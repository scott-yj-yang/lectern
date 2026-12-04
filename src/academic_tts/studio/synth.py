"""Drama 3 generation of one book unit (a paragraph or part of one), built for long-form
narration on the batch lane:

* **Preemptible**: `should_stop()` is checked before every frame (~46 ms of audio); when
  it turns true the generation is abandoned and `Preempted` is raised, so Zotero never
  waits behind book work.
* **Continuous across paragraphs**: mlx-audio's `Model.generate` gives each chunk the first
  chunk ("pinned") and the previous chunk of the *same call* as history. Here the caller
  passes the chapter's pinned turn and the previous unit's last turn, so voice and
  prosody carry from paragraph to paragraph exactly as they do inside one text.

This mirrors `mlx_audio.tts.models.fish_drama3.drama3.Model.generate` (mlx-audio 0.6.9);
re-verify it whenever that pinned version changes.
"""

from __future__ import annotations

import argparse
import time
from dataclasses import dataclass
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


def _clear_cache() -> None:
    mx.clear_cache()


def generate_unit(model, text: str, ref_samples: np.ndarray, ref_text: str, *, pinned: Turn | None,
                  previous: Turn | None, should_stop: Callable[[], bool], max_frames: int | None = None,
                  temperature: float | None = None, top_p: float | None = None, top_k: int | None = None) -> UnitAudio:
    from mlx_audio.tts.models.fish_drama3 import drama3 as d3
    from mlx_audio.tts.models.fish_drama3.chunking import split_text, validate_text

    validate_text(text, "text")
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
    pieces: list[np.ndarray] = []
    chunks = split_text(text)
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
            pieces.append(np.asarray(result.audio, dtype=np.float32).reshape(-1))
            _clear_cache()
    finally:
        _clear_cache()
    audio = np.concatenate(pieces) if pieces else np.zeros(0, dtype=np.float32)
    sample_rate = int(getattr(model, "sample_rate", 44100))
    return UnitAudio(audio=audio, sample_rate=sample_rate, first=first,
                     last=latest if latest is not previous else None, chunks=len(chunks))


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
