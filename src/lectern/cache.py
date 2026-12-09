"""Bounded on-disk audio cache.

OpenReader's own cache is in memory (64 MiB), per Zotero process and per
device, and is gone after a restart. This one survives restarts and is shared
by every device on the tailnet, so re-opening a paper or reading it on the
other Mac does not synthesize it again. Files are private to the user (0600 in
a 0700 directory); keys are SHA-256 digests, so no text appears in file names.
"""

from __future__ import annotations

import hashlib
import json
import os
import threading
from pathlib import Path


def cache_key(*parts) -> str:
    return hashlib.sha256(json.dumps(parts, ensure_ascii=False, default=str).encode()).hexdigest()


class AudioCache:
    def __init__(self, directory: Path, max_bytes: int, enabled: bool = True):
        self.dir = directory
        self.max_bytes = max_bytes
        self.enabled = enabled
        self.hits = 0
        self.misses = 0
        self._lock = threading.Lock()
        self._size = 0
        if enabled:
            self.dir.mkdir(parents=True, exist_ok=True)
            os.chmod(self.dir, 0o700)
            self._size = sum(p.stat().st_size for p in self._files())

    def _files(self):
        return (p for p in self.dir.glob("*/*.bin") if p.is_file())

    def _path(self, key: str) -> Path:
        return self.dir / key[:2] / f"{key}.bin"

    def get(self, key: str) -> bytes | None:
        if not self.enabled:
            return None
        path = self._path(key)
        try:
            data = path.read_bytes()
            os.utime(path)  # recency for LRU eviction
        except FileNotFoundError:
            self.misses += 1
            return None
        self.hits += 1
        return data

    def put(self, key: str, data: bytes) -> None:
        if not self.enabled or len(data) > self.max_bytes:
            return
        path = self._path(key)
        path.parent.mkdir(mode=0o700, exist_ok=True)
        tmp = path.with_suffix(f".{os.getpid()}.{threading.get_ident()}.tmp")
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "wb") as fh:
            fh.write(data)
        os.replace(tmp, path)
        with self._lock:
            self._size += len(data)
            if self._size > self.max_bytes:
                self._evict()

    def _evict(self) -> None:
        files = sorted(self._files(), key=lambda p: p.stat().st_mtime)
        target = int(self.max_bytes * 0.9)
        size = sum(p.stat().st_size for p in files)
        for p in files:
            if size <= target:
                break
            try:
                s = p.stat().st_size
                p.unlink()
                size -= s
            except FileNotFoundError:
                pass
        self._size = size

    def clear(self) -> int:
        removed = 0
        with self._lock:
            for p in list(self._files()):
                p.unlink(missing_ok=True)
                removed += 1
            self._size = 0
        return removed

    def stats(self) -> dict:
        return {
            "enabled": self.enabled,
            "dir": str(self.dir),
            "entries": sum(1 for _ in self._files()) if self.enabled else 0,
            "size_mb": round(self._size / 1e6, 1),
            "max_mb": round(self.max_bytes / 1e6, 1),
            "hits": self.hits,
            "misses": self.misses,
        }
