"""OpenAI-compatible TTS gateway for Zotero OpenReader.

One virtual model (`lectern`, also accepted under its old id, see legacy.py); the `voice` routes
to an engine. Endpoints:
  POST /v1/audio/speech   GET /v1/models   GET /v1/audio/voices   GET /health
  GET /admin/status   POST /admin/warmup   POST /admin/unload   POST /admin/cache/clear
"""

from __future__ import annotations

import asyncio
import hashlib
import hmac
import logging
import os
import re
import secrets
import shutil
import time
from contextlib import asynccontextmanager
from importlib.metadata import version as pkg_version
from typing import Literal

from fastapi import Depends, FastAPI, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse, Response
from pydantic import BaseModel, ConfigDict, Field

from . import audio as audiolib
from . import legacy
from .cache import AudioCache, cache_key
from .config import Settings, VoiceSpec, expand_path, load_settings
from .logs import safe_error
from .normalize import NORMALIZER_VERSION, normalize
from .remote import KeyFile, is_remote, log_refusal
from .runtime import JobCancelled, MemoryBudgetExceeded, ModelUnavailable, QueueFull, Runtime
from .voicemaking import TAKE_PAD_MS

log = logging.getLogger("lectern.app")
CACHE_SCHEMA = 1
NOT_ALLOWED = "This tailnet identity is not allowed to use this server."
BAD_KEY = "Missing or invalid API key. Put the server's token in OpenReader's API key field."


class APIError(Exception):
    def __init__(self, status: int, message: str, *, type_: str = "invalid_request_error", param: str | None = None,
                 code: str | None = None, headers: dict | None = None, extra: dict | None = None):
        self.status, self.message, self.type, self.param, self.code, self.headers = status, message, type_, param, code, headers
        self.extra = extra or {}   # more fields of the error object


def _error_body(message: str, type_: str, param: str | None = None, code: str | None = None) -> dict:
    # OpenAI's error shape; OpenReader quotes error.message (or error.param) to the user.
    return {"error": {"message": message, "type": type_, "param": param, "code": code}}


class SpeechRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    model: str | None = None
    input: str
    voice: str | None = None
    response_format: Literal["mp3", "opus", "aac", "flac", "wav", "pcm"] = "mp3"
    speed: float | None = Field(default=None, ge=audiolib.SPEED_MIN, le=audiolib.SPEED_MAX)
    instructions: str | None = None
    stream_format: Literal["audio", "sse"] | None = None
    stream: bool | None = None


class DesignRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    text: str = Field(min_length=20, max_length=600)
    seed: int = Field(ge=0, le=2**31 - 1)
    model: str = "drama3-bf16"
    instruct: str | None = Field(default=None, max_length=500)   # Qwen VoiceDesign: the voice, described
    language: Literal["english", "chinese"] = "english"          # what `text` is in; Drama 3 hears it in the text


class RevoiceRequest(BaseModel):
    """Drama 3 reads `text` in the voice of a candidate take in the candidates folder (`lectern voices`)."""
    model_config = ConfigDict(extra="forbid")
    model: str = "drama3-bf16"
    candidate: str = Field(min_length=5, max_length=80)
    ref_text: str = Field(min_length=20, max_length=600)
    text: str = Field(min_length=20, max_length=600)
    seed: int = Field(ge=0, le=2**31 - 1)


DESIGN_TIMEOUT_S = 1800   # batch work waits out the hold-off after OpenReader requests
CANDIDATE_NAME = re.compile(r"^[a-z0-9-]+\.wav$")


class PolicyRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    model: str | None = None              # None: every model
    idle_unload_s: float | None = Field(default=None, ge=0)  # 0 = never unload on idle
    pinned: bool | None = None


class AdminRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    voice: str | None = None
    model: str | None = None


