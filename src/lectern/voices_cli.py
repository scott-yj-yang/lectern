"""`lectern voices`: make, check, measure and keep new 44.1 kHz Drama 3 reference voices
(spec docs/superpowers/specs/2026-12-15-voice-design-design.md).

Two methods:
- `drama`: a no-reference Drama 3 take per seed (Drama 3 picks the voice);
- `qwen`: a Qwen3-TTS VoiceDesign take from a written description (24 kHz), re-voiced by Drama 3 at 44.1 kHz.

Every take is checked with the Studio's pinned Whisper (an exact transcript), measured (pitch, pace, level, the
12-16 kHz band) and recorded in the candidates folder (`[studio] voice_candidates_dir`, git-ignored, 0700/0600).
`lectern voices page` writes a listening page; `lectern voices add` keeps a voice in `config/voices.local.toml`.
Logs carry ids, seeds and counts only."""

from __future__ import annotations

import argparse
import html
import io
import json
import logging
import os
import sys
import time
import tomllib
import urllib.error
import urllib.request
from pathlib import Path
from typing import Callable, Iterable, Protocol

import numpy as np
from scipy.io import wavfile

from .config import PROJECT_ROOT, Settings, expand_path, load_settings
from .voicelab import measure, pitch_band

log = logging.getLogger("lectern.voices")

DRAMA = "drama3-bf16"
QWEN = "qwen3-voicedesign"
PASSAGE_FILE = PROJECT_ROOT / "voices" / "narrator.txt"
REVOICE_TRIES = 3
HTTP_TIMEOUT_S = 1900          # the service waits up to 1800 s for batch work (it waits out OpenReader's hold-off)
BUSY = ("running", "waiting")

Transcribe = Callable[[np.ndarray, int], str]


class ServiceError(Exception):
    def __init__(self, status: int, message: str, *, timed_out: bool = False):
        super().__init__(message)
        self.status, self.message, self.timed_out = status, message, timed_out


class Service(Protocol):
    def post_wav(self, path: str, body: dict) -> bytes: ...
    def get_json(self, path: str) -> dict: ...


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
    """The Studio's Whisper (pinned `asr_repo` @ `asr_revision`), loaded offline in this process."""
    os.environ.setdefault("HF_HUB_OFFLINE", "1")
    from .studio.checks import Checker

    checker = Checker(settings.studio["asr_repo"], settings.studio["asr_revision"])
    return lambda audio, sr: checker.transcribe(audio, sr)


# ---- files -------------------------------------------------------------------------------

def _write_private(path: Path, data: bytes) -> None:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(data)
    os.chmod(path, 0o600)


def _decode(data: bytes) -> tuple[np.ndarray, int]:
    sr, a = wavfile.read(io.BytesIO(data))
    if a.dtype == np.int16:
        a = a.astype(np.float32) / 32768.0
    elif a.dtype == np.int32:
        a = a.astype(np.float32) / 2147483648.0
    else:
        a = a.astype(np.float32)
    return (a if a.ndim == 1 else a.mean(axis=1)), int(sr)


class CandidateStore:
    """`candidates.json` and the takes, one record per id: `d<seed>` (Drama 3) or `q<n>` (Qwen)."""

    def __init__(self, folder: Path):
        self.folder = Path(folder)
        self.file = self.folder / "candidates.json"
        data = json.loads(self.file.read_text()) if self.file.exists() else {}
        self.records: dict[str, dict] = dict(data.get("candidates") or {})

    def ensure(self) -> None:
        self.folder.mkdir(parents=True, exist_ok=True)
        os.chmod(self.folder, 0o700)

    def wav(self, cid: str) -> Path:
        return self.folder / f"{cid}.wav"

    def next_qwen_id(self) -> str:
        n = max((int(k[1:]) for k in self.records if k.startswith("q") and k[1:].isdigit()), default=0)
        return f"q{n + 1:04d}"

    def put(self, record: dict) -> None:
        self.records[record["id"]] = record
        self.save()

    def save(self) -> None:
        """Atomically, after every take: a run stopped midway leaves a valid file."""
        self.ensure()
        part = self.file.with_name("candidates.json.part")
        _write_private(part, json.dumps({"version": 1, "candidates": self.records}, indent=1).encode())
        os.replace(part, self.file)


