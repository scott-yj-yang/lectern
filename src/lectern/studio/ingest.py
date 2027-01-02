"""Book ingest: EPUB (and PDF, see ingest_pdf) -> Book with readable sections.

Scoping rules (spec §7): Project Gutenberg header/license, cover, contents and copyright
pages are front/back matter; sections that are mostly tables, and short non-chapters, are
switched off by default. Images, captions, page numbers and footnote marks are skipped.
"""

from __future__ import annotations

import codecs
import hashlib
import os
import posixpath
import re
import zipfile
from pathlib import Path
from urllib.parse import unquote

from lxml import etree, html

from ..text_units import mostly_chinese, reading_units
from .textmodel import Book, Paragraph, Section


class IngestError(Exception):
    pass


class InICloudError(IngestError):
    """Some of a book's files are still in iCloud (placeholders, or evicted "dataless" files), not on this Mac."""


SF_DATALESS = 0x40000000   # <sys/stat.h>: the file's contents are in iCloud; reading it makes macOS download it


def is_dataless(path) -> bool:
    """True for a file or folder iCloud has evicted ("Optimize Mac Storage" on current macOS keeps the name and
    flags it dataless instead of leaving a `.X.icloud` placeholder). lstat only: asking doesn't download it."""
    try:
        return bool(os.lstat(path).st_flags & SF_DATALESS)
    except (OSError, AttributeError):
        return False


NS = {"opf": "http://www.idpf.org/2007/opf", "dc": "http://purl.org/dc/elements/1.1/",
      "c": "urn:oasis:names:tc:opendocument:xmlns:container", "ncx": "http://www.daisy.org/z3986/2005/ncx/",
      "enc": "http://www.w3.org/2001/04/xmlenc#"}
BLOCK = {"p", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "li", "div", "table", "pre", "figure", "ul", "ol",
         "section", "article", "header", "footer", "aside", "dl", "dd", "dt", "hr", "nav"}
HEADINGS = {"h1", "h2", "h3", "h4", "h5", "h6"}
SKIP = {"img", "figure", "figcaption", "pre", "script", "style", "svg", "nav", "aside", "hr"}
SKIP_CLASS = re.compile(r"pagenum|page-?number|caption|footnote|fnanchor|noteref|toc", re.I)
FRONT_TITLES = re.compile(r"^(contents|table of contents|copyright|title page|cover|half title|also by|list of illustrations|"
                          r"illustrations|目[录錄]|版[权權](?:信息|資訊|页|頁)?|封面|扉[页頁])$", re.I)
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


_XML_ENCODING = re.compile(rb"""^<\?xml[^>]*?\bencoding\s*=\s*["']([A-Za-z0-9._:-]+)["']""")
_HTML_PARSERS: dict[str, html.HTMLParser] = {}


def xhtml_encoding(data: bytes) -> str | None:
    """The encoding of an EPUB content document by the XML rules: a byte-order mark, else the XML
    declaration's encoding, else UTF-8 (what EPUB requires). None when the bytes aren't UTF-8 and nothing is
    declared (a book made against the rules): then lxml looks for a `<meta charset>` itself.
    lxml's HTML parser, left to itself, reads an undeclared file as Latin-1, turning every ’ into â€™."""
    if data.startswith(codecs.BOM_UTF8):
        return "utf-8"
    if data.startswith((codecs.BOM_UTF16_LE, codecs.BOM_UTF16_BE)):
        return "utf-16"
    if m := _XML_ENCODING.match(data.lstrip()):
        try:
            return codecs.lookup(m.group(1).decode("ascii")).name
        except LookupError:
            pass
    try:
        data.decode("utf-8")
    except UnicodeDecodeError:
        return None
    return "utf-8"


def parse_xhtml(data: bytes):
    """An EPUB content document (XHTML) parsed leniently as HTML, decoded as `xhtml_encoding` says."""
    encoding = xhtml_encoding(data)
    if encoding is None:
        return html.fromstring(data)
    parser = _HTML_PARSERS.get(encoding)
    if parser is None:
        parser = _HTML_PARSERS[encoding] = html.HTMLParser(encoding=encoding)
    return html.fromstring(data, parser=parser)


