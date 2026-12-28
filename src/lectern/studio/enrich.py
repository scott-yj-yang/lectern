"""Enrichment: an on-device LLM decides where the narrator changes delivery.

The LLM sees numbered sentences and returns edits as JSON
`{"edits": [{"sentence": int, "kind": str, "cue": str, "phrase": str}]}`; Python applies
them as offsets over the unchanged text (`Cue`), dropping anything that would not land
exactly. Expressiveness (0-100) picks a level, which limits both the cue kinds offered
to the model (from the calibrated palette) and the number of edits (density cap).
"""

from __future__ import annotations

import hashlib
import json
import logging
import time
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

from ..text_units import HAN, reading_units
from .cues import Cue, Palette, cue_positions_valid, valid_cue_words
from .llm import LLMError
from .textmodel import Paragraph

log = logging.getLogger("lectern.studio.enrich")

PROMPT_VERSION = 2
# Timing-first (docs/superpowers/specs/2026-12-08-timing-first-expressiveness-design.md): the slider runs from
# Monotone to Slightly lively, shaped by pauses and pace. Which cues a level may use comes from the palette, which
# keeps every tone cue at "theatrical", a level the slider no longer reaches.
# level: (slider from, slider to, cues per 1,000 words at "from", at "to"); in between the density rises linearly.
LEVELS = {"monotone": (0, 20, 0, 3), "natural": (21, 60, 3, 8), "lively": (61, 100, 8, 12)}
LEVEL_TEXT = {
    "monotone": "Monotone: steady, even narration. Only a rare short pause at a strong break in thought.",
    "natural": "Natural: a calm, skilled narrator who shapes the reading with timing alone: a short pause before a "
               "turn in thought, a longer pause where the scene or the subject changes.",
    "lively": "Slightly lively: still calm, with a little more shape from timing: pauses that let a striking image "
              "or the end of a build-up land, and a slower pace for a few weighty phrases.",
}
POINT_HELP = {"pause": "a brief pause right before the phrase", "long pause": "a longer, dramatic pause before the phrase",
              "sighs": "an audible sigh before the phrase", "laughs softly": "a soft laugh before the phrase",
              "gasps": "a gasp before the phrase", "clears throat": "the narrator clears their throat"}
SPAN_HELP = {"emphasis": "stress exactly these words", "slow": "read exactly these words more slowly",
             "whisper": "whisper exactly these words", "soft": "read exactly these words softly",
             "fast": "read exactly these words faster"}
_QUOTES = str.maketrans({"’": "'", "‘": "'", "“": '"', "”": '"', "–": "-", "—": "-"})


def level_for(expressiveness: int) -> str:
    x = max(0, min(100, int(expressiveness)))
    for name, (lo, hi, _a, _b) in LEVELS.items():
        if lo <= x <= hi:
            return name
    return "lively"


def cues_per_1000(expressiveness: int) -> float:
    """How many cues per 1,000 words the slider position allows: every position counts."""
    x = max(0, min(100, int(expressiveness)))
    lo, hi, low, high = LEVELS[level_for(x)]
    return low + (high - low) * (x - lo) / max(hi - lo, 1)


@dataclass
class Window:
    paragraphs: list[Paragraph]
    context: Paragraph | None

    @property
    def words(self) -> int:
        return sum(p.words for p in self.paragraphs)

    @property
    def has_han(self) -> bool:
        return any(HAN.search(p.text) for p in self.paragraphs)

    def sentences(self) -> list[tuple[Paragraph, int, str]]:
        """(paragraph, offset of the sentence in the paragraph, sentence) in reading order."""
        out = []
        for p in self.paragraphs:
            offset = 0
            for s in p.sentences:
                start = p.text.index(s, offset)
                out.append((p, start, s))
                offset = start + len(s)
        return out


def make_windows(paragraphs: list[Paragraph], target_words: int = 1000) -> list[Window]:
    windows: list[Window] = []
    current: list[Paragraph] = []
    previous: Paragraph | None = None
    words = 0
    for p in paragraphs:
        if p.kind != "text":
            continue
        size = p.words
        if current and words + size > target_words:
            windows.append(Window(current, previous))
            previous = current[-1]
            current = []
            words = 0
        current.append(p)
        words += size
    if current:
        windows.append(Window(current, previous))
    return windows


def _allowed(settings: dict, palette: Palette) -> tuple[str, dict]:
    level = level_for(settings.get("expressiveness", 35))
    allowed = palette.allowed(level)
    kinds = (settings.get("advanced") or {}).get("allowed_kinds")
    if kinds is not None:  # an empty list means every cue type is off
        allowed = {"point": allowed["point"] if "point" in kinds else [],
                   "span": allowed["span"] if "span" in kinds else [],
                   "line": allowed["line"] and "line" in kinds}
    return level, allowed


