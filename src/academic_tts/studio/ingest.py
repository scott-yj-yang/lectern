"""Book ingest: EPUB (and PDF, see ingest_pdf) -> Book with readable sections.

Scoping rules (spec §7): Project Gutenberg header/license, cover, contents and copyright
pages are front/back matter; sections that are mostly tables, and short non-chapters, are
switched off by default. Images, captions, page numbers and footnote marks are skipped.
"""

from __future__ import annotations

import hashlib
import posixpath
import re
import zipfile
from pathlib import Path
from urllib.parse import unquote

from lxml import etree, html

from .textmodel import Book, Paragraph, Section


class IngestError(Exception):
    pass


NS = {"opf": "http://www.idpf.org/2007/opf", "dc": "http://purl.org/dc/elements/1.1/",
      "c": "urn:oasis:names:tc:opendocument:xmlns:container", "ncx": "http://www.daisy.org/z3986/2005/ncx/",
      "enc": "http://www.w3.org/2001/04/xmlenc#"}
BLOCK = {"p", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "li", "div", "table", "pre", "figure", "ul", "ol",
         "section", "article", "header", "footer", "aside", "dl", "dd", "dt", "hr", "nav"}
HEADINGS = {"h1", "h2", "h3", "h4", "h5", "h6"}
SKIP = {"img", "figure", "figcaption", "pre", "script", "style", "svg", "nav", "aside", "hr"}
SKIP_CLASS = re.compile(r"pagenum|page-?number|caption|footnote|fnanchor|noteref|toc", re.I)
FRONT_TITLES = re.compile(r"^(contents|table of contents|copyright|title page|cover|half title|also by|list of illustrations|illustrations)$", re.I)
BACK_TITLES = re.compile(r"^(index|about the author|colophon|acknowledg(e)?ments)$", re.I)
LABELLED = re.compile(r"^((?:chapter|book|part|appendix|letter|section)\s+[\w.]+)[.:]?\s+(.+)$", re.I)
MIN_WORDS = 40