def pack_epub_folder(folder: Path, out: Path) -> Path:
    """Zip an unpacked EPUB into a standard EPUB file. Apple Books keeps the books in its library as folders
    named `*.epub`. `mimetype` goes first and uncompressed (the EPUB rule); the rest follows in path order with
    fixed timestamps, so the same folder always packs to the same bytes and so to the same book id. Hidden files
    (Finder's `.DS_Store`) and symlinks are left out: only the folder's own files go into the book."""
    folder = Path(folder)
    if not (folder / "META-INF" / "container.xml").is_file():
        raise IngestError(f"'{folder.name}' is a folder, not an EPUB: it has no META-INF/container.xml.")
    files: list[tuple[str, Path]] = []
    for p in folder.rglob("*"):
        rel = p.relative_to(folder)
        if (p.name.startswith(".") and p.name.endswith(".icloud")) or is_dataless(p):
            raise InICloudError("Some of this book's files are still in iCloud, not on this Mac. Open the book in "
                              "Books once so it downloads, then import it again.")
        if any(part.startswith(".") for part in rel.parts) or p.is_symlink() or not p.is_file():
            continue
        if rel.as_posix() != "mimetype":
            files.append((rel.as_posix(), p))

    def entry(name: str) -> zipfile.ZipInfo:
        info = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
        info.external_attr = 0o644 << 16
        return info

    with zipfile.ZipFile(out, "w") as z:
        z.writestr(entry("mimetype"), b"application/epub+zip", compress_type=zipfile.ZIP_STORED)
        for name, p in sorted(files):
            z.writestr(entry(name), p.read_bytes(), compress_type=zipfile.ZIP_DEFLATED, compresslevel=6)
    return out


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


def section_blocks(body) -> tuple[str, str, object | None, list[tuple[str, str, object]], int]:
    """What ingest takes from one spine document's body, in document order: the label and title
    (from the first heading before any paragraph), the heading element they came from (None if
    none did), the paragraphs as (kind, text, element) and the words in tables. Shared by ingest
    and the original pages (`pages.py`), so both always agree on what became a paragraph."""
    label, title, title_el = "", "", None
    blocks: list[tuple[str, str, object]] = []
    table_words = 0
    for tag, el in _blocks(body):
        if tag == "table":
            table_words += reading_units(_norm(el.text_content()))
            continue
        if tag in HEADINGS:
            if not blocks and not label and not title:
                label, title = _heading_parts(el)
                if label or title:
                    title_el = el
                continue
            text = _text_of(el)
            if text:
                blocks.append(("subheading", text, el))
            continue
        text = _text_of(el)
        if text:
            blocks.append(("text", text, el))
    return label, title, title_el, blocks, table_words


def spine_body(z: zipfile.ZipFile, file: str):
    """The <body> of a spine document as ingest parses it (lxml's HTML parser), or None."""
    try:
        doc = parse_xhtml(z.read(file))
    except (KeyError, etree.ParserError):
        return None
    return doc.find(".//body")


class FolderPackage:
    """An unpacked EPUB (a folder named `*.epub`, as Apple Books keeps its library) read like the zip it stands
    for: `read(member)` returns a member's bytes, so `epub_package(FolderPackage(folder))` works without packing
    the book. It only reads. A member that is missing, not a file, outside the folder or reached through a
    symlink raises KeyError, as a zip does for a name it lacks. `read` is the function that reads a file's bytes
    (the scanner passes its own, to count reads)."""

    def __init__(self, root: Path, read=None):
        self.root = Path(root)
        self._base = self.root.resolve()
        self._read = read or (lambda p: p.read_bytes())

    def read(self, name: str) -> bytes:
        rel = posixpath.normpath(name)
        if rel in (".", "..") or rel.startswith(("/", "../")):
            raise KeyError(name)
        path = self._base
        for part in rel.split("/"):
            path = path / part
            if path.is_symlink():
                raise KeyError(name)
        if not path.resolve().is_relative_to(self._base) or not path.is_file():
            raise KeyError(name)
        return self._read(path)


def opf_metadata(opf) -> dict:
    """Title, first creator and language from a package document, each whitespace-normalized; None when absent
    or blank."""
    def meta(tag: str) -> str | None:
        el = opf.find(f".//dc:{tag}", NS)
        return (_norm(el.text) or None) if el is not None and el.text else None
    return {"title": meta("title"), "author": meta("creator"), "language": meta("language")}


def cover_member(opf, manifest: dict) -> str | None:
    """The member path of the cover image: the manifest item with `cover-image` in its properties, else the item
    `<meta name="cover">` names. None when there is none or it isn't an image."""
    item = next((m for m in manifest.values() if "cover-image" in (m["properties"] or "").split()), None)
    if item is None:
        cmeta = opf.find(".//opf:meta[@name='cover']", NS)
        if cmeta is not None and cmeta.get("content") in manifest:
            item = manifest[cmeta.get("content")]
    if item is None or not (item["type"] or "").startswith("image/"):
        return None
    return item["path"]


def encrypted_spine(encryption_xml: bytes | None, spine_paths: list[str]) -> bool:
    """True when META-INF/encryption.xml encrypts a spine (content) document: DRM. Font obfuscation (Adobe's or
    the IDPF's) names only font files, so a book with obfuscated fonts stays readable."""
    if not encryption_xml:
        return False
    enc = etree.fromstring(encryption_xml)
    encrypted = {unquote(r.get("URI") or "") for r in enc.iter("{%s}CipherReference" % NS["enc"])}
    return bool(encrypted & set(spine_paths))


