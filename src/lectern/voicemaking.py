"""Making reference voices: what `lectern voices` and the Studio share (spec
docs/superpowers/specs/2026-12-15-voice-design-design.md).

Two methods, in English or Mandarin:
- `drama`: a no-reference Drama 3 take per seed (Drama 3 picks the voice);
- `qwen`: a Qwen3-TTS VoiceDesign take from a written description (24 kHz), re-voiced by Drama 3 at 44.1 kHz.

Every take reads the language's passage, is checked with the Studio's pinned Whisper (an exact transcript), measured
(pitch, pace, level, the 12-16 kHz band) and recorded in the candidates folder (0700/0600). `add_voice` keeps one in
`config/voices.local.toml`. Logs carry ids, seeds and counts only."""

from __future__ import annotations

import io
import json
import logging
import os
import re
import time
import tomllib
from pathlib import Path
from typing import Callable, Iterable, Protocol

import numpy as np
from scipy.io import wavfile

from .config import PROJECT_ROOT
from .voicelab import measure, pitch_band

log = logging.getLogger("lectern.voices")

DRAMA = "drama3-bf16"
QWEN = "qwen3-voicedesign"
REVOICE_TRIES = 3
GROUPS = ("male", "female", "non-binary")

PASSAGE_FILES = {"english": PROJECT_ROOT / "voices" / "narrator.txt",
                 "chinese": PROJECT_ROOT / "voices" / "narrator.zh.txt"}
WHISPER_LANGUAGE = {"english": "en", "chinese": "zh"}

Transcribe = Callable[..., str]   # (audio, sample rate, *, language: Whisper's code), as `studio.checks.Checker.transcribe`


def passage(language: str) -> str:
    """What every reference voice of a language reads, and so its transcript."""
    return PASSAGE_FILES[language].read_text(encoding="utf-8").strip()


class ServiceError(Exception):
    def __init__(self, status: int, message: str, *, timed_out: bool = False):
        super().__init__(message)
        self.status, self.message, self.timed_out = status, message, timed_out


class Service(Protocol):
    def post_wav(self, path: str, body: dict) -> bytes: ...
    def get_json(self, path: str) -> dict: ...


# ---- files -------------------------------------------------------------------------------

def write_private(path: Path, data: bytes) -> None:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(data)
    os.chmod(path, 0o600)


def decode_wav(data: bytes) -> tuple[np.ndarray, int]:
    sr, a = wavfile.read(io.BytesIO(data))
    if a.dtype == np.int16:
        a = a.astype(np.float32) / 32768.0
    elif a.dtype == np.int32:
        a = a.astype(np.float32) / 2147483648.0
    else:
        a = a.astype(np.float32)
    return (a if a.ndim == 1 else a.mean(axis=1)), int(sr)


def candidate_id(method: str, n: int, language: str = "english") -> str:
    """`d<seed>` (Drama 3) or `q<n>` (Qwen), after `zh-` for a Chinese take: the languages never share an id."""
    return ("zh-" if language == "chinese" else "") + (f"d{n}" if method == "drama" else f"q{n:04d}")


class CandidateStore:
    """`candidates.json` and the takes, one record per id (`candidate_id`). A record without `language` is English."""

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

    def next_qwen_number(self, language: str = "english") -> int:
        ids = re.compile(("zh-" if language == "chinese" else "") + r"q(\d+)")
        return max((int(m[1]) for k in self.records if (m := ids.fullmatch(k))), default=0) + 1

    def put(self, record: dict) -> None:
        self.records[record["id"]] = record
        self.save()

    def save(self) -> None:
        """Atomically, after every take: a run stopped midway leaves a valid file."""
        self.ensure()
        part = self.file.with_name("candidates.json.part")
        write_private(part, json.dumps({"version": 1, "candidates": self.records}, indent=1).encode())
        os.replace(part, self.file)


def measured(audio: np.ndarray, sr: int, text: str, transcribe: Transcribe, language: str = "english") -> dict:
    m = measure(audio, sr, text, transcribe(audio, sr, language=WHISPER_LANGUAGE[language]), language)
    return {**m, "band": pitch_band(m["f0_hz"])}


def post_wav(service: Service, path: str, body: dict) -> bytes:
    """One retry when the service timed out (batch work waits out OpenReader's hold-off)."""
    try:
        return service.post_wav(path, body)
    except ServiceError as e:
        if not e.timed_out:
            raise
        return service.post_wav(path, body)


def pace(rec: dict) -> tuple[int | None, str]:
    """A take's pace and its unit: words a minute, or characters a minute for a Chinese take."""
    unit = "cpm" if rec.get("language") == "chinese" else "wpm"
    return rec.get(unit), unit


def candidate_line(rec: dict) -> str:
    f0 = f"{rec['f0_hz']:.0f} Hz" if rec.get("f0_hz") else "  ? Hz"
    speed, unit = pace(rec)
    return f"{rec['id']:7s} {f0:>7s}  {rec.get('band', '?'):7s} {speed or 0:>3} {unit}  {rec['status']}"


# ---- the two methods ---------------------------------------------------------------------

def make_drama(service: Service, store: CandidateStore, transcribe: Transcribe, text: str, seed: int,
               language: str = "english") -> dict:
    """One no-reference Drama 3 take: made, checked, measured and recorded. Returns its record."""
    cid = candidate_id("drama", seed, language)
    data = post_wav(service, "/admin/design-voice", {"text": text, "seed": seed, "model": DRAMA, "language": language})
    path = store.wav(cid)
    write_private(path, data)
    audio, sr = decode_wav(data)
    m = measured(audio, sr, text, transcribe, language)
    rec = {"id": cid, "method": "drama", "language": language, "seed": seed, "file": path.name, "sample_rate": sr, **m,
           "status": "candidate" if m["usable"] else "rejected", "made_at": round(time.time())}
    store.put(rec)
    return rec


