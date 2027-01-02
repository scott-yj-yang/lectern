"""The book as the Studio sees it: sections (chapters, front/back matter) made of
paragraphs whose text is never changed after ingest (cues are stored as offsets)."""

from __future__ import annotations

import logging
import re
from dataclasses import dataclass, field
from functools import cached_property
from typing import Literal

from ..text_units import han_and_words
from .sentences import split_sentences

log = logging.getLogger("lectern.studio.textmodel")

# The narration paces behind every estimate, pauses included, as measured on finished renders (results/NARRATION_PACE.md).
WORDS_PER_MINUTE = 117         # English; every language but Chinese
HAN_PER_MINUTE = 183           # Chinese: characters
MIN_MEASURED_S = 600           # finished chapters shorter than this together say little about a book's own pace


def sentence_spans(text: str, sentences: list[str]) -> list[tuple[int, int]]:
    """Where each sentence is in `text`, in order: (start, end) offsets. ValueError when one isn't there."""
    spans, offset = [], 0
    for s in sentences:
        start = text.index(s, offset)
        spans.append((start, start + len(s)))
        offset = start + len(s)
    return spans


@dataclass
class Paragraph:
    id: str
    kind: Literal["text", "heading", "subheading"]
    text: str

    @cached_property
    def sentences(self) -> list[str]:
        return split_sentences(self.text)

    @cached_property
    def units(self) -> tuple[int, int]:
        """(Han characters, other words)"""
        return han_and_words(self.text)

    @property
    def words(self) -> int:
        return sum(self.units)

    @cached_property
    def sentence_spans(self) -> list[tuple[int, int]]:
        """The sentences as they are timed, shown and chosen: (start, end) offsets into `text`. A
        heading (or a paragraph whose sentences can't be found in it) is one sentence; an empty
        paragraph has none. Passage sentence bounds index this list."""
        if not self.text:
            return []
        if self.kind == "text" and self.sentences:
            try:
                return sentence_spans(self.text, self.sentences)
            except ValueError:
                log.warning("paragraph %s: sentences not found in its text; treating it as one", self.id)
        return [(0, len(self.text))]

    def excerpt(self, start: int = 0, end: int | None = None) -> "Paragraph":
        """Sentences [start, end) of this paragraph (end None: to its end) as a paragraph with the
        same id and kind: its text is a substring of this one's (the book's words never change,
        there are only fewer of them). The whole paragraph is itself."""
        spans = self.sentence_spans
        end = len(spans) if end is None else end
        if start == 0 and end == len(spans):
            return self
        if not 0 <= start < end <= len(spans):
            raise ValueError(f"sentences {start}-{end} are outside paragraph {self.id} ({len(spans)} sentences)")
        a, b = spans[start][0], spans[end - 1][1]
        part = Paragraph(self.id, self.kind, self.text[a:b])
        # Its sentences are this paragraph's (not split again), so indices mean the same thing.
        part.__dict__["sentences"] = [self.text[x:y] for x, y in spans[start:end]] if self.kind == "text" else [part.text]
        part.__dict__["sentence_spans"] = [(x - a, y - a) for x, y in spans[start:end]]
        return part

    def to_json(self) -> dict:
        return {"id": self.id, "kind": self.kind, "text": self.text}


