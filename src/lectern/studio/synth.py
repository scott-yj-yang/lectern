"""Drama 3 generation of one book unit (a paragraph or part of one), built for long-form
narration on the batch lane:

* **Preemptible**: `should_stop()` is checked before every frame (~46 ms of audio); when
  it turns true the generation is abandoned and `Preempted` is raised, so Zotero never
  waits behind book work.
* **Continuous across paragraphs**: mlx-audio's `Model.generate` gives each chunk the first
  chunk ("pinned") and the previous chunk of the *same call* as history. Here the caller
  passes the chapter's pinned turn and the previous unit's last turn, so voice and
  prosody carry from paragraph to paragraph exactly as they do inside one text.
* **Sentence pauses at chunk joins**: each ~300-byte chunk is a separate turn and mlx-audio
  joins their audio with no pause, so a sentence that starts a chunk followed the previous
  one with median 0.19 s of silence (n = 25), against 0.68 s between sentences inside a
  chunk (n = 41; measured 2026-12-04 on the Yosemite takes). `join_chunks` pads each join
  to the pause its text calls for; existing silence counts and is never shortened.
* **No chunk without words**: mlx-audio's splitter can cut a line cue off a long sentence,
  leaving a chunk like "[with rising excitement]". With nothing to say, Drama 3 re-speaks its
  history (19 s of the chapter's opening inside a paragraph of The Yosemite, 2026-12-08), so
  `speakable_chunks` joins such a chunk to the text after it (or before it, at the end).
* **Pieces (live reading)**: given `pieces` (one per sentence), each piece is split on its own,
  so no chunk holds two sentences, and `piece_spans` says where each one is in the audio: the
  Read page highlights sentences from it with no alignment.

This mirrors `mlx_audio.tts.models.fish_drama3.drama3.Model.generate` (mlx-audio 0.6.9);
re-verify it whenever that pinned version changes.
"""

from __future__ import annotations

import argparse
import re
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

import mlx.core as mx
import numpy as np

from ..runtime import Preempted


@dataclass
class Turn:
    """A generated chunk kept as history: its text and its codes [num_codebooks, frames]."""

    text: str
    codes: np.ndarray

    def to_npz(self, path: Path) -> None:
        np.savez(path, text=np.array(self.text), codes=np.asarray(self.codes, dtype=np.int32))

    @classmethod
    def from_npz(cls, path: Path) -> "Turn":
        with np.load(path) as data:
            return cls(str(data["text"]), np.asarray(data["codes"], dtype=np.int32))

    def as_history(self) -> tuple[str, mx.array]:
        return self.text, mx.array(np.asarray(self.codes, dtype=np.int32))


@dataclass
class UnitAudio:
    audio: np.ndarray
    sample_rate: int
    first: Turn | None
    last: Turn | None
    chunks: int
    chunk_starts: list[float] = field(default_factory=list)   # seconds into `audio`
    piece_spans: list[tuple[float, float]] = field(default_factory=list)   # per piece given: (start, end) s


# ---- sentence pauses where chunks join ---------------------------------------------------

FRAME_S = 0.01
SILENCE_BELOW_PEAK_DB = 35.0      # same silence as the measurement above (10 ms frames, peak - 35 dB)
CLAUSE_PAUSE_FRACTION = 0.4       # a chunk cut at a comma/colon/semicolon (a very long sentence)
_SENTENCE_END = frozenset(".!?\u2026\u3002\uff01\uff1f")
_CLAUSE_END = frozenset(",:;\u2014\u2013\uff0c\uff1a\uff1b\u3001")
_TRAILING_MARKUP = re.compile(r"(?:\s|\[[^\[\]]*\]|</?[A-Za-z][\w-]*\b[^>]*>|<\|[^|>]*\|>|[\"'\u201d\u2019\u00bb)\]])+$")


def join_target_s(chunk_text: str, sentence_pause_s: float) -> float:
    """The silence wanted after a chunk: a sentence pause after a sentence end, a shorter one
    after a clause mark, none after a cut at a space (cues, tags and closing quotes ignored)."""
    body = _TRAILING_MARKUP.sub("", chunk_text)
    if not body:
        return 0.0
    if body[-1] in _SENTENCE_END:
        return float(sentence_pause_s)
    if body[-1] in _CLAUSE_END:
        return CLAUSE_PAUSE_FRACTION * float(sentence_pause_s)
    return 0.0


