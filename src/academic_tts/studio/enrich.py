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

from .cues import Cue, Palette, cue_positions_valid, valid_cue_words
from .llm import LLMError
from .textmodel import Paragraph

log = logging.getLogger("academic_tts.studio.enrich")

PROMPT_VERSION = 1
# level: (slider from, slider to, cues per 1,000 words low, high)
LEVELS = {"monotone": (0, 15, 0, 4), "natural": (16, 40, 4, 10), "lively": (41, 70, 10, 20),
          "theatrical": (71, 100, 20, 35)}
LEVEL_TEXT = {
    "monotone": "Monotone: steady, even narration. Only rare short pauses at strong breaks in thought.",
    "natural": "Natural: a calm, skilled human narrator. Occasional pauses, stress on a few key words, gentle "
               "shifts of tone where the mood clearly changes.",
    "lively": "Lively: an engaged storyteller. Clear mood shifts, excitement that builds in action and settles "
              "after, emphasis and changes of pace where the prose invites them.",
    "theatrical": "Theatrical: a dramatic performance. Strong emotion, audible reactions (sighs, soft laughs) "
                  "where the text invites them, whispers for hushed or secret moments.",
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
    return "theatrical"


@dataclass
class Window:
    paragraphs: list[Paragraph]
    context: Paragraph | None

    @property
    def words(self) -> int:
        return sum(p.words for p in self.paragraphs)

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
    for p in paragraphs:
        if p.kind != "text":
            continue
        if current and sum(q.words for q in current) + p.words > target_words:
            windows.append(Window(current, previous))
            previous = current[-1]
            current = []
        current.append(p)
    if current:
        windows.append(Window(current, previous))
    return windows


def _allowed(settings: dict, palette: Palette) -> tuple[str, dict]:
    level = level_for(settings.get("expressiveness", 35))
    allowed = palette.allowed(level)
    kinds = (settings.get("advanced") or {}).get("allowed_kinds")
    if kinds:
        allowed = {"point": allowed["point"] if "point" in kinds else [],
                   "span": allowed["span"] if "span" in kinds else [],
                   "line": allowed["line"] and "line" in kinds}
    return level, allowed


def edit_cap(words: int, level: str) -> int:
    return int(round(words * LEVELS[level][3] / 1000))


def build_request(window: Window, settings: dict, palette: Palette) -> tuple[str, str, dict, int]:
    level, allowed = _allowed(settings, palette)
    cap = edit_cap(window.words, level) if int(settings.get("expressiveness", 35)) > 0 else 0
    kinds = (["line"] if allowed["line"] else []) + allowed["point"] + allowed["span"]
    help_lines = []
    if allowed["line"]:
        examples = ", ".join(f'"{e}"' for e in palette.line_examples[:5]) or '"with quiet wonder"'
        help_lines.append(f'- "line": how one whole sentence is spoken; cue = 1-4 plain words (e.g. {examples}); '
                          'phrase = "".')
    for name in allowed["point"]:
        help_lines.append(f'- "{name}": {POINT_HELP.get(name, name + " before the phrase")}; cue = "{name}"; '
                          "phrase = the 2-8 words it comes before.")
    for name in allowed["span"]:
        help_lines.append(f'- "{name}": {SPAN_HELP.get(name, name + " on exactly these words")}; cue = "{name}"; '
                          "phrase = those 2-8 words.")
    system = (
        "You direct an audiobook narrator: the Fish Audio Drama 3 text-to-speech model, one voice for the whole book. "
        "You mark where and how the narrator changes delivery by returning edits. You never change, add or remove "
        "any word of the book.\n\nEdit kinds you may use:\n" + "\n".join(help_lines) + "\n\nRules:\n"
        "1. phrase must be copied exactly, character for character, from that numbered sentence.\n"
        f"2. Use at most {cap} edits in total; fewer, well-placed edits are better than many.\n"
        "3. Put cues where a skilled human narrator would naturally change delivery: a turn in the story, a striking "
        "image, a moment of danger or awe, the end of a build-up. Leave plain description plain.\n"
        "4. No brackets, parentheses or quotation marks inside cue.\n"
        f"5. Expressiveness: {LEVEL_TEXT[level]}\n"
        "6. Follow the listener's direction when it does not conflict with these rules.\n"
        "Return only the JSON object."
    )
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
                if not 1 <= len(paragraph.text[cue.start:cue.end].split()) <= 12:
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
        return hashlib.sha256(json.dumps(material, sort_keys=True).encode()).hexdigest()

    def pending(self, windows: list[Window], settings: dict) -> list[Window]:
        """Windows that would need an LLM call (not cached, and the level allows cues)."""
        level, allowed = _allowed(settings, self.palette)
        kinds = (["line"] if allowed["line"] else []) + allowed["point"] + allowed["span"]
        if not kinds:
            return []
        if int(settings.get("expressiveness", 35)) <= 0:
            return []  # 0 = the plain read: no cues, no LLM
        return [w for w in windows if edit_cap(w.words, level) > 0
                and not (self.cache_dir / f"{self._key(w, settings)}.json").exists()]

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
        t0 = time.monotonic()
        edits, usage = None, {}
        for attempt, temperature in enumerate((0.3, 0.1)):
            try:
                data, usage = self.llm.chat_json(system, user, schema, max_tokens=max(400, 60 * cap + 200),
                                                 temperature=temperature)
                edits = data.get("edits") if isinstance(data, dict) else None
                if isinstance(edits, list):
                    break
                edits = None
            except LLMError as exc:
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