def edit_cap(words: int, expressiveness: int) -> int:
    return int(round(words * cues_per_1000(expressiveness) / 1000))


def build_request(window: Window, settings: dict, palette: Palette) -> tuple[str, str, dict, int]:
    level, allowed = _allowed(settings, palette)
    expressiveness = int(settings.get("expressiveness", 35))
    cap = edit_cap(window.words, expressiveness) if expressiveness > 0 else 0
    kinds = (["line"] if allowed["line"] else []) + allowed["point"] + allowed["span"]
    phrase_length = "2-8 words or Chinese characters" if window.has_han else "2-8 words"
    help_lines = []
    if allowed["line"]:
        examples = ", ".join(f'"{e}"' for e in palette.line_examples[:5]) or '"with quiet wonder"'
        help_lines.append(f'- "line": how one whole sentence is spoken; cue = 1-4 plain words (e.g. {examples}); '
                          'phrase = "".')
    for name in allowed["point"]:
        help_lines.append(f'- "{name}": {POINT_HELP.get(name, name + " before the phrase")}; cue = "{name}"; '
                          f"phrase = the {phrase_length} it comes before.")
    for name in allowed["span"]:
        help_lines.append(f'- "{name}": {SPAN_HELP.get(name, name + " on exactly these words")}; cue = "{name}"; '
                          f"phrase = those {phrase_length}.")
    system = (
        "You direct an audiobook narrator: the Fish Audio Drama 3 text-to-speech model, one voice for the whole book. "
        "You shape the reading with timing: you mark where the narrator pauses or slows down by returning edits. "
        "You never change, add or remove any word of the book.\n\nEdit kinds you may use:\n" + "\n".join(help_lines)
        + "\n\nRules:\n"
        "1. phrase must be copied exactly, character for character, from that numbered sentence.\n"
        f"2. Use at most {cap} edits in total; fewer, well-placed edits are better than many.\n"
        "3. Put cues where a skilled narrator lets the reading breathe: a turn in thought, a change of scene, a "
        "striking image, the end of a build-up. Leave plain description plain.\n"
        "4. Never add emotion or change the tone of voice: the narrator stays calm and even; only the timing changes.\n"
        "5. No brackets, parentheses or quotation marks inside cue.\n"
        f"6. Expressiveness: {LEVEL_TEXT[level]}\n"
        "7. Follow the listener's direction where these edit kinds can serve it.\n"
        "Return only the JSON object."
    )
    if window.has_han:
        system += "\nCopy Chinese phrases verbatim, without adding spaces, translating or changing script."
    numbered = "\n".join(f"[{i}] {s}" for i, (_p, _o, s) in enumerate(window.sentences(), 1))
    direction = (settings.get("direction") or "").strip() or "(none)"
    context = f"Context, already read (do not edit):\n{window.context.text}\n\n" if window.context else ""
    user = f"Listener's direction: {direction}\n\n{context}Sentences:\n{numbered}"
    schema = {"type": "object", "required": ["edits"], "properties": {"edits": {
        "type": "array", "maxItems": max(cap, 1),
        "items": {"type": "object", "required": ["sentence", "kind", "cue", "phrase"], "properties": {
            "sentence": {"type": "integer"}, "kind": {"type": "string", "enum": kinds or ["none"]},
            "cue": {"type": "string"}, "phrase": {"type": "string"}}}}}}
    return system, user, schema, cap


@dataclass
class EnrichedWindow:
    cues: dict[str, list[Cue]]
    dropped: list[tuple[dict, str]] = field(default_factory=list)
    requested: int = 0


def _find_once(sentence: str, phrase: str) -> int:
    """Offset of phrase in sentence if it occurs exactly once (curly/straight quotes and
    dashes treated as equal; the substitution keeps lengths, so offsets map back)."""
    if not phrase.strip():
        return -1
    for hay, needle in ((sentence, phrase), (sentence.translate(_QUOTES), phrase.translate(_QUOTES))):
        if hay.count(needle) == 1:
            return hay.index(needle)
    return -1


