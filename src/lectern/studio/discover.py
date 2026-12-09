"""Apple Books discovery (spec: Apple Books discovery, §1): a listing of the books in Apple Books' iCloud folder,
read from their metadata alone. A scan never packs, hashes or imports a book, and never writes to the folder.

    studio/discovery.json   {"scanned_at", "scan_error", "entries": {entry_id: entry}}

An entry is one top-level item of the folder: an EPUB stored as a folder (how Apple Books keeps them), an EPUB
file, a PDF, or the `.X.epub.icloud` placeholder iCloud leaves when it evicts a book. Scans are incremental: an
entry whose package file (or file) is unchanged since the last scan is not read again.
"""

from __future__ import annotations

import hashlib
import os
import plistlib
import posixpath
import re
import unicodedata
import zipfile
from pathlib import Path

from lxml import etree

from .ingest import NS, FolderPackage, _norm, cover_member, encrypted_spine, epub_package, opf_metadata

AVAILABILITY = ("available", "in_icloud", "protected", "unreadable", "missing")
ITUNES = "iTunesMetadata.plist"
SCAN_ERRORS = {
    "not_found": "Lectern can't find the Apple Books folder. Turn on iCloud Drive for Books on this Mac, "
                 "or choose the folder in Settings.",
    "not_allowed": "macOS doesn't let Lectern read the Apple Books folder. Allow it in System Settings › "
                   "Privacy & Security › Files and Folders.",
    "unreadable": "Lectern couldn't read the Apple Books folder.",
}
_PLACEHOLDER = re.compile(r"^\.(.+\.(?:epub|pdf))\.icloud$", re.I)
_PARSED = ("kind", "title", "author", "opf_title", "opf_author", "language", "cover_path", "availability",
           "stamp", "size", "opf_member")


def _read(path: Path) -> bytes:
    """The only function a scan reads file contents with (tests pass a counting one)."""
    return Path(path).read_bytes()


def real_name(name: str) -> str:
    """`.X.epub.icloud` (an evicted book's placeholder) -> `X.epub`; any other name comes back unchanged."""
    m = _PLACEHOLDER.match(name)
    return m.group(1) if m else name


def entry_id(name: str) -> str:
    """A stable id for a top-level entry, the same for a book and its iCloud placeholder, and for the NFD
    names macOS hands back and the NFC ones people type."""
    norm = unicodedata.normalize("NFC", real_name(name))
    return "d_" + hashlib.sha256(norm.encode()).hexdigest()[:10]


def _fold(text: str | None) -> str:
    return " ".join(unicodedata.normalize("NFKC", text or "").casefold().split())


def match_key(title: str | None, author: str | None) -> str | None:
    """Title and author, compared without regard to Unicode form, case or spacing. None without a title."""
    t = _fold(title)
    return f"{t}\x1f{_fold(author)}" if t else None


def _stem(name: str) -> str:
    return os.path.splitext(name)[0]


# ---- reading one entry -----------------------------------------------------------------

def _stat_key(path: Path) -> list[int] | None:
    try:
        st = path.stat()
    except OSError:
        return None
    return [st.st_mtime_ns, st.st_size]


def _container_opf(pkg) -> str:
    container = etree.fromstring(pkg.read("META-INF/container.xml"))
    return container.find(".//c:rootfile", NS).get("full-path")


def _itunes_names(data: bytes | None) -> tuple[str | None, str | None]:
    if not data:
        return None, None
    try:
        meta = plistlib.loads(data)
    except Exception:
        return None, None
    if not isinstance(meta, dict):
        return None, None

    def pick(key: str) -> str | None:
        value = meta.get(key)
        return (_norm(value) or None) if isinstance(value, str) else None
    return pick("itemName"), pick("artistName")


def _maybe(pkg, member: str) -> bytes | None:
    try:
        return pkg.read(member)
    except KeyError:
        return None


def _from_package(pkg, name: str, *, sinf: bool, itunes: bytes | None, cover_ok) -> dict:
    """The parsed fields of an EPUB, read through `pkg` (a FolderPackage or a ZipFile)."""
    opf, manifest, spine = epub_package(pkg)
    meta = opf_metadata(opf)
    it_title, it_author = _itunes_names(itunes)
    protected = sinf or encrypted_spine(_maybe(pkg, "META-INF/encryption.xml"), spine)
    cover = cover_member(opf, manifest)
    return {"title": it_title or meta["title"] or _stem(name), "author": it_author or meta["author"],
            "opf_title": meta["title"], "opf_author": meta["author"], "language": meta["language"],
            "cover_path": cover if cover is not None and cover_ok(cover) else None,
            "availability": "protected" if protected else "available"}