def create_app(settings: Settings | None = None, runtime: Runtime | None = None, *,
               studio_overrides: dict | None = None) -> FastAPI:
    settings = settings or load_settings()
    runtime = runtime or Runtime(settings)
    cache = AudioCache(settings.cache_dir, int(float(settings.cache["max_size_gb"]) * 1e9), bool(settings.cache["enabled"]))
    studio = _build_studio(settings, runtime, studio_overrides or {}, cache)
    inflight: dict[str, asyncio.Future] = {}
    voice_fingerprints: dict[str, str] = {}
    started = time.time()
    model_installed, offered_voices = studio.voice_library.installed, studio.voice_library.offered

    def forget_fingerprints(voice_id: str) -> None:
        for key in list(voice_fingerprints):
            if key.startswith(f"{voice_id}\x00"):
                voice_fingerprints.pop(key, None)

    studio.voice_library.forgetters.append(forget_fingerprints)

    def load_token() -> str | None:
        if not settings.auth.get("require_token", True):
            return None
        path = settings.token_file
        if not path.exists():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(secrets.token_urlsafe(32) + "\n")
            path.chmod(0o600)
            log.warning("generated a new API token at %s", path)
        return path.read_text().strip()

    token = load_token()
    remote_key = KeyFile(settings.remote_token_file)

    async def idle_loop():
        while True:
            await asyncio.sleep(float(settings.runtime["idle_check_interval_s"]))
            try:
                runtime.idle_sweep()  # also retries preloads that failed (e.g. memory tight right after login)
            except Exception as exc:
                log.error("idle sweep failed: %s", safe_error(exc))

    async def watchdog():
        """Exit non-zero if the GPU worker died or a job hangs, so launchd restarts the
        service (KeepAlive restarts on failure) instead of leaving a live but dead API."""
        max_job = float(settings.runtime.get("max_job_s", 900))
        while True:
            await asyncio.sleep(10)
            hung = runtime.busy_since is not None and time.monotonic() - runtime.busy_since > max_job
            if not runtime.alive or hung:
                log.critical("watchdog: %s; exiting so launchd restarts the service",
                             "GPU worker died" if not runtime.alive else f"job {runtime.busy} running > {max_job:.0f}s")
                logging.shutdown()
                os._exit(3)

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        runtime.start()
        studio.manager.start()
        studio.discovery.start()   # its own thread: the first scan never holds up the start
        for key, spec in settings.models.items():
            if spec.preload and model_installed(key):
                runtime.load(key)
        task = asyncio.create_task(idle_loop())
        dog = asyncio.create_task(watchdog())
        log.info("Lectern ready on %s:%s; voices: %s", settings.server["host"], settings.server["port"],
                 ", ".join(v.id for v in offered_voices()))
        try:
            yield
        finally:
            task.cancel()
            dog.cancel()
            await asyncio.to_thread(studio.discovery.stop, 5)
            await asyncio.to_thread(studio.manager.stop, 10)
            await asyncio.to_thread(runtime.stop, 30)
            log.info("Lectern stopped")

    app = FastAPI(title="Lectern", version="0.2.0", lifespan=lifespan, openapi_url=None, docs_url=None, redoc_url=None)
    app.state.settings, app.state.runtime, app.state.cache, app.state.studio = settings, runtime, cache, studio

    @app.exception_handler(APIError)
    async def api_error(_: Request, exc: APIError):
        body = _error_body(exc.message, exc.type, exc.param, exc.code)
        body["error"].update(exc.extra)
        return JSONResponse(body, status_code=exc.status, headers=exc.headers)

    @app.exception_handler(RequestValidationError)
    async def validation_error(_: Request, exc: RequestValidationError):
        first = exc.errors()[0] if exc.errors() else {}
        loc = [str(x) for x in first.get("loc", []) if x != "body"]
        param = ".".join(loc) or None
        kind = first.get("type", "")
        if kind == "extra_forbidden":
            message = f"Unsupported parameter: '{param}'. Supported: model, input, voice, response_format, speed, instructions."
        else:
            message = f"Invalid value for '{param}': {first.get('msg', 'invalid request')}"
        return JSONResponse(_error_body(message, "invalid_request_error", param), status_code=400)

    # ---- auth ------------------------------------------------------------------

    # Local callers use the API token. Remote callers (remote.is_remote) may use the API token or the remote key on
    # /v1 and /admin; on /studio only the remote key, from an allowed Tailscale login through Serve. Every refusal is
    # logged as remote=<bool>, status and code: never the login or the key.

    def refuse(status: int, message: str, *, remote: bool, code: str | None = None) -> APIError:
        log_refusal(remote, status, code)
        if status == 401:
            return APIError(401, message, type_="authentication_error", code=code,
                            headers={"WWW-Authenticate": "Bearer"})
        return APIError(status, message, type_="permission_error", code=code)

    def allowed_logins() -> list[str]:
        return [s.lower() for s in settings.auth.get("allowed_tailscale_logins", [])]

    def bearer(request: Request) -> str:
        header = request.headers.get("authorization", "")
        return header[7:].strip() if header.lower().startswith("bearer ") else ""

    def is_api_token(supplied: str) -> bool:
        return bool(supplied) and token is not None and hmac.compare_digest(supplied.encode(), token.encode())

    async def authorize(request: Request) -> None:
        """/v1/* and /admin/*."""
        remote = is_remote(request.headers)
        allowed, login = allowed_logins(), request.headers.get("tailscale-user-login")
        if allowed and login is not None and login.lower() not in allowed:
            raise refuse(403, NOT_ALLOWED, remote=remote)
        if token is None:
            return
        supplied = bearer(request)
        if not (is_api_token(supplied) or (remote and remote_key.matches(supplied))):
            raise refuse(401, BAD_KEY, remote=remote)

    async def authorize_studio(request: Request) -> None:
        """/studio/*: a local caller as `authorize`; a remote one passes every check below, in this order
        (spec docs/superpowers/specs/2026-12-09-remote-client-design.md, section 1)."""
        if not is_remote(request.headers):
            return await authorize(request)
        allowed, login = allowed_logins(), request.headers.get("tailscale-user-login")
        if not allowed:
            raise refuse(403, "Remote access to the Studio is off: add your Tailscale login to [auth] "
                              "allowed_tailscale_logins on the Studio.", remote=True, code="remote_not_configured")
        if login is None:
            raise refuse(403, "Remote access to the Studio works only through Tailscale Serve from your own "
                              "(untagged) device.", remote=True, code="remote_not_configured")
        if login.lower() not in allowed:
            raise refuse(403, NOT_ALLOWED, remote=True)
        if remote_key.value() is None:
            raise refuse(403, "The Studio has no remote key yet: run “lectern remote-key” on the Studio.",
                         remote=True, code="remote_not_configured")
        supplied = bearer(request)
        if remote_key.matches(supplied):
            return
        if is_api_token(supplied):
            raise refuse(403, "This is the Zotero key; the Studio needs the remote key from `lectern remote-key`.",
                         remote=True, code="remote_key_required")
        raise refuse(401, BAD_KEY, remote=True)

    # ---- public ----------------------------------------------------------------

    @app.get("/health")
    async def health():
        """Liveness (status) and readiness: `ready` once every preload model is resident."""
        ok = runtime.alive
        pending = [k for k in runtime.preload_pending if model_installed(k) and k not in runtime.engines]
        body = {"status": "ok" if ok else "degraded", "worker_alive": ok, "ready": ok and not pending,
                "loaded": list(runtime.engines)}
        if pending:
            body["loading" if (runtime.busy or "").startswith("load:") else "not_loaded"] = pending
        return JSONResponse(body, status_code=200 if ok else 503)

    @app.get("/openapi.json", dependencies=[Depends(authorize)], include_in_schema=False)
    async def api_description():   # a route of ours, as FastAPI's own asks for no key
        return app.openapi()

    # The model id, then the ids it had before the rename (OpenReader may still be configured with one).
    model_ids = list(dict.fromkeys([settings.server["virtual_model"], *legacy.MODEL_ALIASES]))

    @app.get("/v1/models", dependencies=[Depends(authorize)])
    async def list_models():
        return {"object": "list", "data": [
            {"id": mid, "object": "model", "created": int(started), "owned_by": "lectern"} for mid in model_ids
        ]}

    @app.get("/v1/audio/voices", dependencies=[Depends(authorize)])
    async def list_voices():
        await asyncio.to_thread(studio.voice_library.take_in)   # also those `lectern voices add` has added since
        names = studio.voice_library.names()
        return {"voices": [{"id": v.id, "name": names.get(v.id, v.label), "model": v.model} for v in offered_voices()]}

    # ---- speech ----------------------------------------------------------------

    def resolve(req: SpeechRequest) -> VoiceSpec:
        model = (req.model or "").strip()
        if model and model not in model_ids:
            also = ", ".join(f"'{m}'" for m in model_ids[1:])
            raise APIError(400, f"Unknown model '{model}'. This server offers one model: '{model_ids[0]}'"
                                + (f" (also accepted: {also})" if also else "") + "; "
                                f"choose the engine with the voice.", param="model", code="model_not_found")
        if req.stream or req.stream_format == "sse":
            raise APIError(400, "Streaming responses are not supported; the complete audio file is returned.", param="stream_format")
        vid = (req.voice or settings.server["default_voice"]).strip()
        voice = settings.voices.get(vid)
        names = ", ".join(v.id for v in offered_voices())
        if voice is None:
            raise APIError(400, f"Unknown voice '{vid}'. Available voices: [{names}]", param="voice", code="voice_not_found")
        if not model_installed(voice.model):
            raise APIError(400, f"Voice '{vid}' needs model '{voice.model}', which is not installed. Available voices: [{names}]",
                           param="voice", code="voice_not_available")
        if req.instructions:
            if settings.models[voice.model].variant != "customvoice":
                raise APIError(400, f"Voice '{vid}' does not take 'instructions' (only Qwen CustomVoice voices do; "
                                    f"Drama 3 takes inline cues such as [whispers] in the text).", param="instructions")
            voice = VoiceSpec(**{**voice.__dict__, "instruct": req.instructions})
        return voice

    def fingerprint(voice: VoiceSpec) -> str:
        key = f"{voice.id}\x00{voice.instruct}"
        if key not in voice_fingerprints:
            voice_fingerprints[key] = voice.fingerprint(settings.model_for(voice))
        return voice_fingerprints[key]

    def wants_normalization(request: Request) -> bool:
        header = request.headers.get("x-atts-normalize", "").strip().lower()
        if header in ("1", "on", "true", "yes"):
            return True
        if header in ("0", "off", "false", "no"):
            return False
        return bool(settings.normalization.get("enabled", False))

    async def produce(voice: VoiceSpec, spoken: str, key: str, fmt: str, speed: float, holder: dict) -> tuple[bytes, dict]:
        """Synthesize, post-process, encode and cache one clip. Runs as its own task,
        detached from any one request: a job that has started on the GPU is allowed
        to finish (and is cached) even if the client gave up, so a retry is instant."""
        queue_timeout = float(settings.server["request_timeout_s"])
        attempts = 2 if settings.runtime.get("retry_implausible", True) else 1
        for attempt in range(1, attempts + 1):
            try:
                job = runtime.synth(voice, spoken, deadline=time.monotonic() + queue_timeout)
            except QueueFull as exc:
                raise APIError(503, f"Server busy: {exc}. Retry shortly.", type_="server_error", code="queue_full",
                               headers={"Retry-After": "2"})
            holder["job"] = job
            try:
                raw, sr, gen_s = await asyncio.wrap_future(job.future)
            except ModelUnavailable as exc:
                raise APIError(503, str(exc), type_="server_error", code="model_unavailable")
            except MemoryBudgetExceeded as exc:
                raise APIError(503, str(exc), type_="server_error", code="insufficient_memory", headers={"Retry-After": "30"})
            except ValueError as exc:
                raise APIError(400, str(exc), param="input")
            problem = audiolib.plausibility(raw, sr, spoken)
            if problem is None:
                break
            log.warning("implausible audio from %s (attempt %d): %s", voice.id, attempt, problem)
        plausible = problem is None
        proc = raw
        if settings.audio.get("trim_silence", True):
            proc = audiolib.trim_silence(proc, sr, settings.audio["lead_pad_ms"], settings.audio["tail_pad_ms"])
        proc = audiolib.apply_gain(proc, voice.gain_db, float(settings.audio["peak_limit"]))
        data = await asyncio.to_thread(audiolib.encode, proc, sr, fmt, speed=speed, mp3_bitrate=settings.audio["mp3_bitrate"])
        if plausible and not holder.get("bypass"):
            await asyncio.to_thread(cache.put, key, data)
        return data, {"gen_s": gen_s, "audio_s": len(proc) / sr, "attempt": attempt if plausible else -attempt}

    def _retrieve(task: asyncio.Task) -> None:
        inflight.pop(task.key, None)  # type: ignore[attr-defined]
        if not task.cancelled():
            task.exception()  # never "exception was never retrieved" when every client left

    @app.post("/v1/audio/speech", dependencies=[Depends(authorize)])
    async def speech(req: SpeechRequest, request: Request):
        t0 = time.perf_counter()
        voice = resolve(req)
        text = req.input
        if not text.strip():
            raise APIError(400, "'input' is empty.", param="input")
        limit = int(settings.server["max_input_chars"])
        if len(text) > limit:
            raise APIError(400, f"'input' is {len(text)} characters; the limit is {limit}.", param="input")
        normalized = wants_normalization(request)
        spoken = normalize(text, settings.normalization, expand_path(settings.normalization["pronunciation_file"])) if normalized else text
        speed = float(req.speed) if req.speed is not None else 1.0
        fmt = req.response_format
        key = cache_key(CACHE_SCHEMA, fingerprint(voice), spoken, NORMALIZER_VERSION if normalized else 0, speed, fmt,
                        settings.audio["mp3_bitrate"], settings.audio["trim_silence"], settings.audio["peak_limit"])
        digest = hashlib.sha256(text.encode()).hexdigest()[:10]
        headers = {"X-ATTS-Voice": voice.id, "Cache-Control": "no-store"}

        bypass = request.headers.get("x-atts-no-cache", "").strip().lower() in ("1", "true", "on", "yes")
        if bypass:  # benchmarking: measure synthesis, and do not store the result
            key = cache_key(key, "bypass", time.time_ns())
        data = None if bypass else await asyncio.to_thread(cache.get, key)
        if data is not None:
            log.info("speech voice=%s chars=%d text=%s cache=hit %.0fms", voice.id, len(text), digest, (time.perf_counter() - t0) * 1e3)
            return Response(data, media_type=audiolib.FORMATS[fmt], headers={**headers, "X-ATTS-Cache": "hit"})

        task = inflight.get(key)  # the same clip already on its way (e.g. both Macs reading one paper)
        if task is None:
            holder: dict = {"bypass": bypass}
            task = asyncio.create_task(produce(voice, spoken, key, fmt, speed, holder))
            task.key, task.holder, task.waiters = key, holder, 0  # type: ignore[attr-defined]
            inflight[key] = task
            task.add_done_callback(_retrieve)
        task.waiters += 1  # type: ignore[attr-defined]
        hard_deadline = time.monotonic() + float(settings.server.get("max_request_s", 600))
        try:
            while not task.done():
                if await request.is_disconnected():
                    job = task.holder.get("job")  # type: ignore[attr-defined]
                    if task.waiters == 1 and job is not None and not job.future.running() and not job.future.done():
                        job.cancel.set()  # still queued and nobody else wants it: drop it (a skip in OpenReader)
                    return Response(status_code=499)
                if time.monotonic() > hard_deadline:
                    raise APIError(504, "No audio in time; the GPU is busy or a model is loading.", type_="server_error", code="timeout")
                await asyncio.wait({task}, timeout=0.2)
        finally:
            task.waiters -= 1  # type: ignore[attr-defined]
        try:
            data, meta = task.result()
        except JobCancelled as exc:
            raise APIError(503, f"Request dropped: {exc}.", type_="server_error", code="cancelled", headers={"Retry-After": "1"})
        total = time.perf_counter() - t0
        log.info("speech voice=%s chars=%d text=%s norm=%s gen=%.2fs audio=%.2fs rtf=%.3f total=%.2fs attempt=%s",
                 voice.id, len(text), digest, normalized, meta["gen_s"], meta["audio_s"],
                 meta["gen_s"] / max(meta["audio_s"], 1e-6), total, meta["attempt"])
        if settings.server.get("log_text"):
            log.info("text[%s]=%r spoken=%r", digest, text, spoken)
        headers.update({"X-ATTS-Cache": "miss", "X-ATTS-Generation-Seconds": f"{meta['gen_s']:.3f}",
                        "X-ATTS-Audio-Seconds": f"{meta['audio_s']:.3f}"})
        return Response(data, media_type=audiolib.FORMATS[fmt], headers=headers)

    # ---- admin -----------------------------------------------------------------

    @app.get("/admin/status", dependencies=[Depends(authorize)])
    async def status():
        st = await asyncio.to_thread(runtime.status)
        st.update({
            "uptime_s": round(time.time() - started),
            "versions": {p: pkg_version(p) for p in ("mlx", "mlx-audio", "fastapi")},
            "voices": {v.id: {"model": v.model, "installed": model_installed(v.model)} for v in settings.voices.values()},
            "models": {k: {"identity": m.identity, "installed": model_installed(k), "est_memory_gb": m.est_memory_gb,
                           "pinned": m.pinned, "idle_unload_s": m.idle_unload_s} for k, m in settings.models.items()},
            "cache": await asyncio.to_thread(cache.stats),
            "normalization_default": bool(settings.normalization.get("enabled")),
        })
        return st

    async def await_job(job, timeout: float = 300):
        try:
            return await asyncio.wait_for(asyncio.wrap_future(job.future), timeout)
        except (ModelUnavailable, MemoryBudgetExceeded) as exc:
            raise APIError(503, str(exc), type_="server_error")

    @app.post("/admin/warmup", dependencies=[Depends(authorize)])
    async def warmup(body: AdminRequest):
        vid = body.voice or settings.server["default_voice"]
        if vid not in settings.voices:
            raise APIError(400, f"Unknown voice '{vid}'", param="voice")
        try:
            return await await_job(runtime.warmup(settings.voices[vid]))
        except QueueFull as exc:
            raise APIError(503, str(exc), type_="server_error")

    @app.post("/admin/load", dependencies=[Depends(authorize)])
    async def load(body: AdminRequest):
        if not body.model or body.model not in settings.models:
            raise APIError(400, f"Unknown model '{body.model}'. Models: {', '.join(settings.models)}", param="model")
        try:
            return {"loaded": await await_job(runtime.load(body.model))}
        except QueueFull as exc:
            raise APIError(503, str(exc), type_="server_error")

    @app.post("/admin/policy", dependencies=[Depends(authorize)])
    async def policy(body: PolicyRequest):
        """Change idle-unload / pinning at run time. Not persisted here: `lectern idle` and
        the menu bar also write config/local.toml so the choice survives restarts."""
        keys = list(settings.models) if body.model is None else [body.model]
        if body.model is not None and body.model not in settings.models:
            raise APIError(400, f"Unknown model '{body.model}'. Models: {', '.join(settings.models)}", param="model")
        result = [runtime.set_policy(k, body.idle_unload_s, body.pinned) for k in keys]
        runtime.idle_sweep()  # apply a shorter timeout right away
        return {"policy": result}

    @app.post("/admin/unload", dependencies=[Depends(authorize)])
    async def unload(body: AdminRequest):
        if body.model and body.model not in settings.models:
            raise APIError(400, f"Unknown model '{body.model}'", param="model")
        try:
            return {"unloaded": await await_job(runtime.unload(body.model, "unloaded by hand"))}
        except QueueFull as exc:
            raise APIError(503, str(exc), type_="server_error")

    @app.get("/admin/whoami", dependencies=[Depends(authorize)])
    async def whoami(request: Request):
        """How a request reached the server: through Tailscale Serve (identity headers) or directly."""
        return {"tailscale_user_login": request.headers.get("tailscale-user-login"),
                "via_tailscale_serve": "tailscale-user-login" in request.headers,
                "forwarded_for": request.headers.get("x-forwarded-for"), "client": request.client.host if request.client else None}

    @app.post("/admin/reset-peak", dependencies=[Depends(authorize)])
    async def reset_peak():
        import mlx.core as mx

        mx.reset_peak_memory()
        return {"ok": True}

    async def local_only(request: Request) -> None:
        """Making voices reads and writes files on this Mac (`lectern voices`): never for another Mac. Checked
        first, before anything looks at the disk."""
        if is_remote(request.headers):
            log_refusal(True, 403, "local_only")
            raise APIError(403, "Only the Studio itself can do this.", type_="permission_error", code="local_only")

    def design_model(key: str, *, instruct: bool) -> None:
        spec = settings.models.get(key)
        if spec is None or not (spec.engine == "drama3" or (spec.engine == "qwen" and spec.variant == "voicedesign")):
            raise APIError(400, f"'{key}' can't design voices: use a Drama 3 or a Qwen VoiceDesign model", param="model")
        if spec.engine == "drama3" and instruct:
            raise APIError(400, "Drama 3 takes no description of the voice: it picks one per seed", param="instruct")
        if spec.engine == "qwen" and not instruct:
            raise APIError(400, "a Qwen VoiceDesign take needs a description of the voice", param="instruct")

    async def wav_response(job) -> Response:
        try:
            audio, sr = await await_job(job, timeout=DESIGN_TIMEOUT_S)
        except QueueFull as exc:
            raise APIError(503, str(exc), type_="server_error")
        except TimeoutError:   # still waiting behind OpenReader: say so, so `lectern voices` can ask again
            raise APIError(504, "The take is still waiting for the service; try again.", type_="server_error",
                           code="timeout")
        audio = audiolib.trim_silence(audio, sr, *TAKE_PAD_MS)
        data = await asyncio.to_thread(audiolib.encode, audio, sr, "wav")
        return Response(data, media_type="audio/wav", headers={"X-ATTS-Audio-Seconds": f"{len(audio) / sr:.3f}", "X-ATTS-Sample-Rate": str(sr)})

    @app.post("/admin/design-voice", dependencies=[Depends(authorize), Depends(local_only)])
    async def design_voice(body: DesignRequest):
        """A take in a voice the model picks (Drama 3, by seed, 44.1 kHz) or is told (Qwen VoiceDesign, `instruct`,
        24 kHz), as a WAV, for making new reference voices. Not cached; not usable for reading. Batch work."""
        design_model(body.model, instruct=bool(body.instruct))
        return await wav_response(runtime.design_voice(body.model, body.text, body.seed, body.instruct, body.language))

    @app.post("/admin/revoice", dependencies=[Depends(authorize), Depends(local_only)])
    async def revoice(body: RevoiceRequest):
        """`text` read by Drama 3 in the voice of a candidate take, as a 44.1 kHz WAV: a designed voice's full-band
        reference. The candidate is a file name in the candidates folder, never a path."""
        spec = settings.models.get(body.model)
        if spec is None or spec.engine != "drama3":
            raise APIError(400, f"'{body.model}' is not a Drama 3 model", param="model")
        if not CANDIDATE_NAME.match(body.candidate):
            raise APIError(400, "candidate must be a file name like q0001-src.wav", param="candidate")
        folder = expand_path(str(settings.studio.get("voice_candidates_dir") or "voices/candidates"))
        path = folder / body.candidate
        if not path.is_file():
            raise APIError(404, "no such candidate", param="candidate", code="not_found")
        return await wav_response(runtime.revoice(body.model, path, body.ref_text, body.text, body.seed))

    @app.post("/admin/cache/clear", dependencies=[Depends(authorize)])
    async def cache_clear():
        return {"removed": await asyncio.to_thread(cache.clear)}

    from .studio.api import build_router

    app.include_router(build_router(studio, authorize_studio, APIError, started))
    return app


