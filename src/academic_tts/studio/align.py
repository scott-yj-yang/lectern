"""Word timings for narrated units, so the app can highlight the word being spoken and play
from any word.

Qwen3-ForcedAligner (0.6B, 8-bit; mlx-audio 0.6.9) times the book's own words against the
audio Drama 3 produced. Its tokenizer keeps letters, digits and apostrophes of each
whitespace-separated token and drops tokens with none (a lone dash); `word_spans` does the
same, so its items map back to character offsets in order. Times come in 80 ms steps.
"""

from __future__ import annotations

import difflib
import logging
import re
import unicodedata
from math import gcd
from pathlib import Path

import numpy as np

log = logging.getLogger("academic_tts.studio.align")

_TOKEN = re.compile(r"\S+")
MIN_WORD_S = 0.08          # the aligner's time step


def _kept(ch: str) -> bool:
    return ch == "'" or unicodedata.category(ch)[0] in "LN"


def clean_token(token: str) -> str:
    return "".join(ch for ch in token if _kept(ch))


def word_spans(text: str) -> list[tuple[int, int, str]]:
    """(start, end, cleaned) for each whitespace-separated token the aligner times; the span
    keeps attached punctuation ('"ever"', 'snow…'), tokens without letters or digits are skipped."""
    out = []
    for m in _TOKEN.finditer(text):
        cleaned = clean_token(m.group())
        if cleaned:
            out.append((m.start(), m.end(), cleaned))
    return out


def map_alignment(text: str, items: list[tuple[str, float, float]], duration_s: float | None = None) -> list[dict]:
    """The aligner's (word, start, end) items as {"start", "end", "t0", "t1"} over `text`.
    Paired in order; if the counts differ, matched on the cleaned words and unmatched ones are
    dropped. Times are made monotonic and clipped to the audio."""
    spans = word_spans(text)
    if len(items) == len(spans):
        pairs = list(zip(spans, items))
    else:
        a = [w.lower() for _, _, w in spans]
        b = [clean_token(str(it[0])).lower() for it in items]
        matcher = difflib.SequenceMatcher(a=a, b=b, autojunk=False)
        pairs = [(spans[m.a + k], items[m.b + k]) for m in matcher.get_matching_blocks() for k in range(m.size)]
        log.info("aligner returned %d words for %d in the text; %d matched", len(items), len(spans), len(pairs))
    out, floor = [], 0.0
    for (start, end, _), (_, t0, t1) in pairs:
        t0 = max(float(t0), floor)
        t1 = max(float(t1), t0)
        if duration_s is not None:
            t0, t1 = min(t0, duration_s), min(t1, duration_s)
        floor = t0
        out.append({"start": start, "end": end, "t0": round(t0, 3), "t1": round(t1, 3)})
    # Short words can collapse onto one 80 ms step: give them up to one step, never past the next word.
    for i, w in enumerate(out):
        if w["t1"] <= w["t0"]:
            limit = out[i + 1]["t0"] if i + 1 < len(out) else (duration_s if duration_s is not None else w["t0"] + MIN_WORD_S)
            if limit > w["t0"]:
                w["t1"] = round(min(w["t0"] + MIN_WORD_S, limit), 3)
    return out


def sentence_times(spans: list[tuple[int, int]], words: list[dict],
                   ranges: list[tuple[int, int, float, float]]) -> list[dict]:
    """Times of each sentence span: from its first to its last timed word; a sentence with no
    timed words is placed by character position inside its unit's (char_start, char_end, t0, t1)."""
    out = []
    for a, b in spans:
        inside = [w for w in words if a <= w["start"] < b]
        if inside:
            out.append({"start": a, "end": b, "t0": inside[0]["t0"], "t1": inside[-1]["t1"]})
            continue
        unit = next((r for r in ranges if r[0] <= a < r[1]), None)
        if unit is None:
            continue
        ca, cb, ta, tb = unit

        def at(c: int) -> float:
            return round(ta + (tb - ta) * (min(max(c, ca), cb) - ca) / max(1, cb - ca), 3)

        out.append({"start": a, "end": b, "t0": at(a), "t1": at(b)})
    return out


class Aligner:
    """Qwen3-ForcedAligner from the pinned local snapshot. Must run on the GPU worker (submit
    it as a batch job); loads lazily, about 1 GB."""

    def __init__(self, repo: str, revision: str, language: str = "English"):
        self.repo, self.revision, self.language = repo, revision, language
        self.model = None

    def _load(self):
        if self.model is None:
            from huggingface_hub import snapshot_download
            from mlx_audio.stt.utils import load_model

            path = Path(snapshot_download(self.repo, revision=self.revision, local_files_only=True))
            self.model = load_model(str(path))
        return self.model

    def align(self, audio: np.ndarray, sr: int, text: str, language: str | None = None) -> list[dict]:
        from scipy.signal import resample_poly

        model = self._load()
        audio = np.asarray(audio, dtype=np.float32)
        if sr != 16000:
            g = gcd(16000, sr)
            audio = resample_poly(audio, 16000 // g, sr // g).astype(np.float32)
        result = model.generate(audio, text=text, language=_language_name(language or self.language))
        items = [(it.text, it.start_time, it.end_time) for it in result]
        return map_alignment(text, items, duration_s=round(len(audio) / 16000, 3))

    def unload(self) -> None:
        if self.model is not None:
            import gc

            import mlx.core as mx

            self.model = None
            gc.collect()
            mx.clear_cache()


_LANGUAGES = {"en": "English", "de": "German", "fr": "French", "es": "Spanish", "it": "Italian", "pt": "Portuguese",
              "nl": "Dutch", "ru": "Russian", "ja": "Japanese", "ko": "Korean", "zh": "Chinese"}


def _language_name(code: str) -> str:
    """Book language ('en', 'en-US') to the aligner's language name; names pass through."""
    base = code.split("-")[0].lower()
    return _LANGUAGES.get(base, code if len(code) > 3 else "English")