def _inside(root: Path, member: str) -> bool:
    """A member path that stays inside the folder, names a file and passes through no symlink."""
    rel = posixpath.normpath(member)
    if rel in (".", "..") or rel.startswith(("/", "../")):
        return False
    path = root
    for part in rel.split("/"):
        path = path / part
        if path.is_symlink():
            return False
    return path.is_file() and path.resolve().is_relative_to(root.resolve())


def _folder_stamp(path: Path, opf_member: str) -> list[int] | None:
    if not _inside(path, opf_member):
        return None
    opf = _stat_key(path / opf_member)
    plist = _stat_key(path / ITUNES)
    return None if opf is None else [opf[0], opf[1], plist[0] if plist else 0]


def _parse_folder(path: Path, name: str, read) -> dict:
    pkg = FolderPackage(path, read=read)
    opf_member = posixpath.normpath(_container_opf(pkg))
    fields = _from_package(pkg, name, sinf=(path / "META-INF" / "sinf.xml").is_file(),
                           itunes=_maybe(pkg, ITUNES), cover_ok=lambda m: _inside(path, m))
    return {**fields, "kind": "epub_folder", "opf_member": opf_member, "size": None,
            "stamp": _folder_stamp(path, opf_member)}


def _parse_zip(path: Path, name: str) -> dict:
    stamp = _stat_key(path)
    with zipfile.ZipFile(path) as z:   # reads the central directory and the few members asked for, no more
        names = set(z.namelist())
        fields = _from_package(z, name, sinf="META-INF/sinf.xml" in names,
                               itunes=z.read(ITUNES) if ITUNES in names else None,
                               cover_ok=lambda m: m in names)
    return {**fields, "kind": "epub", "opf_member": None, "size": stamp[1] if stamp else None, "stamp": stamp}


def _parse_pdf(path: Path, name: str) -> dict:
    stamp = _stat_key(path)
    return {"kind": "pdf", "title": _stem(name), "author": None, "opf_title": None, "opf_author": None,
            "language": None, "cover_path": None, "availability": "available", "opf_member": None,
            "size": stamp[1] if stamp else None, "stamp": stamp}


def _parse_placeholder(path: Path, name: str, read) -> dict:
    size = None
    try:
        info = plistlib.loads(read(path))
        size = info.get("NSURLFileSizeKey") if isinstance(info, dict) else None
    except Exception:
        pass   # the file name says all a placeholder must: the book is in iCloud
    return {"kind": "pdf" if name.lower().endswith(".pdf") else "epub", "title": _stem(name), "author": None,
            "opf_title": None, "opf_author": None, "language": None, "cover_path": None,
            "availability": "in_icloud", "opf_member": None, "size": size if isinstance(size, int) else None,
            "stamp": _stat_key(path)}


def _unreadable(kind: str, name: str) -> dict:
    return {"kind": kind, "title": _stem(name), "author": None, "opf_title": None, "opf_author": None,
            "language": None, "cover_path": None, "availability": "unreadable", "opf_member": None,
            "size": None, "stamp": None}


def _current_stamp(path: Path, kind: str, prev: dict) -> list[int] | None:
    if kind == "epub_folder":
        return _folder_stamp(path, prev["opf_member"]) if prev.get("opf_member") else None
    return _stat_key(path)


def _listing(folder: Path) -> list[tuple[str, str, Path]]:
    """(name, kind, path) for each entry a scan looks at. Raises OSError when the folder can't be listed."""
    real: list[tuple[str, str, Path]] = []
    placeholders: list[tuple[str, str, Path]] = []
    with os.scandir(folder) as it:
        for d in it:
            if d.is_symlink():
                continue
            lower = d.name.lower()
            if d.name.startswith("."):
                if _PLACEHOLDER.match(d.name) and d.is_file(follow_symlinks=False):
                    placeholders.append((real_name(d.name), "placeholder", Path(d.path)))
                continue
            if lower.endswith(".epub") and d.is_dir(follow_symlinks=False):
                real.append((d.name, "epub_folder", Path(d.path)))
            elif lower.endswith(".epub") and d.is_file(follow_symlinks=False):
                real.append((d.name, "epub", Path(d.path)))
            elif lower.endswith(".pdf") and d.is_file(follow_symlinks=False):
                real.append((d.name, "pdf", Path(d.path)))
    # A book being downloaded can briefly have both forms: the real one wins.
    seen = {entry_id(n) for n, _, _ in real}
    return sorted(real + [p for p in placeholders if entry_id(p[0]) not in seen])