def _build_studio(settings: Settings, runtime: Runtime, overrides: dict, cache: AudioCache | None = None):
    """The Audiobook Studio services (docs/AUDIOBOOKS.md); tests inject fakes via overrides. `cache`:
    the OpenReader audio cache, which also keeps the Read page's live pieces."""
    from .config import PROJECT_ROOT
    from .gpu import GPUSampler
    from .studio.align import Aligner
    from .studio.checks import Checker
    from .studio.discover import Discovery
    from .studio.jobs import JobManager
    from .studio.library import Library
    from .studio.live import LiveReader
    from .studio.llm import LMStudio
    from .studio.pipelines import (AlignPipeline, CalibratePipeline, RenderPipeline, RepackagePipeline, StudioServices,
                                   TakePipeline)
    from .studio.store import Store
    from .studio.voice_job import VoicePipeline
    from .studio.voices import VoiceLibrary

    store = Store(expand_path(settings.studio["data_dir"]))
    shutil.rmtree(store.path("uploads"), ignore_errors=True)   # uploads left by a service that stopped mid-import
    settings.studio.update(store.read_json("settings.json", default={}) or {})  # choices made in the app
    runtime.batch_holdoff_s = float(settings.studio.get("batch_holdoff_s", 60))
    llm = overrides.get("llm") or LMStudio.from_settings(settings.studio)
    checker = overrides.get("checker") or Checker(settings.studio["asr_repo"], settings.studio["asr_revision"])
    aligner = overrides["aligner"] if "aligner" in overrides else (
        Aligner(settings.studio["aligner_repo"], settings.studio["aligner_revision"])
        if settings.studio.get("align_words", True) else None)
    services = StudioServices(store=store, runtime=runtime, settings=settings, llm=llm, checker=checker,
                              aligner=aligner,
                              results_dir=overrides.get("results_dir", PROJECT_ROOT / "results"),
                              palette_path=overrides.get("palette_path", PROJECT_ROOT / "config" / "cues.toml"))
    services.manager = JobManager(store, runtime, settings, llm,
                                  {"take": TakePipeline(services), "render": RenderPipeline(services),
                                   "repackage": RepackagePipeline(services),
                                   "calibrate": CalibratePipeline(services), "align": AlignPipeline(services),
                                   "voices": VoicePipeline(services)},
                                  keep_awake=overrides.get("keep_awake", True))
    services.live = LiveReader(services, cache)
    services.gpu = overrides.get("gpu") or GPUSampler()
    services.library = Library(store)
    services.discovery = Discovery(store, settings, services.library)
    services.voice_library = VoiceLibrary(services)
    return services
