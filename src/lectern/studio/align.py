"""Word timings for narrated units, so the app can highlight the word being spoken and play
from any word.

Qwen3-ForcedAligner (0.6B, 8-bit; mlx-audio 0.6.9) times the book's own words against the
audio Drama 3 produced. Its items are the text's letters, digits and apostrophes in order,
one item per Han character in Chinese and roughly one per whitespace-separated word
elsewhere, so they map back to character offsets by walking the text. Times come in 80 ms steps.
"""

from __future__ import annotations

import difflib
import logging
import re
import unicodedata
from math import gcd
from pathlib import Path

import numpy as np

log = logging.getLogger("lectern.studio.align")

_TOKEN = re.compile(r"\S+")
MIN_WORD_S = 0.08          # the aligner's time step
TIMING_REV = 2             # revision of the item mapping; see `needs_timing`
# The aligner's own Han ranges (its is_cjk_char); text_units.HAN is wider and would not match.
_HAN = ((0x4E00, 0x9FFF), (0x3400, 0x4DBF), (0x20000, 0x2A6DF), (0x2A700, 0x2B73F), (0x2B740, 0x2B81F),
        (0x2B820, 0x2CEAF), (0xF900, 0xFAFF))
_KANA = re.compile("[\u3040-\u30ff\u31f0-\u31ff\uff66-\uff9f]")


def _kept(ch: str) -> bool:
    return ch == "'" or unicodedata.category(ch)[0] in "LN"


def clean_token(token: str) -> str:
    return "".join(ch for ch in token if _kept(ch))


def _is_han(ch: str) -> bool:
    return any(lo <= ord(ch) <= hi for lo, hi in _HAN)


def word_spans(text: str) -> list[tuple[int, int, str]]:
    """(start, end, cleaned) for each word of the text. A whitespace-separated token without Han is
    one word, its span keeping attached punctuation ('"ever"', 'snow…'). In a token with Han, each
    Han character is a word and so is each run between them, without the outer punctuation. Tokens
    without letters or digits are skipped."""
    out = []
    for m in _TOKEN.finditer(text):
        token = m.group()
        if not any(map(_is_han, token)):
            cleaned = clean_token(token)
            if cleaned:
                out.append((m.start(), m.end(), cleaned))
            continue
        run: list[int] = []      # kept positions since the last Han character

        def flush():
            if run:
                out.append((run[0], run[-1] + 1, clean_token(text[run[0]:run[-1] + 1])))
                run.clear()

        for i, ch in enumerate(token, m.start()):
            if _is_han(ch):
                flush()
                out.append((i, i + 1, ch))
            elif _kept(ch):
                run.append(i)
        flush()
    return out


def _reach(text: str) -> dict[int, tuple[int, int]]:
    """For each kept character, in text order: where a span starting at it starts and where a span
    ending at it ends. Outside tokens with Han these take in the attached punctuation."""
    out = {}
    for m in _TOKEN.finditer(text):
        kept = [i for i in range(*m.span()) if _kept(text[i])]
        if any(_is_han(text[i]) for i in kept):
            out.update((i, (i, i + 1)) for i in kept)
        else:
            for i, start, end in zip(kept, [m.start(), *kept[1:]], [*kept[1:], m.end()]):
                out[i] = (start, end)
    return out


def _walk(text: str, items: list[tuple[str, float, float]]) -> list[tuple] | None:
    """Each item paired with the span of the next characters of the text, or None if the items'
    characters are not the text's."""
    reach = _reach(text)
    at = list(reach)
    words = [clean_token(str(it[0])) for it in items]
    if "".join(words) != "".join(text[i] for i in at):
        return None
    pairs, n = [], 0
    for word, item in zip(words, items):
        if word:
            pairs.append(((reach[at[n]][0], reach[at[n + len(word) - 1]][1]), item))
            n += len(word)
    return pairs


def map_alignment(text: str, items: list[tuple[str, float, float]], duration_s: float | None = None) -> list[dict]:
    """The aligner's (word, start, end) items as {"start", "end", "t0", "t1"} over `text`.
    Each item takes the next characters of the text; if the items' characters differ from the
    text's, they are matched on whole words and unmatched ones are dropped. Times are made
    monotonic and clipped to the audio."""
    pairs = _walk(text, items)
    if pairs is None:
        spans = word_spans(text)
        a = [w.lower() for _, _, w in spans]
        b = [clean_token(str(it[0])).lower() for it in items]
        matcher = difflib.SequenceMatcher(a=a, b=b, autojunk=False)
        pairs = [(spans[m.a + k][:2], items[m.b + k]) for m in matcher.get_matching_blocks() for k in range(m.size)]
        log.info("aligner returned %d words for %d in the text; %d matched", len(items), len(spans), len(pairs))
    out, floor = [], 0.0
    for (start, end), (_, t0, t1) in pairs:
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


def needs_timing(text: str, meta: dict | None) -> bool:
    """Whether a unit should be aligned: it has words and either no timings yet, or timings from an
    older TIMING_REV that cover under half of its letters and digits."""
    total = len(clean_token(text))
    if not total:
        return False
    words = (meta or {}).get("word_times")
    if words is None:
        return True
    covered = sum(len(clean_token(text[start:end])) for start, end, *_ in words)
    return meta.get("timing_rev", 0) < TIMING_REV and covered * 2 < total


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
        result = model.generate(audio, text=text, language=_language_name(language or self.language, text))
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
              "nl": "Dutch", "ru": "Russian", "ja": "Japanese", "ko": "Korean", "zh": "Chinese", "zho": "Chinese",
              "chi": "Chinese", "cmn": "Chinese", "yue": "Cantonese"}


def _language_name(code: str, text: str = "") -> str:
    """Book language ('en', 'en-US', 'zh_CN') to the aligner's language name; names pass through.
    Text that is at least half Han with no kana is Chinese whatever the code says, unless the code
    is Japanese, Korean or Cantonese."""
    base = code.replace("_", "-").split("-")[0].lower()
    name = _LANGUAGES.get(base, code if len(code) > 3 else "English")
    kept = clean_token(text)
    mostly_han = kept and sum(map(_is_han, kept)) * 2 >= len(kept) and not _KANA.search(kept)
    if mostly_han and name not in ("Japanese", "Korean", "Cantonese"):
        return "Chinese"
    return name