def make_qwen(service: Service, store: CandidateStore, transcribe: Transcribe, text: str, description: str, n: int,
              language: str = "english", revoice: bool = True) -> dict:
    """One Qwen VoiceDesign take (24 kHz), number and seed `n`, which must transcribe exactly; then Drama 3 re-voices it
    at 44.1 kHz (up to REVOICE_TRIES seeds) unless `revoice` is off. Returns its record."""
    cid = candidate_id("qwen", n, language)
    src = store.folder / f"{cid}-src.wav"
    data = post_wav(service, "/admin/design-voice", {"text": text, "seed": n, "model": QWEN, "instruct": description,
                                                     "language": language})
    write_private(src, data)
    audio, sr = decode_wav(data)
    source = measured(audio, sr, text, transcribe, language)
    rec = {"id": cid, "method": "qwen", "language": language, "description": description, "seed": n, "source": src.name,
           "source_sample_rate": sr, "source_measures": source, "made_at": round(time.time())}
    if not source["usable"]:
        rec.update(file=src.name, sample_rate=sr, **source, status="rejected")
    elif not revoice:
        rec.update(file=src.name, sample_rate=sr, **source, status="candidate")
    else:
        rec.update(status="revoice_failed", usable=False)
        for attempt in range(REVOICE_TRIES):
            rseed = n * 100 + attempt
            data = post_wav(service, "/admin/revoice", {"model": DRAMA, "candidate": src.name, "ref_text": text,
                                                        "text": text, "seed": rseed})
            path = store.wav(cid)
            write_private(path, data)
            audio, sr = decode_wav(data)
            m = measured(audio, sr, text, transcribe, language)
            rec.update(file=path.name, sample_rate=sr, revoice_seed=rseed, revoice_tries=attempt + 1, **m)
            if m["usable"]:
                rec["status"] = "candidate"
                break
        if rec["status"] != "candidate":
            rec.update(status="revoice_failed", usable=False)
    store.put(rec)
    return rec


def design_drama(service: Service, store: CandidateStore, transcribe: Transcribe, text: str, seeds: Iterable[int],
                 out: Callable[[str], None] = lambda s: None, language: str = "english") -> list[str]:
    """A no-reference Drama 3 take per seed not already in the store."""
    store.ensure()
    made = []
    for seed in seeds:
        if candidate_id("drama", seed, language) in store.records:
            continue
        rec = make_drama(service, store, transcribe, text, seed, language)
        out(candidate_line(rec))
        made.append(rec["id"])
    log.info("voices: %d drama takes made", len(made))
    return made


def design_qwen(service: Service, store: CandidateStore, transcribe: Transcribe, text: str, descriptions: list[str],
                seeds_per: int, revoice: bool = True, out: Callable[[str], None] = lambda s: None,
                language: str = "english") -> list[str]:
    """`seeds_per` takes of each description."""
    store.ensure()
    made = []
    for description in descriptions:
        for _ in range(seeds_per):
            rec = make_qwen(service, store, transcribe, text, description, store.next_qwen_number(language), language,
                            revoice)
            out(candidate_line(rec))
            made.append(rec["id"])
    log.info("voices: %d qwen takes made", len(made))
    return made


# ---- keeping -----------------------------------------------------------------------------

def _toml_str(value: str) -> str:
    # A JSON string is a TOML basic string, except that TOML also forbids a raw DEL.
    return json.dumps(value, ensure_ascii=False).replace("\x7f", "\\u007f")


def add_voice(store: CandidateStore, cid: str, group: str, label: str | None, *, designed_dir: Path,
              local_toml: Path, ref_text: str | None = None, in_use: Iterable[str] = ()) -> str:
    """Keep a usable candidate as the Drama 3 voice `drama3-<id>`: its take and transcript copied to `designed_dir`
    (0600), and a `[voices.…]` block added to `local_toml` (git-ignored, 0600). The owner names the group. `ref_text`:
    what the take says (None: its language's passage). `in_use`: the voice ids the service already has (voices.toml's
    too), since an id in both lists stops it at start."""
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

    language = rec.get("language", "english")
    ref_text = passage(language) if ref_text is None else ref_text
    label = label or (f"Drama 3 · {cid} ({group}{', designed' if rec['method'] == 'qwen' else ''}"
                      f"{', Mandarin' if language == 'chinese' else ''})")
    speed, unit = pace(rec)
    block = (f"\n[voices.{vid}]\nmodel = {_toml_str(DRAMA)}\nlabel = {_toml_str(label)}\n"
             + (f"language = {_toml_str(language)}\n" if language != "english" else "")
             + f"ref_audio = {_toml_str(where(wav))}\nref_text_file = {_toml_str(where(txt))}\n"
             f"# {rec['method']} {cid}: {rec.get('f0_hz')} Hz, {speed} {unit}; group chosen by ear: {group}\n")
    after = before + block
    try:   # a list the service can't read stops `lectern restart` and every `lectern` command: check it first
        tomllib.loads(after)
    except tomllib.TOMLDecodeError as e:
        raise ValueError(f"that label can't be written to the voice list ({e})") from None
    designed_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(designed_dir, 0o700)
    write_private(wav, (store.folder / rec["file"]).read_bytes())
    write_private(txt, (ref_text.strip() + "\n").encode())
    part = local_toml.with_name(local_toml.name + ".part")
    write_private(part, after.encode())
    os.replace(part, local_toml)
    log.info("voices: added %s", vid)
    return vid