def _parse(path: Path, name: str, kind: str, read) -> dict:
    try:
        if kind == "epub_folder":
            return _parse_folder(path, name, read)
        if kind == "epub":
            return _parse_zip(path, name)
        if kind == "pdf":
            return _parse_pdf(path, name)
        return _parse_placeholder(path, name, read)
    except Exception:
        # Mid-sync, damaged or odd: listed as unreadable with no stamp, so the next scan reads it again.
        return _unreadable("epub" if kind == "placeholder" else kind, name)


# ---- linking to library books ------------------------------------------------------------

def _book_key(book: dict) -> str | None:
    author = book.get("author")
    return match_key(book.get("title"), None if author == "Unknown author" else author)


def _link(entry: dict, by_id: dict, by_name: dict, by_key: dict) -> None:
    if entry.get("link") in ("opened", "matched") and entry.get("book_id") in by_id:
        return
    entry["book_id"], entry["link"] = None, None
    name = unicodedata.normalize("NFC", entry["name"])
    if len(by_name.get(name, ())) == 1:
        entry["book_id"], entry["link"] = by_name[name][0], "matched"
        return
    key = match_key(entry.get("opf_title") or entry.get("title"), entry.get("opf_author"))
    if key and len(by_key.get(key, ())) == 1:
        entry["book_id"], entry["link"] = by_key[key][0], "matched"


# ---- the scan ----------------------------------------------------------------------------

def scan(folder: Path, previous: dict | None, *, books: list[dict], keep: set[str], now: float, read=_read) -> dict:
    """The whole new index for `folder`, given the last one. `books` holds one dict per library book
    (`id`, `source_name`, `title`, `author`); `keep` the keys that have a reading status or tags. When the
    folder can't be listed the previous entries come back unchanged with a `scan_error`: an iCloud or privacy
    hiccup never empties the library."""
    folder = Path(os.path.expanduser(str(folder)))
    prev_entries = {k: dict(v) for k, v in ((previous or {}).get("entries") or {}).items()}
    try:
        listing = _listing(folder)
    except (FileNotFoundError, NotADirectoryError):
        return {"scanned_at": now, "scan_error": {"code": "not_found", "message": SCAN_ERRORS["not_found"]},
                "entries": prev_entries}
    except PermissionError:
        return {"scanned_at": now, "scan_error": {"code": "not_allowed", "message": SCAN_ERRORS["not_allowed"]},
                "entries": prev_entries}
    except OSError:
        return {"scanned_at": now, "scan_error": {"code": "unreadable", "message": SCAN_ERRORS["unreadable"]},
                "entries": prev_entries}

    entries: dict[str, dict] = {}
    for name, kind, path in listing:
        eid = entry_id(name)
        prev = prev_entries.get(eid)
        parsed_kind = "epub" if kind == "placeholder" else kind
        reuse = (prev is not None and prev.get("stamp") is not None and prev.get("availability") != "missing"
                 and (prev.get("availability") == "in_icloud") == (kind == "placeholder")
                 and (kind == "placeholder" or prev.get("kind") == parsed_kind)
                 and _current_stamp(path, kind, prev) == prev["stamp"])
        fields = {k: prev.get(k) for k in _PARSED} if reuse else _parse(path, name, kind, read)
        entries[eid] = {"name": name, **fields,
                        "first_seen": prev.get("first_seen", now) if prev else now, "last_seen": now,
                        "book_id": prev.get("book_id") if prev else None, "link": prev.get("link") if prev else None,
                        "removed": bool(prev.get("removed")) if prev else False}

    for eid, prev in prev_entries.items():
        if eid in entries:
            continue
        if prev.get("book_id") or eid in keep or prev.get("removed"):
            entries[eid] = {**prev, "availability": "missing", "stamp": None}

    by_id = {b["id"]: b for b in books}
    by_name: dict[str, list[str]] = {}
    by_key: dict[str, list[str]] = {}
    for b in books:
        if b.get("source_name"):
            by_name.setdefault(unicodedata.normalize("NFC", b["source_name"]), []).append(b["id"])
        if (key := _book_key(b)) is not None:
            by_key.setdefault(key, []).append(b["id"])
    for entry in entries.values():
        _link(entry, by_id, by_name, by_key)
    # A missing entry kept only for its link goes once the link does.
    entries = {eid: e for eid, e in entries.items()
               if e["availability"] != "missing" or e.get("book_id") or eid in keep or e.get("removed")}
    return {"scanned_at": now, "scan_error": None, "entries": entries}