def apply_edits(window: Window, edits: list[dict], palette: Palette, level: str, cap: int,
                allowed: dict | None = None) -> EnrichedWindow:
    allowed = allowed or palette.allowed(level)
    sentences = window.sentences()
    order = {p.id: i for i, p in enumerate(window.paragraphs)}
    result = EnrichedWindow({p.id: [] for p in window.paragraphs}, requested=len(edits))
    accepted: list[tuple[dict, Paragraph, Cue]] = []
    for edit in edits:
        try:
            n = int(edit.get("sentence", 0))
        except (TypeError, ValueError):
            n = 0
        if not 1 <= n <= len(sentences):
            result.dropped.append((edit, "unknown sentence"))
            continue
        paragraph, s_start, sentence = sentences[n - 1]
        kind = str(edit.get("kind", "")).strip().lower()
        cue_text = str(edit.get("cue", "")).strip()
        phrase = str(edit.get("phrase", "")).strip()
        if kind == "line" and allowed["line"]:
            if not valid_cue_words(cue_text) or len(cue_text.split()) > 4:
                result.dropped.append((edit, "invalid cue words"))
                continue
            cue = Cue("line", cue_text.lower(), s_start, s_start)
        elif kind in allowed["point"] or kind in allowed["span"]:
            at = _find_once(sentence, phrase)
            if at < 0:
                result.dropped.append((edit, "phrase not found exactly once"))
                continue
            start = s_start + at
            if kind in allowed["point"]:
                cue = Cue("point", kind, start, start)
            else:
                cue = Cue("span", kind, start, start + len(phrase))
                if not 1 <= reading_units(paragraph.text[cue.start:cue.end]) <= 12:
                    result.dropped.append((edit, "invalid cue words"))
                    continue
        else:
            result.dropped.append((edit, "kind not allowed"))
            continue
        existing = [c for _e, p, c in accepted if p.id == paragraph.id]
        if cue_positions_valid(paragraph.text, existing + [cue]):
            result.dropped.append((edit, "overlaps another cue"))
            continue
        accepted.append((edit, paragraph, cue))
    accepted.sort(key=lambda item: (order[item[1].id], item[2].start))
    for edit, paragraph, cue in accepted[:max(cap, 0)]:
        result.cues[paragraph.id].append(cue)
    for edit, _p, _c in accepted[max(cap, 0):]:
        result.dropped.append((edit, "over density cap"))
    for cues in result.cues.values():
        cues.sort(key=lambda c: (c.start, c.kind != "line"))
    return result