def _measured(audio: np.ndarray, sr: int, text: str, transcribe: Transcribe) -> dict:
    m = measure(audio, sr, text, transcribe(audio, sr))
    return {**m, "band": pitch_band(m["f0_hz"])}


def _post(service: Service, path: str, body: dict) -> bytes:
    """One retry when the service timed out (batch work waits out OpenReader's hold-off)."""
    try:
        return service.post_wav(path, body)
    except ServiceError as e:
        if not e.timed_out:
            raise
        return service.post_wav(path, body)


def _line(rec: dict) -> str:
    f0 = f"{rec['f0_hz']:.0f} Hz" if rec.get("f0_hz") else "  ? Hz"
    return f"{rec['id']:7s} {f0:>7s}  {rec.get('band', '?'):7s} {rec.get('wpm', 0):>3} wpm  {rec['status']}"


# ---- the two methods ---------------------------------------------------------------------

def design_drama(service: Service, store: CandidateStore, transcribe: Transcribe, text: str, seeds: Iterable[int],
                 out: Callable[[str], None] = lambda s: None) -> list[str]:
    """A no-reference Drama 3 take per seed not already in the store."""
    store.ensure()
    made = []
    for seed in seeds:
        cid = f"d{seed}"
        if cid in store.records:
            continue
        data = _post(service, "/admin/design-voice", {"text": text, "seed": seed, "model": DRAMA})
        path = store.wav(cid)
        _write_private(path, data)
        audio, sr = _decode(data)
        m = _measured(audio, sr, text, transcribe)
        rec = {"id": cid, "method": "drama", "seed": seed, "file": path.name, "sample_rate": sr, **m,
               "status": "candidate" if m["usable"] else "rejected", "made_at": round(time.time())}
        store.put(rec)
        out(_line(rec))
        made.append(cid)
    log.info("voices: %d drama takes made", len(made))
    return made


def design_qwen(service: Service, store: CandidateStore, transcribe: Transcribe, text: str, descriptions: list[str],
                seeds_per: int, revoice: bool = True, out: Callable[[str], None] = lambda s: None) -> list[str]:
    """For each description and seed: a Qwen VoiceDesign take (24 kHz) which must transcribe exactly, then Drama 3
    re-voices it at 44.1 kHz (up to REVOICE_TRIES seeds) unless `revoice` is off."""
    store.ensure()
    made = []
    for description in descriptions:
        for _ in range(seeds_per):
            cid = store.next_qwen_id()
            n = int(cid[1:])
            src = store.folder / f"{cid}-src.wav"
            data = _post(service, "/admin/design-voice", {"text": text, "seed": n, "model": QWEN,
                                                          "instruct": description})
            _write_private(src, data)
            audio, sr = _decode(data)
            source = _measured(audio, sr, text, transcribe)
            rec = {"id": cid, "method": "qwen", "description": description, "seed": n, "source": src.name,
                   "source_sample_rate": sr, "source_measures": source, "made_at": round(time.time())}
            if not source["usable"]:
                rec.update(file=src.name, sample_rate=sr, **source, status="rejected")
            elif not revoice:
                rec.update(file=src.name, sample_rate=sr, **source, status="candidate")
            else:
                rec.update(status="revoice_failed", usable=False)
                for attempt in range(REVOICE_TRIES):
                    rseed = n * 100 + attempt
                    data = _post(service, "/admin/revoice", {"model": DRAMA, "candidate": src.name, "ref_text": text,
                                                             "text": text, "seed": rseed})
                    path = store.wav(cid)
                    _write_private(path, data)
                    audio, sr = _decode(data)
                    m = _measured(audio, sr, text, transcribe)
                    rec.update(file=path.name, sample_rate=sr, revoice_seed=rseed, revoice_tries=attempt + 1, **m)
                    if m["usable"]:
                        rec["status"] = "candidate"
                        break
                if rec["status"] != "candidate":
                    rec.update(status="revoice_failed", usable=False)
            store.put(rec)
            out(_line(rec))
            made.append(cid)
    log.info("voices: %d qwen takes made", len(made))
    return made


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
        cid = f"d{int(f.stem[4:])}"
        if cid in store.records:
            continue
        data = f.read_bytes()
        _write_private(store.wav(cid), data)
        audio, sr = _decode(data)
        m = _measured(audio, sr, text, transcribe)
        rec = {"id": cid, "method": "drama", "seed": int(f.stem[4:]), "file": store.wav(cid).name, "sample_rate": sr,
               **m, "status": "candidate" if m["usable"] else "rejected", "imported": True,
               "made_at": round(time.time())}
        store.put(rec)
        out(_line(rec))
        made.append(cid)
    return made


