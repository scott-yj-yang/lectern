"""Apple Books discovery (spec: Apple Books discovery, §1): a listing of the books in Apple Books' iCloud folder,
read from their metadata alone. A scan never packs, hashes or imports a book, and never writes to the folder.

    studio/discovery.json   {"scanned_at", "scan_error", "entries": {entry_id: entry}}

An entry is one top-level item of the folder: an EPUB stored as a folder (how Apple Books keeps them), an EPUB
file, a PDF, or the `.X.epub.icloud` placeholder iCloud leaves when it evicts a book. Scans are incremental: an
entry whose package file (or file) is unchanged since the last scan is not read again.
"""

from __future__ import annotations

import copy
import hashlib
import logging
import mimetypes
import os
import plistlib
import posixpath
import re
import subprocess
import threading
import time
import unicodedata
import zipfile
from pathlib import Path

from lxml import etree

from . import ingest as _ingest
from .ingest import NS, FolderPackage, _norm, cover_member, encrypted_spine, epub_package, opf_metadata

log = logging.getLogger("lectern.studio.discover")

DEFAULT_DIR = "~/Library/Mobile Documents/iCloud~com~apple~iBooks/Documents"
FILE = "discovery.json"
BRCTL = "/usr/bin/brctl"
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
    """mtime, size and whether iCloud has evicted it: a download changes only the last."""
    try:
        st = path.stat()
    except OSError:
        return None
    return [st.st_mtime_ns, st.st_size, int(_ingest.is_dataless(path))]


class _Evicted(Exception):
    """A file the scan would read is in iCloud: reading it would download it, so the book is listed as in iCloud."""


def _guarded(read):
    def guarded(path):
        if _ingest.is_dataless(path):
            raise _Evicted()
        return read(path)
    return guarded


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
    return None if opf is None else [opf[0], opf[1], plist[0] if plist else 0, opf[2]]


def _parse_folder(path: Path, name: str, read) -> dict:
    pkg = FolderPackage(path, read=_guarded(read))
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


def _safe_stamp(path: Path, kind: str, prev: dict) -> list[int] | None:
    """The entry's stamp now, or None when it can't be had (one unreadable book never stops a scan: it is
    read again, and listed as unreadable if that fails too)."""
    try:
        return _current_stamp(path, kind, prev)
    except OSError:
        return None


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


def _evicted(kind: str, name: str) -> dict:
    return {**_unreadable(kind, name), "availability": "in_icloud"}


def _parse(path: Path, name: str, kind: str, read) -> dict:
    try:
        if kind != "placeholder" and _ingest.is_dataless(path):
            return _evicted(kind, name)   # the file or folder itself is in iCloud: read nothing
        if kind == "epub_folder":
            return _parse_folder(path, name, read)
        if kind == "epub":
            return _parse_zip(path, name)
        if kind == "pdf":
            return _parse_pdf(path, name)
        return _parse_placeholder(path, name, read)
    except _Evicted:
        return _evicted(kind, name)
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
                 and _safe_stamp(path, kind, prev) == prev["stamp"])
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


def downloads_landed(folder: Path, index: dict, read=_read) -> bool:
    """Whether a book the index lists as in iCloud would now be listed otherwise: it came down, by any route
    (Books itself, Finder, Lectern). Only the in-iCloud entries are looked at, through the scan's own `_parse`,
    whose reads are guarded: a file still in iCloud is never read (reading it would download it), and a
    `.X.icloud` placeholder still in the folder means the book is still in iCloud, so it isn't read either."""
    waiting = {eid for eid, e in (index.get("entries") or {}).items()
               if e.get("availability") == "in_icloud" and not e.get("removed")}
    if not waiting:
        return False
    try:
        listing = _listing(Path(os.path.expanduser(str(folder))))
    except OSError:
        return False
    for name, kind, path in listing:
        if kind != "placeholder" and entry_id(name) in waiting \
                and _parse(path, name, kind, read)["availability"] != "in_icloud":
            return True
    return False


# ---- the runner --------------------------------------------------------------------------

def request_icloud_download(path: Path, run=subprocess.run) -> bool:
    """Asks macOS to download an evicted book from iCloud (`brctl download`). It only asks: the folder is never
    written, and the download itself happens in the background."""
    try:
        return run([BRCTL, "download", str(path)], capture_output=True, timeout=30).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def empty_index() -> dict:
    return {"scanned_at": None, "scan_error": None, "entries": {}}


