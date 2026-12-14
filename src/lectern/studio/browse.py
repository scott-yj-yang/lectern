"""Browse on Studio: read-only listing of the audiobooks folder, confined to that folder.

Nothing here writes, and nothing logs a path or a name."""
from __future__ import annotations

import os
import stat as statmod
from pathlib import Path, PurePosixPath

BAD_PATH = "Give a path inside the audiobooks folder."
NOT_FOUND = "No such file in the audiobooks folder."


class BrowseError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status
        self.message = message


def _unlisted(name: str) -> bool:
    """Hidden names, and the audiobook `assemble.build_m4b` is still writing (`<name>.tmp.m4b`, renamed into place
    when done): a download of it would be cut short or change underneath."""
    return name.startswith(".") or name.casefold().endswith(".tmp.m4b")


def _identity(path: Path) -> tuple[int, int] | None:
    try:
        st = os.stat(path)
    except OSError:
        return None
    return (st.st_dev, st.st_ino)


class _Guard:
    """The root and the Studio's private places, compared by file identity (device and inode), so a name that
    differs only in case on a case-insensitive volume is the same place. Does disk work: build it off the loop.

    `always` entries (key files, the data folder) are denied wherever they sit under the root; a root placed
    inside one of them is the owner's choice, and only what lies under the root is reachable. `unless_root_inside`
    folders (the key folders) are denied unless the root sits inside them: that is the owner's own choice too."""

    def __init__(self, root: Path, always: tuple[Path, ...], unless_root_inside: tuple[Path, ...]):
        try:
            self.base = root.resolve()
            root_chain = {_identity(p) for p in (self.base, *self.base.parents)}
            ids = {_identity(Path(p).resolve()) for p in always}
            ids |= {i for i in (_identity(Path(p).resolve()) for p in unless_root_inside) if i not in root_chain}
        except (OSError, RuntimeError, ValueError):
            raise BrowseError(500, "The audiobooks folder can't be read.") from None
        self.ids = ids - {None}

    def hidden_or_denied(self, real: Path) -> bool:
        if not real.is_relative_to(self.base):
            return True
        if any(_unlisted(part) for part in real.relative_to(self.base).parts):
            return True
        cur = real
        while True:
            if _identity(cur) in self.ids:
                return True
            if cur == self.base or cur == cur.parent:
                return False
            cur = cur.parent


def _resolve(guard: _Guard, rel: str) -> Path:
    if "\x00" in rel or rel.startswith(("/", "~")) or ".." in PurePosixPath(rel).parts:
        raise BrowseError(400, BAD_PATH)
    if any(_unlisted(part) for part in PurePosixPath(rel).parts):
        raise BrowseError(404, NOT_FOUND)
    try:
        target = (guard.base / rel).resolve(strict=True)
    except (OSError, RuntimeError, ValueError):
        raise BrowseError(404, NOT_FOUND) from None
    if guard.hidden_or_denied(target):
        raise BrowseError(404, NOT_FOUND)
    return target


def resolve_in(root: Path, rel: str, always: tuple[Path, ...] = (), unless_root_inside: tuple[Path, ...] = ()) -> Path:
    """`rel` (POSIX, relative; "" is the root) resolved inside `root`, symlinks followed and still inside.
    Hidden names (also reached through a symlink) and the private places are as good as missing."""
    return _resolve(_Guard(root, always, unless_root_inside), rel)


def locate_file(root: Path, rel: str, always: tuple[Path, ...] = (),
                unless_root_inside: tuple[Path, ...] = ()) -> tuple[Path, os.stat_result]:
    target = resolve_in(root, rel, always, unless_root_inside)
    try:
        st = os.stat(target)
        if statmod.S_ISREG(st.st_mode):
            with open(target, "rb"):   # stat needs no read permission; the response must not fail after it starts
                pass
    except OSError:
        raise BrowseError(404, NOT_FOUND) from None
    if statmod.S_ISDIR(st.st_mode):
        raise BrowseError(400, "That's a folder.")
    if not statmod.S_ISREG(st.st_mode):
        raise BrowseError(400, "That isn't a file that can be downloaded.")
    return target, st


def list_folder(root: Path, rel: str, always: tuple[Path, ...] = (), unless_root_inside: tuple[Path, ...] = ()) -> dict:
    guard = _Guard(root, always, unless_root_inside)
    folder = _resolve(guard, rel)
    entries = []
    try:
        children = list(folder.iterdir())
    except NotADirectoryError:
        raise BrowseError(400, "That's a file.") from None
    except OSError:
        raise BrowseError(404, NOT_FOUND) from None
    for child in children:
        if _unlisted(child.name):
            continue
        try:
            real = child.resolve(strict=True)
            if guard.hidden_or_denied(real):
                continue
            st = real.stat()
        except (OSError, RuntimeError):
            continue
        if statmod.S_ISDIR(st.st_mode):
            kind, size = "folder", None
        elif statmod.S_ISREG(st.st_mode):
            kind, size = "file", st.st_size
        else:
            continue
        entries.append({"name": child.name, "kind": kind, "size": size, "mtime": st.st_mtime})
    entries.sort(key=lambda e: (e["kind"] != "folder", e["name"].casefold()))
    return {"path": PurePosixPath(rel).as_posix() if rel and PurePosixPath(rel).parts else "", "entries": entries}