QUEUE_KINDS = ("render", "calibrate")   # what holding the queue stops (studio.jobs.QUEUE_KINDS); takes still run


def studio_busy(service: Service) -> bool:
    """A Studio render or take is running or would run: making voices then would wait behind it, or meet the LLM's
    phase (invariant 2). A held queue's renders don't count: only the one that was running says "held", so the
    queue's own `held` flag decides for the rest."""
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
GROUPS = ("male", "female", "non-binary")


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
             "guide: listen, then keep a voice with <code>lectern voices add ID --group male|female|non-binary</code> "
             "and <code>lectern restart</code>.</p>"]
    for band, title in BAND_TITLES:
        rows = sorted((r for r in usable if r.get("band", "unknown") == band), key=lambda r: r.get("f0_hz") or 0)
        if not rows:
            continue
        parts.append(f"<h2>{title} · {len(rows)}</h2>")
        for r in rows:
            f0 = f"{r['f0_hz']:.0f} Hz" if r.get("f0_hz") else "? Hz"
            how = "Drama 3 seed" if r["method"] == "drama" else "Qwen description, re-voiced" if r.get("revoice_seed") is not None else "Qwen description"
            desc = f"<br>{html.escape(r['description'])}" if r.get("description") else ""
            parts.append(
                f'<div class="c"><code>{html.escape(r["id"])}</code>'
                f'<audio controls preload="none" src="{html.escape(r["file"])}"></audio>'
                f'<div class="m">{f0} · {r.get("wpm", "?")} wpm · {r.get("rms_dbfs", "?")} dBFS · '
                f'12–16 kHz {r.get("hf_12_16_db", "?")} dB · {how}{desc}</div></div>')
    parts.append("</body></html>")
    return "\n".join(parts)


def _toml_str(value: str) -> str:
    # A JSON string is a TOML basic string, except that TOML also forbids a raw DEL.
    return json.dumps(value, ensure_ascii=False).replace("\x7f", "\\u007f")


def add_voice(store: CandidateStore, cid: str, group: str, label: str | None, *, designed_dir: Path,
              local_toml: Path, ref_text: str, in_use: Iterable[str] = ()) -> str:
    """Keep a usable candidate as the Drama 3 voice `drama3-<id>`: its take and transcript copied to `designed_dir`
    (0600), and a `[voices.…]` block added to `local_toml` (git-ignored, 0600). The owner names the group. `in_use`:
    the voice ids the service already has (voices.toml's too), since an id in both lists stops it at start."""
    if group not in GROUPS:
        raise ValueError(f"group must be one of {', '.join(GROUPS)}")
    rec = store.records.get(cid)
    if rec is None:
        raise ValueError(f"no candidate {cid}")
    if rec.get("status") != "candidate":
        raise ValueError(f"{cid} isn't usable ({rec.get('status')})")
    vid = f"drama3-{cid}"
    before = local_toml.read_text() if local_toml.exists() else (
        "# Voices made on this Mac with `lectern voices add` (git-ignored). "
        "Loaded after voices.toml; `lectern restart` to use them.\n")
    if vid in tomllib.loads(before).get("voices", {}) or vid in set(in_use):
        raise ValueError(f"{vid} is already added")
    designed_dir = Path(designed_dir)
    wav, txt = designed_dir / f"{cid}.wav", designed_dir / f"{cid}.txt"

    def where(p: Path) -> str:
        return str(p.relative_to(PROJECT_ROOT)) if p.is_relative_to(PROJECT_ROOT) else str(p)

    label = label or f"Drama 3 · {cid} ({group}{', designed' if rec['method'] == 'qwen' else ''})"
    block = (f"\n[voices.{vid}]\nmodel = {_toml_str(DRAMA)}\nlabel = {_toml_str(label)}\n"
             f"ref_audio = {_toml_str(where(wav))}\nref_text_file = {_toml_str(where(txt))}\n"
             f"# {rec['method']} {cid}: {rec.get('f0_hz')} Hz, {rec.get('wpm')} wpm; group chosen by ear: {group}\n")
    after = before + block
    try:   # a list the service can't read stops `lectern restart` and every `lectern` command: check it first
        tomllib.loads(after)
    except tomllib.TOMLDecodeError as e:
        raise ValueError(f"that label can't be written to the voice list ({e})") from None
    designed_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(designed_dir, 0o700)
    _write_private(wav, (store.folder / rec["file"]).read_bytes())
    _write_private(txt, (ref_text.strip() + "\n").encode())
    part = local_toml.with_name(local_toml.name + ".part")
    _write_private(part, after.encode())
    os.replace(part, local_toml)
    log.info("voices: added %s", vid)
    return vid


