"""Drama 3 cues for book text (docs/DRAMA3-CUES.md).

A cue is stored as an offset into the paragraph's *unchanged* text, so the book's words
can never be altered by enrichment. Rendering to Drama 3 syntax happens only when a unit
is synthesized: the book's own brackets are escaped first (read as text, never as cues),
then `[line style] `, `[point] ` and `<span>…</span>` markers are inserted.
"""

from __future__ import annotations

import re
import tomllib
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Literal

LEVEL_ORDER = ["monotone", "natural", "lively", "theatrical"]
_WORDS = re.compile(r"^[A-Za-z][A-Za-z' ,\-]*$")
# Our own markers in rendered text (book brackets are escaped before cues are inserted).
_MARKER = re.compile(r"\[[^\[\]\n]{1,60}\]|</?[a-z][a-z \-]{0,30}>")


@dataclass(frozen=True)
class Cue:
    kind: Literal["line", "point", "span"]
    name: str
    start: int
    end: int

    def to_json(self) -> dict:
        return {"kind": self.kind, "name": self.name, "start": self.start, "end": self.end}

    @classmethod
    def from_json(cls, d: dict) -> "Cue":
        return cls(d["kind"], d["name"], int(d["start"]), int(d["end"]))


@dataclass
class Palette:
    version: int
    calibrated: bool
    point: dict[str, str]
    span: dict[str, str]
    line_free_form: bool
    line_min_level: str
    line_examples: list[str] = field(default_factory=list)
    notes: dict[str, str] = field(default_factory=dict)

    def allowed(self, level: str) -> dict:
        rank = LEVEL_ORDER.index(level)
        ok = lambda min_level: LEVEL_ORDER.index(min_level) <= rank  # noqa: E731
        return {"point": [n for n, lv in self.point.items() if ok(lv)],
                "span": [n for n, lv in self.span.items() if ok(lv)],
                "line": self.line_free_form and ok(self.line_min_level)}

    def to_json(self) -> dict:
        return {"version": self.version, "calibrated": self.calibrated, "point": list(self.point),
                "span": list(self.span), "point_levels": self.point, "span_levels": self.span,
                "line": {"free_form": self.line_free_form, "min_level": self.line_min_level,
                         "examples": self.line_examples}}


def load_palette(path: Path) -> Palette:
    with open(path, "rb") as fh:
        d = tomllib.load(fh)
    line = d.get("line", {})
    return Palette(version=int(d.get("version", 1)), calibrated=bool(d.get("calibrated", False)),
                   point=dict(d.get("point", {})), span=dict(d.get("span", {})),
                   line_free_form=bool(line.get("free_form", False)), line_min_level=line.get("min_level", "natural"),
                   line_examples=list(line.get("examples", [])), notes=dict(d.get("notes", {})))


def valid_cue_words(name: str) -> bool:
    """1-5 plain words (letters, spaces, hyphens, apostrophes, commas)."""
    return bool(name) and bool(_WORDS.match(name)) and 1 <= len(name.split()) <= 5


def escape_book_text(text: str) -> str:
    """Same length as the input, so cue offsets stay valid: square brackets become
    parentheses, and angle brackets touching a letter, '|' or '/' become ‹ › (a '<' between
    numbers is left for the normalizer, which says 'less than')."""
    out = list(text.replace("[", "(").replace("]", ")"))
    for i, ch in enumerate(out):
        if ch in "<>":
            near = (text[i - 1] if i else " ") + (text[i + 1] if i + 1 < len(text) else " ")
            if any(c.isalpha() or c in "|/" for c in near):
                out[i] = "‹" if ch == "<" else "›"
    return "".join(out)


def render_tts_text(text: str, cues: list[Cue]) -> str:
    events: list[tuple[int, int, str]] = []
    for cue in cues:
        if cue.kind == "line":
            events.append((cue.start, 1, f"[{cue.name}] "))
        elif cue.kind == "point":
            events.append((cue.start, 2, f"[{cue.name}] "))
        else:
            events.append((cue.start, 3, f"<{cue.name}>"))
            events.append((cue.end, 0, f"</{cue.name}>"))
    events.sort(key=lambda e: (e[0], e[1]))
    escaped = escape_book_text(text)
    out, pos = [], 0
    for offset, _order, marker in events:
        out.append(escaped[pos:offset])
        out.append(marker)
        pos = offset
    out.append(escaped[pos:])
    return "".join(out)


def cue_positions_valid(text: str, cues: list[Cue]) -> list[str]:
    """Reasons the cue set cannot be rendered cleanly (empty list = fine)."""
    problems = []
    spans = sorted((c for c in cues if c.kind == "span"), key=lambda c: c.start)
    for a, b in zip(spans, spans[1:]):
        if b.start < a.end:
            problems.append(f"spans overlap: {a.name}@{a.start}-{a.end} and {b.name}@{b.start}-{b.end}")
    for c in cues:
        if not (0 <= c.start <= c.end <= len(text)):
            problems.append(f"{c.kind} {c.name} out of range")
        if c.kind == "span" and c.start == c.end:
            problems.append(f"empty span {c.name}")
        if c.kind == "point" and any(s.start < c.start < s.end for s in spans):
            problems.append(f"point {c.name}@{c.start} inside a span")
    lines = [c.start for c in cues if c.kind == "line"]
    if len(lines) != len(set(lines)):
        problems.append("two line styles on one sentence")
    return problems


def normalize_protected(tts_text: str, fn: Callable[[str], str]) -> str:
    """Apply a text normalizer to everything except our cue markers, keeping the
    whitespace around each piece (normalizers may strip it)."""
    out, pos = [], 0
    for m in _MARKER.finditer(tts_text):
        out.append(_apply(tts_text[pos:m.start()], fn))
        out.append(m.group(0))
        pos = m.end()
    out.append(_apply(tts_text[pos:], fn))
    return "".join(out)


def _apply(piece: str, fn: Callable[[str], str]) -> str:
    if not piece.strip():
        return piece
    lead = piece[: len(piece) - len(piece.lstrip())]
    trail = piece[len(piece.rstrip()):]
    return lead + fn(piece.strip()) + trail