def _sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for block in iter(lambda: fh.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def _norm(text: str) -> str:
    return re.sub(r"\s+", " ", text.replace("­", "").replace("​", "")).strip()


def ingest(path: Path) -> Book:
    path = Path(path)
    suffix = path.suffix.lower()
    if suffix == ".epub":
        return ingest_epub(path)
    if suffix == ".pdf":
        return ingest_pdf(path)
    raise IngestError(f"Unsupported file type '{path.suffix}': choose an EPUB or a PDF.")


# ---- EPUB ----------------------------------------------------------------------------

def _text_of(el) -> str:
    """Visible text of an element, skipping footnote marks and page numbers; <br> = space."""
    parts: list[str] = []

    def walk(node):
        tag = node.tag if isinstance(node.tag, str) else ""
        tag = tag.split("}")[-1].lower()
        if tag in SKIP or SKIP_CLASS.search(node.get("class") or ""):
            if node.tail:
                parts.append(node.tail)
            return
        if tag == "sup" and node.find(".//a") is not None:
            if node.tail:
                parts.append(node.tail)
            return
        if tag == "br":
            parts.append(" ")
        elif node.text:
            parts.append(node.text)
        for child in node:
            walk(child)
        if node.tail and node is not el:
            parts.append(node.tail)

    walk(el)
    return _norm("".join(parts))


def _heading_parts(el) -> tuple[str, str]:
    """(label, title) from a heading: 'Chapter 1<br/>The Approach' -> ('Chapter 1', 'The Approach')."""
    pieces, current = [], []

    def walk(node):
        tag = (node.tag if isinstance(node.tag, str) else "").split("}")[-1].lower()
        if tag == "br":
            pieces.append("".join(current))
            current.clear()
        elif node.text and tag not in SKIP:
            current.append(node.text)
        for child in node:
            walk(child)
        if node.tail and node is not el:
            current.append(node.tail)

    walk(el)
    pieces.append("".join(current))
    pieces = [_norm(p) for p in pieces if _norm(p)]
    if len(pieces) >= 2:
        return pieces[0], " ".join(pieces[1:])
    if not pieces:
        return "", ""
    m = LABELLED.match(pieces[0])
    if m:
        return m.group(1), m.group(2)
    return "", pieces[0]


def _blocks(body) -> list[tuple[str, object]]:
    """Leaf blocks in document order: (tag, element)."""
    out = []

    def walk(node):
        tag = (node.tag if isinstance(node.tag, str) else "").split("}")[-1].lower()
        if tag in ("table", "pre"):  # tables and preformatted (ASCII) tables read badly aloud
            out.append(("table", node))
            return
        if not tag or tag in SKIP or SKIP_CLASS.search(node.get("class") or ""):
            return
        if tag in HEADINGS or tag == "p":
            out.append((tag, node))
            return
        children = [c for c in node if isinstance(c.tag, str)]
        has_block_child = any(c.tag.split("}")[-1].lower() in BLOCK for c in children)
        if tag in ("li", "blockquote", "div", "dd", "dt") and not has_block_child:
            out.append(("p", node))
            return
        for child in children:
            walk(child)

    walk(body)
    return out


def _nav_titles(z: zipfile.ZipFile, opf_dir: str, manifest: dict, spine_toc: str | None) -> dict[str, str]:
    titles: dict[str, str] = {}
    nav = next((m for m in manifest.values() if "nav" in (m["properties"] or "").split()), None)
    if nav is not None:
        doc = html.fromstring(z.read(nav["path"]))
        for a in doc.iter("a"):
            href = a.get("href") or ""
            file = posixpath.normpath(posixpath.join(posixpath.dirname(nav["path"]), unquote(href.split("#")[0])))
            text = _norm(a.text_content())
            if file and text and file not in titles:
                titles[file] = text
    elif spine_toc and spine_toc in manifest:
        ncx = etree.fromstring(z.read(manifest[spine_toc]["path"]))
        base = posixpath.dirname(manifest[spine_toc]["path"])
        for point in ncx.iter("{%s}navPoint" % NS["ncx"]):
            label = point.find("ncx:navLabel/ncx:text", NS)
            content = point.find("ncx:content", NS)
            if label is None or content is None:
                continue
            file = posixpath.normpath(posixpath.join(base, unquote((content.get("src") or "").split("#")[0])))
            if file not in titles and label.text:
                titles[file] = _norm(label.text)
    return titles


def ingest_epub(path: Path) -> Book:
    try:
        z = zipfile.ZipFile(path)
    except zipfile.BadZipFile as exc:
        raise IngestError(f"Not a valid EPUB (zip) file: {exc}") from exc
    with z:
        names = set(z.namelist())
        try:
            container = etree.fromstring(z.read("META-INF/container.xml"))
            opf_path = container.find(".//c:rootfile", NS).get("full-path")
            opf = etree.fromstring(z.read(opf_path))
        except (KeyError, AttributeError, etree.XMLSyntaxError) as exc:
            raise IngestError(f"Not a valid EPUB: missing or broken package file ({exc})") from exc
        opf_dir = posixpath.dirname(opf_path)

        manifest = {}
        for item in opf.findall(".//opf:manifest/opf:item", NS):
            href = unquote(item.get("href") or "")
            manifest[item.get("id")] = {"path": posixpath.normpath(posixpath.join(opf_dir, href)),
                                        "type": item.get("media-type"), "properties": item.get("properties")}
        spine_el = opf.find(".//opf:spine", NS)
        spine = [manifest[r.get("idref")]["path"] for r in opf.findall(".//opf:spine/opf:itemref", NS)
                 if r.get("idref") in manifest]

        if "META-INF/encryption.xml" in names:
            enc = etree.fromstring(z.read("META-INF/encryption.xml"))
            encrypted = {unquote(r.get("URI") or "") for r in enc.iter("{%s}CipherReference" % NS["enc"])}
            if encrypted & set(spine):
                raise IngestError("This EPUB is DRM-protected; only DRM-free books can be read.")

        def meta(tag: str, default: str = "") -> str:
            el = opf.find(f".//dc:{tag}", NS)
            return _norm(el.text) if el is not None and el.text else default

        cover, cover_mime = None, None
        cover_item = next((m for m in manifest.values() if "cover-image" in (m["properties"] or "").split()), None)
        if cover_item is None:
            cmeta = opf.find(".//opf:meta[@name='cover']", NS)
            if cmeta is not None and cmeta.get("content") in manifest:
                cover_item = manifest[cmeta.get("content")]
        if cover_item is not None and cover_item["path"] in names and (cover_item["type"] or "").startswith("image/"):
            cover, cover_mime = z.read(cover_item["path"]), cover_item["type"]

        titles = _nav_titles(z, opf_dir, manifest, spine_el.get("toc") if spine_el is not None else None)
        raw_sections = []
        for index, file in enumerate(spine, 1):
            try:
                doc = html.fromstring(z.read(file))
            except (KeyError, etree.ParserError):
                continue
            body = doc.find(".//body")
            if body is None:
                continue
            sid = f"s{index:02d}"
            label, title, paragraphs = "", "", []
            table_words = 0
            for tag, el in _blocks(body):
                if tag == "table":
                    table_words += len(_norm(el.text_content()).split())
                    continue
                if tag in HEADINGS:
                    if not paragraphs and not label and not title:
                        label, title = _heading_parts(el)
                        continue
                    text = _text_of(el)
                    if text:
                        paragraphs.append(Paragraph(f"{sid}.p{len(paragraphs) + 1:03d}", "subheading", text))
                    continue
                text = _text_of(el)
                if text:
                    paragraphs.append(Paragraph(f"{sid}.p{len(paragraphs) + 1:03d}", "text", text))
            text_words = sum(p.words for p in paragraphs if p.kind == "text")
            if text_words + table_words < 5 and not (label or title):
                continue  # cover image wrappers and empty files
            if not title and not label:
                title = titles.get(file) or f"Section {index}"
            raw_sections.append((index, sid, label, title, paragraphs, text_words, table_words, file))

    sections = []
    seen_chapter = False
    for index, sid, label, title, paragraphs, text_words, table_words, _file in raw_sections:
        heading = f"{label} {title}".strip()
        full_text = " ".join(p.text for p in paragraphs[:3])
        gutenberg = "project gutenberg" in heading.lower() or "*** start of" in full_text.lower() \
            or "*** end of" in full_text.lower()
        kind, include, reason = "chapter", True, None
        if gutenberg or FRONT_TITLES.match(title) or BACK_TITLES.match(title):
            front = not seen_chapter and not BACK_TITLES.match(title)
            kind, include, reason = ("front" if front else "back"), False, ("front matter" if front else "back matter")
        elif re.match(r"^appendix\b", heading, re.I):
            kind = "appendix"
        elif not label and text_words < MIN_WORDS:
            kind = "other"
        if include and table_words > text_words:
            include, reason = False, "table"
        if include and text_words < MIN_WORDS and kind != "chapter":
            include, reason = False, "too short"
        if kind == "chapter" and include:
            seen_chapter = True
        sections.append(Section(sid, index, label, title, kind, include, reason, paragraphs))

    if not sections:
        raise IngestError("No readable text found in this EPUB.")
    digest = _sha256(path)
    return Book(id="b_" + digest[:8], title=meta("title", path.stem), author=meta("creator", "Unknown author"),
                language=meta("language", "en"), source="epub", source_sha256=digest, sections=sections,
                cover=cover, cover_mime=cover_mime)


def ingest_pdf(path: Path) -> Book:  # implemented in Task 4
    raise IngestError("PDF support is not available yet.")
