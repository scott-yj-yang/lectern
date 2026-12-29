"""/studio/library, /studio/discovery and /studio/discovered (spec: Apple Books discovery, §4).

One list of library items: the books in the Studio (imported by hand, or opened from Apple Books) and the
books listed from Apple Books' iCloud folder that have not been opened yet. Every item can carry a reading
status and tags (`library.Library`). Opening a listed book imports it (`POST /discovered/{id}/import`).

The router has no prefix: `build_router` includes it, so it inherits `/studio`, the token check and the
this-Mac-only check.
"""

from __future__ import annotations

import asyncio
import logging
import threading
from typing import Literal

from fastapi import APIRouter
from fastapi.responses import Response
from pydantic import BaseModel, ConfigDict, Field

from .discover import empty_index
from . import ingest as _ingest
from .ingest import InICloudError, IngestError
from .library import KEEP, LibraryError
from .store import COVER_EXT

log = logging.getLogger("lectern.studio.library")

Status = Literal["to_read", "reading", "finished", "abandoned"]
REFUSALS = {
    "in_icloud": (409, "This book is still in iCloud. Download it first."),
    "protected": (422, "Apple Books protects this book, so Lectern can't read it."),
    "unreadable": (422, "Lectern couldn't read this book's files."),
    "missing": (422, "This book is no longer in Apple Books."),
}


class PatchBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    status: Status | None = None
    tags: list[str] | None = Field(default=None, max_length=100)
    opened: bool = False
    # When the change was made (an offline one); last write wins. Finite only: a stored Infinity would make every
    # library listing fail. A time later than the Studio's clock is clamped by `Library`, never refused.
    changed_at: float | None = Field(default=None, ge=0, allow_inf_nan=False)


class BatchBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    keys: list[str] = Field(min_length=1, max_length=1000)
    status: Status | None = None
    add_tags: list[str] = Field(default_factory=list, max_length=100)
    remove_tags: list[str] = Field(default_factory=list, max_length=100)
    changed_at: float | None = Field(default=None, ge=0, allow_inf_nan=False)


class RenameBody(BaseModel):
    model_config = ConfigDict(extra="forbid", populate_by_name=True)
    from_: str = Field(alias="from", min_length=1, max_length=200)
    to: str = Field(min_length=1, max_length=200)


class _Books:
    """What the library list needs of each book (title, author, meta), read from book.json and cached by its
    mtime: a book's file carries its whole text, so it is not parsed again on every request."""

    def __init__(self, store):
        self.store = store
        self._cache: dict[str, tuple[int, dict]] = {}
        self._lock = threading.Lock()

    def all(self) -> list[dict]:
        root = self.store.path("books")
        out, seen = [], set()
        with self._lock:
            for d in sorted(root.iterdir()) if root.exists() else []:
                try:
                    mtime = (d / "book.json").stat().st_mtime_ns
                except OSError:
                    continue
                seen.add(d.name)
                cached = self._cache.get(d.name)
                if cached is None or cached[0] != mtime:
                    data = self.store.read_json(f"books/{d.name}/book.json")
                    if not isinstance(data, dict):
                        continue
                    cached = (mtime, {"id": d.name, "title": data.get("title"), "author": data.get("author"),
                                      "meta": data.get("meta") or {}})
                    self._cache[d.name] = cached
                book = dict(cached[1])
                book["has_cover"] = any((d / f"cover.{ext}").exists() for ext in COVER_EXT.values())
                out.append(book)
            for gone in set(self._cache) - seen:
                del self._cache[gone]
        return out


