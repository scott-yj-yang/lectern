"""Remote callers: how the service tells them from local ones, and the remote key they must present.

A request is remote when it carries `Tailscale-User-Login` or `X-Forwarded-For`, or a `Host` that is not
loopback (a missing Host counts as remote). The remote key is a second secret, in its own 0600 file, that
only the other Macs hold; the Zotero `api.token` never opens the Studio to them.
"""

from __future__ import annotations

import hmac
import logging
import os
import re
import secrets
import tempfile
from collections.abc import Mapping
from pathlib import Path

log = logging.getLogger("lectern.remote")

LOOPBACK_HOSTS: frozenset[str] = frozenset({"127.0.0.1", "localhost", "[::1]"})
_PORT = re.compile(r"(?::[0-9]+)?")


def host_name(host: str) -> str:
    """The Host header without its port, lowercased; a bracketed IPv6 address keeps its brackets. Only nothing or
    `:<digits>` may follow the name: with anything else the whole header comes back, so it never looks like loopback."""
    host = host.strip().lower()
    if host.startswith("["):
        end = host.find("]")
        name, rest = (host[: end + 1], host[end + 1 :]) if end != -1 else (host, "")
    else:
        name, colon, port = host.partition(":")
        rest = colon + port
    return name if _PORT.fullmatch(rest) else host


def is_remote(headers: Mapping[str, str]) -> bool:
    if headers.get("tailscale-user-login") is not None or headers.get("x-forwarded-for") is not None:
        return True
    return host_name(headers.get("host", "")) not in LOOPBACK_HOSTS


def log_refusal(remote: bool, status: int, code: str | None) -> None:
    """One line per refused request: whether it was remote, the status and the error code; never the login or key."""
    log.warning("auth refused: remote=%s status=%d code=%s", remote, status, code)


class KeyFile:
    """The remote key on disk. It is stat'ed on every call and re-read when the file was replaced or
    changed, so a rotated key stops working at the very next request (even within the same second)."""

    def __init__(self, path: Path):
        self.path = path
        self._sig: tuple[int, int, int] | None = None
        self._key: str | None = None

    def value(self) -> str | None:
        try:
            st = self.path.stat()
            sig = (st.st_ino, st.st_mtime_ns, st.st_size)
            if sig != self._sig:
                self._key = self.path.read_text().strip() or None
                self._sig = sig
            return self._key
        except (OSError, UnicodeDecodeError):
            self._sig = self._key = None
            return None

    def matches(self, supplied: str) -> bool:
        key = self.value()
        if key is None:
            return False
        return hmac.compare_digest(supplied.encode(), key.encode())   # bytes: a non-ASCII value never raises


def write_key(path: Path) -> str:
    """Write a new random key (0600, a new inode each time) and return it."""
    key = secrets.token_urlsafe(32)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=".remote-")
    try:
        with os.fdopen(fd, "w") as f:
            f.write(key + "\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except BaseException:
        Path(tmp).unlink(missing_ok=True)
        raise
    return key
