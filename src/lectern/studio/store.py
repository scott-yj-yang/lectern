"""On-disk state of the Studio (spec §11), private to the user (dirs 0700, files 0600).

    books/<book_id>/book.json   Book (sections + paragraph text) and meta (status, output)
    books/<book_id>/source.*    the imported file;  cover.<ext>
    enrich/<key>.json           enrichment cache (shared by takes and renders)
    takes/<take_id>/            take.json, take.m4a, units/
    jobs/<job_id>/              state.json, events.jsonl, cues.json, units/
    voices/                     names.json, samples/ (made by voices.VoiceLibrary)
"""

from __future__ import annotations

import json
import os
import re
import shutil
import tempfile
import time
from pathlib import Path

from .ingest import IngestError, ingest, pack_epub_folder
from .textmodel import Book

COVER_EXT = {"image/jpeg": "jpg", "image/png": "png", "image/gif": "gif", "image/webp": "webp"}
TAKE_ID = re.compile(r"t_[A-Za-z0-9_]{1,64}")


class Store:
    def __init__(self, root: Path):
        self.root = Path(os.path.expanduser(str(root)))
        for sub in ("", "books", "enrich", "takes", "jobs"):
            d = self.root / sub
            d.mkdir(parents=True, exist_ok=True)
            os.chmod(d, 0o700)

    # ---- generic json ------------------------------------------------------------------

    def path(self, rel: str | Path) -> Path:
        return self.root / rel

    def write_json(self, rel: str | Path, obj) -> None:
        """Atomic and safe under concurrent writers: each write gets its own temp file (0600)."""
        path = self.path(rel)
        path.parent.mkdir(parents=True, exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")
        try:
            with os.fdopen(fd, "w") as fh:
                json.dump(obj, fh, ensure_ascii=False)
            os.replace(tmp, path)
        except BaseException:
            Path(tmp).unlink(missing_ok=True)
            raise

    def read_json(self, rel: str | Path, default=None):
        path = self.path(rel)
        try:
            return json.loads(path.read_text())
        except (FileNotFoundError, json.JSONDecodeError):
            return default

    # ---- directories -------------------------------------------------------------------

    def book_dir(self, book_id: str) -> Path:
        return self.root / "books" / book_id

    def take_dir(self, take_id: str) -> Path:
        d = self.root / "takes" / take_id
        d.mkdir(parents=True, exist_ok=True)
        return d

    def job_dir(self, job_id: str) -> Path:
        d = self.root / "jobs" / job_id
        d.mkdir(parents=True, exist_ok=True)
        return d

    def enrich_cache_dir(self) -> Path:
        return self.root / "enrich"

    # ---- takes -------------------------------------------------------------------------

    def take_record(self, take_id: str) -> dict | None:
        """The take's take.json; None when it is gone or the id isn't one (a render may name anything as its take)."""
        return self.read_json(f"takes/{take_id}/take.json") if TAKE_ID.fullmatch(take_id) else None

    def take_name(self, take_id: str) -> str | None:
        """What a person sees for the take: its name, or "Take 4". None when it is gone or can't be read; never raises."""
        try:
            take = self.take_record(take_id) or {}
            name = (take.get("name") or "").strip()
            return name or (f"Take {int(take['number'])}" if take.get("number") is not None else None)
        except Exception:  # noqa: BLE001 - a broken file must not break the job that names the take
            return None

    # ---- books -------------------------------------------------------------------------

    def import_book(self, path: Path) -> Book:
        path = Path(path)
        if path.is_dir():
            if path.suffix.lower() != ".epub":
                raise IngestError(f"'{path.name}' is a folder: choose an EPUB or a PDF file.")
            # An unpacked EPUB (how Apple Books keeps its library): pack it under the store, which is private
            # and in $HOME, keeping the folder's name so a book without a title is still called by it.
            with tempfile.TemporaryDirectory(dir=self.root, prefix="import-") as tmp:
                return self._import_file(pack_epub_folder(path, Path(tmp) / path.name), source_name=path.name)
        return self._import_file(path, source_name=path.name)

    def _import_file(self, path: Path, *, source_name: str) -> Book:
        book = ingest(path)
        d = self.book_dir(book.id)
        if (d / "book.json").exists():
            return self.book(book.id)
        d.mkdir(parents=True, exist_ok=True)
        os.chmod(d, 0o700)
        shutil.copyfile(path, d / f"source{path.suffix.lower()}")
        os.chmod(d / f"source{path.suffix.lower()}", 0o600)
        if book.cover:
            cover = d / f"cover.{COVER_EXT.get(book.cover_mime or '', 'img')}"
            cover.write_bytes(book.cover)
            os.chmod(cover, 0o600)
        self.save_book(book, meta={"added_at": time.time(), "status": "new", "output": {"folder": None, "m4b": None},
                                   "takes": 0, "source_name": source_name})
        return book

    def reingest_book(self, book_id: str) -> Book:
        """Read a book again from its stored source, after a fix to how books are read (e.g. text decoded
        with the wrong encoding). Keeps the id, the metadata, the title and author (the stored copy has lost
        the file name a book without them was named by) and which sections are on or off."""
        old = self.book(book_id)
        d = self.book_dir(book_id)
        source = next((p for p in (d / "source.epub", d / "source.pdf") if p.exists()), None)
        if source is None:
            raise IngestError("This book's stored copy is missing: import the file again.")
        fresh = ingest(source)
        if fresh.id != book_id:
            raise IngestError("This book's stored copy has changed since it was imported.")
        fresh.title, fresh.author = old.title, old.author
        prior = {s.id: s for s in old.sections}
        for s in fresh.sections:
            if s.id in prior:
                s.include, s.reason = prior[s.id].include, prior[s.id].reason
        self.save_book(fresh)
        return fresh

    def save_book(self, book: Book, meta: dict | None = None) -> None:
        current = self.read_json(f"books/{book.id}/book.json", default={}) or {}
        data = book.to_json()
        data["meta"] = {**current.get("meta", {}), **(meta or {})}
        self.write_json(f"books/{book.id}/book.json", data)

    def book_meta(self, book_id: str) -> dict:
        data = self.read_json(f"books/{book_id}/book.json")
        if data is None:
            raise KeyError(book_id)
        return data.get("meta", {})

    def update_book_meta(self, book_id: str, **fields) -> dict:
        data = self.read_json(f"books/{book_id}/book.json")
        if data is None:
            raise KeyError(book_id)
        data["meta"] = {**data.get("meta", {}), **fields}
        self.write_json(f"books/{book_id}/book.json", data)
        return data["meta"]

    def cover(self, book_id: str) -> tuple[bytes, str] | None:
        d = self.book_dir(book_id)
        for mime, ext in COVER_EXT.items():
            p = d / f"cover.{ext}"
            if p.exists():
                return p.read_bytes(), mime
        return None

    def book(self, book_id: str) -> Book:
        data = self.read_json(f"books/{book_id}/book.json")
        if data is None:
            raise KeyError(book_id)
        return Book.from_json(data)

    def books(self) -> list[Book]:
        out = []
        for d in sorted((self.root / "books").iterdir()):
            if (d / "book.json").exists():
                out.append(self.book(d.name))
        return out

    def delete_book(self, book_id: str) -> None:
        shutil.rmtree(self.book_dir(book_id), ignore_errors=True)