@dataclass
class Section:
    id: str
    index: int
    label: str
    title: str
    kind: Literal["chapter", "front", "back", "appendix", "other"]
    include: bool
    reason: str | None
    paragraphs: list[Paragraph] = field(default_factory=list)

    @property
    def words(self) -> int:
        return sum(p.words for p in self.paragraphs if p.kind == "text")

    def excerpt(self, start: int, end: int, start_sentence: int = 0, end_sentence: int | None = None) -> list[Paragraph]:
        """A passage's paragraphs: [start, end), the first from its sentence `start_sentence`, the last
        up to (not including) its sentence `end_sentence` (None: to its end); the ones between whole.
        ValueError when the bounds are outside the section or its paragraphs' sentences."""
        if not 0 <= start < end <= len(self.paragraphs):
            raise ValueError("passage paragraph range is out of bounds")
        paras = list(self.paragraphs[start:end])
        first, last = len(paras[0].sentence_spans), len(paras[-1].sentence_spans)
        stop = last if end_sentence is None else end_sentence
        if not (0 <= start_sentence < first or start_sentence == 0 == first):
            raise ValueError(f"start_sentence {start_sentence} is outside the first paragraph ({first} sentences)")
        if not (1 <= stop <= last or end_sentence is None):
            raise ValueError(f"end_sentence {end_sentence} is outside the last paragraph ({last} sentences)")
        if len(paras) == 1:
            if first and start_sentence >= stop:
                raise ValueError("the passage's sentence range is empty")
            paras[0] = paras[0].excerpt(start_sentence, stop)
        else:
            paras[0] = paras[0].excerpt(start_sentence)
            paras[-1] = paras[-1].excerpt(0, stop)
        return paras

    @property
    def est_audio_s(self) -> float:
        units = [p.units for p in self.paragraphs if p.kind == "text"]
        return round(sum(han / HAN_PER_MINUTE + words / WORDS_PER_MINUTE for han, words in units) * 60, 1)

    @property
    def display_title(self) -> str:
        return f"{self.label} · {self.title}" if self.label and self.title else (self.title or self.label)

    @property
    def spoken_title(self) -> str:
        def clean(s: str) -> str:
            return re.sub(r"[\s.:;,]+$", "", s.strip())
        parts = [clean(p) for p in (self.label, self.title) if p and clean(p)]
        return ". ".join(parts) + "." if parts else ""

    def to_json(self, with_text: bool = True) -> dict:
        out = {"id": self.id, "index": self.index, "label": self.label, "title": self.title, "kind": self.kind,
               "include": self.include, "reason": self.reason, "words": self.words, "est_audio_s": self.est_audio_s}
        if with_text:
            out["paragraphs"] = [p.to_json() for p in self.paragraphs]
        return out

    @classmethod
    def from_json(cls, d: dict) -> "Section":
        return cls(id=d["id"], index=d["index"], label=d["label"], title=d["title"], kind=d["kind"],
                   include=d["include"], reason=d["reason"],
                   paragraphs=[Paragraph(p["id"], p["kind"], p["text"]) for p in d.get("paragraphs", [])])


def measured_pace(sections: list[Section], finished: dict[str, float | None]) -> float:
    """A book's own pace against the usual one, from its finished chapters (section id: seconds): 1.1 when they came out a
    tenth longer than estimated. 1 until there is enough of them."""
    done = [(s.est_audio_s, seconds) for s in sections if (seconds := finished.get(s.id))]
    estimated = sum(est for est, _ in done)
    return sum(seconds for _, seconds in done) / estimated if estimated >= MIN_MEASURED_S else 1.0


@dataclass
class Book:
    id: str
    title: str
    author: str
    language: str
    source: Literal["epub", "pdf"]
    source_sha256: str
    sections: list[Section]
    cover: bytes | None = None
    cover_mime: str | None = None

    def section(self, section_id: str) -> Section:
        for s in self.sections:
            if s.id == section_id:
                return s
        raise KeyError(section_id)

    @property
    def words_included(self) -> int:
        return sum(s.words for s in self.sections if s.include)

    def to_json(self) -> dict:
        return {"id": self.id, "title": self.title, "author": self.author, "language": self.language,
                "source": self.source, "source_sha256": self.source_sha256, "cover_mime": self.cover_mime,
                "sections": [s.to_json() for s in self.sections]}

    @classmethod
    def from_json(cls, d: dict, cover: bytes | None = None) -> "Book":
        return cls(id=d["id"], title=d["title"], author=d["author"], language=d["language"], source=d["source"],
                   source_sha256=d["source_sha256"], sections=[Section.from_json(s) for s in d["sections"]],
                   cover=cover, cover_mime=d.get("cover_mime"))
