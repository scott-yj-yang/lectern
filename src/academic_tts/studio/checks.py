"""Quality checks for narrated units: a Whisper transcript compared with the text."""

from __future__ import annotations

import re
import unicodedata
from math import gcd
from pathlib import Path

import numpy as np

_TOKEN = re.compile(r"[a-z0-9]+(?:'[a-z0-9]+)*")


def _words(text: str) -> list[str]:
    text = unicodedata.normalize("NFKC", text).lower().replace("’", "'").replace("‘", "'")
    return _TOKEN.findall(text)


def word_error_rate(reference: str, hypothesis: str) -> float:
    """Word-level Levenshtein distance / reference length (punctuation and case ignored)."""
    ref, hyp = _words(reference), _words(hypothesis)
    if not ref:
        return 0.0 if not hyp else 1.0
    prev = list(range(len(hyp) + 1))
    for i, r in enumerate(ref, 1):
        cur = [i] + [0] * len(hyp)
        for j, h in enumerate(hyp, 1):
            cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (r != h))
        prev = cur
    return round(prev[-1] / len(ref), 4)


def transcript_from_segments(segments: list[dict], duration_s: float, margin_s: float = 0.25) -> str:
    """Join Whisper segments, dropping any that start at or after the end of the clip: Whisper
    invents text on the zero padding of its last 30 s window (observed 2026-12-04: segments at
    69.2-97.8 s for a 69.4 s clip turned a correct narration into WER 0.30)."""
    keep = [s["text"].strip() for s in segments if float(s.get("start", 0.0)) < duration_s - margin_s]
    return " ".join(t for t in keep if t)


class Checker:
    """Whisper large-v3-turbo from the pinned local snapshot. Must run on the GPU worker
    (submit it as a batch job); loads lazily, about 1.6 GB."""

    def __init__(self, repo: str, revision: str):
        self.repo, self.revision = repo, revision
        self.model = None

    def _load(self):
        if self.model is None:
            from huggingface_hub import snapshot_download
            from mlx_audio.stt.utils import load_model

            path = Path(snapshot_download(self.repo, revision=self.revision, local_files_only=True))
            self.model = load_model(str(path))
        return self.model

    def transcribe(self, audio: np.ndarray, sr: int) -> str:
        from scipy.signal import resample_poly

        model = self._load()
        if sr != 16000:
            g = gcd(16000, sr)
            audio = resample_poly(np.asarray(audio, dtype=np.float32), 16000 // g, sr // g).astype(np.float32)
        result = model.generate(audio, language="en", condition_on_previous_text=False)
        segments = getattr(result, "segments", None)
        if not segments:
            return result.text.strip()
        return transcript_from_segments(segments, len(audio) / 16000)

    def unload(self) -> None:
        if self.model is not None:
            import gc

            import mlx.core as mx

            self.model = None
            gc.collect()
            mx.clear_cache()
