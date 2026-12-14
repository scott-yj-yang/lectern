"""Reading status and tags for every library item (spec: Apple Books discovery, §3).

`studio/library.json` (0600) holds `{"items": {key: record}}`, where `key` is a book id (`b_…`) or a listed
Apple Books entry id (`d_…`) and a record is `{status, tags, updated_at, last_opened_at}`. A record with no
status, no tags and no `last_opened_at` is not stored. Every change reads, changes and writes the file under one
lock, so concurrent requests never lose an edit.

"Auto-discovered" is not a tag: it is derived from where an item came from, so it can't be stored or removed.
"""

from __future__ import annotations

import threading
import time

STATUSES = ("to_read", "reading", "finished", "abandoned")
AUTO_TAG = "Auto-discovered"
MAX_TAG_LEN = 40
MAX_TAGS = 20
FILE = "library.json"


class _Keep:
    def __repr__(self) -> str:
        return "KEEP"


KEEP = _Keep()   # "leave the status as it is" (None clears it)


class LibraryError(ValueError):
    pass


def _fold(tag: str) -> str:
    return tag.casefold()


def clean_tags(tags) -> list[str]:
    """Trimmed, without empties, unique case-insensitively (the first spelling wins), each at most MAX_TAG_LEN
    characters, at most MAX_TAGS, and never the Auto-discovered pseudo-tag."""
    if isinstance(tags, str) or not isinstance(tags, (list, tuple, set)):
        raise LibraryError("Tags must be a list of names.")
    out, seen = [], set()
    for tag in tags:
        if not isinstance(tag, str):
            raise LibraryError("Tags must be a list of names.")
        tag = " ".join(tag.split())
        if not tag or _fold(tag) in seen:
            continue
        if len(tag) > MAX_TAG_LEN:
            raise LibraryError(f"A tag can be at most {MAX_TAG_LEN} characters long.")
        if _fold(tag) == _fold(AUTO_TAG):
            raise LibraryError(f"“{AUTO_TAG}” is set by Lectern and can't be used as a tag.")
        seen.add(_fold(tag))
        out.append(tag)
    if len(out) > MAX_TAGS:
        raise LibraryError(f"A book can have at most {MAX_TAGS} tags.")
    return out


def _check_status(status) -> None:
    if status is not None and status not in STATUSES:
        raise LibraryError("Status must be one of to_read, reading, finished or abandoned, or null.")


def _empty() -> dict:
    return {"status": None, "tags": [], "updated_at": None, "last_opened_at": None}


def _is_empty(record: dict) -> bool:
    return record["status"] is None and not record["tags"] and record["last_opened_at"] is None


def _clamped(changed_at: float | None, now: float) -> float | None:
    """No change is later than the Studio's clock: a time in milliseconds, from a clock that runs ahead, or out of
    range counts as made now. Clamped, not refused: the app drops a refused offline change without a word."""
    return None if changed_at is None else min(float(changed_at), now)


def _is_newer(record: dict, changed_at: float | None) -> bool:
    """The stored record was changed strictly later than a change made at `changed_at` (none: never)."""
    return changed_at is not None and record["updated_at"] is not None and record["updated_at"] > changed_at


def _union(first: list[str], second: list[str]) -> list[str]:
    seen = {_fold(t) for t in first}
    return first + [t for t in second if _fold(t) not in seen and not seen.add(_fold(t))]


