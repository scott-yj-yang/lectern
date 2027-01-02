"""PDF ingest: chapters from the outline (or big fonts), running headers, page numbers
and footnotes removed, hyphenated line breaks joined; scanned PDFs refused."""

from __future__ import annotations

import pymupdf
import pytest

from lectern.studio.ingest import IngestError, ingest

BODY = ("The river ran clear and cold beneath the granite walls of the valley, and the light came down "
        "in long bright bands across the water. ")


def make_pdf(path, *, outline=True, image_only=False):
    doc = pymupdf.open()
    titles = ["Chapter One: The River", "Chapter Two: The Meadow", "Chapter Three: The Summit"]
    toc = []
    for c, title in enumerate(titles):
        for page_in_chapter in range(2):
            page = doc.new_page(width=420, height=600)
            if image_only:
                page.draw_rect(pymupdf.Rect(50, 50, 370, 550), color=(0, 0, 0), fill=(0.5, 0.5, 0.5))
                continue
            page.insert_text((150, 30), "THE TEST BOOK", fontsize=8)
            page.insert_text((205, 580), str(doc.page_count), fontsize=8)
            y = 70
            if page_in_chapter == 0:
                toc.append([1, title, doc.page_count])
                page.insert_text((40, y), title, fontsize=18)
                y += 40
            lines = (BODY * 6).split(". ")
            for i in range(0, 10):
                text = lines[i % len(lines)].strip() + "."
                if c == 0 and page_in_chapter == 0 and i == 2:
                    page.insert_text((40, y), "We walked toward the distant moun-", fontsize=11)
                    page.insert_text((40, y + 14), "tains before the evening came.", fontsize=11)
                    y += 40
                    continue
                page.insert_text((40, y), text[:70], fontsize=11)
                y += 26
            if c == 1 and page_in_chapter == 1:
                page.insert_text((40, 555), "1 A footnote about the meadow.", fontsize=7)
    if outline and not image_only:
        doc.set_toc(toc)
    doc.set_metadata({"title": "The Test Book", "author": "A. Writer"})
    doc.save(path)
    return path


def test_pdf_outline_sections(tmp_path):
    book = ingest(make_pdf(tmp_path / "b.pdf"))
    assert book.source == "pdf" and book.title == "The Test Book" and book.author == "A. Writer"
    assert [(s.label, s.title) for s in book.sections] == [
        ("Chapter One", "The River"), ("Chapter Two", "The Meadow"), ("Chapter Three", "The Summit")]
    assert all(s.include for s in book.sections)


def test_pdf_running_header_and_page_numbers_removed(tmp_path):
    book = ingest(make_pdf(tmp_path / "b.pdf"))
    text = " ".join(p.text for s in book.sections for p in s.paragraphs)
    assert "THE TEST BOOK" not in text
    assert not any(p.text.strip().isdigit() for s in book.sections for p in s.paragraphs)
    assert "footnote" not in text


def test_pdf_hyphenation_joined(tmp_path):
    book = ingest(make_pdf(tmp_path / "b.pdf"))
    text = " ".join(p.text for p in book.sections[0].paragraphs)
    assert "distant mountains before" in text


def test_pdf_without_outline_uses_font_size(tmp_path):
    book = ingest(make_pdf(tmp_path / "b.pdf", outline=False))
    assert [s.title for s in book.sections] == ["The River", "The Meadow", "The Summit"]
    assert book.sections[0].label == "Chapter One"


def test_scanned_pdf_rejected(tmp_path):
    with pytest.raises(IngestError, match="no text layer"):
        ingest(make_pdf(tmp_path / "b.pdf", image_only=True))


def test_a_pdf_that_will_not_open_says_so_without_its_path_or_name(tmp_path):
    broken = tmp_path / "Secret Title.pdf"
    broken.write_bytes(b"%PDF-1.7 not really a pdf")
    with pytest.raises(IngestError) as caught:
        ingest(broken)
    assert str(caught.value) == "Could not open the PDF." and caught.value.__cause__ is not None


HAN = "落日映在水面。山间微风吹过松林，小船慢慢靠岸。"


def test_a_pdfs_language_is_what_its_text_is_in(tmp_path):
    """A PDF has no tag that says it. The word timing and the speech check go by it."""
    doc = pymupdf.open()
    for title in ("第一章 山谷", "第二章 河流"):
        page = doc.new_page(width=420, height=600)
        page.insert_text((40, 70), title, fontsize=18, fontname="china-s")
        for i in range(12):
            page.insert_text((40, 110 + 26 * i), HAN, fontsize=11, fontname="china-s")
    doc.save(tmp_path / "zh.pdf")
    book = ingest(tmp_path / "zh.pdf")
    assert "松林" in book.sections[0].paragraphs[0].text and book.words_included > 200
    assert book.language == "zh"
    assert ingest(make_pdf(tmp_path / "en.pdf")).language == "en"
