"""`lectern voices`: make, check, measure and keep new 44.1 kHz Drama 3 reference voices, in English or Mandarin
(spec docs/superpowers/specs/2026-12-15-voice-design-design.md). How a voice is made and kept is in `voicemaking.py`.

`lectern voices design` makes takes through the running service into the candidates folder (`[studio]
voice_candidates_dir`, git-ignored, 0700/0600); `lectern voices page` writes a listening page; `lectern voices add`
keeps a voice in `config/voices.local.toml`. Logs carry ids, seeds and counts only."""

from __future__ import annotations

import argparse
import html
import json
import os
import sys
import time
import tomllib
import urllib.error
import urllib.request
from pathlib import Path
from typing import Callable, Iterable

from .config import PROJECT_ROOT, Settings, expand_path, load_settings
from .voicemaking import (FIRST_SEED, GROUPS, NO_WHISPER, PASSAGE_FILES, CandidateStore, Service, ServiceError, Transcribe,
                          add_voice, candidate_id, candidate_line, decode_wav, design_drama, design_qwen, measured, pace,
                          passage, write_private)

HTTP_TIMEOUT_S = 1900          # the service waits up to 1800 s for batch work (it waits out OpenReader's hold-off)
BUSY = ("running", "waiting")


class HttpService:
    """The local Lectern service, with the API token (design endpoints are local-only)."""

    def __init__(self, settings: Settings):
        self.base = f"http://{settings.server['host']}:{settings.server['port']}"
        self.token = settings.token_file.read_text().strip() if settings.token_file.exists() else None

    def _send(self, method: str, path: str, body: dict | None) -> tuple[bytes, str]:
        req = urllib.request.Request(self.base + path, method=method,
                                     data=json.dumps(body).encode() if body is not None else None)
        req.add_header("Content-Type", "application/json")
        if self.token:
            req.add_header("Authorization", f"Bearer {self.token}")
        try:
            with urllib.request.urlopen(req, timeout=HTTP_TIMEOUT_S) as r:
                return r.read(), r.headers.get("content-type", "")
        except urllib.error.HTTPError as e:
            raw = e.read()
            try:
                message = json.loads(raw)["error"]["message"]
            except Exception:
                message = raw[:200].decode(errors="replace")
            raise ServiceError(e.code, message, timed_out=e.code == 504) from None   # 504: the service waited too
        except TimeoutError:
            raise ServiceError(0, "timed out", timed_out=True) from None
        except (urllib.error.URLError, ConnectionError) as e:
            raise ServiceError(0, str(getattr(e, "reason", e))) from None

    def post_wav(self, path: str, body: dict) -> bytes:
        return self._send("POST", path, body)[0]

    def get_json(self, path: str) -> dict:
        return json.loads(self._send("GET", path, None)[0])


def make_transcriber(settings: Settings) -> Transcribe:
    """The Studio's Whisper (pinned `asr_repo` @ `asr_revision`), loaded offline in this process. ValueError when it isn't
    installed."""
    os.environ.setdefault("HF_HUB_OFFLINE", "1")
    from .studio.checks import Checker

    checker = Checker(settings.studio["asr_repo"], settings.studio["asr_revision"])
    if not checker.installed():
        raise ValueError(NO_WHISPER)
    return checker.transcribe


def import_old(store: CandidateStore, transcribe: Transcribe, folder: Path, text: str,
               out: Callable[[str], None] = lambda s: None, in_use: Iterable[str] = ()) -> list[str]:
    """The first round's takes (`voices/drama3-candidates/seedNNNN.wav`), measured and recorded as `dNNNN`; the ones
    that round rejected (`rejected-*`) are left out, and so are those already kept as voices (`drama3-NNNN` in
    `in_use`)."""
    store.ensure()
    in_use = set(in_use)
    made = []
    for f in sorted(Path(folder).glob("seed*.wav")):
        if not f.stem[4:].isdigit() or f"drama3-{int(f.stem[4:])}" in in_use:
            continue
        cid = candidate_id("drama", int(f.stem[4:]))
        if cid in store.records:
            continue
        data = f.read_bytes()
        write_private(store.wav(cid), data)
        audio, sr = decode_wav(data)
        m = measured(audio, sr, text, transcribe)
        rec = {"id": cid, "method": "drama", "language": "english", "seed": int(f.stem[4:]),
               "file": store.wav(cid).name, "sample_rate": sr, **m,
               "status": "candidate" if m["usable"] else "rejected", "imported": True, "made_at": round(time.time())}
        store.put(rec)
        out(candidate_line(rec))
        made.append(cid)
    return made