class Enricher:
    def __init__(self, llm, palette: Palette, cache_dir: Path):
        self.llm = llm
        self.palette = palette
        self.cache_dir = Path(cache_dir)
        self.cache_dir.mkdir(parents=True, exist_ok=True)
        self.stats = {"windows": 0, "cached": 0, "skipped": 0, "requested": 0, "dropped": 0, "tokens": 0, "seconds": 0.0}

    def _key(self, window: Window, settings: dict) -> str:
        level, allowed = _allowed(settings, self.palette)
        material = {"texts": [p.text for p in window.paragraphs], "context": window.context.text if window.context else "",
                    "level": level, "expressiveness": int(settings.get("expressiveness", 35)),
                    "direction": (settings.get("direction") or "").strip(), "allowed": allowed,
                    "palette": self.palette.to_json(), "prompt": PROMPT_VERSION,
                    "model": getattr(self.llm, "model_key", "")}
        if window.has_han:
            # Old windows used whitespace counts and English sentence boundaries.
            material["han"] = 1
            material["ids"] = [p.id for p in window.paragraphs]
        return hashlib.sha256(json.dumps(material, sort_keys=True).encode()).hexdigest()

    def pending(self, windows: list[Window], settings: dict) -> list[Window]:
        """Windows that would need an LLM call (not cached, and the level allows cues)."""
        level, allowed = _allowed(settings, self.palette)
        kinds = (["line"] if allowed["line"] else []) + allowed["point"] + allowed["span"]
        if not kinds:
            return []
        if int(settings.get("expressiveness", 35)) <= 0:
            return []  # 0 = the plain read: no cues, no LLM
        return [w for w in windows if edit_cap(w.words, int(settings.get("expressiveness", 35))) > 0
                and not (self.cache_dir / f"{self._key(w, settings)}.json").exists()]

    def _smaller(self, window: Window, settings: dict, cap: int) -> dict[str, list[Cue]]:
        """Drop read-only context first. Bisect oversized input without changing job batches."""
        ps = window.paragraphs
        if window.context:
            return self._one(Window(ps, None), settings)
        if len(ps) > 1:
            mid = len(ps) // 2
            out = self._one(Window(ps[:mid], None), settings) | self._one(Window(ps[mid:], None), settings)
            # Rounding the two halves independently can otherwise exceed the original cap.
            for p in ps:
                out[p.id] = out[p.id][:cap]
                cap -= len(out[p.id])
            return out
        p, = ps
        mid = len(p.text) // 2
        if not mid:
            raise LLMError("context", "No room for text in the LLM context. Shorten the direction or increase llm_context.")
        # Prefer a nearby sentence break. Even a single unpunctuated run must make progress.
        cuts = [a for a, _ in p.sentence_spans if mid // 2 < a < mid + mid // 2]
        cut = min(cuts, key=lambda a: abs(a - mid), default=mid)
        cues = []
        for offset, part in ((0, p.text[:cut]), (cut, p.text[cut:])):
            sub = Window([Paragraph(p.id, p.kind, part)], None)
            for c in self._one(sub, settings)[p.id]:
                cues.append(Cue(c.kind, c.name, offset + c.start, offset + c.end))
        return {p.id: cues[:cap]}

    def _one(self, window: Window, settings: dict) -> dict[str, list[Cue]]:
        if int(settings.get("expressiveness", 35)) <= 0:
            self.stats["skipped"] += 1
            return {p.id: [] for p in window.paragraphs}  # the plain read, whatever is cached
        key = self._key(window, settings)
        path = self.cache_dir / f"{key}.json"
        if path.exists():
            self.stats["cached"] += 1
            data = json.loads(path.read_text())
            return {pid: [Cue.from_json(c) for c in cues] for pid, cues in data["cues"].items()}
        level, allowed = _allowed(settings, self.palette)
        system, user, schema, cap = build_request(window, settings, self.palette)
        kinds = (["line"] if allowed["line"] else []) + allowed["point"] + allowed["span"]
        if cap <= 0 or not kinds:
            self.stats["skipped"] += 1
            return {p.id: [] for p in window.paragraphs}
        max_tokens = max(400, 60 * cap + 200)
        # UTF-8 bytes upper-bound byte-level BPE tokens, even for rare ideographs. Count
        # numbering, instructions and previous context too, with headroom for chat framing.
        context = getattr(self.llm, "context", 16384)
        if len(system.encode()) + len(user.encode()) + max_tokens + 512 > context:
            return self._smaller(window, settings, cap)
        t0 = time.monotonic()
        edits, usage = None, {}
        for attempt, temperature in enumerate((0.3, 0.1)):
            try:
                data, usage = self.llm.chat_json(system, user, schema, max_tokens=max_tokens,
                                                 temperature=temperature)
                edits = data.get("edits") if isinstance(data, dict) else None
                if isinstance(edits, list):
                    break
                edits = None
            except LLMError as exc:
                if exc.reason == "context":
                    return self._smaller(window, settings, cap)
                if exc.reason != "bad_output":
                    raise
                log.warning("enrichment window gave bad output (attempt %d)", attempt + 1)
        result = apply_edits(window, edits or [], self.palette, level, cap, allowed)
        self.stats["seconds"] += time.monotonic() - t0
        self.stats["tokens"] += int(usage.get("completion_tokens") or 0)
        self.stats["requested"] += result.requested
        self.stats["dropped"] += len(result.dropped)
        out = result.cues
        if edits is not None:
            payload = {"cues": {pid: [c.to_json() for c in cues] for pid, cues in out.items()},
                       "requested": result.requested, "dropped": [[e, r] for e, r in result.dropped]}
            tmp = path.with_suffix(".tmp")
            tmp.write_text(json.dumps(payload))
            tmp.replace(path)
        return out

    def enrich_windows(self, windows: list[Window], settings: dict, *, parallel: int = 4,
                       should_stop: Callable[[], bool] = lambda: False,
                       on_window: Callable[[int, int], None] | None = None) -> dict[str, list[Cue]]:
        out: dict[str, list[Cue]] = {}
        total, done = len(windows), 0
        pending = list(windows)
        with ThreadPoolExecutor(max(1, parallel)) as pool:
            running = set()
            while pending or running:
                while pending and len(running) < max(1, parallel) and not should_stop():
                    running.add(pool.submit(self._one, pending.pop(0), settings))
                if not running:
                    break
                finished, running = wait(running, return_when=FIRST_COMPLETED)
                for fut in finished:
                    out.update(fut.result())  # re-raises LLMError (e.g. the LLM was unloaded for Zotero)
                    done += 1
                    self.stats["windows"] += 1
                    if on_window:
                        on_window(done, total)
        return out

    def enrich(self, paragraphs: list[Paragraph], settings: dict, *, parallel: int = 4,
               should_stop: Callable[[], bool] = lambda: False,
               on_window: Callable[[int, int], None] | None = None) -> dict[str, list[Cue]]:
        return self.enrich_windows(make_windows(paragraphs), settings, parallel=parallel, should_stop=should_stop,
                                   on_window=on_window)


def cue_density(cues: dict[str, list[Cue]], words: int) -> float:
    n = sum(len(v) for v in cues.values())
    return round(n * 1000 / words, 1) if words else 0.0

