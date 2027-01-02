"""/studio/* — the HTTP API of the Audiobook Studio (contract: docs/superpowers/plans/
2026-12-03-audiobook-studio.md, "API contract"). Callers on this Mac use OpenReader's Bearer token; other Macs
come through Tailscale Serve from an allowed login with the remote key (`authorize_studio` in app.py).
Endpoints that take or change Studio paths stay local-only (403 `local_only` for remote callers): importing a
book by its path (`POST /studio/books`), and changing `output_dir`, `apple_books_dir` or `remote_browse` in `PATCH /studio/settings`.
So does what changes the voice library (voices_api.py)."""

from __future__ import annotations

import asyncio
import json
import logging
import shutil
import time
from pathlib import Path, PurePath
from urllib.parse import quote

from fastapi import APIRouter, Depends, Request
from fastapi.responses import FileResponse, JSONResponse, Response, StreamingResponse
from pydantic import BaseModel, ConfigDict, Field

from ..remote import is_remote, log_refusal
from . import uploads
from .browse import BrowseError, list_folder, locate_file
from .ingest import IngestError
from .library_api import build_library_router
from .pages import epub_resource, section_page
from ..runtime import JobCancelled, MemoryBudgetExceeded, ModelUnavailable, QueueFull
from .pipelines import NotRendered, StudioServices
from .textmodel import measured_pace
from .voices import book_language
from .voices_api import build_voices_router

VERSION = "0.2.0"
SETTINGS_KEYS = ("batch_holdoff_s", "enrich_holdoff_s", "output_dir", "asr_check", "llm_model", "default_voice",
                 "default_voice_chinese", "discover_apple_books", "apple_books_dir", "discover_interval_s", "remote_browse")
DISCOVERY_KEYS = ("discover_apple_books", "apple_books_dir", "discover_interval_s")
LOCAL_ONLY_SETTINGS = ("output_dir", "apple_books_dir", "remote_browse")   # the Studio's folders and who may browse them: changed only on the Studio

log = logging.getLogger("lectern.studio.api")


class ImportBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    path: str


class SectionsBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    include: dict[str, bool]


class PassageBody(BaseModel):
    """Paragraphs [start, end); the first from sentence `start_sentence`, the last up to sentence
    `end_sentence` (exclusive; null: to its end). Sentences are the section text's `sentences`."""
    model_config = ConfigDict(extra="ignore")
    section_id: str
    start: int = Field(ge=0)
    end: int = Field(ge=1)
    start_sentence: int = Field(default=0, ge=0)
    end_sentence: int | None = Field(default=None, ge=1)


class StyleBody(BaseModel):
    model_config = ConfigDict(extra="ignore")
    voice: str | None = None
    expressiveness: int = Field(default=35, ge=0, le=100)
    direction: str = Field(default="", max_length=2000)
    advanced: dict | None = None


class TakeBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    passage: PassageBody
    settings: StyleBody


class TakePatchBody(BaseModel):
    """Either or both: `favorite`, and `name` (null clears it)."""
    model_config = ConfigDict(extra="forbid")
    favorite: bool | None = None
    name: str | None = Field(default=None, max_length=120)


class RenderBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    settings: StyleBody | None = None
    sections: list[str] | None = None
    from_take: str | None = None


class QueueOrderBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    job_ids: list[str] = Field(min_length=1)


class PolicyBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    idle_unload_s: float = Field(ge=0)


class LiveBody(BaseModel):
    """Sentences [start_sentence, end_sentence) (null: to its end) of one paragraph of the section,
    or of its spoken title (`sNN.title`); `voice` null: the book's voice (live.LiveReader.book_voice)."""
    model_config = ConfigDict(extra="forbid")
    paragraph_id: str = Field(min_length=1, max_length=64)
    start_sentence: int = Field(default=0, ge=0)
    end_sentence: int | None = Field(default=None, ge=1)
    voice: str | None = None


class SettingsBody(BaseModel):
    model_config = ConfigDict(extra="forbid")
    batch_holdoff_s: float | None = Field(default=None, ge=0, le=3600)
    enrich_holdoff_s: float | None = Field(default=None, ge=0, le=7200)
    output_dir: str | None = None
    asr_check: bool | None = None
    llm_model: str | None = None
    default_voice: str | None = None
    default_voice_chinese: str | None = None    # "": as default_voice
    discover_apple_books: bool | None = None
    apple_books_dir: str | None = None
    discover_interval_s: int | None = Field(default=None, ge=60, le=86400)
    remote_browse: bool | None = None