def epub_package(z) -> tuple[object, dict[str, dict], list[str]]:
    """The package (OPF) document, the manifest (id -> path from the zip root, media type,
    properties) and the spine (paths in reading order). Section sNN is spine item NN.
    `z` is a ZipFile or anything with the same `read(member)` (a FolderPackage)."""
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
    spine = [manifest[r.get("idref")]["path"] for r in opf.findall(".//opf:spine/opf:itemref", NS)
             if r.get("idref") in manifest]
    return opf, manifest, spine


def _nav_titles(z: zipfile.ZipFile, manifest: dict, spine_toc: str | None) -> dict[str, str]:
    titles: dict[str, str] = {}
    nav = next((m for m in manifest.values() if "nav" in (m["properties"] or "").split()), None)
    if nav is not None:
        doc = parse_xhtml(z.read(nav["path"]))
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
        opf, manifest, spine = epub_package(z)
        spine_el = opf.find(".//opf:spine", NS)

        enc = z.read("META-INF/encryption.xml") if "META-INF/encryption.xml" in names else None
        if encrypted_spine(enc, spine):
            raise IngestError("This EPUB is DRM-protected; only DRM-free books can be read.")
        meta = opf_metadata(opf)

        cover, cover_mime = None, None
        member = cover_member(opf, manifest)
        if member is not None and member in names:
            cover = z.read(member)
            cover_mime = next(m["type"] for m in manifest.values() if m["path"] == member)

        titles = _nav_titles(z, manifest, spine_el.get("toc") if spine_el is not None else None)
        raw_sections = []
        for index, file in enumerate(spine, 1):
            body = spine_body(z, file)
            if body is None:
                continue
            sid = f"s{index:02d}"
            label, title, _title_el, blocks, table_words = section_blocks(body)
            paragraphs = [Paragraph(f"{sid}.p{n:03d}", kind, text) for n, (kind, text, _el) in enumerate(blocks, 1)]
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
    return Book(id="b_" + digest[:8], title=meta["title"] or path.stem, author=meta["author"] or "Unknown author",
                language=meta["language"] or "en", source="epub", source_sha256=digest, sections=sections,
                cover=cover, cover_mime=cover_mime)


# ---- PDF -----------------------------------------------------------------------------

def _pdf_lines(page) -> list[dict]:
    """Text lines of a page: text, size (dominant span), bbox, block number."""
    out = []
    for block in page.get_text("dict")["blocks"]:
        if block.get("type") != 0:
            continue
        for line in block["lines"]:
            spans = [sp for sp in line["spans"] if sp["text"].strip()]
            if not spans:
                continue
            text = "".join(sp["text"] for sp in line["spans"])
            size = max(spans, key=lambda sp: len(sp["text"]))["size"]
            out.append({"text": _norm(text), "size": round(size, 1), "y0": line["bbox"][1], "y1": line["bbox"][3],
                        "block": block["number"]})
    return out


def _join_lines(lines: list[str]) -> str:
    text = ""
    for line in lines:
        if text.endswith("-") and line[:1].islower() and len(text) > 1 and text[-2].isalpha():
            text = text[:-1] + line
        else:
            text = f"{text} {line}" if text else line
    return _norm(text)


