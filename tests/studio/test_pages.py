"""Original pages: a section's own XHTML from the stored EPUB, with data-pid on exactly the
elements ingest turned into paragraphs, scripts removed, resources served from the manifest only."""

from __future__ import annotations

import zipfile
from pathlib import Path

import pytest
from lxml import html

from lectern.studio.ingest import _text_of, ingest
from lectern.studio.pages import epub_resource, section_breaks, section_page

from .conftest import CONTAINER, YOSEMITE, make_epub

LOREM = " ".join(["The river ran clear and cold beneath the granite walls."] * 8)

CH1 = f"""<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>One</title><link rel="stylesheet" type="text/css" href="../css/style.css"/>
<script type="text/javascript">document.title = "x";</script></head>
<body onload="steal()">
<h1 class="chapter">Chapter 1<br/>The River</h1>
<p class="first">{LOREM}<sup><a href="#fn1" id="r1">1</a></sup> and more.</p>
<script>alert(1)</script>
<div class="box"><p onclick="x()">Inside a box, a paragraph of its own.</p>
<p>Another one <span class="pagenum">[12]</span>with a page number.</p></div>
<p><img src="../images/pic.jpg" alt="A picture"/></p>
<p>   </p>
<h3>A Ride on an Avalanche</h3>
<ul><li>First item of a list.</li><li>Second <a href="javascript:alert(2)">item</a> of a list.</li></ul>
<blockquote>Words someone else wrote, quoted here.</blockquote>
<table><tr><td>Yosemite</td><td>12 miles</td></tr></table>
<div class="footnote"><p id="fn1">1. A footnote that is not read.</p></div>
<p>The last paragraph. It has two sentences.</p>
</body></html>"""

CH2 = f"""<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Two</title></head>
<body><div><div><p>{LOREM}</p></div><p>No heading here, so the title comes from the nav.</p></div></body></html>"""

CH3 = f"""<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Three</title></head>
<body><h2><img src="../images/pic.jpg" alt=""/></h2><h2>Chapter III. Snow-Storms</h2>
<p>{LOREM}</p><h2>Later Heading</h2><p>After the later heading.</p></body></html>"""


def rich_epub(tmp_path: Path) -> Path:
    """Three chapters with what real books have: scripts, event handlers, nested divs, lists, a
    table, a footnote, a picture, a stylesheet, an empty heading and a section without one."""
    path = tmp_path / "rich.epub"
    with zipfile.ZipFile(path, "w") as z:
        z.writestr("mimetype", "application/epub+zip")
        z.writestr("META-INF/container.xml", CONTAINER)
        z.writestr("OEBPS/text/ch1.xhtml", CH1)
        z.writestr("OEBPS/text/ch2.xhtml", CH2)
        z.writestr("OEBPS/text/ch3.xhtml", CH3)
        z.writestr("OEBPS/css/style.css", "p { text-indent: 1em; }")
        z.writestr("OEBPS/images/pic.jpg", b"\xff\xd8\xff\xe0 not really a jpeg")
        z.writestr("OEBPS/secret.txt", "not in the manifest")
        z.writestr("OEBPS/nav.xhtml", '<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml" '
                   'xmlns:epub="http://www.idpf.org/2007/ops"><body><nav epub:type="toc"><ol>'
                   '<li><a href="text/ch1.xhtml">One</a></li><li><a href="text/ch2.xhtml">The Meadow</a></li>'
                   '<li><a href="text/ch3.xhtml">Three</a></li></ol></nav></body></html>')
        z.writestr("OEBPS/content.opf", '''<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
 <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Rich Book</dc:title>
 <dc:creator>A. Writer</dc:creator><dc:language>en</dc:language></metadata>
 <manifest>
  <item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
  <item id="c2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>
  <item id="c3" href="text/ch3.xhtml" media-type="application/xhtml+xml"/>
  <item id="css" href="css/style.css" media-type="text/css"/>
  <item id="pic" href="images/pic.jpg" media-type="image/jpeg"/>
  <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
 </manifest><spine><itemref idref="c1"/><itemref idref="c2"/><itemref idref="c3"/></spine></package>''')
    return path


def _marked(page: str) -> list[tuple[str, object]]:
    doc = html.fromstring(page.encode())
    return [(el.get("data-pid"), el) for el in doc.iter() if isinstance(el.tag, str) and el.get("data-pid")]


def _assert_every_paragraph_marked(path: Path) -> None:
    book = ingest(path)
    assert book.sections
    for section in book.sections:
        page, _spine_path = section_page(path, section)
        marked = _marked(page)
        ids = [pid for pid, _ in marked]
        assert [pid for pid in ids if pid != f"{section.id}.title"] == [p.id for p in section.paragraphs], section.id
        assert ids.count(f"{section.id}.title") <= 1
        texts = {p.id: p.text for p in section.paragraphs}
        for pid, el in marked:          # the marked element is the one whose text the narrator read
            if pid in texts:
                assert _text_of(el) == texts[pid], pid