# What holding the queue stops (studio.jobs.QUEUE_KINDS); takes, and voices made in the app, still run.
QUEUE_KINDS = ("render", "calibrate")


def studio_busy(service: Service) -> bool:
    """A Studio job is running or would run: making voices then would wait behind it, meet a render's LLM phase
    (invariant 2), or make the same Drama 3 seeds as a job that makes voices. One paused by hand doesn't count: the
    numbers of its described voices are reserved (`CandidateStore.reserve_qwen`). A held queue's renders don't either:
    only those that had begun say "held", so the queue's own `held` flag decides for the rest."""
    held = bool(service.get_json("/studio/queue").get("held"))
    for job in service.get_json("/studio/jobs").get("jobs", []):
        status = job.get("status")
        if status in BUSY:
            return True
        if status == "queued" and job.get("pause_reason") != "held" and not (held and job.get("kind") in QUEUE_KINDS):
            return True
    return False


# ---- listening and keeping ---------------------------------------------------------------

BAND_TITLES = (("lower", "Lower pitch (often heard as male)"),
               ("middle", "Middle pitch (often heard as androgynous)"),
               ("higher", "Higher pitch (often heard as female)"),
               ("unknown", "Pitch not measured"))


def render_page(store: CandidateStore) -> str:
    """A plain local page: the usable candidates by measured pitch band, each with a player and its measures."""
    usable = [r for r in store.records.values() if r.get("status") == "candidate"]
    parts = ["<!DOCTYPE html>", '<html lang="en"><head><meta charset="utf-8"><title>Lectern voice candidates</title>',
             "<style>body{font:15px/1.45 -apple-system,system-ui,sans-serif;max-width:60rem;margin:2rem auto;"
             "padding:0 1rem}h2{margin-top:2rem}.c{display:grid;grid-template-columns:6rem 18rem 1fr;gap:.75rem;"
             "align-items:center;padding:.4rem 0;border-bottom:1px solid #ddd}.m{color:#555;font-size:13px}"
             "code{font-size:13px}</style></head><body>",
             "<h1>Voice candidates</h1>",
             f"<p>{len(usable)} usable takes of the reference passage, grouped by measured pitch. The groups are only a "
             "guide: listen, then keep a voice with <code>lectern voices add ID --group male|female|non-binary</code>. "
             "It can read at once.</p>"]
    for band, title in BAND_TITLES:
        rows = sorted((r for r in usable if r.get("band", "unknown") == band), key=lambda r: r.get("f0_hz") or 0)
        if not rows:
            continue
        parts.append(f"<h2>{title} · {len(rows)}</h2>")
        for r in rows:
            f0 = f"{r['f0_hz']:.0f} Hz" if r.get("f0_hz") else "? Hz"
            how = "Drama 3 seed" if r["method"] == "drama" else "Qwen description, re-voiced" if r.get("revoice_seed") is not None else "Qwen description"
            language = "Mandarin · " if r.get("language") == "chinese" else ""
            speed, unit = pace(r)
            desc = f"<br>{html.escape(r['description'])}" if r.get("description") else ""
            parts.append(
                f'<div class="c"><code>{html.escape(r["id"])}</code>'
                f'<audio controls preload="none" src="{html.escape(r["file"])}"></audio>'
                f'<div class="m">{language}{f0} · {"?" if speed is None else speed} {unit} · {r.get("rms_dbfs", "?")} dBFS · '
                f'12–16 kHz {r.get("hf_12_16_db", "?")} dB · {how}{desc}</div></div>')
    parts.append("</body></html>")
    return "\n".join(parts)


# ---- the command -------------------------------------------------------------------------

def add_parsers(sp) -> None:
    d = sp.add_parser("design", help="make candidate voices: --method drama (seeds) or qwen (descriptions)")
    d.add_argument("--method", choices=("drama", "qwen"), required=True)
    d.add_argument("--language", choices=tuple(PASSAGE_FILES), default="english",
                   help="what the voice reads: chinese is the Mandarin passage")
    d.add_argument("--count", type=int, default=12, help="drama: how many seeds")
    d.add_argument("--first-seed", type=int, default=FIRST_SEED, help="drama: the first seed")
    d.add_argument("--describe", help="qwen: one voice, described in English")
    d.add_argument("--descriptions", type=Path, help='qwen: a TOML file with descriptions = ["…", "…"]')
    d.add_argument("--seeds", type=int, default=1, help="qwen: takes per description")
    d.add_argument("--no-revoice", action="store_true", help="qwen: keep the 24 kHz take instead of Drama 3's")
    d.add_argument("--json", action="store_true")
    i = sp.add_parser("import", help="bring in the first round's takes (voices/drama3-candidates)")
    i.add_argument("folder", type=Path, nargs="?", default=PROJECT_ROOT / "voices" / "drama3-candidates")
    i.add_argument("--json", action="store_true")
    ls = sp.add_parser("list", help="the candidates and their measures")
    ls.add_argument("--json", action="store_true")
    sp.add_parser("page", help="write the listening page (voices/candidates/index.html)")
    k = sp.add_parser("add", help="keep a candidate as a voice: lectern voices add ID --group male|female|non-binary")
    k.add_argument("id")
    k.add_argument("--group", choices=GROUPS, required=True)
    k.add_argument("--label")