def build_router(services: StudioServices, authorize, api_error, started: float) -> APIRouter:
    router = APIRouter(prefix="/studio", dependencies=[Depends(authorize)])
    store, runtime, settings, llm = services.store, services.runtime, services.settings, services.llm
    llm_cache: dict = {"at": 0.0, "value": {"loaded": False, "reachable": False, "gb": 0.0}}

    def manager():
        return services.manager

    # ---- helpers -----------------------------------------------------------------------

    def local_only(request: Request) -> None:
        """Refuse a remote caller. Called first, before anything that looks at the Studio's disk, so a refusal says
        nothing about which paths exist."""
        if is_remote(request.headers):
            log_refusal(True, 403, "local_only")
            raise api_error(403, "Only the Studio itself can do this.", type_="permission_error", code="local_only")

    def llm_state() -> dict:
        if time.monotonic() - llm_cache["at"] > 4:
            reachable = llm.reachable()
            loaded = reachable and llm.is_loaded()
            llm_cache["value"] = {"loaded": loaded, "reachable": reachable, "gb": 29.5 if loaded else 0.0}
            llm_cache["at"] = time.monotonic()
        return llm_cache["value"]

    def book_json(book) -> dict:
        meta = store.book_meta(book.id)
        rendered, states = services.section_states(book.id)
        sections = [{**s.to_json(with_text=False), "rendered": rendered.get(s.id), "render_state": states.get(s.id)}
                    for s in book.sections]
        pace = measured_pace(book.sections, {sid: r.get("duration_s") for sid, r in rendered.items()})
        for s in sections:
            s["est_audio_s"] = round(s["est_audio_s"] * pace, 1)
        return {"id": book.id, "title": book.title, "author": book.author, "language": book.language,
                "text_language": book_language(book), "source": book.source, "added_at": meta.get("added_at", 0.0),
                "updated_at": services.book_updated_at(book.id), "has_cover": store.cover(book.id) is not None,
                "status": meta.get("status", "new"), "words_included": book.words_included,
                "est_audio_s": round(sum(s["est_audio_s"] for s in sections if s["include"]), 1), "sections": sections,
                "output": meta.get("output") or {"folder": None, "m4b": None}}

    def get_book(book_id: str):
        try:
            return store.book(book_id)
        except KeyError:
            raise api_error(404, f"No book '{book_id}'.", param="book_id")

    def get_job(job_id: str):
        try:
            return manager().job(job_id)
        except KeyError:
            raise api_error(404, f"No job '{job_id}'.", param="job_id")

    def status_payload(caller: str) -> dict:
        st = runtime.status()
        loaded = [{"key": k, "resident_gb": v["resident_gb"], "idle_s": v["idle_s"], "unloads_in_s": v["unloads_in_s"],
                   "pinned": v["pinned"]} for k, v in st["loaded_models"].items()]
        policy = (st.get("policy") or {}).get("drama3-bf16") or next(iter((st.get("policy") or {}).values()), {})
        llm_now = llm_state()
        idle = runtime.reading_idle_s()   # a voice's sample is no reading
        mem = st["memory"]
        active = manager().active()
        return {
            "service": {"up": True, "uptime_s": round(time.time() - started), "version": VERSION},
            "models": {"loaded": loaded, "busy": st["busy"]},
            "memory": {"total_gb": mem["system_total_gb"], "available_gb": mem["system_available_gb"],
                       "pressure": mem["pressure"], "drama3_gb": round(sum(m["resident_gb"] for m in loaded), 1),
                       "llm_gb": llm_now["gb"]},
            "llm": {"model": llm.model_key, "identifier": getattr(llm, "identifier", "atts-enricher"),
                    "loaded": llm_now["loaded"], "reachable": llm_now["reachable"]},
            "zotero": {"active": st["queue_depth"] > 0 or (st.get("busy_lane") == "interactive" and not runtime.sampling)
                       or idle < float(settings.studio.get("batch_holdoff_s", 60)),
                       "last_request_s_ago": None if idle == float("inf") else round(idle, 1),
                       "queued": st["queue_depth"]},
            "policy": {"idle_unload_s": policy.get("idle_unload_s"), "pinned": policy.get("pinned", False)},
            "job": manager().summary(active) if active is not None and active.status not in ("done", "failed", "cancelled") else None,
            "caller": caller,
            # Only a remote app needs it: the app on the Studio reads IOKit itself, so local callers never sample.
            "gpu_percent": services.gpu.percent() if caller == "remote" and services.gpu is not None else None,
        }

    def caller_of(request: Request) -> str:
        return "remote" if is_remote(request.headers) else "local"

    def studio_settings() -> dict:
        return {k: settings.studio.get(k) for k in SETTINGS_KEYS}

    # ---- status and events -------------------------------------------------------------

    @router.get("/status")
    async def status(request: Request):
        return await asyncio.to_thread(status_payload, caller_of(request))

    @router.get("/events")
    async def events(request: Request, limit: int | None = None):
        caller = caller_of(request)
        q = manager().subscribe()

        async def stream():
            sent, last_status, last_ping = 0, None, time.monotonic()
            next_status = 0.0
            try:
                while limit is None or sent < limit:
                    if services.stopping or await request.is_disconnected():
                        break
                    now = time.monotonic()
                    if now >= next_status:
                        try:   # the key may have been rotated since the stream opened: check it again each tick
                            await authorize(request)
                        except api_error:
                            break
                        payload = json.dumps(await asyncio.to_thread(status_payload, caller))
                        next_status = now + 2.0
                        if payload != last_status:
                            last_status = payload
                            sent += 1
                            yield f"event: status\ndata: {payload}\n\n"
                            continue
                    while not q.empty() and (limit is None or sent < limit):
                        sent += 1
                        yield f"event: job\ndata: {json.dumps(q.get_nowait())}\n\n"
                    if now - last_ping > 15:
                        last_ping = now
                        yield ": ping\n\n"
                    await asyncio.sleep(0.25)
            finally:
                manager().unsubscribe(q)

        return StreamingResponse(stream(), media_type="text/event-stream",
                                 headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"})

    # ---- books -------------------------------------------------------------------------

    @router.get("/books")
    async def books():
        return {"books": await asyncio.to_thread(lambda: [book_json(b) for b in store.books()])}

    @router.post("/books")
    async def import_book(body: ImportBody, request: Request):
        local_only(request)
        path = Path(body.path).expanduser()
        if not path.is_absolute():
            raise api_error(400, "Give the absolute path of an EPUB or PDF file.", param="path")
        if not path.exists():
            raise api_error(400, f"No such file: {path}", param="path")
        if path.suffix.lower() not in (".epub", ".pdf"):
            raise api_error(400, "Only EPUB and PDF files can be imported.", param="path")
        if path.is_dir() and path.suffix.lower() != ".epub":
            raise api_error(400, f"'{path.name}' is a folder: choose an EPUB or a PDF file.", param="path")
        try:
            book = await asyncio.to_thread(store.import_book, path)
        except IngestError as exc:
            raise api_error(422, str(exc), param="path")
        except OSError as exc:  # unreadable (permissions, iCloud): say so instead of a bare 500
            raise api_error(422, f"Couldn't read '{path.name}': {exc.strerror or exc}.", param="path")
        return book_json(book)

    @router.post("/books/upload")
    async def upload_book(request: Request):
        """Open to remote callers: the body is the book (raw), `X-Filename` its name."""
        declared = request.headers.get("content-length", "")
        path = None
        try:
            name = uploads.upload_name(request.headers.get("x-filename"))
            if declared.isdigit() and int(declared) > uploads.MAX_UPLOAD_BYTES:
                raise uploads.UploadError(413, "upload_too_large", uploads.TOO_LARGE)
            path = await uploads.save_upload(request.stream(), store.path("uploads"), name)
            size = path.stat().st_size
            book = await asyncio.to_thread(store.import_book, path)
        except uploads.UploadError as exc:
            raise api_error(exc.status, str(exc), code=exc.code)
        except IngestError as exc:
            raise api_error(422, str(exc), code="import_failed")
        except Exception as exc:   # the message could carry a title or a path: log the type only
            log.warning("upload import failed: %s", type(exc).__name__)
            raise api_error(422, "The Studio couldn't read this book.", code="import_failed")
        finally:
            if path is not None:
                shutil.rmtree(path.parent, ignore_errors=True)
        log.info("upload: %d bytes -> book %s", size, book.id)
        return book_json(book)

    @router.get("/books/{book_id}")
    async def book(book_id: str):
        return book_json(get_book(book_id))

    @router.delete("/books/{book_id}")
    async def delete_book(book_id: str):
        get_book(book_id)
        await asyncio.to_thread(services.delete_book, book_id)
        return {"deleted": book_id}

    @router.post("/books/{book_id}/reingest")
    async def reingest_book(book_id: str):
        """Read the book again from its stored copy (after a fix to how books are read)."""
        get_book(book_id)
        try:
            book = await asyncio.to_thread(services.reingest_book, book_id)
        except IngestError as exc:
            raise api_error(422, str(exc), param="book_id")
        except ValueError as exc:
            raise api_error(409, str(exc))
        return book_json(book)

    @router.patch("/books/{book_id}/sections")
    async def set_sections(book_id: str, body: SectionsBody):
        b = get_book(book_id)
        ids = {s.id for s in b.sections}
        unknown = sorted(set(body.include) - ids)
        if unknown:
            raise api_error(400, f"Unknown sections: {', '.join(unknown)}", param="include")
        for s in b.sections:
            if s.id in body.include:
                s.include = bool(body.include[s.id])
                s.reason = None if s.include else (s.reason or "excluded by you")
        store.save_book(b)
        return book_json(b)

    @router.get("/books/{book_id}/sections/{section_id}")
    async def section_text(book_id: str, section_id: str):
        try:
            s = get_book(book_id).section(section_id)
        except KeyError:
            raise api_error(404, f"No section '{section_id}'.", param="section_id")
        return {"id": s.id, "label": s.label, "title": s.title,
                "paragraphs": [{**p.to_json(), "sentences": [list(span) for span in p.sentence_spans]} for p in s.paragraphs]}

    @router.get("/books/{book_id}/passages")
    async def passages(book_id: str, mode: str = "suggest"):
        get_book(book_id)
        return {"passages": await asyncio.to_thread(services.suggest_passages, book_id, mode)}

    @router.get("/books/{book_id}/cover")
    async def cover(book_id: str):
        get_book(book_id)
        found = store.cover(book_id)
        if found is None:
            raise api_error(404, "This book has no cover image.")
        data, mime = found
        return Response(data, media_type=mime, headers={"Cache-Control": "max-age=3600"})

    @router.get("/books/{book_id}/source")
    async def source(book_id: str):
        """The stored copy of the book (Range-capable), so another Mac can keep it offline."""
        get_book(book_id)
        d = store.book_dir(book_id)
        for name, mime in (("source.epub", "application/epub+zip"), ("source.pdf", "application/pdf")):
            if (d / name).exists():
                return FileResponse(d / name, media_type=mime, filename=name)
        raise api_error(404, "This book's stored copy is missing.")

    # ---- takes ------------------------------------------------------------------------

    @router.post("/books/{book_id}/takes")
    async def create_take(book_id: str, body: TakeBody):
        get_book(book_id)
        try:
            _take, job = await asyncio.to_thread(services.create_take, book_id, body.passage.model_dump(),
                                                 body.settings.model_dump())
        except (KeyError, ValueError) as exc:
            raise api_error(400, str(exc).strip("'"), param="passage")
        return manager().summary(job)

    @router.get("/books/{book_id}/takes")
    async def list_takes(book_id: str, untimed: bool = False):
        """`untimed=true`: only the finished takes with a part that `POST /takes/{id}/align` would time."""
        get_book(book_id)
        return {"takes": await asyncio.to_thread(services.takes, book_id, untimed)}

    @router.get("/takes/{take_id}")
    async def take(take_id: str):
        try:
            return services.take(take_id)
        except KeyError:
            raise api_error(404, f"No take '{take_id}'.", param="take_id")

    @router.patch("/takes/{take_id}")
    async def update_take(take_id: str, body: TakePatchBody):
        fields = {k: getattr(body, k) for k in body.model_fields_set}
        if fields.get("favorite", False) is None:
            raise api_error(400, "favorite must be true or false.", param="favorite")
        try:
            return services.update_take(take_id, **fields)
        except KeyError:
            raise api_error(404, f"No take '{take_id}'.", param="take_id")

    @router.delete("/takes/{take_id}")
    async def delete_take(take_id: str):
        try:
            await asyncio.to_thread(services.delete_take, take_id)
        except KeyError:
            raise api_error(404, f"No take '{take_id}'.", param="take_id")
        except ValueError as exc:
            raise api_error(409, str(exc))
        return {"deleted": take_id}

    @router.post("/takes/{take_id}/align")
    async def align_take(take_id: str):
        """Word timings for a take made before they existed (reads its stored units); `untimed` in the answer: how many
        of its narrated parts still have none."""
        try:
            return await asyncio.to_thread(services.align_take, take_id)
        except KeyError:
            raise api_error(404, f"No take '{take_id}'.", param="take_id")
        except ValueError as exc:
            raise api_error(409, str(exc))

    @router.get("/takes/{take_id}/audio")
    async def take_audio(take_id: str):
        if store.take_record(take_id) is None:
            raise api_error(404, f"No take '{take_id}'.", param="take_id")
        path = store.path(f"takes/{take_id}/take.m4a")
        if not path.exists():
            raise api_error(404, "This take has no audio yet.")
        return FileResponse(path, media_type="audio/mp4")

    # ---- renders and jobs -------------------------------------------------------------

    @router.post("/books/{book_id}/renders")
    async def render(book_id: str, body: RenderBody):
        get_book(book_id)
        try:
            job = await asyncio.to_thread(services.start_render, book_id,
                                          body.settings.model_dump() if body.settings else None, body.sections,
                                          body.from_take)
        except (KeyError, ValueError) as exc:
            raise api_error(400, str(exc).strip("'"))
        return manager().summary(job)

    @router.post("/books/{book_id}/repackage")
    async def repackage(book_id: str):
        """Rebuild the rendered chapter files and the .m4b with the current pauses (a `repackage` job)."""
        get_book(book_id)
        try:
            job = await asyncio.to_thread(services.start_repackage, book_id)
        except NotRendered as exc:
            raise api_error(409, str(exc))
        return manager().summary(job)

    @router.get("/books/{book_id}/chapters/{section_id}/audio")
    async def chapter_audio(book_id: str, section_id: str):
        get_book(book_id)
        rendered = services.section_states(book_id)[0].get(section_id)   # the file the book's sections report
        if rendered is None:
            raise api_error(404, "This chapter has not been rendered yet.")
        return FileResponse(rendered["file"], media_type="audio/mp4")

    # ---- the reader ---------------------------------------------------------------------

    def get_section(book_id: str, section_id: str):
        b = get_book(book_id)
        try:
            return b, b.section(section_id)
        except KeyError:
            raise api_error(404, f"No section '{section_id}'.", param="section_id")

    @router.get("/books/{book_id}/sections/{section_id}/reading")
    async def reading(book_id: str, section_id: str):
        """The chapter's text timed on its newest rendered file (rendered: false when there is none)."""
        get_section(book_id, section_id)
        try:
            return await asyncio.to_thread(services.reading, book_id, section_id)
        except KeyError:
            raise api_error(404, f"No section '{section_id}'.", param="section_id")
        except ValueError as exc:
            raise api_error(409, str(exc))

    @router.post("/books/{book_id}/sections/{section_id}/align")
    async def align_chapter(book_id: str, section_id: str):
        """Queue word timings for a rendered chapter, or return the align job already doing it."""
        get_section(book_id, section_id)
        try:
            job = await asyncio.to_thread(services.align_chapter, book_id, section_id)
        except KeyError:
            raise api_error(404, f"No section '{section_id}'.", param="section_id")
        except NotRendered as exc:
            raise api_error(404, str(exc))
        except ValueError as exc:
            raise api_error(409, str(exc))
        return manager().summary(job)

    @router.post("/books/{book_id}/sections/{section_id}/live")
    async def live(book_id: str, section_id: str, body: LiveBody, request: Request):
        """Read sentences of a chapter aloud now (live reading): Drama 3 on the interactive lane, like
        OpenReader; no enrichment, no job. The audio (MP3, base64) with each sentence's time in it."""
        get_section(book_id, section_id)
        try:
            plan = await asyncio.to_thread(services.live.plan, book_id, section_id, body.paragraph_id,
                                           body.start_sentence, body.end_sentence, body.voice)
        except KeyError:
            raise api_error(404, f"No paragraph '{body.paragraph_id}' in section '{section_id}'.", param="paragraph_id")
        except ValueError as exc:
            raise api_error(400, str(exc).strip("'"), param="voice" if "voice" in str(exc).lower() else "start_sentence")
        try:
            payload = await services.live.read(plan, request.is_disconnected)
        except QueueFull as exc:
            raise api_error(503, f"Server busy: {exc}. Retry shortly.", type_="server_error", code="queue_full",
                            headers={"Retry-After": "2"})
        except (ModelUnavailable, JobCancelled) as exc:
            raise api_error(503, str(exc), type_="server_error", headers={"Retry-After": "1"})
        except MemoryBudgetExceeded as exc:
            raise api_error(503, str(exc), type_="server_error", code="insufficient_memory", headers={"Retry-After": "30"})
        except ValueError as exc:
            raise api_error(400, str(exc), param="voice")
        if payload is None:
            return Response(status_code=499)
        return JSONResponse(payload, headers={"Cache-Control": "no-store"})

    @router.get("/books/{book_id}/transcripts")
    async def transcripts(book_id: str, sections: str | None = None):
        """Per narrated unit of the rendered chapters (`sections`: comma-separated ids, default all): the
        book's words, what Drama 3 was given and what Whisper heard. For `lectern studio transcripts`,
        which writes them to a file the user names."""
        b = get_book(book_id)
        wanted = [x.strip().lower() for x in sections.split(",") if x.strip()] if sections else None
        unknown = sorted(set(wanted or []) - {s.id for s in b.sections})
        if unknown:
            raise api_error(400, f"Unknown sections: {', '.join(unknown)}", param="sections")
        return await asyncio.to_thread(services.transcripts, book_id, wanted)

    def epub_source(book_id: str):
        b = get_book(book_id)
        path = store.book_dir(book_id) / "source.epub"
        if b.source != "epub" or not path.exists():
            raise api_error(404, "Original pages exist for EPUB books only.")
        return b, path

    @router.get("/books/{book_id}/pages/{section_id}")
    async def original_page(book_id: str, section_id: str):
        """The section's own XHTML page as HTML: data-pid on what was read, no scripts. Its resource
        URLs are relative to the spine document, whose path in the EPUB is in X-Epub-Path
        (percent-encoded) and Content-Location (the matching /epub/ URL)."""
        b, source = epub_source(book_id)
        try:
            section = b.section(section_id)
            text, spine_path = await asyncio.to_thread(section_page, source, section)
        except (KeyError, IngestError):
            raise api_error(404, f"No page for section '{section_id}' in this EPUB.", param="section_id")
        quoted = quote(spine_path, safe="/")
        return Response(text, media_type="text/html; charset=utf-8",
                        headers={"X-Epub-Path": quoted, "Content-Location": f"/studio/books/{book_id}/epub/{quoted}",
                                 "Cache-Control": "no-cache"})

    @router.get("/books/{book_id}/epub/{path:path}")
    async def epub_file(book_id: str, path: str):
        """A file the EPUB's manifest lists (CSS, images, fonts), by its path from the EPUB's root."""
        _b, source = epub_source(book_id)
        try:
            data, mime = await asyncio.to_thread(epub_resource, source, path)
        except (KeyError, IngestError):
            raise api_error(404, "Not a file of this book's EPUB.", param="path")
        return Response(data, media_type=mime, headers={"Cache-Control": "max-age=3600"})

    # ---- the render queue ---------------------------------------------------------------

    @router.get("/queue")
    async def queue_view():
        return await asyncio.to_thread(services.queue_view)

    @router.post("/queue/order")
    async def queue_order(body: QueueOrderBody):
        try:
            manager().reorder(body.job_ids)
        except ValueError as exc:
            raise api_error(400, str(exc), param="job_ids")
        return await asyncio.to_thread(services.queue_view)

    @router.post("/queue/hold")
    async def queue_hold():
        manager().hold()
        return await asyncio.to_thread(services.queue_view)

    @router.post("/queue/release")
    async def queue_release():
        manager().release()
        return await asyncio.to_thread(services.queue_view)

    @router.get("/jobs")
    async def jobs():
        return await asyncio.to_thread(lambda: {"jobs": [manager().summary(j) for j in manager().jobs()]})

    @router.get("/jobs/{job_id}")
    async def job(job_id: str):
        return manager().summary(get_job(job_id))

    @router.post("/jobs/{job_id}/{action}")
    async def job_action(job_id: str, action: str):
        get_job(job_id)
        if action not in ("pause", "resume", "cancel"):
            raise api_error(400, "Action must be pause, resume or cancel.", param="action")
        return manager().summary(getattr(manager(), action)(job_id))

    @router.post("/calibrate")
    async def calibrate():
        return manager().summary(services.start_calibration())

    # ---- palette, settings, policy ----------------------------------------------------

    @router.get("/palette")
    async def palette():
        return services.palette().to_json()

    # ---- Browse on Studio (read only, confined to the audiobooks folder) ---------------

    def browse_root(request: Request) -> tuple[Path, tuple[Path, ...], tuple[Path, ...]]:
        """The root and the Studio's private places (cheap, no disk work: the thread helpers resolve them)."""
        if is_remote(request.headers) and settings.studio.get("remote_browse") is not True:
            log_refusal(True, 403, "browse_off")
            raise api_error(403, "The Studio doesn't let other Macs browse its audiobooks. Turn on “Let other Macs browse "
                                 "this folder” in Settings › Library on the Studio.",
                            type_="permission_error", code="browse_off")
        always = (settings.token_file, settings.remote_token_file, Path(settings.studio["data_dir"]).expanduser())
        key_folders = (settings.token_file.parent, settings.remote_token_file.parent)   # unless the root is inside
        return Path(settings.studio["output_dir"]).expanduser(), always, key_folders

    @router.get("/files")
    async def browse_files(request: Request, path: str = ""):
        root, always, key_folders = browse_root(request)
        try:
            return await asyncio.to_thread(list_folder, root, path, always, key_folders)
        except BrowseError as e:
            raise api_error(e.status, e.message, param="path")

    @router.get("/files/content")
    async def browse_content(request: Request, path: str = ""):
        root, always, key_folders = browse_root(request)
        try:
            target, st = await asyncio.to_thread(locate_file, root, path, always, key_folders)
        except BrowseError as e:
            raise api_error(e.status, e.message, param="path")
        return FileResponse(target, filename=PurePath(path).name, stat_result=st)

    @router.get("/settings")
    async def get_settings():
        return studio_settings()

    @router.patch("/settings")
    async def patch_settings(body: SettingsBody, request: Request):
        changes = {k: v for k, v in body.model_dump().items() if v is not None}
        for key in LOCAL_ONLY_SETTINGS:   # the app sends its whole form back: an unchanged folder is no change
            if key in changes and changes[key] == settings.studio.get(key):
                del changes[key]
        if any(key in changes for key in LOCAL_ONLY_SETTINGS):
            local_only(request)
        if "output_dir" in changes:
            target = Path(changes["output_dir"]).expanduser().resolve()
            if not target.is_relative_to(Path.home().resolve()):
                raise api_error(400, "The audiobooks folder must be inside your home folder.", param="output_dir")
        if "apple_books_dir" in changes:
            target = Path(changes["apple_books_dir"]).expanduser().resolve()
            if not target.is_relative_to(Path.home().resolve()):
                raise api_error(400, "The Apple Books folder must be inside your home folder.", param="apple_books_dir")
        for key, known in (("default_voice", settings.voices), ("default_voice_chinese", {"", *settings.voices})):
            if key in changes and changes[key] not in known and changes[key] != settings.studio.get(key):   # one that is gone may stay
                raise api_error(400, f"Unknown voice '{changes[key]}'.", param=key)
        woke = any(k in changes and changes[k] != settings.studio.get(k) for k in DISCOVERY_KEYS)
        settings.studio.update(changes)
        if "batch_holdoff_s" in changes:
            runtime.batch_holdoff_s = float(changes["batch_holdoff_s"])
        if "llm_model" in changes:
            llm.model_key = changes["llm_model"]
        saved = store.read_json("settings.json", default={}) or {}
        saved.update(changes)
        store.write_json("settings.json", saved)
        if services.discovery is not None and woke:
            services.discovery.wake()   # a new folder or a switch turned on: look now
        return studio_settings()

    @router.post("/policy")
    async def policy(body: PolicyBody):
        from ..cli import persist_policy

        keys = list(settings.models)
        await asyncio.to_thread(persist_policy, keys, settings.config_dir / "local.toml",
                                idle_unload_s=int(body.idle_unload_s), pinned=False, preload=False)
        result = [runtime.set_policy(k, body.idle_unload_s, False) for k in keys]
        runtime.idle_sweep()
        return {"policy": result}

    # reading status, tags and the Apple Books listing (library_api.py), under the same guards
    router.include_router(build_library_router(services, api_error, book_json))
    router.include_router(build_voices_router(services, api_error, local_only))
    return router