def _frame_db(audio: np.ndarray, frame: int) -> np.ndarray:
    n = len(audio) // frame
    if n == 0:
        return np.zeros(0)
    return 20 * np.log10(np.sqrt(np.mean(audio[: n * frame].reshape(n, frame) ** 2, axis=1)) + 1e-10)


def _edge_silence(audio: np.ndarray, frame: int, threshold_db: float, *, tail: bool) -> int:
    """Samples of silence at the start (or end) of audio, in whole frames."""
    db = _frame_db(audio[::-1] if tail else audio, frame)
    loud = np.nonzero(db >= threshold_db)[0]
    return int((loud[0] if loud.size else len(db)) * frame)


def join_chunks(pieces: list[np.ndarray], chunk_texts: list[str], sr: int,
                sentence_pause_s: float) -> tuple[np.ndarray, list[float]]:
    """Concatenate chunk audio, padding each join with silence up to the pause the previous
    chunk's text calls for. Returns the audio and the start time of each chunk."""
    frame = max(1, int(sr * FRAME_S))
    levels = [float(db.max()) for db in (_frame_db(p, frame) for p in pieces) if db.size]
    threshold = (max(levels) if levels else 0.0) - SILENCE_BELOW_PEAK_DB
    out: list[np.ndarray] = []
    starts: list[float] = []
    t = 0
    for i, piece in enumerate(pieces):
        if i > 0:
            target = join_target_s(chunk_texts[i - 1], sentence_pause_s)
            if target > 0:
                existing = (_edge_silence(pieces[i - 1], frame, threshold, tail=True)
                            + _edge_silence(piece, frame, threshold, tail=False))
                pad = int(round(target * sr)) - existing
                if pad > 0:
                    out.append(np.zeros(pad, dtype=np.float32))
                    t += pad
        starts.append(t / sr)
        out.append(np.asarray(piece, dtype=np.float32))
        t += len(piece)
    audio = np.concatenate(out) if out else np.zeros(0, dtype=np.float32)
    return audio, starts


_MARKUP = re.compile(r"\[[^\]]*\]|<[^>]+>")   # cues ([…]) and tags (<emphasis>); book brackets are escaped
_WORD = re.compile(r"[^\W_]")


def has_words(chunk: str) -> bool:
    """Something to say: a letter or digit (any script) once cues and tags are removed."""
    return bool(_WORD.search(_MARKUP.sub(" ", chunk)))


def speakable_chunks(chunks: list[str]) -> list[str]:
    """Join every chunk without words to the next chunk with words (or, at the end, to the one
    before), so Drama 3 is never asked to speak markup alone."""
    out: list[str] = []
    carry: list[str] = []
    for chunk in chunks:
        if has_words(chunk):
            out.append(" ".join([*carry, chunk]))
            carry = []
        else:
            carry.append(chunk)
    if carry:
        if out:
            out[-1] = " ".join([out[-1], *carry])
        else:
            out = [" ".join(carry)]
    return out


def piece_chunks(pieces: list[str], split: Callable[[str], list[str]]) -> tuple[list[str], list[int]]:
    """The chunks of each piece, split apart (a chunk never holds two pieces), and the piece each
    chunk belongs to. A piece without words gets no chunk."""
    chunks: list[str] = []
    owners: list[int] = []
    for k, piece in enumerate(pieces):
        if not has_words(piece):
            continue
        for chunk in speakable_chunks(split(piece)):
            chunks.append(chunk)
            owners.append(k)
    return chunks, owners


def piece_spans(count: int, owners: list[int], starts: list[float], ends: list[float]) -> list[tuple[float, float]]:
    """(start, end) seconds of each of `count` pieces from its chunks' spans; a piece with no
    chunk is an empty span where it stands (the end of the piece before it)."""
    spans: list[tuple[float, float]] = []
    t = 0.0
    for k in range(count):
        mine = [i for i, owner in enumerate(owners) if owner == k]
        if mine:
            spans.append((starts[mine[0]], ends[mine[-1]]))
            t = ends[mine[-1]]
        else:
            spans.append((t, t))
    return spans


def _clear_cache() -> None:
    mx.clear_cache()


