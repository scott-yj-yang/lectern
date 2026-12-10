"""Browse on Studio: read-only listing of the audiobooks folder, confined to that folder.

Nothing here writes, and nothing logs a path or a name."""
from __future__ import annotations

from pathlib import Path, PurePosixPath

BAD_PATH = "Give a path inside the audiobooks folder."
NOT_FOUND = "No such file in the audiobooks folder."


class BrowseError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status
        self.message = message


def resolve_in(root: Path, rel: str) -> Path:
    """`rel` (POSIX, relative; "" is the root) resolved inside `root`, symlinks followed and still inside."""
    if "\x00" in rel or rel.startswith(("/", "~")) or ".." in PurePosixPath(rel).parts:
        raise BrowseError(400, BAD_PATH)
    base = root.resolve()
    try:
        target = (base / rel).resolve(strict=True)
    except (OSError, RuntimeError, ValueError):
        raise BrowseError(404, NOT_FOUND) from None
    if not target.is_relative_to(base):
        raise BrowseError(404, NOT_FOUND)
    return target


def list_folder(root: Path, rel: str) -> dict:
    folder = resolve_in(root, rel)
    if not folder.is_dir():
        raise BrowseError(400, "That's a file.")
    base = root.resolve()
    entries = []
    for child in folder.iterdir():
        if child.name.startswith("."):
            continue
        try:
            real = child.resolve(strict=True)
            if not real.is_relative_to(base):
                continue
            st = real.stat()
        except (OSError, RuntimeError):
            continue
        is_dir = real.is_dir()
        entries.append({"name": child.name, "kind": "folder" if is_dir else "file",
                        "size": None if is_dir else st.st_size, "mtime": st.st_mtime})
    entries.sort(key=lambda e: (e["kind"] != "folder", e["name"].casefold()))
    return {"path": PurePosixPath(rel).as_posix() if rel and PurePosixPath(rel).parts else "", "entries": entries}
