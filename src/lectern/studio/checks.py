"""Quality checks for narrated units: a Whisper transcript compared with the text."""

from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass
from difflib import SequenceMatcher
from math import gcd
from pathlib import Path

import numpy as np

from ..config import local_snapshot
from ..text_units import HAN

_TOKEN = re.compile(r"[^\W_]+(?:'[^\W_]+)*")
# Symbols a narrator speaks that the book prints ("www.gutenberg.org/ebooks" → "slash").
_SPOKEN_SYMBOLS = frozenset({"slash", "dot"})
NEAR_MIN_LETTERS = 4      # shorter words are never "nearly" the same ("the" / "a")
NEAR_RATIO = 0.75         # Lyell/Lyle, minor/miner, Illilouette/Illalouette, cañons/canyons
MIN_FAILED_WORDS = 2      # a line fails only with at least two wrong words
MAX_RUN = 5               # 6+ extra or missing words in a row: a phrase repeated, invented or skipped


def _words(text: str) -> list[str]:
    """Lower-case words with accents folded (cañon → canon) and apostrophes unified."""
    text = unicodedata.normalize("NFKD", text.replace("’", "'").replace("‘", "'"))
    text = "".join(ch for ch in text if not unicodedata.combining(ch)).lower()
    # A transcript may insert spaces between any two characters. Score Han by character.
    text = HAN.sub(r" \g<0> ", text)
    return [w for w in _TOKEN.findall(text) if w not in _SPOKEN_SYMBOLS]


def _same(a: str, b: str) -> bool:
    if a == b:
        return True
    if min(len(a), len(b)) < NEAR_MIN_LETTERS:
        return False
    return SequenceMatcher(None, a, b, autojunk=False).ratio() >= NEAR_RATIO


@dataclass(frozen=True)
class Comparison:
    """How a transcript differs from the book: `errors` word edits against `words` book words, and
    the longest runs of words heard that are not in the book / in the book but not heard."""
    errors: int
    words: int
    longest_extra: int = 0
    longest_missing: int = 0

    @property
    def wer(self) -> float:
        if not self.words:
            return 0.0 if not self.errors else 1.0
        return round(self.errors / self.words, 4)


def compare(reference: str, hypothesis: str) -> Comparison:
    """Word-level edit distance that forgives what is spelled differently but said the same: case,
    punctuation and accents; a word written as two or two as one (e-book/eBook, snow storms/
    snowstorms); spoken symbols ("slash"); and words of 4+ letters spelled almost alike (names,
    homophones). Insertions, deletions and other substitutions cost 1."""
    ref, hyp = _words(reference), _words(hypothesis)
    n, m = len(ref), len(hyp)
    inf = n + m + 1
    d = [[inf] * (m + 1) for _ in range(n + 1)]
    move = [[""] * (m + 1) for _ in range(n + 1)]   # how each cell was reached, for the runs
    for i in range(1, n + 1):
        d[i][0], move[i][0] = i, "missing"
    for j in range(1, m + 1):
        d[0][j], move[0][j] = j, "extra"
    d[0][0] = 0
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            options = [(d[i - 1][j - 1] + (0 if _same(ref[i - 1], hyp[j - 1]) else 1), "pair"),
                       (d[i - 1][j] + 1, "missing"), (d[i][j - 1] + 1, "extra")]
            # A word written as two, or two as one, must match exactly ("e"+"book" = "ebook"):
            # near-matching a pair would let "the"+"yosemite" swallow a missing "the".
            if i >= 2 and ref[i - 2] + ref[i - 1] == hyp[j - 1]:
                options.append((d[i - 2][j - 1], "two-as-one"))
            if j >= 2 and ref[i - 1] == hyp[j - 2] + hyp[j - 1]:
                options.append((d[i - 1][j - 2], "one-as-two"))
            d[i][j], move[i][j] = min(options, key=lambda o: o[0])
    runs = {"extra": 0, "missing": 0}
    i, j, run, kind = n, m, 0, ""
    while i > 0 or j > 0:
        step = move[i][j]
        run = run + 1 if step == kind else 1
        kind = step
        if step in runs:
            runs[step] = max(runs[step], run)
        i, j = {"pair": (i - 1, j - 1), "missing": (i - 1, j), "extra": (i, j - 1),
                "two-as-one": (i - 2, j - 1), "one-as-two": (i - 1, j - 2)}[step]
    return Comparison(errors=d[n][m], words=n, longest_extra=runs["extra"], longest_missing=runs["missing"])


def word_error_rate(reference: str, hypothesis: str) -> float:
    """Word errors / words in the book (see `compare` for what counts as the same word)."""
    return compare(reference, hypothesis).wer


def speech_failed(c: Comparison, threshold: float) -> bool:
    """Too many errors for the paragraph's length, and at least two wrong words (in a 3-word line
    one misheard word is 33 %, which says more about Whisper than about the narration); or a phrase
    repeated, invented or skipped (6+ extra or missing words in a row), whatever the rate."""
    too_many = c.wer > threshold and c.errors >= MIN_FAILED_WORDS
    return too_many or max(c.longest_extra, c.longest_missing) > MAX_RUN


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

    def installed(self) -> bool:
        return self.model is not None or local_snapshot(self.repo, self.revision) is not None

    def _load(self):
        if self.model is None:
            from huggingface_hub import snapshot_download
            from mlx_audio.stt.utils import load_model

            path = Path(snapshot_download(self.repo, revision=self.revision, local_files_only=True))
            self.model = load_model(str(path))
        return self.model

    def transcribe(self, audio: np.ndarray, sr: int, *, language: str = "en") -> str:
        from scipy.signal import resample_poly

        model = self._load()
        if sr != 16000:
            g = gcd(16000, sr)
            audio = resample_poly(np.asarray(audio, dtype=np.float32), 16000 // g, sr // g).astype(np.float32)
        result = model.generate(audio, language=language, condition_on_previous_text=False)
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
