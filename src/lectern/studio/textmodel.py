"""The book as the Studio sees it: sections (chapters, front/back matter) made of
paragraphs whose text is never changed after ingest (cues are stored as offsets)."""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from functools import cached_property
from typing import Literal

from .sentences import split_sentences

WORDS_PER_MINUTE = 155  # narration pace used for estimates (Drama 3 narrator, measured on samples)


@dataclass
class Paragraph:
    id: str
    kind: Literal["text", "heading", "subheading"]
    text: str

    @cached_property
    def sentences(self) -> list[str]:
        return split_sentences(self.text)

    @property
    def words(self) -> int:
        return len(self.text.split())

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

    @property
    def est_audio_s(self) -> float:
        return round(self.words / WORDS_PER_MINUTE * 60, 1)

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