class Discovery:
    """Keeps `studio/discovery.json` current from a daemon thread of its own (`studio-discovery`): one scan
    right after start, then every `discover_interval_s`, whenever `wake()` is called (a settings change), and as
    soon as a book listed as in iCloud has come down (checked every `discover_quick_check_s`).
    It never touches a model or the job worker. One lock covers every read-modify-write of the index and a
    whole scan, so a scan and an import never interleave. Logs carry counts and ids only."""

    def __init__(self, store, settings, library=None, downloader=request_icloud_download):
        self.store, self.settings, self.library = store, settings, library
        self.downloader = downloader
        self._lock = threading.Lock()
        self._wake = threading.Event()
        self._stop = threading.Event()
        self._thread: threading.Thread | None = None
        self._book_cache: dict[str, tuple[int, dict]] = {}

    # ---- settings -----------------------------------------------------------------------

    def enabled(self) -> bool:
        return bool(self.settings.studio.get("discover_apple_books", True))

    def folder(self) -> Path:
        return Path(os.path.expanduser(str(self.settings.studio.get("apple_books_dir") or DEFAULT_DIR)))

    def interval(self) -> float:
        return max(5.0, float(self.settings.studio.get("discover_interval_s", 300) or 300))

    def quick_interval(self) -> float:
        """How often, between full scans, the books listed as in iCloud are checked for having come down."""
        return max(0.5, float(self.settings.studio.get("discover_quick_check_s", 5) or 5))

    # ---- lifecycle ----------------------------------------------------------------------

    def start(self) -> None:
        if self._thread is not None and self._thread.is_alive():
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._run, name="studio-discovery", daemon=True)
        self._thread.start()

    def stop(self, timeout: float = 5) -> None:
        self._stop.set()
        self._wake.set()
        if self._thread is not None:
            self._thread.join(timeout)
            self._thread = None

    def wake(self) -> None:
        self._wake.set()

    def _run(self) -> None:
        while not self._stop.is_set():
            try:
                if self.enabled():
                    self.scan_now()
            except Exception as exc:   # never let one bad scan end discovery
                log.warning("discovery scan failed: %s", type(exc).__name__)
            self._wait_for_next_scan()

    def _wait_for_next_scan(self) -> None:
        """Until the next full scan is due, unless woken (or stopped) first, or a book listed as in iCloud comes
        down: those are checked every `quick_interval()`, so a book downloaded in Books shows within seconds."""
        deadline = time.monotonic() + self.interval()
        while not self._stop.is_set():
            left = deadline - time.monotonic()
            if left <= 0:
                return
            if self._wake.wait(min(self.quick_interval(), left)):
                self._wake.clear()
                return
            try:
                if self.enabled() and self.check_downloads():
                    log.info("discovery: a book listed as in iCloud came down; scanning now")
                    return
            except Exception as exc:   # a failed check waits for the next one
                log.warning("discovery download check failed: %s", type(exc).__name__)

    def check_downloads(self) -> bool:
        """Whether a book listed as in iCloud has come down (reads the index and the folder, writes nothing; the
        index file is replaced atomically, so this needs no lock)."""
        return downloads_landed(self.folder(), self._load())

    # ---- scanning -----------------------------------------------------------------------

    def _books(self) -> list[dict]:
        """One dict per library book for linking: read from each book.json, cached by its mtime (a book's
        file holds its whole text, so it is not re-read every scan)."""
        out, root, seen = [], self.store.path("books"), set()
        for d in sorted(root.iterdir()) if root.exists() else []:
            path = d / "book.json"
            try:
                mtime = path.stat().st_mtime_ns
            except OSError:
                continue
            seen.add(d.name)
            cached = self._book_cache.get(d.name)
            if cached is None or cached[0] != mtime:
                data = self.store.read_json(f"books/{d.name}/book.json") or {}
                cached = (mtime, {"id": d.name, "source_name": (data.get("meta") or {}).get("source_name"),
                                  "title": data.get("title"), "author": data.get("author")})
                self._book_cache[d.name] = cached
            out.append(cached[1])
        for gone in set(self._book_cache) - seen:
            del self._book_cache[gone]
        return out

    def scan_now(self) -> dict:
        """Scans the folder now (waits for a scan in progress) and returns the counts."""
        if not self.enabled():
            return {"enabled": False}
        t0 = time.monotonic()
        with self._lock:
            previous = self._load()
            keep = set(self.library.records()) if self.library is not None else set()
            idx = scan(self.folder(), previous, books=self._books(), keep=keep, now=time.time())
            self.store.write_json(FILE, idx)
            # An entry the scan linked to a book (the same book, imported by hand) shows as that book from now
            # on: its status and tags go with it, as when it is opened.
            if self.library is not None:
                for eid, entry in idx["entries"].items():
                    book_id = entry.get("book_id")
                    if book_id and eid in keep and (previous["entries"].get(eid) or {}).get("book_id") != book_id:
                        self.library.merge(eid, book_id)
        counts = self.counts(idx)
        new = len(set(idx["entries"]) - set(previous["entries"]))
        log.info("discovery: %d entries (%d new, %d missing) in %.2fs%s", counts["entries"], new,
                 counts["missing"], time.monotonic() - t0,
                 f"; error {counts['error']}" if counts["error"] else "")
        return counts

    @staticmethod
    def counts(idx: dict) -> dict:
        shown = [e for e in idx["entries"].values() if not e.get("removed")]
        out = {"scanned_at": idx.get("scanned_at"), "entries": len(shown)}
        for a in AVAILABILITY:
            out[a] = sum(1 for e in shown if e.get("availability") == a)
        out["removed"] = len(idx["entries"]) - len(shown)
        out["error"] = (idx.get("scan_error") or {}).get("code")
        return out

    # ---- reading the index --------------------------------------------------------------

    def _load(self) -> dict:
        data = self.store.read_json(FILE, default=None)
        if not isinstance(data, dict) or not isinstance(data.get("entries"), dict):
            return empty_index()
        return {**empty_index(), **data}

    def index(self) -> dict:
        """A copy of the index (the file is replaced atomically, so this needs no lock)."""
        return copy.deepcopy(self._load())

    def entry(self, entry_id: str) -> dict:
        return dict(self._load()["entries"][entry_id])

    def path_of(self, entry_id: str) -> Path:
        return self.folder() / self.entry(entry_id)["name"]

    def request_download(self, entry_id: str) -> bool:
        """Asks iCloud (through `downloader`) to download a listed book to this Mac."""
        ok = bool(self.downloader(self.path_of(entry_id)))
        log.info("discovery: asked iCloud for entry %s: %s", entry_id, ok)
        return ok

    def cover(self, entry_id: str) -> tuple[bytes, str] | None:
        """The cover image, read straight from the Apple Books folder and only from inside the entry."""
        try:
            e = self.entry(entry_id)
        except KeyError:
            return None
        member = e.get("cover_path")
        if not member or e.get("availability") not in ("available", "protected"):
            return None
        mime = mimetypes.guess_type(member)[0] or "application/octet-stream"
        if not mime.startswith("image/"):
            return None
        path = self.folder() / e["name"]
        try:
            if e.get("kind") == "epub_folder":
                return FolderPackage(path).read(member), mime
            if e.get("kind") == "epub":
                with zipfile.ZipFile(path) as z:
                    return z.read(member), mime
        except (KeyError, OSError, zipfile.BadZipFile):
            return None
        return None

    # ---- changing the index ---------------------------------------------------------------

    def _change(self, fn) -> object:
        with self._lock:
            idx = self._load()
            result = fn(idx["entries"])
            self.store.write_json(FILE, idx)
            return result

    def set_link(self, entry_id: str, book_id: str | None, link: str | None) -> None:
        def change(entries):
            entries[entry_id].update(book_id=book_id, link=link if book_id else None)
        self._change(change)

    def unlink_book(self, book_id: str) -> None:
        def change(entries):
            for e in entries.values():
                if e.get("book_id") == book_id:
                    e.update(book_id=None, link=None)
        self._change(change)

    def hide(self, entry_id: str) -> None:
        def change(entries):
            entries[entry_id]["removed"] = True
        self._change(change)

    def unhide_all(self) -> int:
        def change(entries):
            hidden = [e for e in entries.values() if e.get("removed")]
            for e in hidden:
                e["removed"] = False
            return len(hidden)
        return self._change(change)
