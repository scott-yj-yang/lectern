"""Making reference voices: what `lectern voices` and the Studio share (spec
docs/superpowers/specs/2026-12-15-voice-design-design.md).

Two methods, in English or Mandarin:
- `drama`: a no-reference Drama 3 take per seed (Drama 3 picks the voice);
- `qwen`: a Qwen3-TTS VoiceDesign take from a written description (24 kHz), re-voiced by Drama 3 at 44.1 kHz.

Every take reads the language's passage, is checked with the Studio's pinned Whisper (an exact transcript), measured
(pitch, pace, level, the 12-16 kHz band) and recorded in the candidates folder (0700/0600). `add_voice` keeps one in
`config/voices.local.toml`, `remove_voice` takes it out. Logs carry ids, seeds and counts only."""

from __future__ import annotations

import fcntl
import io
import json
import logging
import os
import re
import time
import tomllib
from contextlib import contextmanager
from pathlib import Path
from typing import Callable, Iterable, Iterator, Protocol

import numpy as np
from scipy.io import wavfile

from .config import PROJECT_ROOT, expand_path
from .voicelab import USABLE_CPM, USABLE_WPM, measure, pitch_band

log = logging.getLogger("lectern.voices")

DRAMA = "drama3-bf16"
QWEN = "qwen3-voicedesign"
MODELS = {"drama": (DRAMA,), "qwen": (QWEN, DRAMA)}   # what each method needs: Drama 3 reads Qwen's voice again
REVOICE_TRIES = 3
FIRST_SEED = 3000             # Drama 3's: the seeds below made the first voices
TAKE_PAD_MS = (60, 250)       # the silence a take keeps before and after its words
GROUPS = ("male", "female", "non-binary")

PASSAGE_FILES = {"english": PROJECT_ROOT / "voices" / "narrator.txt",
                 "chinese": PROJECT_ROOT / "voices" / "narrator.zh.txt"}
WHISPER_LANGUAGE = {"english": "en", "chinese": "zh"}

NO_WHISPER = ("Whisper, which checks that a new voice says every word, isn't installed on this Mac, so no voices can be made. "
              "Run `lectern doctor` to see what is.")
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