# ---- the command -------------------------------------------------------------------------

def add_parsers(sp) -> None:
    d = sp.add_parser("design", help="make candidate voices: --method drama (seeds) or qwen (descriptions)")
    d.add_argument("--method", choices=("drama", "qwen"), required=True)
    d.add_argument("--count", type=int, default=12, help="drama: how many seeds")
    d.add_argument("--first-seed", type=int, default=3000, help="drama: the first seed")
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
                print(_line(rec))
        return 0
    if cmd == "page":
        if not store.records:
            return _err("no candidates yet: `lectern voices design --method drama --count 12` first")
        store.ensure()
        page = store.folder / "index.html"
        _write_private(page, render_page(store).encode())
        print(page)
        return 0
    if cmd == "add":
        try:
            vid = add_voice(store, a.id, a.group, a.label, designed_dir=expand_path("voices/designed"),
                            local_toml=settings.config_dir / "voices.local.toml", ref_text=PASSAGE_FILE.read_text(),
                            in_use=settings.voices)
        except ValueError as e:
            return _err(str(e))
        print(f"added {vid}: `lectern restart` to use it")
        return 0
    out = (lambda s: None) if getattr(a, "json", False) else print
    text = PASSAGE_FILE.read_text().strip()
    if cmd == "import":
        made = import_old(store, transcribe or make_transcriber(settings), a.folder, text, out=out,
                          in_use=settings.voices)
        print(json.dumps({"imported": made}) if a.json else f"{len(made)} imported -> {store.folder}")
        return 0
    if cmd == "design":
        service = service or HttpService(settings)
        try:
            if studio_busy(service):
                return _err("The Studio is rendering or has work queued: pause or wait for it first "
                            "(`lectern studio jobs`), then make voices.")
        except ServiceError as e:
            return _err(f"The Lectern service isn't answering ({e.message}): `lectern status`, `lectern start`.")
        transcribe = transcribe or make_transcriber(settings)
        try:
            if a.method == "drama":
                made = design_drama(service, store, transcribe, text, range(a.first_seed, a.first_seed + a.count),
                                    out=out)
            else:
                descriptions = _descriptions(a)
                if not descriptions:
                    return _err("--method qwen needs --describe \"…\" or --descriptions FILE")
                made = design_qwen(service, store, transcribe, text, descriptions, a.seeds,
                                   revoice=not a.no_revoice, out=out)
        except ServiceError as e:
            return _err(f"stopped: the service answered {e.status}: {e.message} (the takes so far are kept)")
        usable = sum(1 for c in made if store.records[c]["status"] == "candidate")
        if a.json:
            print(json.dumps({"made": made, "usable": usable}))
        else:
            print(f"{usable} usable of {len(made)} -> {store.folder}  (`lectern voices page` to listen)")
        return 0
    return _err(f"unknown voices command {cmd!r}")
