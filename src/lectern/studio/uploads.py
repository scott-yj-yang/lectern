"""Books sent to the Studio from another Mac (`POST /studio/books/upload`): the raw body is streamed into a private
temporary folder under `<data>/uploads/`, imported, and removed again. The name is only a name: it is never a path."""

from __future__ import annotations

import os
import shutil
import tempfile
from pathlib import Path
from typing import AsyncIterator
from urllib.parse import unquote

MAX_UPLOAD_BYTES = 300 * 1024 * 1024
SUFFIXES = (".epub", ".pdf")
INVALID_NAME = "Send an EPUB or PDF file, named in X-Filename."
TOO_LARGE = "The file is larger than 300 MB, the most the Studio accepts."


class UploadError(ValueError):
    def __init__(self, status: int, code: str, message: str):
        super().__init__(message)
        self.status, self.code = status, code


def upload_name(header: str | None) -> str:
    """The file name from `X-Filename` (percent-encoded): its last path part, with an .epub or .pdf suffix."""
    name = unquote(header or "").replace("\\", "/").rsplit("/", 1)[-1]
    if (not name or name.startswith(".") or any(ord(c) < 32 or ord(c) == 127 for c in name)
            or len(name.encode()) > 255 or not name.lower().endswith(SUFFIXES)):
        raise UploadError(400, "invalid_upload", INVALID_NAME)
    return name


async def save_upload(chunks: AsyncIterator[bytes], folder: Path, name: str, limit: int | None = None) -> Path:
    """Streams `chunks` into `<folder>/<temp dir>/<name>` (0700 folders, 0600 file) and returns the file's path.
    Past `limit` (default `MAX_UPLOAD_BYTES`, read now) the temp directory is removed and the upload refused."""
    limit = MAX_UPLOAD_BYTES if limit is None else limit
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    os.chmod(folder, 0o700)
    tmp = Path(tempfile.mkdtemp(dir=folder))
    try:
        size = 0
        fd = os.open(tmp / name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "wb") as out:
            async for chunk in chunks:
                size += len(chunk)
                if size > limit:
                    raise UploadError(413, "upload_too_large", TOO_LARGE)
                out.write(chunk)
        return tmp / name
    except BaseException:
        shutil.rmtree(tmp, ignore_errors=True)
        raise