class Library:
    def __init__(self, store):
        self.store = store
        self._lock = threading.Lock()

    # ---- file ---------------------------------------------------------------------------

    def _load(self) -> dict[str, dict]:
        data = self.store.read_json(FILE, default=None) or {}
        items = data.get("items") if isinstance(data, dict) else None
        out = {}
        for key, rec in (items or {}).items():
            if isinstance(rec, dict):
                out[key] = {**_empty(), **{k: rec.get(k) for k in _empty() if k in rec}}
                out[key]["tags"] = [t for t in out[key]["tags"] or [] if isinstance(t, str)]
        return out

    def _save(self, items: dict[str, dict]) -> None:
        self.store.write_json(FILE, {"items": {k: v for k, v in items.items() if not _is_empty(v)}})

    # ---- reading ------------------------------------------------------------------------

    def record(self, key: str) -> dict:
        with self._lock:
            return dict(self._load().get(key) or _empty())

    def records(self) -> dict[str, dict]:
        with self._lock:
            return {k: dict(v) for k, v in self._load().items() if not _is_empty(v)}

    def tags(self) -> list[str]:
        with self._lock:
            items = self._load()
        out: list[str] = []
        for key in sorted(items):
            out = _union(out, items[key]["tags"])
        return sorted(out, key=lambda t: (_fold(t), t))

    # ---- changing -----------------------------------------------------------------------

    def patch(self, key: str, *, status=KEEP, tags: list[str] | None = None, opened: bool = False,
              now: float | None = None, changed_at: float | None = None) -> dict:
        """Last write wins: with `changed_at` (when the change was made, maybe offline), a record already changed
        later is left alone and the returned copy carries `"stale": True`. `opened` is not a change to compare."""
        if status is not KEEP:
            _check_status(status)
        cleaned = clean_tags(tags) if tags is not None else None
        now = time.time() if now is None else now
        changed_at = _clamped(changed_at, now)
        with self._lock:
            items = self._load()
            rec = items.get(key) or _empty()
            stale = False
            if status is not KEEP or cleaned is not None:
                if _is_newer(rec, changed_at):
                    stale = True
                else:
                    if status is not KEEP:
                        rec["status"] = status
                    if cleaned is not None:
                        rec["tags"] = cleaned
                    rec["updated_at"] = now if changed_at is None else changed_at
            if opened:
                rec["last_opened_at"] = now
            items[key] = rec
            self._save(items)
            return {**rec, "stale": True} if stale else dict(rec)

    def batch(self, keys: list[str], *, status=KEEP, add_tags=(), remove_tags=(), now: float | None = None,
              changed_at: float | None = None) -> dict[str, dict]:
        if status is not KEEP:
            _check_status(status)
        add = clean_tags(list(add_tags))
        remove = {_fold(" ".join(t.split())) for t in remove_tags if isinstance(t, str)}
        now = time.time() if now is None else now
        changed_at = _clamped(changed_at, now)
        with self._lock:
            items = self._load()
            out = {}
            for key in dict.fromkeys(keys):
                rec = dict(items.get(key) or _empty())
                if _is_newer(rec, changed_at):
                    out[key] = {**rec, "stale": True}
                    continue
                tags = _union([t for t in rec["tags"] if _fold(t) not in remove], add)
                if len(tags) > MAX_TAGS:
                    raise LibraryError(f"A book can have at most {MAX_TAGS} tags.")
                changed = tags != rec["tags"] or (status is not KEEP and status != rec["status"])
                rec["tags"] = tags
                if status is not KEEP:
                    rec["status"] = status
                if changed:
                    rec["updated_at"] = now if changed_at is None else changed_at
                out[key] = rec
            items.update({k: {f: v for f, v in r.items() if f != "stale"} for k, r in out.items()})
            self._save(items)
            return {k: dict(v) for k, v in out.items()}

    def rename_tag(self, old: str, new: str, now: float | None = None) -> int:
        """Renames a tag on every item (case-insensitively); where the item already has `new`, the two merge."""
        cleaned = clean_tags([new]) if isinstance(new, str) else []
        if not cleaned:
            raise LibraryError("A tag needs a name.")
        new = cleaned[0]
        old_f = _fold(" ".join(str(old).split()))
        now = time.time() if now is None else now
        changed = 0
        with self._lock:
            items = self._load()
            for rec in items.values():
                if old_f not in {_fold(t) for t in rec["tags"]}:
                    continue
                others = {_fold(t) for t in rec["tags"] if _fold(t) != old_f}
                if _fold(new) in others:
                    tags = [t for t in rec["tags"] if _fold(t) != old_f]
                else:
                    tags = [new if _fold(t) == old_f else t for t in rec["tags"]]
                if tags != rec["tags"]:
                    rec["tags"], rec["updated_at"] = tags, now
                    changed += 1
            if changed:
                self._save(items)
        return changed

    def delete_tag(self, name: str, now: float | None = None) -> int:
        fold = _fold(" ".join(str(name).split()))
        now = time.time() if now is None else now
        changed = 0
        with self._lock:
            items = self._load()
            for rec in items.values():
                tags = [t for t in rec["tags"] if _fold(t) != fold]
                if tags != rec["tags"]:
                    rec["tags"], rec["updated_at"] = tags, now
                    changed += 1
            if changed:
                self._save(items)
        return changed

    def merge(self, src: str, dst: str, now: float | None = None) -> dict:
        """Moves `src`'s record onto `dst` (a listed entry's onto the book it became): `dst`'s status wins if set,
        tags are unioned (`dst`'s first, capped at MAX_TAGS), the later `last_opened_at` wins; `src` is removed."""
        now = time.time() if now is None else now
        with self._lock:
            items = self._load()
            if src == dst or src not in items:
                return dict(items.get(dst) or _empty())
            a, b = items.pop(src), items.get(dst) or _empty()
            opened = [t for t in (a["last_opened_at"], b["last_opened_at"]) if t is not None]
            rec = {"status": b["status"] if b["status"] is not None else a["status"],
                   "tags": _union(b["tags"], a["tags"])[:MAX_TAGS],
                   "updated_at": now,
                   "last_opened_at": max(opened) if opened else None}
            items[dst] = rec
            self._save(items)
            return dict(rec)

    def drop(self, key: str) -> None:
        with self._lock:
            items = self._load()
            if items.pop(key, None) is not None:
                self._save(items)
