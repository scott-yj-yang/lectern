"""Original pages for the Reader: a section's own XHTML from the book's stored EPUB, so the app
can show the book as it was designed (styles, images) and still follow the narration.

* Section `sNN` is spine item NN (as in ingest). The page is that spine document parsed the way
  ingest parses it, walked with the same `ingest.section_blocks`, and marked up: every element
  that became a paragraph gets `data-pid="sNN.pNNN"` (the stored paragraph ids, in order) and the
  heading ingest took as the section's label/title gets `data-pid="sNN.title"`.
* Nothing runs: `<script>`, `<base>`, meta refresh, `on*` attributes and `javascript:` URLs are
  removed. Resource URLs stay relative to the spine document (`section_page` returns its path in
  the EPUB), so a client resolves them against the EPUB resource route, which serves only what the
  OPF manifest lists (`epub_resource`: no path traversal, no files outside the manifest).
* The words are never changed (invariant 3): the markup only gains attributes.
"""

from __future__ import annotations

import difflib
import logging
import mimetypes
import posixpath
import re
import zipfile
from pathlib import Path

from lxml import html

from .ingest import epub_package, parse_xhtml, section_blocks, spine_body
from .textmodel import Paragraph, Section

log = logging.getLogger("lectern.studio.pages")

HTML_TYPES = ("application/xhtml+xml", "text/html")
_URL_JUNK = re.compile(r"[\s\x00-\x1f]+")


def _match(stored: list[Paragraph], blocks: list[tuple[str, str, object]]) -> list[tuple[Paragraph, object]]:
    """Stored paragraphs paired with the elements they came from. Identical texts in the same order
    (always, unless ingest changed since the book was imported); otherwise matched on their text,
    and a paragraph whose element can't be found is left unmarked."""
    walked = [text for _kind, text, _el in blocks]
    if [p.text for p in stored] == walked:
        return [(p, el) for p, (_kind, _text, el) in zip(stored, blocks)]
    matcher = difflib.SequenceMatcher(a=[p.text for p in stored], b=walked, autojunk=False)
    pairs = [(stored[m.a + k], blocks[m.b + k][2]) for m in matcher.get_matching_blocks() for k in range(m.size)]
    log.info("page: %d of %d stored paragraphs matched the EPUB's elements", len(pairs), len(stored))
    return pairs


def _sanitize(root) -> None:
    """Remove what could run or redirect: scripts, <base>, meta refresh, on* handlers, script URLs."""
    for el in list(root.iter()):
        if not isinstance(el.tag, str):
            continue
        tag = el.tag.split("}")[-1].lower()
        if tag in ("script", "base") or (tag == "meta" and (el.get("http-equiv") or "").lower() == "refresh"):
            el.drop_tree()          # keeps the element's tail text
            continue
        for name, value in list(el.attrib.items()):
            url = _URL_JUNK.sub("", value).lower()
            if name.lower().startswith("on") or url.startswith(("javascript:", "vbscript:")):
                del el.attrib[name]


def _serialize(root) -> str:
    """HTML5 text (UTF-8 declared in a <meta charset>, replacing any other charset declaration)."""
    head = root.find("head")
    if head is None:
        head = html.Element("head")
        root.insert(0, head)
    for meta in head.findall("meta"):
        if meta.get("charset") is not None or (meta.get("http-equiv") or "").lower() == "content-type":
            meta.drop_tree()
    charset = html.Element("meta")
    charset.set("charset", "utf-8")
    head.insert(0, charset)
    return "<!DOCTYPE html>\n" + html.tostring(root, encoding="unicode", method="html")


def section_page(epub_path: Path, section: Section) -> tuple[str, str]:
    """(the section's page as HTML with data-pid marks, the spine document's path in the EPUB).
    KeyError if the EPUB has no such spine document."""
    with zipfile.ZipFile(epub_path) as z:
        _opf, _manifest, spine = epub_package(z)
        if not 1 <= section.index <= len(spine):
            raise KeyError(section.id)
        path = spine[section.index - 1]
        body = spine_body(z, path)
    if body is None:
        raise KeyError(section.id)
    _label, _title, title_el, blocks, _table_words = section_blocks(body)
    if title_el is not None:
        title_el.set("data-pid", f"{section.id}.title")
    for paragraph, el in _match(section.paragraphs, blocks):
        el.set("data-pid", paragraph.id)
    root = body.getroottree().getroot()
    _sanitize(root)
    return _serialize(root), path


BREAK_TAGS = ("hr", "img", "svg", "image")


def section_breaks(epub_path: Path, section: Section) -> set[str]:
    """The paragraphs of a section that follow a section break in its EPUB: an `<hr>`, or an image (an
    ornament like Ace's `<p class="center"><img alt=""/></p>`, or a picture) between two things that
    are read. Ingest skips both, so the narration learns of them only here. An image inside a paragraph
    or inside the title is not a break; nor is one before anything is read. The words are untouched;
    a paragraph whose element can't be matched is never marked. KeyError: no such spine document."""
    with zipfile.ZipFile(epub_path) as z:
        _opf, _manifest, spine = epub_package(z)
        if not 1 <= section.index <= len(spine):
            raise KeyError(section.id)
        body = spine_body(z, spine[section.index - 1])
    if body is None:
        raise KeyError(section.id)
    _label, _title, title_el, blocks, _table_words = section_blocks(body)
    starts = {el for _kind, _text, el in blocks}
    read = [el for _kind, _text, el in blocks] + ([title_el] if title_el is not None else [])
    inside = {node for el in read for node in el.iter()}
    after_break, seen, pending = set(), False, False
    for el in body.iter():
        if el in starts or el is title_el:
            if pending and el in starts:
                after_break.add(el)
            seen, pending = True, False
            continue
        if el in inside or not isinstance(el.tag, str):
            continue
        if seen and el.tag.split("}")[-1].lower() in BREAK_TAGS:
            pending = True
    return {p.id for p, el in _match(section.paragraphs, blocks) if el in after_break}


def epub_resource(epub_path: Path, path: str) -> tuple[bytes, str]:
    """(bytes, media type) of a file the EPUB's manifest lists, by its path from the EPUB's root
    (e.g. "OEBPS/css/style.css"). KeyError for anything else. HTML documents are served with
    the same scripts removed as pages."""
    wanted = posixpath.normpath(path) if path else ""
    with zipfile.ZipFile(epub_path) as z:
        _opf, manifest, _spine = epub_package(z)
        item = next((m for m in manifest.values() if m["path"] == wanted), None)
        if item is None or not wanted or wanted.startswith(("/", "../")):
            raise KeyError(path)
        data = z.read(item["path"])           # KeyError if listed but not in the zip
    mime = item["type"] or mimetypes.guess_type(wanted)[0] or "application/octet-stream"
    if mime in HTML_TYPES:
        root = parse_xhtml(data).getroottree().getroot()
        _sanitize(root)
        return _serialize(root).encode(), "text/html; charset=utf-8"
    return data, mime