def _err(message: str) -> int:
    print(message, file=sys.stderr)
    return 1


def _offered(service: Service, vid: str) -> bool:
    """Whether the running service offers the voice. Asking makes it look at the voice list again; one from before it did
    that, or none that answers, needs `lectern restart`."""
    try:
        return vid in {v.get("id") for v in service.get_json("/studio/voices").get("voices", [])}
    except (ServiceError, ValueError):
        return False


def _descriptions(a) -> list[str]:
    if a.describe:
        return [a.describe]
    if a.descriptions:
        return [str(d) for d in tomllib.loads(Path(a.descriptions).read_text()).get("descriptions", [])]
    return []


def run(a, *, settings: Settings | None = None, service: Service | None = None,
        transcribe: Transcribe | None = None) -> int:
    settings = settings or load_settings()
    store = CandidateStore(expand_path(str(settings.studio.get("voice_candidates_dir") or "voices/candidates")))
    cmd = a.voices_cmd
    if cmd == "list":
        rows = [store.records[k] for k in sorted(store.records)]
        if getattr(a, "json", False):
            print(json.dumps({"candidates": rows}, indent=1))
        else:
            for rec in rows:
                print(candidate_line(rec))
        return 0
    if cmd == "page":
        if not store.records:
            return _err("no candidates yet: `lectern voices design --method drama --count 12` first")
        store.ensure()
        page = store.folder / "index.html"
        write_private(page, render_page(store).encode())
        print(page)
        return 0
    if cmd == "add":
        try:
            vid = add_voice(store, a.id, a.group, a.label,
                            designed_dir=expand_path(str(settings.studio["designed_voices_dir"])),
                            local_toml=settings.config_dir / "voices.local.toml", in_use=settings.voices)
        except ValueError as e:
            return _err(str(e))
        print(f"added {vid}: " + ("it can read now" if _offered(service or HttpService(settings), vid)
                                  else "`lectern restart` to use it"))
        return 0
    if cmd in ("import", "design") and transcribe is None:
        try:   # before anything is made: every take is checked by it
            transcribe = make_transcriber(settings)
        except ValueError as e:
            return _err(str(e))
    out = (lambda s: None) if getattr(a, "json", False) else print
    if cmd == "import":
        made = import_old(store, transcribe, a.folder, passage("english"), out=out,
                          in_use=settings.voices)
        print(json.dumps({"imported": made}) if a.json else f"{len(made)} imported -> {store.folder}")
        return 0
    if cmd == "design":
        service = service or HttpService(settings)
        try:
            if studio_busy(service):
                return _err("The Studio is rendering, making voices or has work queued: pause or wait for it first "
                            "(`lectern studio jobs`), then make voices.")
        except ServiceError as e:
            return _err(f"The Lectern service isn't answering ({e.message}): `lectern status`, `lectern start`.")
        text = passage(a.language)
        try:
            if a.method == "drama":
                made = design_drama(service, store, transcribe, text, range(a.first_seed, a.first_seed + a.count),
                                    out=out, language=a.language)
            else:
                descriptions = _descriptions(a)
                if not descriptions:
                    return _err("--method qwen needs --describe \"…\" or --descriptions FILE")
                made = design_qwen(service, store, transcribe, text, descriptions, a.seeds,
                                   revoice=not a.no_revoice, out=out, language=a.language)
        except ServiceError as e:
            return _err(f"stopped: the service answered {e.status}: {e.message} (the takes so far are kept)")
        usable = sum(1 for c in made if store.records[c]["status"] == "candidate")
        if a.json:
            print(json.dumps({"made": made, "usable": usable}))
        else:
            print(f"{usable} usable of {len(made)} -> {store.folder}  (`lectern voices page` to listen)")
        return 0
    return _err(f"unknown voices command {cmd!r}")