def test_every_paragraph_of_every_section_gets_a_data_pid(tmp_path):
    _assert_every_paragraph_marked(rich_epub(tmp_path))
    _assert_every_paragraph_marked(make_epub(tmp_path, [("Chapter 1<br/>Snow", [LOREM, "Two. Sentences."]),
                                                        ("", [LOREM]), ("Chapter 3", [LOREM])], name="plain.epub"))


@pytest.mark.skipif(not YOSEMITE.exists(), reason="The Yosemite EPUB is not on this machine")
def test_every_paragraph_of_the_yosemite_gets_a_data_pid():
    _assert_every_paragraph_marked(YOSEMITE)


def test_the_heading_taken_as_the_title_is_marked(tmp_path):
    path = rich_epub(tmp_path)
    book = ingest(path)
    s1, s2, s3 = book.sections
    ids = [pid for pid, _ in _marked(section_page(path, s1)[0])]
    assert ids[0] == "s01.title" and (s1.label, s1.title) == ("Chapter 1", "The River")
    title_el = _marked(section_page(path, s1)[0])[0][1]
    assert title_el.tag == "h1"
    assert "s02.title" not in [pid for pid, _ in _marked(section_page(path, s2)[0])]   # title from the nav
    marked3 = _marked(section_page(path, s3)[0])
    assert marked3[0][0] == "s03.title" and marked3[0][1].text_content().strip() == "Chapter III. Snow-Storms"
    assert [p.kind for p in s3.paragraphs] == ["text", "subheading", "text"]


def test_pages_have_no_scripts_or_handlers_and_keep_relative_resources(tmp_path):
    path = rich_epub(tmp_path)
    section = ingest(path).sections[0]
    page, spine_path = section_page(path, section)
    assert spine_path == "OEBPS/text/ch1.xhtml"
    doc = html.fromstring(page.encode())
    assert doc.findall(".//script") == []
    attrs = [(k, v) for el in doc.iter() if isinstance(el.tag, str) for k, v in el.attrib.items()]
    assert not [k for k, _ in attrs if k.lower().startswith("on")]
    assert not [v for _, v in attrs if v.strip().lower().startswith("javascript:")]
    assert doc.find(".//img").get("src") == "../images/pic.jpg"
    assert doc.find(".//link").get("href") == "../css/style.css"
    assert "Inside a box" in page and "with a page number" in page        # text around scripts is kept
    assert page.lstrip().lower().startswith("<!doctype html>")
    assert doc.find(".//meta[@charset]") is not None


def test_resources_come_from_the_manifest_only(tmp_path):
    path = rich_epub(tmp_path)
    data, mime = epub_resource(path, "OEBPS/css/style.css")
    assert data == b"p { text-indent: 1em; }" and mime == "text/css"
    data, mime = epub_resource(path, "OEBPS/images/pic.jpg")
    assert mime == "image/jpeg" and data.startswith(b"\xff\xd8")
    for bad in ("OEBPS/secret.txt", "META-INF/container.xml", "OEBPS/../META-INF/container.xml",
                "../../etc/passwd", "/etc/passwd", "OEBPS/css/../../OEBPS/secret.txt", ""):
        with pytest.raises(KeyError):
            epub_resource(path, bad)
    # a spine document fetched as a resource has no scripts either
    data, mime = epub_resource(path, "OEBPS/text/ch1.xhtml")
    assert mime.startswith("text/html") and b"<script" not in data and b"onclick" not in data


def test_original_pages_keep_curly_quotes_without_a_declared_encoding(tmp_path):
    text = "She wasn\u2019t sure \u2014 \u201cquite\u201d so."
    path = make_epub(tmp_path, [("Chapter 1<br/>Snow", [text])], xml_decl="", name="nodecl.epub")
    page, _ = section_page(path, ingest(path).sections[0])
    assert text in page and "\u00e2\u0080" not in page


# ---- section breaks: what the narration pauses for (2026-12-09-chapter-pauses-design.md) ----------

def test_section_breaks_are_the_paragraphs_after_an_ornament_or_a_rule(tmp_path):
    """Ace marks the sections inside its chapters with <p class="center"><img alt=""/></p>; other books
    use <hr/>. Ingest skips both, so the narration had no pause there."""
    paras = [LOREM, '<img src="orn.gif" alt=""/>', "After the ornament.", "Next paragraph.", "<hr/>",
             "After the rule.", 'An <img src="x.gif" alt=""/> inline image.', "Last."]
    path = make_epub(tmp_path, [('Chapter 1<br/><img src="c.gif" alt=""/>Snow', paras)], name="breaks.epub")
    section = ingest(path).sections[0]
    ids = {p.text: p.id for p in section.paragraphs}
    assert len(section.paragraphs) == 6                   # the ornament and the rule are not paragraphs
    assert section_breaks(path, section) == {ids["After the ornament."], ids["After the rule."]}


def test_a_picture_before_a_subheading_is_a_break_and_one_before_the_title_is_not(tmp_path):
    path = rich_epub(tmp_path)
    s1, s2, s3 = ingest(path).sections
    assert s1.paragraphs[3].kind == "subheading"
    assert section_breaks(path, s1) == {s1.paragraphs[3].id}
    assert section_breaks(path, s2) == set()
    assert section_breaks(path, s3) == set()             # its <h2><img/></h2> comes before anything read
