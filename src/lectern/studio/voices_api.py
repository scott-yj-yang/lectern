"""/studio/voices: the HTTP side of the voice library (`voices.VoiceLibrary`) and of the job that makes voices
(`voice_job.make_voices`). Listing and hearing voices, samples included, work from another Mac; what makes voices or
changes the library is for this Mac only (`local_only`, asked first).

The router has no prefix: `build_router` includes it, so it inherits `/studio` and the token check."""

from __future__ import annotations

import asyncio
from pathlib import Path
from typing import Annotated, Literal

from fastapi import APIRouter, Depends, Request
from fastapi.responses import FileResponse, JSONResponse, Response
from pydantic import BaseModel, ConfigDict, Field, StringConstraints

from ..runtime import JobCancelled, MemoryBudgetExceeded, ModelUnavailable, QueueFull
from .voice_job import make_voices
from .voices import VoiceError

Language = Literal["english", "chinese"]
AUDIO = {".wav": "audio/wav", ".mp3": "audio/mpeg", ".flac": "audio/flac", ".m4a": "audio/mp4"}   # the app names a download by it


class SampleBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    language: Language
    short: bool = False    # the two short sentences, also in the voice's own language


class NameBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    name: str


class MakeBody(BaseModel):
    """`count`: how many voices in all; the descriptions (Qwen's method only) are used in turn."""
    model_config = ConfigDict(extra="forbid")
    language: Language
    method: Literal["drama", "qwen"]
    count: int = Field(ge=1, le=12)
    descriptions: list[Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=500)]] | None = (
        Field(default=None, min_length=1, max_length=6))


def build_voices_router(services, api_error, local_only) -> APIRouter:
    router = APIRouter(prefix="/voices")
    here = [Depends(local_only)]

    def library():
        return services.voice_library

    def refused(exc: VoiceError):
        return api_error(exc.status, str(exc), code=exc.code, extra=exc.extra,
                         type_="server_error" if exc.status >= 500 else "invalid_request_error")

    async def call(fn, *args):
        try:
            return await asyncio.to_thread(fn, *args)
        except VoiceError as exc:
            raise refused(exc)

    def recording(path: Path) -> FileResponse:
        return FileResponse(path, media_type=AUDIO.get(path.suffix.lower(), "application/octet-stream"),
                            headers={"Cache-Control": "no-cache"})

    @router.get("")
    async def voices():
        return await call(library().view)

    @router.post("/make", dependencies=here)
    async def make(body: MakeBody):
        """A job (kind `voices`) that makes candidates: its summary."""
        return services.manager.summary(await call(make_voices, services, body.language, body.method, body.count, body.descriptions))

    @router.get("/{voice_id}/sample")
    async def sample(voice_id: str, language: Language | None = None, short: bool = False):
        """In the voice's own language: the reference recording itself, or with `short` the sentences every other sample
        says."""
        return recording(await call(library().sample, voice_id, language, short))

    @router.post("/{voice_id}/sample")
    async def make_sample(voice_id: str, body: SampleBody, request: Request):
        """Answers the voice once the sample is there (made now, or before)."""
        try:
            voice = await library().make_sample(voice_id, body.language, request.is_disconnected, body.short)
        except VoiceError as exc:
            raise refused(exc)
        except (QueueFull, MemoryBudgetExceeded, ModelUnavailable, JobCancelled) as exc:
            code, wait = {QueueFull: ("queue_full", "2"), MemoryBudgetExceeded: ("insufficient_memory", "30")}.get(
                type(exc), (None, "1"))
            raise api_error(503, f"The sample wasn't made: {exc}.", type_="server_error", code=code,
                            headers={"Retry-After": wait})
        return Response(status_code=499) if voice is None else JSONResponse(voice)

    @router.get("/candidates/{candidate_id}/audio")
    async def candidate_audio(candidate_id: str):
        return recording(await call(library().candidate_audio, candidate_id))

    @router.post("/candidates/{candidate_id}/keep", dependencies=here)
    async def keep(candidate_id: str, body: NameBody):
        return await call(library().keep, candidate_id, body.name)

    @router.post("/candidates/{candidate_id}/discard", dependencies=here)
    async def discard(candidate_id: str):
        return await call(library().discard, candidate_id)

    @router.post("/candidates/{candidate_id}/restore", dependencies=here)
    async def restore(candidate_id: str):
        return await call(library().restore, candidate_id)

    @router.patch("/{voice_id}", dependencies=here)
    async def rename(voice_id: str, body: NameBody):
        return await call(library().rename, voice_id, body.name)

    @router.delete("/{voice_id}", dependencies=here)
    async def remove(voice_id: str):
        await call(library().remove, voice_id)
        return {"deleted": voice_id}

    return router
