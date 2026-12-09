from __future__ import annotations

import pytest

from lectern.studio.ingest import IngestError, ingest, parse_xhtml, xhtml_encoding
from lectern.studio.textmodel import Book

from .conftest import YOSEMITE

LOREM = " ".join(["The river ran clear and cold beneath the granite walls."] * 8)


@pytest.mark.skipif(not YOSEMITE.exists(), reason="The Yosemite EPUB is not on this machine")
def test_yosemite_sections():
    book = ingest(YOSEMITE)
    assert book.title == "The Yosemite" and book.author == "John Muir" and book.source == "epub"
    assert len(book.sections) == 21
    included = [s for s in book.sections if s.include]
    assert len(included) == 17
    first = included[0]
    assert (first.id, first.label, first.title, first.kind) == ("s03", "Chapter 1", "The Approach to the Valley", "chapter")
    reasons = {s.title: s.reason for s in book.sections if not s.include}
    assert reasons.get("The Project Gutenberg eBook of The Yosemite") == "front matter"
    assert any(r == "back matter" for r in reasons.values())
    assert sum(1 for r in reasons.values() if r == "table") == 2
    assert 59_000 <= sum(s.words for s in included) <= 61_500
    ch3 = next(s for s in book.sections if s.id == "s05")
    assert ch3.label == "Chapter 3"
    assert any(p.kind == "subheading" and p.text.lower() == "a ride on an avalanche" for p in ch3.paragraphs)
    assert ch3.spoken_title == "Chapter 3. Snow-Storms."
    assert book.cover and book.cover_mime == "image/jpeg"
    assert next(s for s in book.sections if s.id == "s07").title == "The Trees of the Valley"


def test_epub_without_nav_uses_headings(epub_factory):
    path = epub_factory([("Chapter I<br/>The River", [LOREM]), ("", [LOREM]), ("The End", [LOREM])], nav=False)
    book = ingest(path)
    assert [(s.label, s.title) for s in book.sections] == [("Chapter I", "The River"), ("", "Section 2"), ("", "The End")]


def test_nav_titles_used_when_no_heading(epub_factory):
    path = epub_factory([("", [LOREM])], nav=True)
    assert ingest(path).sections[0].title == "Nav Title 1"


def test_drm_epub_rejected(epub_factory):
    path = epub_factory([("Chapter 1", [LOREM])], encrypted=True)
    with pytest.raises(IngestError, match="DRM"):
        ingest(path)


def test_short_non_chapter_excluded(epub_factory):
    path = epub_factory([("Dedication", ["For my mother."]), ("Chapter 1", [LOREM])])
    book = ingest(path)
    assert [(s.include, s.reason) for s in book.sections] == [(False, "too short"), (True, None)]


def test_book_json_roundtrip(epub_factory):
    book = ingest(epub_factory([("Chapter 1<br/>Rivers", [LOREM, "Second paragraph. It has two sentences."])]))
    back = Book.from_json(book.to_json())
    assert back.to_json() == book.to_json()
    p = back.sections[0].paragraphs[1]
    assert p.id == "s01.p002" and p.sentences == ["Second paragraph.", "It has two sentences."]


CURLY = "She wasn\u2019t sure \u2014 \u201cquite\u201d so, caf\u00e9 and all."


@pytest.mark.parametrize("xml_decl", ["", '<?xml version="1.0"?>', "<?xml version='1.0' encoding='utf-8'?>"])
def test_chapters_are_utf8_unless_they_say_otherwise(epub_factory, xml_decl):
    """XML without a declared encoding is UTF-8; lxml's HTML parser assumed Latin-1 and made ’ into â€™."""
    book = ingest(epub_factory([("Chapter 1<br/>Snow", [CURLY])], xml_decl=xml_decl))
    assert book.sections[0].paragraphs[0].text == CURLY


def test_xhtml_encoding_follows_the_xml_rules():
    body = "<html><body><p>caf\u00e9 wasn\u2019t</p></body></html>"
    assert xhtml_encoding(body.encode()) == "utf-8"
    assert xhtml_encoding(b"\xef\xbb\xbf" + body.encode()) == "utf-8"
    assert xhtml_encoding(body.encode("utf-16")) == "utf-16"
    latin = "<?xml version='1.0' encoding='ISO-8859-1'?><html><body><p>caf\u00e9</p></body></html>"
    assert parse_xhtml(latin.encode("latin-1")).text_content() == "caf\u00e9"
    assert parse_xhtml(body.encode("utf-16")).text_content() == "caf\u00e9 wasn\u2019t"
    assert xhtml_encoding("<html><body>caf\u00e9</body></html>".encode("cp1252")) is None   # not UTF-8: let lxml look for a meta charset