def generate_unit(model, text: str, ref_samples: np.ndarray, ref_text: str, *, pinned: Turn | None,
                  previous: Turn | None, should_stop: Callable[[], bool], max_frames: int | None = None,
                  temperature: float | None = None, top_p: float | None = None, top_k: int | None = None,
                  sentence_pause_s: float = 0.0, pieces: list[str] | None = None) -> UnitAudio:
    from mlx_audio.tts.models.fish_drama3 import drama3 as d3
    from mlx_audio.tts.models.fish_drama3.chunking import split_text, validate_text

    if pieces is None:
        validate_text(text, "text")
    else:
        for piece in pieces:
            if has_words(piece):
                validate_text(piece, "text")
    sampling = (
        d3.DEFAULT_TEMPERATURE if temperature is None else temperature,
        d3.DEFAULT_TOP_K if top_k is None else top_k,
        d3.DEFAULT_TOP_P if top_p is None else top_p,
    )
    max_frames = max_frames or d3.DEFAULT_MAX_FRAMES
    voice = model._voice(ref_samples, ref_text)
    model.codec.reset_streaming_state()

    pin: Turn | None = pinned
    latest: Turn | None = previous
    first: Turn | None = None
    audio_pieces: list[np.ndarray] = []
    if pieces is None:
        chunks, owners = speakable_chunks(split_text(text)), []
    else:
        chunks, owners = piece_chunks(pieces, split_text)
    try:
        for index, chunk in enumerate(chunks):
            history: list[Turn] = []
            for turn in (pin, latest):
                if turn is not None and all(turn is not h for h in history):
                    history.append(turn)
            frames, system_rows = model.build_frames(voice.references, [t.as_history() for t in history], chunk)
            codes: list[mx.array] = []
            generator = model._frames(frames, system_rows, voice, max_frames, *sampling)
            try:
                while True:
                    if should_stop():
                        raise Preempted("an interactive request is waiting")
                    try:
                        codes.append(next(generator))
                    except StopIteration:
                        break
            finally:
                generator.close()
            if codes:
                turn = Turn(chunk, np.asarray(mx.stack(codes, axis=1), dtype=np.int32))
                if first is None:
                    first = turn
                if pin is None:
                    pin = turn
                latest = turn
            result = model._result(codes, index, time.perf_counter(), False, index == len(chunks) - 1)
            audio_pieces.append(np.asarray(result.audio, dtype=np.float32).reshape(-1))
            _clear_cache()
    finally:
        _clear_cache()
    sample_rate = int(getattr(model, "sample_rate", 44100))
    audio, starts = join_chunks(audio_pieces, chunks[: len(audio_pieces)], sample_rate, sentence_pause_s)
    spans: list[tuple[float, float]] = []
    if pieces is not None:
        ends = [start + len(piece) / sample_rate for start, piece in zip(starts, audio_pieces)]
        spans = piece_spans(len(pieces), owners, starts, ends)
    return UnitAudio(audio=audio, sample_rate=sample_rate, first=first,
                     last=latest if latest is not previous else None, chunks=len(chunks), chunk_starts=starts,
                     piece_spans=spans)


def _smoke() -> None:  # pragma: no cover - needs the real model (~77 GB)
    """Two consecutive paragraphs, the second continuing from the first; prints RTF."""
    from ..audio import encode
    from ..config import PROJECT_ROOT, load_settings
    from ..engines import make_engine

    settings = load_settings()
    voice = settings.voices[settings.server["default_voice"]]
    spec = settings.model_for(voice)
    engine = make_engine(spec, spec.local_path())
    engine.load()
    out = PROJECT_ROOT / "results" / "studio-smoke"
    out.mkdir(parents=True, exist_ok=True)
    paragraphs = [
        "Few Yosemite visitors ever see snow avalanches and fewer still know the exhilaration of riding on them. "
        "In all my mountaineering I have enjoyed only one avalanche ride.",
        "The wallowing ascent had taken nearly all day, [pause] the descent only about a minute. "
        "When the avalanche swedged and came to rest I found myself on top of the crumpled pile without bruise or scar.",
    ]
    pinned = previous = None
    for i, text in enumerate(paragraphs, 1):
        t0 = time.perf_counter()
        unit = engine.synthesize_unit(text, voice, pinned=pinned, previous=previous, should_stop=lambda: False)
        dt = time.perf_counter() - t0
        seconds = unit.audio.size / unit.sample_rate
        (out / f"unit{i}.mp3").write_bytes(encode(unit.audio, unit.sample_rate, "mp3"))
        print(f"unit {i}: {seconds:.1f}s audio in {dt:.1f}s (RTF {dt / max(seconds, 1e-6):.2f}), chunks={unit.chunks}")
        pinned = pinned or unit.first
        previous = unit.last
    engine.unload()


if __name__ == "__main__":  # pragma: no cover
    parser = argparse.ArgumentParser()
    parser.add_argument("--smoke", action="store_true")
    if parser.parse_args().smoke:
        _smoke()