def ingest_pdf(path: Path) -> Book:
    import pymupdf

    try:
        doc = pymupdf.open(path)
    except Exception as exc:  # noqa: BLE001 - pymupdf raises its own types
        raise IngestError("Could not open the PDF.") from exc
    if doc.needs_pass:
        raise IngestError("This PDF is password-protected.")
    if doc.page_count == 0:
        raise IngestError("This PDF has no pages.")
    pages = [_pdf_lines(page) for page in doc]
    chars = sum(len(line["text"]) for lines in pages for line in lines)
    if chars / doc.page_count < 20:
        raise IngestError("This PDF has no text layer (scanned pages); OCR is not supported.")

    from collections import Counter

    sizes = Counter()
    for lines in pages:
        for line in lines:
            sizes[line["size"]] += len(line["text"])
    body = sizes.most_common(1)[0][0]

    # Running headers/footers: lines in the top/bottom 8% that repeat (digits ignored) on >= half the pages.
    heights = [page.rect.height for page in doc]
    edge = Counter()
    for lines, h in zip(pages, heights):
        seen = set()
        for line in lines:
            if line["y0"] < 0.08 * h or line["y1"] > 0.92 * h:
                seen.add(re.sub(r"\d+", "#", line["text"].lower()))
        edge.update(seen)
    repeated = {k for k, n in edge.items() if n >= max(2, 0.5 * doc.page_count)}

    def keep(line, h) -> bool:
        at_edge = line["y0"] < 0.08 * h or line["y1"] > 0.92 * h
        if at_edge and (re.sub(r"\d+", "#", line["text"].lower()) in repeated
                        or re.fullmatch(r"[\divxlcm]+", line["text"].lower())):
            return False
        if line["size"] <= body * 0.8 and line["y0"] > 0.85 * h:
            return False  # footnote
        return True

    toc = [(title, page) for level, title, page, *_ in doc.get_toc() if level == 1 and page >= 1]
    heading_size = body * 1.25
    # Assemble paragraphs per page with their page numbers; headings flagged.
    items: list[tuple[int, str, str]] = []  # (page_no, kind, text)
    for page_no, (lines, h) in enumerate(zip(pages, heights), 1):
        kept = [ln for ln in lines if keep(ln, h)]
        current: list[str] = []
        last_block, last_y1 = None, None
        for line in kept:
            if line["size"] >= heading_size:
                if current:
                    items.append((page_no, "text", _join_lines(current)))
                    current = []
                items.append((page_no, "heading", line["text"]))
                last_block, last_y1 = None, None
                continue
            new_para = last_block is not None and (line["block"] != last_block and line["y0"] - last_y1 > body * 0.9)
            if current and (new_para or (last_y1 is not None and line["y0"] - last_y1 > body * 1.6)):
                items.append((page_no, "text", _join_lines(current)))
                current = []
            current.append(line["text"])
            last_block, last_y1 = line["block"], line["y1"]
        if current:
            items.append((page_no, "text", _join_lines(current)))

    # Merge a paragraph that continues across a page break.
    merged: list[tuple[int, str, str]] = []
    for item in items:
        if merged and item[1] == "text" and merged[-1][1] == "text" and item[0] == merged[-1][0] + 1 \
                and not re.search(r"[.!?:”\"’)]$", merged[-1][2]) and item[2][:1].islower():
            merged[-1] = (merged[-1][0], "text", _join_lines([merged[-1][2], item[2]]))
        else:
            merged.append(item)

    starts: list[tuple[int, str]] = []
    if toc:
        starts = [(page, title) for title, page in toc]
    elif any(kind == "heading" for _, kind, _ in merged):
        starts = []  # by headings, handled below
    else:
        starts = [(p, f"Pages {p}\u2013{min(p + 9, doc.page_count)}") for p in range(1, doc.page_count + 1, 10)]

    raw: list[tuple[str, list[tuple[str, str]]]] = []  # (heading text, [(kind, text)])
    if starts:
        bounds = starts + [(doc.page_count + 1, "")]
        for (page, title), (next_page, _) in zip(bounds, bounds[1:]):
            body_items = [(k, t) for p, k, t in merged if page <= p < next_page]
            if body_items and body_items[0][0] == "heading" and _norm(body_items[0][1]).lower() == _norm(title).lower():
                body_items = body_items[1:]
            raw.append((title, [(("subheading" if k == "heading" else k), t) for k, t in body_items]))
    else:
        for _, kind, text in merged:
            if kind == "heading" or not raw:
                raw.append((text if kind == "heading" else "", []))
                if kind == "heading":
                    continue
            raw[-1][1].append(("text", text))

    sections: list[Section] = []
    for index, (heading, body_items) in enumerate(raw, 1):
        sid = f"s{index:02d}"
        m = LABELLED.match(heading)
        label, title = (m.group(1), m.group(2)) if m else ("", heading or f"Section {index}")
        paragraphs = [Paragraph(f"{sid}.p{n:03d}", kind, text) for n, (kind, text) in enumerate(body_items, 1)]
        section = Section(sid, index, label, title, "chapter", True, None, paragraphs)
        if FRONT_TITLES.match(title):
            section.kind, section.include, section.reason = "front", False, "front matter"
        elif BACK_TITLES.match(title):
            section.kind, section.include, section.reason = "back", False, "back matter"
        elif re.match(r"^appendix\b", f"{label} {title}".strip(), re.I):
            section.kind = "appendix"
        if section.include and section.words < MIN_WORDS and not label:
            section.include, section.reason, section.kind = False, "too short", "other"
        sections.append(section)
    meta = doc.metadata or {}
    digest = _sha256(path)
    read = [s for s in sections if s.include] or sections
    chinese = mostly_chinese("\n".join(p.text for s in read for p in s.paragraphs))   # a PDF has no tag that says it
    return Book(id="b_" + digest[:8], title=_norm(meta.get("title") or "") or path.stem,
                author=_norm(meta.get("author") or "") or "Unknown author", language="zh" if chinese else "en", source="pdf",
                source_sha256=digest, sections=sections)