@contextmanager
def locked(folder: Path) -> Iterator[None]:
    """One writer at a time for the lists in `folder`, across threads and processes (the service and `lectern voices`)."""
    fd = os.open(folder, os.O_RDONLY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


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


def voice_id(cid: str) -> str:
    """The id a candidate has as a voice."""
    return f"drama3-{cid}"


class CandidateStore:
    """`candidates.json` and the takes, one record per id (`candidate_id`). A record without `language` is English.
    `reserved`: the Qwen ids given out for takes that have no record (yet)."""

    def __init__(self, folder: Path):
        self.folder = Path(folder)
        self.file = self.folder / "candidates.json"
        self.records, self.reserved = self._read()

    def _read(self) -> tuple[dict[str, dict], set[str]]:
        data = json.loads(self.file.read_text()) if self.file.exists() else {}
        return dict(data.get("candidates") or {}), set(data.get("reserved") or ())

    def ensure(self) -> None:
        self.folder.mkdir(parents=True, exist_ok=True)
        os.chmod(self.folder, 0o700)

    def wav(self, cid: str) -> Path:
        return self.folder / f"{cid}.wav"

    def audio(self, cid: str) -> Path | None:
        """A take's recording, None when it is gone (or its record names anything but a file in the folder)."""
        name = str(self.records[cid].get("file") or "")
        path = self.folder / name
        return path if name and Path(name).name == name and path.is_file() else None

    def reserve_qwen(self, language: str, choose: Callable[[set[str]], list[int]]) -> list[int]:
        """Numbers for new Qwen takes: `choose` picks them, given the ids already taken. From then on no other run or job
        on this folder gets them, also when their takes are never made: two descriptions under one number would write
        over each other. Drama 3 needs none of this: a seed is the same voice whoever makes it."""
        self.ensure()
        with locked(self.folder):
            records, self.reserved = self._read()
            self.records = {**self.records, **records}
            numbers = choose(self.records.keys() | self.reserved)
            self.reserved |= {candidate_id("qwen", n, language) for n in numbers}
            self.save()
        return numbers

    def next_qwen_number(self, language: str = "english") -> int:
        """The number after the last one, reserved."""
        ids = re.compile(("zh-" if language == "chinese" else "") + r"q(\d+)")
        return self.reserve_qwen(language, lambda taken: [
            max((int(m[1]) for k in taken if (m := ids.fullmatch(k))), default=0) + 1])[0]

    def put(self, record: dict) -> None:
        self.ensure()
        with locked(self.folder):   # another process may have changed other records since this one read them
            records, reserved = self._read()
            self.records, self.reserved = {**self.records, **records, record["id"]: record}, reserved - {record["id"]}
            self.save()

    def save(self) -> None:
        """Atomically, after every take: a run stopped midway leaves a valid file."""
        self.ensure()
        part = self.file.with_name("candidates.json.part")
        write_private(part, json.dumps({"version": 1, "reserved": sorted(self.reserved), "candidates": self.records},
                                       indent=1).encode())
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


def rejection(rec: dict) -> str | None:
    """Why a take can't be a reference, in plain words; None for a usable one."""
    if rec.get("usable", True):
        return None
    speed, unit = pace(rec)
    slowest, fastest = USABLE_CPM if unit == "cpm" else USABLE_WPM
    why = [("said a word wrong", bool(rec.get("wer"))),
           ("too slow", speed is not None and speed < slowest), ("too fast", speed is not None and speed > fastest),
           ("clipped", (rec.get("peak") or 0) >= 0.999)]
    return ", ".join(words for words, so in why if so) or "not usable"


def _with_reason(rec: dict) -> dict:
    """A take's record as it is stored: one that can't be a reference says why."""
    why = rejection(rec)
    return {**rec, "reason": why} if why else rec


def candidate_line(rec: dict) -> str:
    f0 = f"{rec['f0_hz']:.0f} Hz" if rec.get("f0_hz") else "  ? Hz"
    speed, unit = pace(rec)
    return f"{rec['id']:7s} {f0:>7s}  {rec.get('band', '?'):7s} {speed or 0:>3} {unit}  {rec['status']}"


# ---- the two methods ---------------------------------------------------------------------

def _spoken(language: str) -> dict:
    """The field for a design request: none for English, which a service from before Mandarin would refuse it for."""
    return {} if language == "english" else {"language": language}


def make_drama(service: Service, store: CandidateStore, transcribe: Transcribe, text: str, seed: int,
               language: str = "english") -> dict:
    """One no-reference Drama 3 take: made, checked, measured and recorded. Returns its record."""
    cid = candidate_id("drama", seed, language)
    data = post_wav(service, "/admin/design-voice", {"text": text, "seed": seed, "model": DRAMA, **_spoken(language)})
    path = store.wav(cid)
    write_private(path, data)
    audio, sr = decode_wav(data)
    m = measured(audio, sr, text, transcribe, language)
    rec = _with_reason({"id": cid, "method": "drama", "language": language, "seed": seed, "file": path.name,
                        "sample_rate": sr, **m, "status": "candidate" if m["usable"] else "rejected",
                        "made_at": round(time.time())})
    store.put(rec)
    return rec


def make_qwen(service: Service, store: CandidateStore, transcribe: Transcribe, text: str, description: str, n: int,
              language: str = "english", revoice: bool = True) -> dict:
    """One Qwen VoiceDesign take (24 kHz), number and seed `n`, which must transcribe exactly; then Drama 3 re-voices it
    at 44.1 kHz (up to REVOICE_TRIES seeds) unless `revoice` is off. Returns its record."""
    cid = candidate_id("qwen", n, language)
    src = store.folder / f"{cid}-src.wav"
    data = post_wav(service, "/admin/design-voice", {"text": text, "seed": n, "model": QWEN, "instruct": description,
                                                     **_spoken(language)})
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
    rec = _with_reason(rec)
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


def _voice_list(text: str) -> tuple[dict, dict]:
    """What a voice list holds: (its voices, everything else)."""
    data = tomllib.loads(text)
    return data.pop("voices", {}), data


def _read_voice_list(local_toml: Path) -> tuple[str, dict, dict]:
    """The file's text, its voices and the rest of it. ValueError when it can't be read: it may have been edited by
    hand, and nothing is written over it then."""
    text = local_toml.read_text() if local_toml.exists() else (
        "# Voices made on this Mac (git-ignored): kept on the Studio's Voices page, or with `lectern voices add` and\n"
        "# `lectern restart`. Loaded after voices.toml.\n")
    try:
        return text, *_voice_list(text)
    except tomllib.TOMLDecodeError as e:
        raise ValueError(f"{local_toml.name} can't be read ({e}): correct it, then try again") from None


def local_voices(local_toml: Path) -> dict[str, dict]:
    """The voices made on this Mac, by id, as the file has them. ValueError when it can't be read."""
    return _read_voice_list(local_toml)[1]


def _write_voice_list(local_toml: Path, text: str, voices: dict, rest: dict) -> None:
    """Whole or not at all, and only when it reads as exactly `voices` and `rest`: a list the service can't read stops
    `lectern restart` and every `lectern` command, and nothing the owner wrote may be lost."""
    try:
        exact = _voice_list(text) == (voices, rest)
    except tomllib.TOMLDecodeError:
        exact = False
    if not exact:
        raise ValueError(f"{local_toml.name} was left as it was: this voice can't be changed there safely. "
                         "Edit it by hand")
    part = local_toml.with_name(local_toml.name + ".part")
    write_private(part, text.encode())
    os.replace(part, local_toml)


def add_voice(store: CandidateStore, cid: str, group: str | None, label: str | None, *, designed_dir: Path,
              local_toml: Path, ref_text: str | None = None, in_use: Iterable[str] = ()) -> str:
    """Keep a usable candidate as the Drama 3 voice `drama3-<id>`: its take and transcript copied to `designed_dir`
    (0600), and a `[voices.…]` block added to `local_toml` (git-ignored, 0600). The owner names the group (the Voices
    page asks for a name instead: None). `ref_text`: what the take says (None: its language's passage). `in_use`: the
    voice ids the service already has (voices.toml's too), since an id in both lists stops it at start."""
    if group is not None and group not in GROUPS:
        raise ValueError(f"group must be one of {', '.join(GROUPS)}")
    rec = store.records.get(cid)
    if rec is None:
        raise ValueError(f"no candidate {cid}")
    if rec.get("status") != "candidate":
        raise ValueError(f"{cid} isn't usable ({rec.get('status')})")
    vid = voice_id(cid)
    designed_dir = Path(designed_dir)
    wav, txt = designed_dir / f"{cid}.wav", designed_dir / f"{cid}.txt"

    def where(p: Path) -> str:
        return str(p.relative_to(PROJECT_ROOT)) if p.is_relative_to(PROJECT_ROOT) else str(p)

    language = rec.get("language", "english")
    ref_text = passage(language) if ref_text is None else ref_text
    about = [group, "designed" if rec["method"] == "qwen" else None, "Mandarin" if language == "chinese" else None]
    label = label or f"Drama 3 · {cid}" + (f" ({', '.join(a for a in about if a)})" if any(about) else "")
    speed, unit = pace(rec)
    block = (f"\n[voices.{vid}]\nmodel = {_toml_str(DRAMA)}\nlabel = {_toml_str(label)}\n"
             + (f"language = {_toml_str(language)}\n" if language != "english" else "")
             + f"ref_audio = {_toml_str(where(wav))}\nref_text_file = {_toml_str(where(txt))}\n"
             f"# {rec['method']} {cid}: {rec.get('f0_hz')} Hz, {speed} {unit}"
             + (f"; group chosen by ear: {group}" if group else "") + "\n")
    try:
        added = tomllib.loads(block)["voices"][vid]
    except tomllib.TOMLDecodeError as e:
        raise ValueError(f"that label can't be written to the voice list ({e})") from None
    with locked(local_toml.parent):
        before, voices, rest = _read_voice_list(local_toml)
        if vid in voices or vid in set(in_use):
            raise ValueError(f"{vid} is already added")
        designed_dir.mkdir(parents=True, exist_ok=True)
        os.chmod(designed_dir, 0o700)
        write_private(wav, (store.folder / rec["file"]).read_bytes())
        write_private(txt, (ref_text.strip() + "\n").encode())
        _write_voice_list(local_toml, before + block, {**voices, vid: added}, rest)
    log.info("voices: added %s", vid)
    return vid


def _without_block(text: str, vid: str) -> str:
    """The voice list without one voice's block: its header, its keys, and the empty line above and the comment below that
    `add_voice` wrote. Everything else stays as it is, a comment of the owner's above the next header too."""
    lines = text.split("\n")
    name = re.escape(vid)
    header = re.compile(rf"""\s*\[\s*voices\s*\.\s*(?:{name}|"{name}"|'{name}')\s*\]""")
    start = next((i for i, line in enumerate(lines) if header.match(line)), None)
    if start is None:
        return text
    end = next((i for i in range(start + 1, len(lines)) if lines[i].lstrip().startswith("[")), len(lines))
    last = max((i for i in range(start, end) if lines[i].strip() and not lines[i].lstrip().startswith("#")))
    if last + 1 < end and re.match(rf"# (?:drama|qwen) {re.escape(vid.removeprefix('drama3-'))}: ", lines[last + 1]):
        last += 1
    if start and not lines[start - 1].strip():
        start -= 1
    return "\n".join(lines[:start] + lines[last + 1:])


def remove_voice(vid: str, *, designed_dir: Path, local_toml: Path) -> None:
    """Take a voice out of `local_toml` and set its files aside in `designed_dir/_removed/`. Files that another voice
    uses, or that were not put there by `add_voice`, stay where they are."""
    def files(raw: dict) -> set[Path]:
        return {expand_path(raw[key]) for key in ("ref_audio", "ref_text_file") if key in raw}

    designed_dir, shared = Path(designed_dir), local_toml.with_name("voices.toml")
    with locked(local_toml.parent):
        before, voices, rest = _read_voice_list(local_toml)
        if vid not in voices:
            raise ValueError(f"{vid} is not in {local_toml.name}")
        others = {k: raw for k, raw in voices.items() if k != vid}
        kept = [*others.values(), *(_voice_list(shared.read_text())[0].values() if shared.exists() else ())]
        _write_voice_list(local_toml, _without_block(before, vid), others, rest)
        aside = designed_dir / "_removed"
        try:
            for path in sorted(files(voices[vid]) - set().union(*map(files, kept))):
                if path.parent != designed_dir or not path.exists():
                    continue
                aside.mkdir(exist_ok=True)
                os.chmod(aside, 0o700)
                to = aside / path.name
                if to.exists():   # removed before, kept again since
                    to = aside / f"{path.stem}-{time.time_ns()}{path.suffix}"
                os.replace(path, to)
        except OSError as e:   # the voice is out of the list: files left behind harm nothing
            log.warning("voices: the files of %s were not set aside (%s)", vid, type(e).__name__)
    log.info("voices: removed %s", vid)