def build_library_router(services, api_error, book_json) -> APIRouter:
    router = APIRouter()
    store = services.store
    books_index = _Books(store)
    import_lock = threading.Lock()   # one import at a time: a double click opens one book, not two

    def library():
        return services.library

    def discovery():
        return services.discovery

    def disc_enabled() -> bool:
        return discovery() is not None and discovery().enabled()

    def index() -> dict:
        return discovery().index() if discovery() is not None else empty_index()

    # ---- items -----------------------------------------------------------------------------

    def items(*, hidden: bool = False) -> tuple[list[dict], dict]:
        """Every item, books first. Entries linked to a book appear only as that book. `hidden`: also the
        removed entries and, with discovery off, the unopened ones (for answering a change to them)."""
        idx = index()
        entries = idx["entries"]
        records = library().records()
        books = books_index.all()
        book_ids = {b["id"] for b in books}
        linked: dict[str, dict] = {}
        for e in entries.values():
            if e.get("book_id") in book_ids:
                prior = linked.get(e["book_id"])
                if prior is None or (e.get("link") == "opened" and prior.get("link") != "opened"):
                    linked[e["book_id"]] = e
        out = []
        for b in books:
            rec = records.get(b["id"]) or {}
            e = linked.get(b["id"])
            link = e.get("link") if e else None
            out.append({"key": b["id"], "kind": "book", "book_id": b["id"], "name": None,
                        "title": b["title"], "author": b["author"], "has_cover": b["has_cover"],
                        "cover_url": f"/studio/books/{b['id']}/cover" if b["has_cover"] else None,
                        "status": rec.get("status"), "tags": rec.get("tags") or [],
                        "auto_discovered": link == "opened", "link": link,
                        "availability": e.get("availability") if e else None,
                        "added_at": b["meta"].get("added_at"), "first_seen": None,
                        "last_opened_at": rec.get("last_opened_at"), "updated_at": rec.get("updated_at"),
                        "render_status": b["meta"].get("status", "new")})
        show = disc_enabled() or hidden
        for eid, e in entries.items():
            if e.get("book_id") in book_ids or not show or (e.get("removed") and not hidden):
                continue
            rec = records.get(eid) or {}
            has_cover = bool(e.get("cover_path")) and e.get("availability") in ("available", "protected")
            out.append({"key": eid, "kind": "discovered", "book_id": None, "name": e.get("name"),
                        "title": e.get("title"), "author": e.get("author"), "has_cover": has_cover,
                        "cover_url": f"/studio/discovered/{eid}/cover" if has_cover else None,
                        "status": rec.get("status"), "tags": rec.get("tags") or [],
                        "auto_discovered": True, "link": None, "availability": e.get("availability"),
                        "added_at": None, "first_seen": e.get("first_seen"),
                        "last_opened_at": rec.get("last_opened_at"), "updated_at": rec.get("updated_at"),
                        "render_status": None})
        return out, idx

    def resolve(keys: list[str]) -> list[str]:
        """The keys changes apply to: a book id, or a listed entry's id (an entry opened as a book: the book).
        One read of the listing for all of them; 404 for a key that is neither."""
        entries = index()["entries"] if any(str(k).startswith("d_") for k in keys) else {}
        books = store.path("books")
        out = []
        for key in keys:
            if not isinstance(key, str) or not key:
                raise api_error(404, "No such library item.", param="key")
            if key.startswith("b_") and (books / key / "book.json").exists():
                out.append(key)
                continue
            entry = entries.get(key) if key.startswith("d_") else None
            if entry is None:
                raise api_error(404, f"No library item '{key}'.", param="key")
            book_id = entry.get("book_id")
            out.append(book_id if book_id and (books / book_id / "book.json").exists() else key)
        return list(dict.fromkeys(out))

    def items_for(keys: list[str]) -> list[dict]:
        everything = {i["key"]: i for i in items(hidden=True)[0]}
        return [everything[k] for k in keys if k in everything]

    def entry_or_404(entry_id: str) -> dict:
        if discovery() is None:
            raise api_error(404, f"No Apple Books entry '{entry_id}'.", param="id")
        try:
            return discovery().entry(entry_id)
        except KeyError:
            raise api_error(404, f"No Apple Books entry '{entry_id}'.", param="id")

    # ---- the list, status and tags ------------------------------------------------------------

    @router.get("/library")
    async def get_library():
        def read():
            listed, idx = items()
            return listed, idx, library().tags()
        listed, idx, tags = await asyncio.to_thread(read)
        entries = idx["entries"].values()
        return {"scanned_at": idx.get("scanned_at"), "scan_error": idx.get("scan_error"),
                "discover_enabled": disc_enabled(),
                "entries": sum(1 for e in entries if not e.get("removed")),
                "removed": sum(1 for e in entries if e.get("removed")),
                "tags": tags, "items": listed}

    # Every change runs off the event loop: reading the listing and library.json grows with the library, and
    # OpenReader's requests must never wait behind it.

    @router.patch("/library/{key}")
    async def patch_item(key: str, body: PatchBody):
        status = body.status if "status" in body.model_fields_set else KEEP

        def change() -> dict:
            (target,) = resolve([key])
            try:
                changed = library().patch(target, status=status, tags=body.tags, opened=body.opened,
                                          changed_at=body.changed_at)
            except LibraryError as exc:
                raise api_error(400, str(exc), code="invalid_library_change")
            return {**items_for([target])[0], "stale": bool(changed.get("stale"))}
        return await asyncio.to_thread(change)

    @router.post("/library/batch")
    async def batch(body: BatchBody):
        status = body.status if "status" in body.model_fields_set else KEEP

        def change() -> dict:
            targets = resolve(body.keys)
            try:
                changed = library().batch(targets, status=status, add_tags=body.add_tags,
                                          remove_tags=body.remove_tags, changed_at=body.changed_at)
            except LibraryError as exc:
                raise api_error(400, str(exc), code="invalid_library_change")
            log.info("library: batch change on %d items", len(targets))
            return {"items": [{**i, "stale": bool(changed[i["key"]].get("stale"))} for i in items_for(targets)]}
        return await asyncio.to_thread(change)

    @router.post("/library/tags/rename")
    async def rename_tag(body: RenameBody):
        def change() -> dict:
            try:
                return {"changed": library().rename_tag(body.from_, body.to)}
            except LibraryError as exc:
                raise api_error(400, str(exc), code="invalid_library_change")
        return await asyncio.to_thread(change)

    @router.delete("/library/tags/{name:path}")
    async def delete_tag(name: str):
        return {"changed": await asyncio.to_thread(library().delete_tag, name)}

    # ---- discovery ------------------------------------------------------------------------------

    @router.post("/discovery/scan")
    async def scan_now():
        if discovery() is None:
            return {"enabled": False}
        try:
            return await asyncio.to_thread(discovery().scan_now)
        except Exception as exc:   # never a traceback: it could carry a book's path
            log.warning("discovery scan failed: %s", type(exc).__name__)
            raise api_error(500, "The scan didn't finish. Try again; the service's log says what went wrong.",
                            type_="server_error", code="scan_failed")

    @router.get("/discovered/{entry_id}/cover")
    async def discovered_cover(entry_id: str):
        def read():
            entry_or_404(entry_id)
            return discovery().cover(entry_id)
        found = await asyncio.to_thread(read)
        if found is None:
            raise api_error(404, "This book has no cover image.")
        data, mime = found
        return Response(data, media_type=mime, headers={"Cache-Control": "max-age=3600"})

    def import_entry(entry_id: str):
        """Imports a listed book (packing its folder under the Studio's own folder; Apple Books' copy is only
        read) and links the entry to it. Returns the book, or the refusal's code."""
        with import_lock:
            entry = discovery().entry(entry_id)
            availability = entry.get("availability")
            if availability in REFUSALS:
                return None, availability
            existing = {d.name for d in store.path("books").iterdir() if (d / "book.json").exists()}
            path = discovery().path_of(entry_id)
            if _ingest.is_dataless(path):   # evicted since the last scan: reading it would download it here
                return None, "in_icloud"
            try:
                book = store.import_book(path)
            except InICloudError:
                return None, "in_icloud"
            except (IngestError, OSError):
                return None, "unreadable"
            if entry.get("book_id") == book.id and entry.get("link"):
                link = entry["link"]             # opened again: not a hand import
            else:
                link = "matched" if book.id in existing else "opened"
            discovery().set_link(entry_id, book.id, link)
            library().merge(entry_id, book.id)
            log.info("discovery: opened entry %s as book %s (%s)", entry_id, book.id, link)
            return book, None

    @router.post("/discovered/{entry_id}/import")
    async def import_discovered(entry_id: str):
        await asyncio.to_thread(entry_or_404, entry_id)
        book, refusal = await asyncio.to_thread(import_entry, entry_id)
        if refusal is not None:
            status, message = REFUSALS[refusal]
            raise api_error(status, message, code=refusal, param="id")
        return book_json(book)

    @router.post("/discovered/{entry_id}/download")
    async def download_discovered(entry_id: str):
        """Asks the Studio's iCloud to download a listed book (it only asks; the scan sees the result)."""
        def ask():
            entry = entry_or_404(entry_id)
            if entry.get("availability") != "in_icloud" and not _ingest.is_dataless(discovery().path_of(entry_id)):
                return None
            return discovery().request_download(entry_id)
        asked = await asyncio.to_thread(ask)
        if asked is None:
            return {"requested": False}
        if not asked:
            raise api_error(409, "macOS on the Studio didn't start downloading this book from iCloud. Open it "
                                 "once in Books on the Studio, then try again.", code="download_refused", param="id")
        return {"requested": True}

    @router.delete("/discovered/{entry_id}")
    async def remove_discovered(entry_id: str):
        def hide():
            entry_or_404(entry_id)
            discovery().hide(entry_id)
        await asyncio.to_thread(hide)
        return {"removed": entry_id}

    @router.post("/discovered/unhide")
    async def unhide():
        if discovery() is None:
            return {"shown": 0}
        return {"shown": await asyncio.to_thread(discovery().unhide_all)}

    return router
