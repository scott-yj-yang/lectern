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


def _hidden_below(real: Path, base: Path) -> bool:
    return any(part.startswith(".") for part in real.relative_to(base).parts)


def _denied(real: Path, deny: tuple[Path, ...]) -> bool:
    return any(real.is_relative_to(d) for d in deny)


def resolve_in(root: Path, rel: str, deny: tuple[Path, ...] = ()) -> Path:
    """`rel` (POSIX, relative; "" is the root) resolved inside `root`, symlinks followed and still inside.
    Hidden names (also reached through a symlink) and the `deny` folders are as good as missing."""
    if "\x00" in rel or rel.startswith(("/", "~")) or ".." in PurePosixPath(rel).parts:
        raise BrowseError(400, BAD_PATH)
    if any(part.startswith(".") for part in PurePosixPath(rel).parts):
        raise BrowseError(404, NOT_FOUND)
    base = root.resolve()
    try:
        target = (base / rel).resolve(strict=True)
    except (OSError, RuntimeError, ValueError):
        raise BrowseError(404, NOT_FOUND) from None
    if not target.is_relative_to(base) or _hidden_below(target, base) or _denied(target, deny):
        raise BrowseError(404, NOT_FOUND)
    return target


def locate_file(root: Path, rel: str, deny: tuple[Path, ...] = ()) -> tuple[Path, os.stat_result]:
    target = resolve_in(root, rel, deny)
    try:
        st = os.stat(target)
    except OSError:
        raise BrowseError(404, NOT_FOUND) from None
    if statmod.S_ISDIR(st.st_mode):
        raise BrowseError(400, "That's a folder.")
    if not statmod.S_ISREG(st.st_mode):
        raise BrowseError(400, "That isn't a file that can be downloaded.")
    return target, st


def list_folder(root: Path, rel: str, deny: tuple[Path, ...] = ()) -> dict:
    folder = resolve_in(root, rel, deny)
    base = root.resolve()
    entries = []
    try:
        children = list(folder.iterdir())
    except NotADirectoryError:
        raise BrowseError(400, "That's a file.") from None
    except OSError:
        raise BrowseError(404, NOT_FOUND) from None
    for child in children:
        if child.name.startswith("."):
            continue
        try:
            real = child.resolve(strict=True)
            if not real.is_relative_to(base) or _hidden_below(real, base) or _denied(real, deny):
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
