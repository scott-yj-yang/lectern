"""The Studio's three job pipelines and the services the API uses to start them.

* Take (Tune): enrich a short passage -> narrate it -> one take.m4a + take.json
  (segments with cue offsets and timings, so the app can highlight what is playing).
* Render: snapshot chapters -> enrich in batches -> narrate every unit -> one .m4a per
  chapter + an .m4b with chapter markers in ~/Audiobooks/<Author> – <Title>/.
* Calibrate: synthesize probe sentences with each candidate cue (and without), measure
  with Whisper and signal statistics, write results/cues/<run>/ and config/cues.toml.

Every model step runs on the runtime's batch lane, so Zotero always goes first.
"""

from __future__ import annotations

import json
import logging
import re
import shutil
import threading
import time
from dataclasses import dataclass, field, replace
from pathlib import Path

import numpy as np

from concurrent.futures import CancelledError, Future

from .. import audio as audiolib
from ..config import PROJECT_ROOT, expand_path
from ..logs import safe_error
from ..normalize import normalize
from ..runtime import JobCancelled, MemoryBudgetExceeded, ModelUnavailable, Preempted
from ..text_units import HAN, mostly_chinese, reading_units
from .align import TIMING_REV, needs_timing, sentence_times
from .assemble import (audio_encoding, concat, encode_m4a, build_m4b, flac_samples, package_chapter_file, probe_tags,
                       read_flac, silence, write_flac)
from .checks import compare, speech_failed, word_error_rate
from .cues import Cue, Palette, escape_book_text, load_palette, normalize_protected, render_tts_text
from .enrich import Enricher, cue_density, make_windows
from .packaging import PackagePool
from .jobs import TERMINAL, JobContext, JobRecord, Step, StepInterrupted
from .synth import Turn
from .textmodel import HAN_PER_MINUTE, WORDS_PER_MINUTE, Paragraph, Section, measured_pace
from .textmodel import sentence_spans as _sentence_spans
from .voice_job import seconds_left
from .voices import book_language, default_voice_for

log = logging.getLogger("lectern.studio.pipelines")

# Pauses between units, in seconds (the paragraph pause is a setting, 0.75 s by default). Measured on
# Ace and changed 2026-12-09 (docs/superpowers/specs/2026-12-09-chapter-pauses-design.md): the pause
# after a heading was 0.9 s, only 0.15 s longer than between paragraphs; a section break (an ornament
# or <hr> between paragraphs, which ingest skips) had none of its own.
GAP_PART = 0.25
GAP_BEFORE_HEADING = 1.2
GAP_AFTER_HEADING = 1.2
GAP_SECTION_BREAK = GAP_BEFORE_HEADING
GAP_AFTER_TITLE = 1.8
GAP_CHAPTER_END = 2.5
# How a chapter file is laid out. 1: packaged before 2026-12-09 (no pause after the last unit, 0.9 s
# after a heading, no section breaks); such a file has no package record and keeps those timings.
# 2: the pauses above, the chapter's end included, recorded per unit in jobs/<job>/package/<sid>.json.
PAUSE_LAYOUT = 2
MAX_UNIT_BYTES = 1200
# GPU seconds per narrated word (Chinese: character) before measurements exist: 0.58 of real time (results/BENCHMARKS.md).
# That counts the pauses, which cost nothing, for about what the checks cost: 0.30 a word, measured 0.275-0.292.
SECONDS_PER_WORD_GUESS = {"english": 0.58 * 60 / WORDS_PER_MINUTE, "chinese": 0.58 * 60 / HAN_PER_MINUTE}
NARRATE_OVERHEAD = 1.07         # wall time / synthesis time with checks and packaging: 1.06-1.07 on four
                                # uninterrupted jobs (2026-12-04, e.g. Chapter 5: 0.275 -> 0.292 s/word)
ENRICH_WORDS_PER_S = 60.0       # ~3,600 words/min with 4 parallel windows (measured 2026-12-04)
ENRICH_OVERHEAD_S = 60.0        # loading the LLM, then Drama 3 again
CALIBRATE_EST_S = 900.0
_MARKERS = re.compile(r"\[[^\[\]]+\] |</?[a-z][a-z \-]*>")


class NotRendered(Exception):
    """The chapter has no rendered file (yet, or any more)."""


class PackagingFailed(RuntimeError):
    """A render's chapter (or its .m4b) failed while packaged in the background; raised by the render's next
    step, so the job fails as before and Resume packages the chapter again."""


def _failure(exc: BaseException) -> str:
    """How a background packaging failure reads on the job: an OSError by its type, errno and
    reason, without its file names (the book's folder and files carry its author and titles: invariant 4);
    any other as `Type: message` (ffmpeg's messages hide the files, `assemble._hide`)."""
    if isinstance(exc, OSError):
        return f"{type(exc).__name__}: [Errno {exc.errno}] {exc.strerror}" if exc.errno else type(exc).__name__
    return f"{type(exc).__name__}: {exc}"


def _known(manager, job_id: str) -> bool:
    """Whether the manager still knows the job (False once its book was deleted: writing anything of it
    then would bring its removed folder back)."""
    try:
        manager.job(job_id)
    except KeyError:
        return False
    return True


# ---- units ------------------------------------------------------------------------------

@dataclass
class Unit:
    key: str
    paragraph_id: str
    kind: str              # title | heading | text
    tts_text: str          # escaped book text with cues rendered (before normalization)
    plain_text: str        # the book's words, for checks
    gap_after_s: float
    part: int = 0
    cues: list[Cue] = field(default_factory=list)
    char_start: int = 0    # where plain_text starts in the paragraph's text
    chinese: bool | None = None   # whether its whole paragraph is Chinese (None: not a part of one)

    @property
    def file_stem(self) -> str:
        return re.sub(r"[^A-Za-z0-9_.-]", "-", self.key)


def _word_chunks(text: str, a: int, b: int, max_bytes: int) -> list[tuple[int, int]]:
    """Split text[a:b] at spaces into pieces of at most max_bytes (a very long sentence). A run
    with no spaces (CJK, URLs) is cut by size; no character is ever dropped."""
    out, start = [], a
    while len(text[start:b].encode()) > max_bytes:
        cut = start
        for m in re.finditer(r" ", text[start:b]):
            if len(text[start:start + m.start()].encode()) > max_bytes - 40:
                break
            cut = start + m.start()
        if cut > start:
            out.append((start, cut))
            start = cut + 1          # skip the space we cut at
        else:
            cut = start + 1
            while cut < b and len(text[start:cut + 1].encode()) <= max_bytes - 40:
                cut += 1
            out.append((start, cut))
            start = cut              # no separator to skip
    out.append((start, b))
    return out


def _part_cues(cues: list[Cue], a: int, b: int) -> list[Cue]:
    return [Cue(c.kind, c.name, c.start - a, c.end - a) for c in cues if a <= c.start < b]


def plan_units(section: Section, cues: dict[str, list[Cue]], *, read_titles: bool = True,
               paragraph_pause_s: float = 0.75, max_bytes: int = MAX_UNIT_BYTES,
               paragraphs: list[Paragraph] | None = None, breaks: set[str] | frozenset = frozenset()) -> list[Unit]:
    """A section's narration units and the pause after each. `breaks`: ids of paragraphs that follow a
    section break in the book (`pages.section_breaks`); the pause before them is at least a heading's."""
    units: list[Unit] = []
    if read_titles and section.spoken_title:
        title = section.spoken_title
        units.append(Unit(f"{section.id}.title", f"{section.id}.title", "title", escape_book_text(title), title,
                          GAP_AFTER_TITLE))
    for p in (section.paragraphs if paragraphs is None else paragraphs):
        if p.id in breaks and units:
            units[-1].gap_after_s = max(units[-1].gap_after_s, GAP_SECTION_BREAK)
        if p.kind != "text":
            if units:
                units[-1].gap_after_s = max(units[-1].gap_after_s, GAP_BEFORE_HEADING)
            spoken = p.text if re.search(r"[.!?…:]$", p.text) else p.text + "."
            units.append(Unit(f"{p.id}#0", p.id, "heading", escape_book_text(spoken), p.text, GAP_AFTER_HEADING))
            continue
        pc = sorted(cues.get(p.id, []), key=lambda c: (c.start, c.kind != "line"))
        rendered = render_tts_text(p.text, pc)
        if len(rendered.encode()) <= max_bytes:
            units.append(Unit(f"{p.id}#0", p.id, "text", rendered, p.text, paragraph_pause_s, 0, pc))
            continue
        ranges: list[tuple[int, int]] = []
        group: tuple[int, int] | None = None
        for a, b in _sentence_spans(p.text, p.sentences):
            if group is not None:
                candidate = (group[0], b)
                if len(render_tts_text(p.text[candidate[0]:b], _part_cues(pc, *candidate)).encode()) <= max_bytes:
                    group = candidate
                    continue
                ranges.append(group)
            group = (a, b)
        if group is not None:
            ranges.append(group)
        pieces: list[tuple[int, int]] = []
        for a, b in ranges:
            pieces += _word_chunks(p.text, a, b, max_bytes) if len(p.text[a:b].encode()) > max_bytes else [(a, b)]
        chinese = mostly_chinese(p.text)
        for i, (a, b) in enumerate(pieces):
            part = _part_cues(pc, a, b)
            last = i == len(pieces) - 1
            units.append(Unit(f"{p.id}#{i}", p.id, "text", render_tts_text(p.text[a:b], part), p.text[a:b],
                              paragraph_pause_s if last else GAP_PART, i, part, char_start=a, chinese=chinese))
    if units:
        units[-1].gap_after_s = GAP_CHAPTER_END
    return units


def render_units(section: Section, cues: dict[str, list[Cue]], settings: dict | None,
                 breaks: set[str] | frozenset = frozenset()) -> list[Unit]:
    """The units a render narrates for a chapter with its settings. The reader and the chapter
    align job plan them again the same way to find the render's stored unit files (section breaks
    change only the pauses, never which units there are)."""
    advanced = (settings or {}).get("advanced") or {}
    return plan_units(section, cues, read_titles=advanced.get("read_titles", True),
                      paragraph_pause_s=float(advanced.get("paragraph_pause_s", 0.75)), breaks=breaks)


def chapter_gaps(units: list[Unit]) -> list[float]:
    """The silence after each unit in a chapter file (layout 2): the planned pauses, the last one the
    chapter's end, so the file ends with it and the next chapter of the .m4b does not start at once."""
    return [u.gap_after_s for u in units]


def legacy_gaps(units: list[Unit], paragraph_pause_s: float) -> list[float]:
    """The silence after each unit in a chapter file packaged before 2026-12-09 (layout 1), with that
    day's numbers frozen here: 1.8 s after the title, 0.9 s after a heading, 0.25 s between the parts
    of a paragraph, the paragraph pause after one, at least 1.2 s before a heading, and nothing after
    the last unit. Such files have no package record; their timings must not follow later rules."""
    gaps = []
    for i, u in enumerate(units):
        if i == len(units) - 1:
            gaps.append(0.0)
            continue
        nxt = units[i + 1]
        if u.kind == "title":
            gap = 1.8
        elif u.kind == "heading":
            gap = 0.9
        elif nxt.paragraph_id == u.paragraph_id:
            gap = 0.25
        else:
            gap = paragraph_pause_s
        gaps.append(max(gap, 1.2) if nxt.kind == "heading" else gap)
    return gaps


def saved_cues(store, rel: str | Path) -> dict[str, list[Cue]]:
    saved = store.read_json(rel, default={"cues": {}}) or {"cues": {}}
    return {pid: [Cue.from_json(x) for x in v] for pid, v in (saved.get("cues") or {}).items()}


# ---- services ---------------------------------------------------------------------------

@dataclass
class StudioServices:
    store: object
    runtime: object
    settings: object
    llm: object
    checker: object
    manager: object = None
    aligner: object = None
    live: object = None            # live.LiveReader: the Read page's live pieces (set by the app)
    library: object = None         # library.Library: reading status and tags (set by the app)
    gpu: object = None             # gpu.GPUSampler: GPU percent for remote callers (set by the app)
    discovery: object = None       # discover.Discovery: the Apple Books listing (set by the app)
    voice_library: object = None   # voices.VoiceLibrary: samples, names, keeping and removing (set by the app)
    stopping: bool = False         # the server is shutting down: event streams end (set by server.build_server)
    palette_path: Path = PROJECT_ROOT / "config" / "cues.toml"
    results_dir: Path = PROJECT_ROOT / "results"
    _palette: Palette | None = None
    _take_lock: threading.Lock = field(default_factory=threading.Lock)
    _checks_cache: dict = field(default_factory=dict)
    _text_languages: dict[str, str] = field(default_factory=dict)
    _package_pool: object = None
    _package_lock: threading.Lock = field(default_factory=threading.Lock)

    @property
    def studio(self) -> dict:
        return self.settings.studio

    def palette(self) -> Palette:
        if self._palette is None:
            self._palette = load_palette(self.palette_path)
        return self._palette

    def reload_palette(self) -> Palette:
        self._palette = None
        return self.palette()

    def unload_checkers(self) -> None:
        """Free Whisper and the aligner (about 2.6 GB) once a take or render is packaged."""
        for model in (self.checker, self.aligner):
            if model is not None:
                model.unload()

    def enricher(self) -> Enricher:
        return Enricher(self.llm, self.palette(), self.store.enrich_cache_dir())

    def voice(self, voice_id: str | None, book=None):
        """The voice asked for; without one, the default for the language of the book's text."""
        vid = voice_id or default_voice_for(self.settings, "english" if book is None else book_language(book))
        if vid not in self.settings.voices:
            raise ValueError(f"The voice {vid!r} isn't there any more. Choose another one.")
        return self.settings.voices[vid]

    def package_pool(self) -> PackagePool:
        with self._package_lock:
            if self._package_pool is None:
                workers = min(16, max(1, int(self.studio.get("package_workers", 6))))
                self._package_pool = PackagePool(workers)
            return self._package_pool

    def output_folder(self, author: str, title: str) -> Path:
        name = _safe_name(f"{author} – {title}")
        return expand_path(self.studio.get("output_dir", "~/Audiobooks")) / name

    def m4b_path(self, book) -> Path:
        """Where a render writes the book's .m4b; `str()` of it is the packaging pool's rebuild key."""
        return self.output_folder(book.author, book.title) / (_safe_name(f"{book.author} – {book.title}") + ".m4b")

    # passages ------------------------------------------------------------------------

    def passage(self, book_id: str, section_id: str, start: int, end: int, start_sentence: int = 0,
                end_sentence: int | None = None) -> dict:
        """A passage: paragraphs [start, end) of a section, the first from sentence `start_sentence`,
        the last up to sentence `end_sentence` (exclusive; None: its end, also when it names the
        last sentence). Words count what is read. ValueError for bounds outside the paragraphs."""
        section = self.store.book(book_id).section(section_id)
        paras = section.excerpt(start, end, start_sentence, end_sentence)
        if end_sentence is not None and end_sentence >= len(section.paragraphs[end - 1].sentence_spans):
            end_sentence = None
        sub = next((p.text for p in reversed(section.paragraphs[:start + 1]) if p.kind != "text"), None)
        head = section.label.replace("Chapter ", "Ch. ") if section.label else section.title
        title = f"{head} · {sub or section.title}" if section.label else head
        return {"section_id": section.id, "start": start, "end": end, "start_sentence": start_sentence,
                "end_sentence": end_sentence, "title": title, "words": sum(p.words for p in paras if p.kind == "text")}

    def suggest_passages(self, book_id: str, mode: str = "suggest", count: int = 5) -> list[dict]:
        """Paragraphs that make good samples: 120-450 words; 'suggest' favours lively prose
        (dialogue, exclamations, questions), 'random' picks any."""
        import random

        book = self.store.book(book_id)
        candidates = []
        for section in book.sections:
            if not section.include:
                continue
            for i, p in enumerate(section.paragraphs):
                if p.kind == "text" and 120 <= p.words <= 450:
                    score = p.text.count("!") * 3 + p.text.count("?") * 2 + p.text.count("“") + p.text.count('"')
                    candidates.append((score, section.id, i))
        if not candidates:
            candidates = [(0, s.id, i) for s in book.sections if s.include
                          for i, p in enumerate(s.paragraphs) if p.kind == "text"][:50]
        if mode == "random":
            picks = random.sample(candidates, min(count, len(candidates)))
        else:
            picks = sorted(candidates, key=lambda c: -c[0])[:count]
        return [self.passage(book_id, sid, i, i + 1) for _score, sid, i in picks]

    # takes -----------------------------------------------------------------------------

    def create_take(self, book_id: str, passage: dict, settings: dict) -> tuple[dict, JobRecord]:
        book = self.store.book(book_id)
        section = book.section(passage["section_id"])
        start, end = int(passage.get("start", 0)), int(passage.get("end", len(section.paragraphs)))
        end_sentence = passage.get("end_sentence")
        passage = self.passage(book_id, section.id, start, end, int(passage.get("start_sentence") or 0),
                               None if end_sentence is None else int(end_sentence))
        self.voice(settings.get("voice"))
        settings = self.with_pauses(settings, book)
        meta = self.store.book_meta(book_id)
        number = int(meta.get("takes", 0)) + 1
        self.store.update_book_meta(book_id, takes=number,
                                    status=meta.get("status") if meta.get("status") in ("rendering", "done") else "tuning")
        take_id = f"t_{book_id[2:]}_{number:03d}"
        take = {"id": take_id, "book_id": book_id, "number": number, "name": None, "created_at": time.time(),
                "status": "queued", "favorite": False, "settings": settings, "passage": passage, "duration_s": 0.0,
                "audio_url": f"/studio/takes/{take_id}/audio", "segments": [], "checks": {}, "job_id": None}
        # The record exists before its job does: the worker updates it from its first step.
        with self._take_lock:
            self.store.write_json(f"takes/{take_id}/take.json", take)
        try:
            job = self.manager.submit("take", book_id, {"passage": passage, "settings": settings}, take_id=take_id,
                                      book_title=book.title, author=book.author)
        except Exception:
            shutil.rmtree(self.store.path(f"takes/{take_id}"), ignore_errors=True)
            raise
        return self.patch_take(take_id, job_id=job.id) or take, job

    def patch_take(self, take_id: str, **fields) -> dict | None:
        """Set fields of a take's record, under the lock every writer of it holds. A record that is gone
        (the take or its book was deleted) stays gone: returns None."""
        with self._take_lock:
            take = self.store.read_json(f"takes/{take_id}/take.json")
            if take is None:
                return None
            take.update(fields)
            self.store.write_json(f"takes/{take_id}/take.json", take)
            return take

    def with_pauses(self, settings: dict | None, book=None) -> dict:
        """Settings with the voice and the sentence pause made explicit (a take or render records
        what it used, even when the default was meant)."""
        settings = dict(settings or {})
        settings["voice"] = self.voice(settings.get("voice"), book).id
        advanced = dict(settings.get("advanced") or {})
        advanced.setdefault("sentence_pause_s", float(self.studio.get("sentence_pause_s", 0.6)))
        settings["advanced"] = advanced
        return settings

    def take(self, take_id: str) -> dict:
        take = self.store.take_record(take_id)
        if take is None:
            raise KeyError(take_id)
        take.setdefault("name", None)
        if take.get("status") != "done" and take.get("job_id"):
            try:
                job = self.manager.job(take["job_id"])
                take["status"] = job.status if job.status != "done" else take["status"]
                take["message"] = job.message
            except KeyError:
                pass
        return take

    def takes(self, book_id: str, untimed: bool = False) -> list[dict]:
        """A book's takes, the newest first. `untimed`: only finished ones that `align_take` has something to do in."""
        out = []
        root = self.store.path("takes")
        for d in sorted(root.iterdir()) if root.exists() else []:
            t = self.store.read_json(f"takes/{d.name}/take.json")
            if t and t.get("book_id") == book_id:
                out.append(self.take(t["id"]))
        if untimed:
            out = [t for t in out if t.get("status") == "done" and self._untimed(t)]
        return sorted(out, key=lambda t: t["number"], reverse=True)

    def _take_plan(self, take: dict) -> tuple[object, list[Paragraph], list[Unit], dict[str, list[Cue]], Path]:
        """A finished take's (book, paragraphs, units, cues, folder of its units), planned again as it was made."""
        book = self.store.book(take["book_id"])
        section = book.section(take["passage"]["section_id"])
        paras = passage_paragraphs(section, take["passage"])
        cues = saved_cues(self.store, f"takes/{take['id']}/cues.json")
        advanced = take.get("settings", {}).get("advanced") or {}
        units = plan_units(section, cues, read_titles=False,
                           paragraph_pause_s=float(advanced.get("paragraph_pause_s", 0.75)), paragraphs=paras)
        return book, paras, units, cues, self.store.path(f"takes/{take['id']}/units")

    def _untimed(self, take: dict) -> bool:
        """Whether a narrated part of the take needs timing (`align.needs_timing`). Not when the book has lost the
        passage: there is nothing to time it with."""
        try:
            _book, _paras, units, _cues, units_dir = self._take_plan(take)
        except (KeyError, ValueError):
            return False
        rel = units_dir.relative_to(self.store.root)
        return any(needs_timing(u.plain_text, self.store.read_json(rel / f"{u.file_stem}.json")) for u in units)

    def set_favorite(self, take_id: str, favorite: bool) -> dict:
        return self.update_take(take_id, favorite=favorite)

    def update_take(self, take_id: str, **fields) -> dict:
        """favorite: bool; name: str (trimmed; empty or None clears it)."""
        with self._take_lock:
            take = self.store.take_record(take_id)
            if take is None:
                raise KeyError(take_id)
            name = take.get("name")
            if "favorite" in fields:
                take["favorite"] = bool(fields["favorite"])
            if "name" in fields:
                take["name"] = (fields["name"] or "").strip() or None
            self.store.write_json(f"takes/{take_id}/take.json", take)
        if take.get("name") != name:
            self.manager.publish_take(take_id)
        return self.take(take_id)

    def delete_take(self, take_id: str) -> None:
        """Remove a finished take (its audio, units and job record); refused while it is being made."""
        take = self.take(take_id)
        job = None
        if take.get("job_id"):
            try:
                job = self.manager.job(take["job_id"])
            except KeyError:
                job = None
        if job is not None and job.status not in ("done", "failed", "cancelled"):
            raise ValueError("This take is still being made: cancel it first.")
        if job is not None:
            self.manager.forget(job.id)
            shutil.rmtree(self.store.path(f"jobs/{job.id}"), ignore_errors=True)
        shutil.rmtree(self.store.path(f"takes/{take_id}"), ignore_errors=True)
        self.manager.publish_take(take_id)

    def align_take(self, take_id: str) -> dict:
        """Word timings for a finished take's units that need them (takes made before word
        timing existed, or whose alignment failed or was left empty); then rebuild its segments.
        A unit the aligner fails on stays untimed: the answer's `untimed` counts those."""
        take = self.take(take_id)
        if take.get("status") != "done":
            raise ValueError("This take isn't finished yet.")
        if self.aligner is None:
            raise ValueError("Word timing is turned off (studio.align_words).")
        book, paras, units, cues, units_dir = self._take_plan(take)
        metas = []
        try:
            for u in units:
                rel = units_dir.relative_to(self.store.root) / f"{u.file_stem}.json"
                meta = self.store.read_json(rel) or {}
                if needs_timing(u.plain_text, meta):
                    audio, sr = read_flac(units_dir / f"{u.file_stem}.flac")
                    try:
                        words = self.runtime.submit(
                            f"studio:align:{u.key}",
                            lambda audio=audio, sr=sr, text=u.plain_text: self.aligner.align(audio, sr, text, book.language),
                            lane="batch", priority=2).future.result()
                    except _RUNTIME_CONTROL:
                        raise
                    except Exception as exc:  # noqa: BLE001 - the take stands with this paragraph untimed
                        log.warning("take %s: unit %s not timed (%s)", take_id, u.key, type(exc).__name__)
                    else:
                        meta.update(word_times=[[w["start"], w["end"], w["t0"], w["t1"]] for w in words],
                                    timing_rev=TIMING_REV)
                        self.store.write_json(rel, meta)
                metas.append(meta)
        finally:
            self.runtime.submit("studio:align-unload", self.aligner.unload, lane="batch", priority=2)
        _audio, _sr, spans = assemble_units(units, units_dir)
        segments = take_segments(paras, units, spans, metas, cues)
        with self._take_lock:
            current = self.store.read_json(f"takes/{take_id}/take.json") or {}
            current["segments"] = segments
            self.store.write_json(f"takes/{take_id}/take.json", current)
        return {**self.take(take_id), "untimed": sum(needs_timing(u.plain_text, m) for u, m in zip(units, metas))}

    # renders ---------------------------------------------------------------------------

    def start_render(self, book_id: str, settings: dict | None, sections: list[str] | None,
                     from_take: str | None) -> JobRecord:
        book = self.store.book(book_id)
        if from_take:
            settings = {**self.take(from_take)["settings"], **(settings or {})}
        settings = self.with_pauses(settings or {"voice": None, "expressiveness": 35, "direction": ""}, book)
        self.voice(settings.get("voice"))
        if sections:
            for sid in sections:
                book.section(sid)
        self.store.update_book_meta(book_id, status="rendering")
        return self.manager.submit("render", book_id, {"settings": settings, "sections": sections,
                                                       "from_take": from_take},
                                   book_title=book.title, author=book.author)

    def _going_on(self, job: JobRecord) -> JobRecord:
        """The unfinished job that does what was asked for now; one that waited for Resume goes on."""
        return self.manager.resume(job.id) if job.waits_for_resume else job

    def start_repackage(self, book_id: str) -> JobRecord:
        """Queue a `repackage` job: the book's rendered chapter files and its .m4b rebuilt from the stored
        narrated units with the current pauses, in place (or the unfinished one for the book, which goes on
        if it was paused). Nothing is narrated again. KeyError: no such book; NotRendered: nothing of it is rendered."""
        book = self.store.book(book_id)
        for job in self.manager.jobs():
            if job.kind == "repackage" and job.book_id == book_id and job.status not in TERMINAL:
                return self._going_on(job)
        rendered, _states = self.section_states(book_id)
        sections = [s.id for s in book.sections if s.id in rendered]
        if not sections:
            raise NotRendered("Nothing of this book has been rendered yet.")
        return self.manager.submit("repackage", book_id, {"sections": sections}, book_title=book.title,
                                   author=book.author)

    def m4b_chapters(self, book_id: str, planned: set[str]) -> tuple[list[tuple[Path, str]], int]:
        """What the book's .m4b holds: (file, chapter title) of every section that is readable or `planned`
        and has a rendered file (each chapter's newest), in book order; and how many such sections there are."""
        current = self.store.book(book_id)
        wanted = [s for s in current.sections if s.include or s.id in planned]
        rendered, _states = self.section_states(book_id)
        files = [(Path(rendered[s.id]["file"]), s.spoken_title or s.title) for s in wanted if s.id in rendered]
        return files, len(wanted)

    # the render queue -----------------------------------------------------------------

    def text_language(self, book_id: str | None) -> str:
        """What a book's text is in, kept by its id: the queue's estimates ask it of every recent job."""
        if book_id not in self._text_languages:
            try:
                self._text_languages[book_id] = book_language(self.store.book(book_id))
            except (KeyError, TypeError):   # deleted since, or a job without a book
                return "english"
        return self._text_languages[book_id]

    def seconds_per_word(self, language: str | None = None) -> float:
        """Wall seconds per narrated word (Chinese: character), from the last jobs that narrated at least 100 of them: in
        books in `language`, or (None) in any."""
        recent = [j for j in self.manager.jobs() if j.stats.get("narrate_words", 0) >= 100
                  and (language is None or self.text_language(j.book_id) == language)][:10]
        words = sum(j.stats["narrate_words"] for j in recent)
        if not words:
            return SECONDS_PER_WORD_GUESS[language or "english"]
        return sum(j.stats.get("narrate_s", 0.0) for j in recent) / words * NARRATE_OVERHEAD

    def job_sections(self, job: JobRecord) -> list[str]:
        """The sections a render covers: its chapters once extracted, else what it asked for."""
        if job.chapters:
            return [c["section_id"] for c in job.chapters]
        plan = self.store.read_json(f"jobs/{job.id}/plan.json")
        if plan and plan.get("sections"):
            return list(plan["sections"])
        try:
            book = self.store.book(job.book_id)
        except KeyError:
            return []
        wanted = job.payload.get("sections")
        return [s.id for s in book.sections if (s.id in wanted if wanted else s.include)]

    def _job_estimate(self, job: JobRecord) -> tuple[int, float]:
        """(words still to narrate, seconds still to go) for a queued or running render."""
        if job.kind == "calibrate":
            return 0, float(job.eta_s if job.eta_s is not None else CALIBRATE_EST_S)
        try:
            words = {s.id: s.words for s in self.store.book(job.book_id).sections}
        except KeyError:
            return 0, 0.0
        chapters = {c["section_id"]: c for c in job.chapters}
        sids = self.job_sections(job)
        left = 0.0
        for sid in sids:
            ch = chapters.get(sid)
            if ch and ch.get("status") == "done":
                continue
            left += words.get(sid, 0) * (1.0 - float(ch.get("progress", 0.0)) if ch else 1.0)
        enrich = job.phases.get("enrich") or {}
        enrich_left = 1.0 if not enrich else (1 - enrich["done"] / enrich["total"] if enrich.get("total") else 0.0)
        total_words = sum(words.get(sid, 0) for sid in sids)
        spw = self.seconds_per_word(self.text_language(job.book_id))
        seconds = left * spw + (enrich_left * (total_words / ENRICH_WORDS_PER_S + ENRICH_OVERHEAD_S) if enrich_left else 0)
        return round(left), seconds

    def _voices_first_s(self) -> float:
        """Seconds of making voices that go before every render: not those paused by hand, or for want of memory."""
        jobs = self.manager.jobs()
        return sum(seconds_left(j, jobs) for j in jobs if j.kind == "voices" and j.status not in TERMINAL
                   and not (j.status == "paused" and j.pause_reason != "take"))

    def queue_view(self) -> dict:
        """The render queue in run order with estimates (Zotero pauses not included)."""
        t, jobs = time.time() + self._voices_first_s(), []
        for i, job in enumerate(self.manager.queue_order()):
            words, seconds = self._job_estimate(job)
            scheduled = not job.waits_for_resume
            start = t if scheduled else None
            if scheduled:
                t += seconds
            jobs.append({**self.manager.summary(job), "position": i + 1, "words": words, "est_remaining_s": round(seconds),
                         "est_start_at": start, "est_finish_at": t if scheduled else None})
        return {"held": self.manager.held, "seconds_per_word": round(self.seconds_per_word(), 3),
                "seconds_per_word_in": {lang: round(self.seconds_per_word(lang), 3) for lang in SECONDS_PER_WORD_GUESS},
                "est_finish_at": t if any(j["est_finish_at"] for j in jobs) else None, "jobs": jobs}

    def section_states(self, book_id: str) -> tuple[dict, dict]:
        """Per section: `rendered` (the newest rendered chapter file that still exists, with what
        its checks found) and `render_state` (queued / rendering / paused in an unfinished render,
        or failed when its last render failed before finishing it, or missing when the newest
        rendered file of a chapter is gone)."""
        jobs = [j for j in self.manager.jobs() if j.kind == "render" and j.book_id == book_id]   # newest first
        rendered: dict[str, dict] = {}
        for job in jobs:
            for ch in job.chapters:
                sid, path = ch.get("section_id"), ch.get("file")
                if sid in rendered or ch.get("status") != "done" or not path or not Path(path).exists():
                    continue
                checks = ch if "units" in ch else self._stored_checks(job.id, sid)
                rendered[sid] = {"file": path, "duration_s": ch.get("duration_s"),
                                 "finished_at": ch.get("finished_at") or job.finished_at or Path(path).stat().st_mtime,
                                 "job_id": job.id, "failed_units": int(checks.get("failed_units", 0) or 0),
                                 "wer": checks.get("wer"), "issues": checks.get("issues") or [],
                                 "settings": job.payload.get("settings"), "from_take": job.payload.get("from_take")}
        states: dict[str, dict] = {}
        positions = {j.id: i + 1 for i, j in enumerate(self.manager.queue_order())}
        for job in sorted((j for j in jobs if j.id in positions), key=lambda j: positions[j.id]):
            chapters = {c["section_id"]: c for c in job.chapters}
            for sid in self.job_sections(job):
                ch = chapters.get(sid) or {}
                if sid in states or ch.get("status") == "done":
                    continue
                states[sid] = self._render_state(job, ch, positions[job.id])
        for job in jobs:
            if job.status != "failed":
                continue
            chapters = {c["section_id"]: c for c in job.chapters}
            for sid in self.job_sections(job):
                newer = rendered.get(sid, {}).get("finished_at", 0) > (job.finished_at or 0)
                if sid in states or chapters.get(sid, {}).get("status") == "done" or newer:
                    continue
                states[sid] = {"state": "failed", "job_id": job.id, "progress": float(chapters.get(sid, {}).get("progress", 0)),
                               "position": None, "message": job.message}
        newest_done: set[str] = set()
        for job in jobs:                       # newest first: only a chapter's latest file counts
            for ch in job.chapters:
                sid, path = ch.get("section_id"), ch.get("file")
                if ch.get("status") != "done" or not path or sid in newest_done:
                    continue
                newest_done.add(sid)
                if sid not in rendered and sid not in states:
                    states[sid] = {"state": "missing", "job_id": job.id, "progress": 1.0, "position": None,
                                   "message": f"The chapter file is gone: {Path(path).name}"}
        return rendered, states

    def _stored_checks(self, job_id: str, section_id: str) -> dict:
        """Checks of a chapter rendered before chapters recorded them, read once from its units."""
        key = (job_id, section_id)
        if key not in self._checks_cache:
            metas = [self.store.read_json(p.relative_to(self.store.root)) or {}
                     for p in sorted(self.store.path(f"jobs/{job_id}/units/{section_id}").glob("*.json"))]
            failed = [m for m in metas if not m.get("ok", True)]
            checked = [(m["wer"], m.get("words", 0)) for m in metas if m.get("wer") is not None]
            words = sum(n for _, n in checked)
            self._checks_cache[key] = {
                "units": len(metas), "failed_units": len(failed),
                "wer": round(sum(w * n for w, n in checked) / words, 4) if words else None,
                "issues": [{"unit": m.get("key"), "problem": m.get("problem"), "wer": m.get("wer")} for m in failed[:20]]}
        return self._checks_cache[key]

    def _render_state(self, job: JobRecord, ch: dict, position: int) -> dict:
        state = {"job_id": job.id, "progress": float(ch.get("progress", 0.0)), "position": position}
        if job.status in ("running", "waiting"):
            if ch.get("status") == "running":
                msg = (job.message or "Waiting while you read in Zotero") if job.status == "waiting" else None
                return {**state, "state": "rendering", "message": msg}
            return {**state, "state": "queued", "message": "Up next in this render"}
        if job.status == "paused":
            reasons = {"user": "Paused", "held": "Queue paused", "take": job.message or "Paused while a sample is made"}
            return {**state, "state": "paused", "message": reasons.get(job.pause_reason or "", job.message or "Paused")}
        held = job.pause_reason == "held" or self.manager.held
        return {**state, "state": "queued", "message": "Queue paused" if held else None}

    # the reader ------------------------------------------------------------------------

    def render_plan(self, job: JobRecord, section: Section,
                    breaks: set[str] | frozenset = frozenset()) -> tuple[list[Unit], dict[str, list[Cue]], Path]:
        """A rendered chapter's units (planned again with that render's cues and settings, so
        they name its stored unit files), its cues, and the folder of those files."""
        cues = saved_cues(self.store, f"jobs/{job.id}/cues.json")
        units = render_units(section, cues, job.payload.get("settings"), breaks)
        return units, cues, self.store.path(f"jobs/{job.id}/units/{section.id}")

    def section_breaks(self, book_id: str, section: Section) -> set[str]:
        """The section's paragraphs that follow a section break in the book's stored EPUB (none for a PDF,
        or when the EPUB can't be read: a missing break costs a pause, never the chapter)."""
        from .pages import section_breaks

        path = self.store.book_dir(book_id) / "source.epub"
        if not path.exists():
            return set()
        try:
            return section_breaks(path, section)
        except Exception as exc:  # noqa: BLE001 - the pauses are a nicety; packaging goes on without them
            log.warning("section breaks of %s/%s: %s", book_id, section.id, type(exc).__name__)
            return set()

    def package_record(self, job_id: str, section_id: str) -> dict | None:
        """What packaging a render's chapter file used (`write_package_record`), or None for a file
        packaged before records existed (layout 1)."""
        return self.store.read_json(f"jobs/{job_id}/package/{section_id}.json")

    def write_package_record(self, job_id: str, section_id: str, gaps: list[float], duration_s: float,
                             packaged_by: str, loudness: dict | None = None) -> None:
        """Record how a chapter file was laid out, once it is in place: the reader times the file with
        these gaps (never with rules made later). `loudness` (what `package_chapter_file` measured or
        reused) lets a later packaging of the same units skip measuring."""
        record = {"layout": PAUSE_LAYOUT, "gaps": [round(float(g), 6) for g in gaps],
                  "duration_s": round(float(duration_s), 3), "packaged_at": time.time(),
                  "packaged_by": packaged_by, "encoding": audio_encoding()}
        if loudness is not None:
            record["loudness"] = loudness
        self.store.write_json(f"jobs/{job_id}/package/{section_id}.json", record)

    def file_gaps(self, job: JobRecord, section_id: str, units: list[Unit]) -> list[float]:
        """The silence after each unit in a rendered chapter's file: what its package record says, or the
        layout every chapter had before records existed."""
        record = self.package_record(job.id, section_id) or {}
        gaps = record.get("gaps")
        if isinstance(gaps, list) and len(gaps) == len(units):
            return [float(g) for g in gaps]
        advanced = (job.payload.get("settings") or {}).get("advanced") or {}
        return legacy_gaps(units, float(advanced.get("paragraph_pause_s", 0.75)))

    def chapter_aligning(self, book_id: str, section_id: str, render_job_id: str) -> JobRecord | None:
        """The unfinished align job for this rendered chapter, if there is one (it may wait for Resume)."""
        for job in self.manager.jobs():
            if (job.kind == "align" and job.book_id == book_id and job.status not in TERMINAL
                    and job.payload.get("section_id") == section_id
                    and job.payload.get("render_job_id") == render_job_id):
                return job
        return None

    def align_chapter(self, book_id: str, section_id: str) -> JobRecord:
        """Queue word timings for the newest rendered file of a chapter (an `align` job), or
        return the unfinished one for it, which goes on if it was paused. KeyError: no such book or section;
        NotRendered; ValueError: word timing is turned off."""
        book = self.store.book(book_id)
        book.section(section_id)
        rendered = self.section_states(book_id)[0].get(section_id)
        if rendered is None:
            raise NotRendered("This chapter has not been rendered yet.")
        if self.aligner is None:
            raise ValueError("Word timing is turned off (studio.align_words).")
        existing = self.chapter_aligning(book_id, section_id, rendered["job_id"])
        if existing is not None:
            return self._going_on(existing)
        return self.manager.submit("align", book_id, {"section_id": section_id, "render_job_id": rendered["job_id"]},
                                   book_title=book.title, author=book.author)

    def reading(self, book_id: str, section_id: str) -> dict:
        """What the reader needs to play a chapter from any sentence: the newest rendered file of
        the chapter and its text as segments (one per paragraph, the title first when the render
        read it) timed on that file. `timing` is "words" once every text unit has word timings,
        else "paragraphs" (each sentence then spans its paragraph). `aligning`: an align job is queued or
        running; false for one that waits for Resume, which `align_chapter` gives it. KeyError: no such section;
        ValueError: the render's narrated units are gone."""
        section = self.store.book(book_id).section(section_id)
        rendered = self.section_states(book_id)[0].get(section_id)
        if rendered is None:
            return {"section_id": section_id, "rendered": False, "audio": None, "timing": "paragraphs",
                    "aligning": False, "segments": []}
        job = self.manager.job(rendered["job_id"])
        units, cues, units_dir = self.render_plan(job, section)
        metas = [self.store.read_json(units_dir.relative_to(self.store.root) / f"{u.file_stem}.json") for u in units]
        missing = [u.key for u, m in zip(units, metas) if m is None or not (units_dir / f"{u.file_stem}.flac").exists()]
        if missing or not units:
            log.warning("reading %s/%s: %d of %d units missing in %s", book_id, section_id, len(missing), len(units),
                        job.id)
            raise ValueError("This chapter's narrated paragraphs are missing; render it again to read along.")
        spans, length = unit_layout(units, units_dir, self.file_gaps(job, section_id, units))
        segments, timing = reading_segments(section, units, spans, metas, cues)
        timed_by = self.chapter_aligning(book_id, section_id, job.id)
        return {"section_id": section_id, "rendered": True,
                "audio": {"file": rendered["file"], "url": f"/studio/books/{book_id}/chapters/{section_id}/audio",
                          "duration_s": round(length, 3), "job_id": job.id},
                "timing": timing, "aligning": timed_by is not None and not timed_by.waits_for_resume,
                "segments": segments}

    def transcripts(self, book_id: str, sections: list[str] | None = None) -> dict:
        """The speech checks of the rendered chapters (`sections`, default all), one row per narrated unit
        of each chapter's newest rendered file: the unit's book text, what Drama 3 was given (`tts_text`),
        what Whisper heard (`heard`; None when the check was off) and how they differed. For the export
        to a file the user names (`lectern studio transcripts`); never logged. `missing` counts units
        whose stored record is gone. KeyError: no such book or section."""
        book = self.store.book(book_id)
        wanted = [book.section(sid) for sid in sections] if sections else list(book.sections)
        rendered = self.section_states(book_id)[0]
        rows, missing = [], 0
        for section in wanted:
            chapter = rendered.get(section.id)
            if chapter is None:
                continue
            job = self.manager.job(chapter["job_id"])
            units, _cues, units_dir = self.render_plan(job, section)
            voice = (job.payload.get("settings") or {}).get("voice")
            for u in units:
                meta = self.store.read_json(units_dir.relative_to(self.store.root) / f"{u.file_stem}.json")
                if meta is None:
                    missing += 1
                    continue
                rows.append({"book_id": book_id, "section_id": section.id, "job_id": job.id, "unit": u.key,
                             "paragraph_id": u.paragraph_id, "kind": u.kind, "voice": voice, "text": u.plain_text,
                             "tts_text": meta.get("tts_text"), "heard": meta.get("heard"), "wer": meta.get("wer"),
                             "errors": meta.get("errors"), "ok": meta.get("ok"), "problem": meta.get("problem"),
                             "attempts": meta.get("attempts"), "duration_s": meta.get("duration_s"),
                             "audio": str(units_dir / f"{u.file_stem}.flac")})
        return {"book_id": book_id, "units": rows, "missing": missing}

    def book_updated_at(self, book_id: str) -> float:
        meta = self.store.book_meta(book_id)
        times = [float(meta.get("added_at", 0.0))]
        times += [j.created_at for j in self.manager.jobs() if j.book_id == book_id]
        times += [j.finished_at for j in self.manager.jobs() if j.book_id == book_id and j.finished_at]
        return max(times)

    def reingest_book(self, book_id: str):
        """`Store.reingest_book`, refused (ValueError) while a job of the book is unfinished or once a chapter
        is rendered: rendered audio and its timing follow the text as it was. Takes keep their own copy."""
        busy = [j for j in self.manager.jobs() if j.book_id == book_id and j.status not in TERMINAL]
        if busy:
            raise ValueError(f"This book has an unfinished {busy[0].kind} job: let it finish or cancel it first.")
        rendered, _states = self.section_states(book_id)
        if rendered:
            raise ValueError(f"{len(rendered)} chapter(s) of this book are rendered, and their audio follows the "
                             "current text, so it is kept. Import the book again as a new copy instead.")
        return self.store.reingest_book(book_id)

    def delete_book(self, book_id: str, wait_s: float = 30.0) -> None:
        """Cancel the book's jobs, wait until they and their background packaging have let go, and remove the
        book with its takes, jobs and narrated units (finished audiobooks in the output folder are left alone).
        `wait_s` bounds the wait for the job thread and for the jobs' chapters in the packaging pool together;
        a background rebuild of the book's .m4b (queued or running) is always waited for, however long it takes."""
        jobs = [j for j in self.manager.jobs() if j.book_id == book_id]
        for j in jobs:
            self.manager.cancel(j.id)
        # Wait until the worker has let go of them: a job reads "done" (or stops) before the worker writes
        # its last record, and that write would bring back the folder removed below.
        ids = {j.id for j in jobs}
        deadline = time.monotonic() + wait_s
        while (active := self.manager.active()) is not None and active.id in ids and time.monotonic() < deadline:
            time.sleep(0.05)
        # Their chapters packaged in the background write the job's records too: let them finish, and no
        # background rebuild of the book's .m4b be queued or running (its failure would be reported on the job).
        pool = self._package_pool
        if pool is not None:
            for j in jobs:
                pool.wait(j.id, timeout=max(0.0, deadline - time.monotonic()))
            keys: list[str] = []
            try:
                keys.append(str(self.m4b_path(self.store.book(book_id))))
                output = self.store.book_meta(book_id).get("output") or {}
            except KeyError:
                output = {}
            if output.get("m4b") and str(output["m4b"]) not in keys:
                keys.append(str(output["m4b"]))
            for key in keys:
                pool.rebuild_now(key, lambda: None)
        for j in jobs:
            self.manager.forget(j.id)
            shutil.rmtree(self.store.path(f"jobs/{j.id}"), ignore_errors=True)
        root = self.store.path("takes")
        for d in list(root.iterdir()) if root.exists() else []:
            take = self.store.read_json(f"takes/{d.name}/take.json") or {}
            if take.get("book_id") == book_id:
                shutil.rmtree(d, ignore_errors=True)
        self.store.delete_book(book_id)
        if self.library:
            self.library.drop(book_id)
        if self.discovery:
            self.discovery.unlink_book(book_id)

    def start_calibration(self) -> JobRecord:
        return self.manager.submit("calibrate", None, {"settings": {"voice": self.studio.get("default_voice")}})


def _chapter_number(book, section_id: str, planned: set[str]) -> int:
    """A chapter's number among the book's readable sections (plus any explicitly planned)."""
    order = [s.id for s in book.sections if s.include or s.id in planned]
    return order.index(section_id) + 1 if section_id in order else len(order) + 1


def _safe_name(name: str) -> str:
    return re.sub(r"[/:\\\x00]", "-", name).strip().strip(".") or "Untitled"


# ---- narration ------------------------------------------------------------------------

_ENGLISH_WORD = re.compile(r"[A-Za-z]{2,}")


def _normalizer(settings, text: str, chinese: bool | None = None):
    """The normalizer for the pieces of `text` (cues and sentences split it): whether it is Chinese is decided from the
    whole, since a piece can be only "37°C" (`chinese`: when that is known already). A sentence that is English by itself,
    as a quotation, is read as English."""
    if not settings.normalization.get("enabled", False):
        return lambda s: s
    pron = expand_path(settings.normalization["pronunciation_file"])
    chinese = mostly_chinese(text) if chinese is None else chinese
    return lambda s: normalize(s, settings.normalization, pron, chinese=chinese and (
        HAN.search(s) is not None or len(_ENGLISH_WORD.findall(s)) < 4))


def narrate_unit(services: StudioServices, ctx: JobContext, units: list[Unit], index: int, units_dir: Path,
                 voice_id: str | None, priority: int, *, sentence_pause_s: float = 0.0, align: bool = False,
                 language: str | None = None) -> dict:
    """Synthesize units[index] on the batch lane (with history and sentence pauses), check it,
    time its words when `align` (never fails the unit), store it."""
    unit = units[index]
    voice = services.voice(voice_id)
    runtime = services.runtime
    units_dir.mkdir(parents=True, exist_ok=True)
    previous = None
    if index > 0:
        prev_path = units_dir / f"{units[index - 1].file_stem}.last.npz"
        previous = Turn.from_npz(prev_path) if prev_path.exists() else None
    first_text = next((i for i, u in enumerate(units) if u.kind == "text"), None)
    pinned = None
    if first_text is not None and index > first_text:
        pin_path = units_dir / f"{units[first_text].file_stem}.first.npz"
        pinned = Turn.from_npz(pin_path) if pin_path.exists() else None
    text = normalize_protected(unit.tts_text, _normalizer(services.settings, unit.plain_text, unit.chinese))
    asr = bool(services.studio.get("asr_check", True)) and services.checker is not None
    threshold = float(services.studio.get("asr_wer_threshold", 0.12))

    best = None
    attempts = 0
    for attempts in (1, 2):
        def synth():
            engine = runtime.engine(voice.model)
            return engine.synthesize_unit(text, voice, pinned=pinned, previous=previous,
                                          should_stop=runtime.preempt_requested, sentence_pause_s=sentence_pause_s)

        t0 = time.monotonic()
        result = runtime.submit(f"studio:{unit.key}", synth, lane="batch", priority=priority).future.result()
        gen_s = time.monotonic() - t0
        sr = result.sample_rate
        lead, end = audiolib.trim_bounds(result.audio, sr, 20, 60)
        trimmed = result.audio[lead:end]
        problem = audiolib.plausibility(trimmed, sr, unit.plain_text)
        wer = heard = errors = None
        if asr and problem is None:
            pcm = trimmed
            # Missing or incorrect EPUB language tags are common. Also handle Chinese PDFs.
            lang = (language or "").lower().replace("_", "-").split("-")[0]
            han = len(HAN.findall(unit.plain_text))
            chinese = lang in ("zh", "zho", "chi") or (han and 2 * han >= len(unit.plain_text) and lang != "ja")
            options = {"language": "zh"} if chinese else {}
            heard = runtime.submit("studio:asr", lambda: services.checker.transcribe(pcm, sr, **options),
                                   lane="batch", priority=priority).future.result()
            comparison = compare(unit.plain_text, heard)
            wer, errors = comparison.wer, comparison.errors
        ok = problem is None and (wer is None or not speech_failed(comparison, threshold))
        score = (0 if ok else 1, 1 if problem else 0, wer if wer is not None else 0.0)
        if best is None or score < best[0]:
            best = (score, trimmed, sr, result, wer, problem, ok, gen_s, lead / sr, heard, errors)
        if ok:
            break
        log.warning("unit %s attempt %d failed checks: %s", unit.key, attempts, problem or f"WER {wer}")
    _score, trimmed, sr, result, wer, problem, ok, gen_s, lead_s, heard, errors = best
    word_times = None
    if align and services.aligner is not None and needs_timing(unit.plain_text, None):
        pcm = trimmed
        try:
            words = runtime.submit(f"studio:align:{unit.key}", lambda: services.aligner.align(pcm, sr, unit.plain_text, language),
                                   lane="batch", priority=priority).future.result()
            word_times = [[w["start"], w["end"], w["t0"], w["t1"]] for w in words]
        except CancelledError:
            raise
        except Exception as exc:  # word timings are a nicety: the unit stands without them
            log.warning("unit %s: no word timings (%s)", unit.key, type(exc).__name__)
    stem = unit.file_stem
    write_flac(units_dir / f"{stem}.flac", trimmed, sr)
    if result.last is not None:
        result.last.to_npz(units_dir / f"{stem}.last.npz")
    if result.first is not None:
        result.first.to_npz(units_dir / f"{stem}.first.npz")
    meta = {"key": unit.key, "paragraph_id": unit.paragraph_id, "kind": unit.kind, "duration_s": round(len(trimmed) / sr, 3),
            "sample_rate": sr, "attempts": attempts, "wer": wer, "errors": errors, "problem": problem, "ok": ok,
            "gen_s": round(gen_s, 2), "words": reading_units(unit.plain_text), "cues": [c.name for c in unit.cues],
            "sentence_pause_s": sentence_pause_s,
            "chunk_starts": [round(max(0.0, t - lead_s), 3) for t in (getattr(result, "chunk_starts", None) or [0.0])],
            "word_times": word_times,
            **({} if word_times is None else {"timing_rev": TIMING_REV}),
            # What Drama 3 was given and what Whisper heard: for reviewing a flagged paragraph and
            # as training data (private, like the book text it comes from).
            "tts_text": text, "heard": heard}
    services.store.write_json(units_dir.relative_to(services.store.root) / f"{stem}.json", meta)
    stats = ctx.job.stats
    stats["narrate_s"] = stats.get("narrate_s", 0.0) + gen_s
    stats["narrate_words"] = stats.get("narrate_words", 0) + meta["words"]
    return meta


def _seconds_per_word(job: JobRecord, language: str) -> float:
    words = job.stats.get("narrate_words", 0)
    return job.stats["narrate_s"] / words if words >= 50 else SECONDS_PER_WORD_GUESS[language]


def _gaps(units: list[Unit], gaps: list[float] | None) -> list[float]:
    """The silence after each unit: as given, or (None) the units' own pauses and none after the last
    (a take, which is not a chapter)."""
    if gaps is None:
        return [u.gap_after_s for u in units[:-1]] + [0.0] if units else []
    if len(gaps) != len(units):
        raise ValueError(f"{len(gaps)} pauses for {len(units)} units")
    return list(gaps)


def unit_layout(units: list[Unit], units_dir: Path, gaps: list[float] | None = None) -> tuple[list, float]:
    """Each unit's (start, end) in the audio `assemble_units` makes of them with these gaps (a chapter's
    .m4a), and that audio's length, from the FLAC headers without decoding: the same sums, so the same
    numbers."""
    spans, t = [], 0.0
    for u, gap in zip(units, _gaps(units, gaps)):
        path = units_dir / f"{u.file_stem}.flac"
        info = flac_samples(path)
        if info is None:
            audio, sr = read_flac(path)
            info = (len(audio), sr)
        samples, sr = info
        spans.append((t, t + samples / sr))
        t += samples / sr
        t += len(silence(gap, sr)) / sr          # two sums, in assemble_units' order: the same floats
    return spans, t


def unit_spans(units: list[Unit], units_dir: Path, gaps: list[float] | None = None) -> list[tuple[float, float]]:
    """Each unit's (start, end) in the audio `assemble_units` makes of them (see `unit_layout`)."""
    return unit_layout(units, units_dir, gaps)[0]


def assemble_units(units: list[Unit], units_dir: Path, *,
                   gaps: list[float] | None = None) -> tuple[np.ndarray, int, list]:
    """Concatenate stored units, each followed by its gap (`gaps`, one per unit; None: the units'
    own pauses and none after the last); returns audio, sr, per-unit (start, end)."""
    pieces, spans, t, sr = [], [], 0.0, 44100
    for u, gap_s in zip(units, _gaps(units, gaps)):
        audio, sr = read_flac(units_dir / f"{u.file_stem}.flac")
        spans.append((t, t + len(audio) / sr))
        pieces.append(audio)
        t += len(audio) / sr
        gap = silence(gap_s, sr)
        if len(gap):
            pieces.append(gap)
            t += len(gap) / sr
    return concat(pieces), sr, spans


def chapter_checks(store, units: list[Unit], units_dir: Path, max_issues: int = 20) -> dict:
    """What a rendered chapter's speech checks found: paragraphs that failed (after the retry) are
    listed so the app can say which chapters need attention."""
    metas = [(u, store.read_json(units_dir.relative_to(store.root) / f"{u.file_stem}.json") or {}) for u in units]
    failed = [(u, m) for u, m in metas if m and not m.get("ok", True)]
    checked = [(m["wer"], m.get("words", 0)) for _, m in metas if m.get("wer") is not None]
    words = sum(n for _, n in checked)
    return {"units": len(units), "failed_units": len(failed),
            "wer": round(sum(w * n for w, n in checked) / words, 4) if words else None,
            "issues": [{"unit": u.key, "problem": m.get("problem"), "wer": m.get("wer")} for u, m in failed[:max_issues]]}


def fidelity_ok(text: str, cues: list[Cue]) -> bool:
    return _MARKERS.sub("", render_tts_text(text, cues)) == escape_book_text(text)


# ---- take ----------------------------------------------------------------------------------

def passage_paragraphs(section: Section, passage: dict) -> list[Paragraph]:
    """What a take reads: its passage's paragraphs, the first and last trimmed to its sentence
    bounds (`Section.excerpt`). Passages from before sentence bounds are whole paragraphs."""
    return section.excerpt(int(passage["start"]), int(passage["end"]), int(passage.get("start_sentence") or 0),
                           passage.get("end_sentence"))


def take_segments(paras: list[Paragraph], units: list[Unit], spans: list[tuple[float, float]], metas: list[dict],
                  cues: dict[str, list[Cue]]) -> list[dict]:
    """One segment per paragraph: its time span in the take, its cues, and the timings the app
    highlights with — words (character offsets in the paragraph, seconds in the take) and
    sentences (from the words; spread by length inside each unit when a unit has none)."""
    parts: dict[str, list] = {}
    for u, (a, b), meta in zip(units, spans, metas):
        parts.setdefault(u.paragraph_id, []).append((u, a, b, meta or {}))
    segments = []
    for pid, group in parts.items():
        para = next(p for p in paras if p.id == pid)
        words = []
        for u, a, b, meta in group:
            for s, e, t0, t1 in meta.get("word_times") or []:
                words.append({"start": u.char_start + s, "end": u.char_start + e,
                              "t0": round(min(a + t0, b), 3), "t1": round(min(a + t1, b), 3)})
        sentence_spans = para.sentence_spans or [(0, len(para.text))]   # never fails (one sentence at worst)
        ranges = [(u.char_start, u.char_start + len(u.plain_text), a, b) for u, a, b, _ in group]
        segments.append({"paragraph_id": pid, "kind": para.kind, "start_s": round(group[0][1], 3),
                         "end_s": round(group[-1][2], 3), "text": para.text,
                         "cues": [x.to_json() for x in cues.get(pid, [])], "words": words,
                         "sentences": sentence_times(sentence_spans, words, ranges)})
    return segments


def reading_segments(section: Section, units: list[Unit], spans: list[tuple[float, float]], metas: list[dict],
                     cues: dict[str, list[Cue]]) -> tuple[list[dict], str]:
    """A rendered chapter's segments (a take's segment shape; the title unit, when there is one,
    is the segment `sNN.title` of kind "heading" whose text is the spoken title) and its timing:
    "words" when no text unit needs timing (`align.needs_timing`), else "paragraphs". A sentence without timed
    words gets its paragraph's span: estimating inside a paragraph from character counts can be
    seconds off, and the reader should then play from the paragraph's start."""
    paras = list(section.paragraphs)
    if any(u.kind == "title" for u in units):
        paras.insert(0, Paragraph(f"{section.id}.title", "heading", section.spoken_title))
    segments = take_segments(paras, units, spans, metas, cues)
    for seg in segments:
        for s in seg["sentences"]:
            if not any(s["start"] <= w["start"] < s["end"] for w in seg["words"]):
                s["t0"], s["t1"] = seg["start_s"], seg["end_s"]
    aligned = not any(needs_timing(u.plain_text, m) for u, m in zip(units, metas) if u.kind == "text")
    return segments, "words" if aligned else "paragraphs"


class TakePipeline:
    def __init__(self, services: StudioServices):
        self.s = services

    def _context(self, ctx: JobContext):
        job = ctx.job
        book = self.s.store.book(job.book_id)
        section = book.section(job.payload["passage"]["section_id"])
        return book, section, passage_paragraphs(section, job.payload["passage"])

    def phases(self, ctx: JobContext) -> dict[str, int]:
        _book, section, paras = self._context(ctx)
        return {"enrich": 1, "narrate": len(plan_units(section, {}, read_titles=False, paragraphs=paras)), "package": 1}

    def steps(self, ctx: JobContext):
        job, store = ctx.job, self.s.store
        settings = job.payload["settings"]
        book, section, paras = self._context(ctx)
        tdir = store.take_dir(job.take_id)
        enricher = self.s.enricher()
        windows = make_windows([p for p in paras if p.kind == "text"])
        parallel = int(self.s.studio.get("llm_parallel", 4))

        def enrich(c: JobContext):
            self._set_take(job.take_id, status="enriching")
            c.set_current("Adding cues (LLM)…")
            cues = enricher.enrich_windows(windows, settings, parallel=parallel, should_stop=c.should_stop)
            if c.should_stop():
                raise StepInterrupted("enrichment interrupted")
            store.write_json(tdir.relative_to(store.root) / "cues.json",
                             {"cues": {pid: [x.to_json() for x in v] for pid, v in cues.items()},
                              "dropped": enricher.stats["dropped"], "requested": enricher.stats["requested"]})

        yield Step("enrich", "enrich", enrich, "llm" if enricher.pending(windows, settings) else "none")
        saved = store.read_json(tdir.relative_to(store.root) / "cues.json", default={"cues": {}})
        cues = {pid: [Cue.from_json(x) for x in v] for pid, v in saved["cues"].items()}
        advanced = settings.get("advanced") or {}
        pause = float(advanced.get("paragraph_pause_s", 0.75))
        sentence_pause = float(advanced.get("sentence_pause_s", self.s.studio.get("sentence_pause_s", 0.6)))
        align = bool(self.s.studio.get("align_words", True))
        units = plan_units(section, cues, read_titles=False, paragraph_pause_s=pause, paragraphs=paras)
        units_dir = tdir / "units"
        for i, unit in enumerate(units):
            def narrate(c: JobContext, i=i):
                if i == 0:
                    self._set_take(job.take_id, status="narrating")
                c.set_current(f"Narrating {i + 1} of {len(units)}")
                narrate_unit(self.s, c, units, i, units_dir, settings.get("voice"), priority=0,
                             sentence_pause_s=sentence_pause, align=align, language=book.language)
                c.set_progress("narrate", i + 1, len(units))
            yield Step("narrate", f"narrate:{unit.key}", narrate, "tts")

        def package(c: JobContext):
            c.set_current("Packaging the take")
            audio, sr, spans = assemble_units(units, units_dir)
            duration = encode_m4a(audio, sr, tdir / "take.m4a", title=f"Take {job.take_id[-3:]}", album=book.title,
                                  artist=book.author)
            metas = [store.read_json(units_dir.relative_to(store.root) / f"{u.file_stem}.json") or {} for u in units]
            segments = take_segments(paras, units, spans, metas, cues)
            text_paras = [p for p in paras if p.kind == "text"]
            words = sum(p.words for p in text_paras)
            checked = [(m["wer"], m["words"]) for m in metas if m.get("wer") is not None]
            wer = round(sum(w * n for w, n in checked) / max(1, sum(n for _, n in checked)), 4) if checked else None
            checks = {"fidelity_ok": all(fidelity_ok(p.text, cues.get(p.id, [])) for p in text_paras),
                      "cues": sum(len(cues.get(p.id, [])) for p in text_paras),
                      "cues_per_1000": cue_density({p.id: cues.get(p.id, []) for p in text_paras}, words),
                      "wer": wer, "dropped_edits": int(saved.get("dropped", 0)),
                      "failed_units": sum(1 for m in metas if m and not m.get("ok", True))}
            self._set_take(job.take_id, status="done", duration_s=round(duration, 2), segments=segments, checks=checks)
            c.job.audio_done_s = duration
            self.s.runtime.submit("studio:asr-unload", self.s.unload_checkers, lane="batch").future.result()

        yield Step("package", "package", package, "none")

    def _set_take(self, take_id: str, **fields) -> None:
        self.s.patch_take(take_id, **fields)


# ---- render --------------------------------------------------------------------------

class RenderPipeline:
    """A book's chapters: extract, enrich in batches, narrate every unit; each narrated chapter is handed to the
    packaging pool (`package:{sid}`) and packaged there while the next one is narrated, then marked done and the
    .m4b rebuilt in the background; `package:m4b` packages whatever is left and builds the .m4b once more."""

    def __init__(self, services: StudioServices):
        self.s = services
        # What failed in the background, per job id and key (a chapter's section id, or "m4b"), across runs of
        # the job: raised by its next step.
        self._failures: dict[str, dict[str, str]] = {}
        self._failures_lock = threading.Lock()

    def _report(self, c: JobContext, key: str, what: str, exc: Exception) -> None:
        """A background failure: logged with ids, its kind and place, kept for the job's next step and shown on
        the job at once; only logged for a job the manager no longer knows (book deleted)."""
        log.error("job %s: background packaging (%s) failed: %s", c.job.id, key, safe_error(exc))
        message = f"{what} failed: {_failure(exc)}"
        if not _known(self.s.manager, c.job.id):
            return
        with self._failures_lock:
            self._failures.setdefault(c.job.id, {})[key] = message
        c.emit(message, log_it=False)

    def _raise_failures(self, job_id: str) -> None:
        with self._failures_lock:
            messages = list(self._failures.pop(job_id, {}).values())
        if messages:
            raise PackagingFailed("; ".join(messages))

    def _drop_failures(self, job_id: str) -> None:
        with self._failures_lock:
            self._failures.pop(job_id, None)

    def _sections(self, ctx: JobContext) -> tuple[object, list[Section]]:
        """The render's sections: fixed by its plan once Extract ran (include flags changed later,
        e.g. while it is paused, must not shift chapters under a running render)."""
        book = self.s.store.book(ctx.job.book_id)
        plan = self.s.store.read_json(f"jobs/{ctx.job.id}/plan.json")
        if plan and plan.get("sections"):
            by_id = {s.id: s for s in book.sections}
            return book, [by_id[sid] for sid in plan["sections"] if sid in by_id]
        wanted = ctx.job.payload.get("sections")
        sections = [s for s in book.sections if (s.id in wanted if wanted else s.include)]
        return book, sections

    def _settings(self, ctx: JobContext) -> dict:
        return ctx.job.payload.get("settings") or {}

    def phases(self, ctx: JobContext) -> dict[str, int]:
        book, sections = self._sections(ctx)
        windows = [w for s in sections for w in make_windows(s.paragraphs)]
        parallel = max(1, int(self.s.studio.get("llm_parallel", 4)))
        read_titles = (self._settings(ctx).get("advanced") or {}).get("read_titles", True)
        units = sum(len(plan_units(s, {}, read_titles=read_titles)) for s in sections)
        return {"extract": 1, "enrich": -(-len(windows) // parallel), "narrate": units, "package": len(sections) + 1}

    def steps(self, ctx: JobContext):
        job, store = ctx.job, self.s.store
        settings = self._settings(ctx)
        advanced = settings.get("advanced") or {}
        book, sections = self._sections(ctx)
        jdir = store.job_dir(job.id)
        rel = jdir.relative_to(store.root)
        parallel = max(1, int(self.s.studio.get("llm_parallel", 4)))
        language = self.s.text_language(job.book_id)

        def audio_s() -> float:
            finished = {sid: r["duration_s"] for sid, r in self.s.section_states(job.book_id)[0].items()}
            return round(sum(s.est_audio_s for s in sections) * measured_pace(book.sections, finished), 1)

        def extract(c: JobContext):
            words = sum(s.words for s in sections)
            c.job.audio_total_s = audio_s()
            c.job.chapters = [{"section_id": s.id, "title": s.spoken_title.rstrip(".") or s.title, "status": "pending",
                               "progress": 0.0, "duration_s": None} for s in sections]
            c.set_eta(words * SECONDS_PER_WORD_GUESS[language] + words / 3600 * 60)
            store.write_json(rel / "plan.json", {"sections": [s.id for s in sections]})

        yield Step("extract", "extract", extract, "none")

        enricher = self.s.enricher()
        total_words = sum(s.words for s in sections)
        windows = [w for s in sections for w in make_windows(s.paragraphs)]
        batches = [windows[i:i + parallel] for i in range(0, len(windows), parallel)]
        prefix = "enrich:"
        if any(w.has_han for w in windows):
            # A saved whitespace batch may have skipped whole chapters. Its number no
            # longer identifies the same text. Never change cues underneath existing audio.
            prefix = f"enrich:han1:{parallel}:"
            if any(key.startswith("narrate:") for key in job.done):
                job.phases["enrich"] = {"done": len(batches), "total": len(batches)}
                batches = []
            else:
                job.audio_total_s = audio_s()
                job.phases["enrich"] = {"done": sum(k.startswith(prefix) for k in job.done), "total": len(batches)}
        for bi, batch in enumerate(batches):
            def enrich(c: JobContext, bi=bi, batch=batch):
                c.set_current(f"Adding cues · batch {bi + 1} of {len(batches)}")
                dropped_before = enricher.stats["dropped"]
                cues = enricher.enrich_windows(batch, settings, parallel=parallel, should_stop=c.should_stop)
                if c.should_stop():
                    raise StepInterrupted("enrichment interrupted")
                saved = store.read_json(rel / "cues.json", default={"cues": {}, "dropped": 0})
                saved["cues"].update({pid: [x.to_json() for x in v] for pid, v in cues.items()})
                saved["dropped"] = saved.get("dropped", 0) + enricher.stats["dropped"] - dropped_before
                store.write_json(rel / "cues.json", saved)
                # windows of a batch run concurrently, so a batch takes about one window's time
                per_batch = max(enricher.stats["seconds"] / max(1, enricher.stats["windows"]), 5.0)
                c.set_eta((len(batches) - bi - 1) * per_batch + total_words * SECONDS_PER_WORD_GUESS[language])
            yield Step("enrich", f"{prefix}{bi}", enrich, "llm" if enricher.pending(batch, settings) else "none")

        cues = saved_cues(store, rel / "cues.json")
        sentence_pause = float(advanced.get("sentence_pause_s", self.s.studio.get("sentence_pause_s", 0.6)))
        # Word timings as it goes, for the reader (off by default until measured: bench/align_cost.py).
        align = bool(self.s.studio.get("align_renders", False))
        plans = {s.id: render_units(s, cues, settings, self.s.section_breaks(book.id, s)) for s in sections}
        folder = self.s.output_folder(book.author, book.title)
        pool, m4b = self.s.package_pool(), self.s.m4b_path(book)
        gaps = {s.id: chapter_gaps(plans[s.id]) for s in sections}
        # Each chapter's place in the render, its file and its track number: numbered by its place among the
        # book's readable sections, so partial renders line up.
        planned = {s.id for s in sections}
        targets: dict[str, tuple[int, Path, int]] = {}
        for n, section in enumerate(sections):
            number = _chapter_number(book, section.id, planned)
            name = _safe_name(f"{number:02d} – {section.title or section.label or section.id}") + ".m4a"
            targets[section.id] = (n, folder / name, number)

        def rebuild_m4b(c: JobContext, *, final: bool) -> None:
            # The .m4b always covers the whole book: every readable chapter that has been rendered
            # (by this or an earlier render), so re-rendering one chapter never shrinks the book.
            # Rebuilt after every chapter, so a long book can be listened to while it renders;
            # until it is complete its comment tag says how many chapters it has. Each chapter's
            # file is the newest one a render recorded for it: numbers shift when the readable
            # sections change, so another chapter's old file can carry the same number.
            files, wanted = self.s.m4b_chapters(book.id, {s.id for s in sections})
            if not files:
                return
            complete = len(files) == wanted
            comment = None if complete else (f"{len(files)} of {wanted} chapters rendered" if final
                                             else f"Rendering: {len(files)} of {wanted} chapters")
            cover = store.cover(book.id)
            out = build_m4b(files, folder / (_safe_name(f"{book.author} – {book.title}") + ".m4b"),
                            title=book.title, author=book.author, cover=cover[0] if cover else None,
                            comment=comment)
            c.job.output = {"folder": str(folder), "m4b": str(out)}
            if final:
                store.update_book_meta(book.id, status="done" if complete else "tuning", output=c.job.output)
                if not complete:
                    c.emit(f"The .m4b has {len(files)} of {wanted} chapters; render the rest to complete it")

        def current(record: dict | None, sid: str) -> bool:
            """Whether a package record describes the file this render makes of the chapter now."""
            return bool(record) and (record.get("layout") == PAUSE_LAYOUT and record.get("encoding") == audio_encoding()
                                     and record.get("gaps") == [round(float(g), 6) for g in gaps[sid]])

        def chapter_file(sid: str) -> Path:
            """Where the chapter's file is: the one recorded once it was done (numbers shift when the readable
            sections change), else where this render puts it."""
            n, path, _number = targets[sid]
            recorded = job.chapters[n].get("file")
            return Path(recorded) if recorded else path

        def packaged(sid: str) -> bool:
            """Done, its file in place and its package record current: nothing left to package."""
            return (job.chapters[targets[sid][0]].get("status") == "done" and chapter_file(sid).exists()
                    and current(self.s.package_record(job.id, sid), sid))

        def save(c: JobContext) -> None:
            for _attempt in range(4):
                try:
                    c.save()
                    return
                except RuntimeError:     # the job thread changed the record while it was being serialized
                    continue
            log.warning("job %s: not saved from the packaging pool; its next step saves it", c.job.id)

        def background_rebuild(c: JobContext) -> None:
            try:
                rebuild_m4b(c, final=False)
            except Exception as exc:  # noqa: BLE001 - reported on the job, raised by its next step
                self._report(c, "m4b", "Updating the audiobook (.m4b)", exc)

        def package_task(c: JobContext, section: Section) -> None:
            # A pool thread, while the job thread narrates: never change the record's dicts in place (the job
            # thread serializes them); replace the chapter's dict and rebind `output` instead.
            sid = section.id
            n, _path, number = targets[sid]
            units, units_dir = plans[sid], jdir / "units" / sid
            try:
                record = self.s.package_record(c.job.id, sid)
                out = chapter_file(sid)
                if current(record, sid) and out.exists():
                    if c.job.chapters[n].get("status") == "done":
                        return
                    duration = float(record["duration_s"])
                else:
                    made = package_chapter_file([units_dir / f"{u.file_stem}.flac" for u in units], gaps[sid], out,
                                                title=section.spoken_title or section.title, album=book.title,
                                                artist=book.author, track=number, previous=record)
                    if not _known(self.s.manager, c.job.id):
                        return
                    self.s.write_package_record(c.job.id, sid, gaps[sid], made.duration_s, c.job.id,
                                                loudness=made.loudness)
                    duration = made.duration_s
                if not _known(self.s.manager, c.job.id):
                    return
                c.job.chapters[n] = {**c.job.chapters[n], "status": "done", "progress": 1.0,
                                     "duration_s": round(duration, 1), "file": str(out), "finished_at": time.time(),
                                     **chapter_checks(store, units, units_dir)}
                c.job.output = {**c.job.output, "folder": str(folder)}
                save(c)
                pool.rebuild(str(m4b), lambda: background_rebuild(c))
            except Exception as exc:  # noqa: BLE001 - reported on the job, raised by its next step
                self._report(c, sid, f"Packaging chapter {n + 1} ({sid})", exc)

        def hand_out(c: JobContext, section: Section) -> None:
            # A failure kept for the chapter stays: this may return its still-running task, not a new one.
            pool.submit(job.id, section.id, lambda: package_task(c, section))

        # Running again (after a pause, a failure or a restart): failures kept so far were raised already or
        # came while the job was stopped (their events are on it), and every chapter they concern is handed
        # out again here or by package:m4b. A hand-off marks `package:{sid}` done, not the chapter.
        self._drop_failures(job.id)
        for section in sections:
            if f"package:{section.id}" in job.done and job.chapters[targets[section.id][0]].get("status") != "done":
                hand_out(ctx, section)

        for n, section in enumerate(sections):
            units = plans[section.id]
            units_dir = jdir / "units" / section.id
            for i, unit in enumerate(units):
                def narrate(c: JobContext, section=section, units=units, i=i, units_dir=units_dir, n=n):
                    self._raise_failures(job.id)
                    c.set_current(f"Ch. {section.label.replace('Chapter ', '') + ' · ' if section.label else ''}"
                                  f"{section.title}")
                    meta = narrate_unit(self.s, c, units, i, units_dir, settings.get("voice"), priority=1,
                                        sentence_pause_s=sentence_pause, align=align, language=book.language)
                    chapter = c.job.chapters[n]
                    chapter["status"] = "running"
                    chapter["progress"] = round((i + 1) / len(units), 3)
                    c.job.audio_done_s += meta["duration_s"] + units[i].gap_after_s
                    done_words = c.job.stats.get("narrate_words", 0)
                    c.set_eta(max(0, total_words - done_words) * _seconds_per_word(c.job, language))
                yield Step("narrate", f"narrate:{section.id}:{unit.key}", narrate, "tts")

            # Packaged as soon as it is narrated, so it can be played right away, but in the background: the
            # next chapter is narrated meanwhile. The chapter stays running at 100 % until it is done.
            def package_chapter(c: JobContext, section=section):
                self._raise_failures(job.id)
                hand_out(c, section)
            yield Step("package", f"package:{section.id}", package_chapter, "none")

        def package_book(c: JobContext):
            self._raise_failures(job.id)
            for section in sections:
                if not packaged(section.id):
                    hand_out(c, section)
            c.set_current("Packaging the last chapters")
            pool.wait(job.id)
            self._raise_failures(job.id)
            # A failure cleared when this run started can belong to a task that was still running then (the
            # hand-out got that task back, not a new one): never finish with a chapter left unpackaged.
            left = [f"Chapter {targets[s.id][0] + 1} ({s.id}) was not packaged; resume the render to package it again"
                    for s in sections if not packaged(s.id)]
            if left:
                raise PackagingFailed("; ".join(left))
            c.set_current("Building the audiobook (.m4b)")
            # After any background rebuild of the file (and its follow-up), so none lands after this one.
            pool.rebuild_now(str(m4b), lambda: rebuild_m4b(c, final=True))
            self._drop_failures(job.id)     # a failed background rebuild is superseded (its event stays)
            self.s.runtime.submit("studio:asr-unload", self.s.unload_checkers,
                                  lane="batch").future.result()
        yield Step("package", "package:m4b", package_book, "none")


# ---- repackage: a rendered book's files laid out again, nothing narrated ----------------------

def _track(value) -> int | None:
    head = str(value or "").split("/")[0].strip()
    return int(head) if head.isdigit() else None


class RepackagePipeline:
    """A rendered book's chapter files and .m4b rebuilt from its stored narrated units with the current
    pauses (`chapter_gaps`, layout `PAUSE_LAYOUT`): one step per chapter (`repackage:{sid}`), then the
    .m4b (`repackage:m4b`). The first chapter step of a run hands every chapter not done yet to the
    packaging pool (`[studio] package_workers` at once), once the book's other jobs (a paused render) have no
    chapter left in the pool; each step then waits for its own chapter. Each
    chapter's newest rendered file is replaced in place (same path and tags, written to a temporary file
    first), then its package record says how it is laid out (and the gain it was measured at, reused next
    time), so the reader times it right. A chapter already laid out this way is left alone, so a resumed or
    repeated job only does what is left; one whose narrated units are gone is kept as it was. A chapter not
    started when the job is paused, cancelled or stopped does nothing; the next run hands it out again.
    No model, no words changed."""

    def __init__(self, services: StudioServices):
        self.s = services

    def phases(self, ctx: JobContext) -> dict[str, int]:
        return {"package": len(ctx.job.payload.get("sections") or []) + 1}

    def steps(self, ctx: JobContext):
        sids = list(ctx.job.payload.get("sections") or [])
        handed: dict[str, Future] = {}     # sid -> what this run handed to the pool

        def task(c: JobContext, sid: str) -> None:
            if c.job.cancel_requested or c.job.user_paused or c.job.status != "running":
                raise StepInterrupted("the repackage stopped before this chapter started")
            self._chapter(c, sid)

        def hand_out(c: JobContext, sid: str) -> None:
            # A task still pending from an earlier run of this job is returned instead of a second one.
            handed[sid] = self.s.package_pool().submit(c.job.id, sid, lambda: task(c, sid))

        for i, sid in enumerate(sids):
            def chapter(c: JobContext, sid=sid, i=i):
                if not handed:
                    # Another job of the book (a paused render) may still package one of its chapters in the
                    # background: two writers on one file, and the last rename wins. Wait for them first.
                    for other in self.s.manager.jobs():
                        if other.book_id == c.job.book_id and other.id != c.job.id:
                            self.s.package_pool().wait(other.id)
                    for x in sids:
                        if f"repackage:{x}" not in c.job.done:
                            hand_out(c, x)
                c.set_current(f"Repackaging chapters · {i} of {len(sids)} done")
                fut = handed.get(sid)
                # Skipped while the job was paused, and resumed before this step ran: hand it out again
                # (returning the same finished future would make the job re-run this step forever).
                if fut is None or (fut.done() and isinstance(fut.exception(), StepInterrupted)):
                    hand_out(c, sid)
                handed[sid].result()
            yield Step("package", f"repackage:{sid}", chapter, "none")

        def book(c: JobContext):
            c.set_current("Rebuilding the audiobook (.m4b)")
            self._m4b(c, set(sids))
        yield Step("package", "repackage:m4b", book, "none")

    def _chapter(self, c: JobContext, sid: str) -> None:
        # A pool thread. Nothing of a job the manager no longer knows (its book was deleted) is written: its
        # record, events or state would bring the removed folder back.
        book = self.s.store.book(c.job.book_id)
        section = book.section(sid)
        rendered = self.s.section_states(book.id)[0].get(sid)
        if rendered is None:
            if _known(self.s.manager, c.job.id):
                c.emit(f"{sid}: no rendered file any more; nothing to repackage")
            return
        render = self.s.manager.job(rendered["job_id"])
        record = self.s.package_record(render.id, sid) or {}
        if record.get("layout") == PAUSE_LAYOUT and record.get("encoding") == audio_encoding():
            return
        units, _cues, units_dir = self.s.render_plan(render, section, self.s.section_breaks(book.id, section))
        missing = [u.key for u in units if not (units_dir / f"{u.file_stem}.flac").exists()]
        if missing or not units:
            if _known(self.s.manager, c.job.id):
                c.emit(f"{sid}: {len(missing)} narrated paragraph(s) are missing, so its file is kept as it was "
                       "(render the chapter again)")
            return
        path = Path(rendered["file"])
        tags = probe_tags(path)
        gaps = chapter_gaps(units)
        packaged = package_chapter_file([units_dir / f"{u.file_stem}.flac" for u in units], gaps, path,
                                        title=tags.get("title") or section.spoken_title or section.title,
                                        album=tags.get("album") or book.title, artist=tags.get("artist") or book.author,
                                        track=_track(tags.get("track")), previous=record)
        if not (_known(self.s.manager, render.id) and _known(self.s.manager, c.job.id)):
            return
        self.s.write_package_record(render.id, sid, gaps, packaged.duration_s, c.job.id, loudness=packaged.loudness)
        # A pool thread: replace the chapter's dict instead of adding to it while another thread serializes it.
        for k, ch in enumerate(render.chapters):
            if ch.get("section_id") == sid and ch.get("file") == str(path):
                render.chapters[k] = {**ch, "duration_s": round(packaged.duration_s, 1)}
        replace(c, job=render).save()      # the render's record: the chapter's new length

    def _m4b(self, c: JobContext, planned: set[str]) -> None:
        book = self.s.store.book(c.job.book_id)
        output = self.s.store.book_meta(book.id).get("output") or {}
        path = Path(output["m4b"]) if output.get("m4b") else self.s.m4b_path(book)

        def build() -> Path | None:
            files, wanted = self.s.m4b_chapters(book.id, planned)
            if not files:
                return None
            cover = self.s.store.cover(book.id)
            return build_m4b(files, path, title=book.title, author=book.author, cover=cover[0] if cover else None,
                             comment=None if len(files) == wanted else f"{len(files)} of {wanted} chapters rendered")

        # Never at the same time as another build of this file (a render's background rebuild).
        out = self.s.package_pool().rebuild_now(str(path), build)
        if out is not None:
            c.job.output = {"folder": output.get("folder") or str(out.parent), "m4b": str(out)}


# ---- word timings for a rendered chapter (the reader) ---------------------------------------

_RUNTIME_CONTROL = (CancelledError, Preempted, JobCancelled, MemoryBudgetExceeded, ModelUnavailable)


class AlignPipeline:
    """Word timings for a rendered chapter, so the reader can follow the narration word by word
    and play from any sentence. Runs the aligner (batch lane) over the chapter's stored units of
    the render the job was asked for, unit by unit (steps `align:{sid}:{unit key}`), and writes
    `word_times` and `timing_rev` into each unit's meta (atomic, 0600). A unit that doesn't need
    timing (`align.needs_timing`) is skipped, so a resumed or repeated job only does what is left.
    A unit the aligner fails on stays untimed and the job still finishes (the next request retries
    it); the aligner is unloaded at the end (`align:{sid}:unload`)."""

    def __init__(self, services: StudioServices):
        self.s = services

    def _target(self, ctx: JobContext) -> tuple[object, Section, list[Unit], Path]:
        job = ctx.job
        book = self.s.store.book(job.book_id)
        section = book.section(job.payload["section_id"])
        render = self.s.manager.job(job.payload["render_job_id"])
        units, _cues, units_dir = self.s.render_plan(render, section)
        return book, section, [u for u in units if u.plain_text.strip()], units_dir

    def phases(self, ctx: JobContext) -> dict[str, int]:
        return {"align": len(self._target(ctx)[2])}

    def steps(self, ctx: JobContext):
        job, store, runtime = ctx.job, self.s.store, self.s.runtime
        book, section, units, units_dir = self._target(ctx)
        rel = units_dir.relative_to(store.root)

        for i, unit in enumerate(units):
            def align(c: JobContext, unit=unit, i=i):
                aligner = self.s.aligner
                if aligner is None:
                    raise ValueError("Word timing is turned off (studio.align_words).")
                meta_rel = rel / f"{unit.file_stem}.json"
                meta = store.read_json(meta_rel)
                if meta is None:
                    raise ValueError(f"The narrated unit {unit.key} is missing; render the chapter again.")
                if not needs_timing(unit.plain_text, meta):
                    return
                c.set_current(f"Timing words for the reader · {i + 1} of {len(units)}")
                audio, sr = read_flac(units_dir / f"{unit.file_stem}.flac")
                try:
                    words = runtime.submit(f"studio:align:{unit.key}",
                                           lambda: aligner.align(audio, sr, unit.plain_text, book.language),
                                           lane="batch", priority=1).future.result()
                except _RUNTIME_CONTROL:
                    raise
                except Exception as exc:  # noqa: BLE001 - one untimed paragraph must not stop the chapter
                    log.warning("align job %s: unit %s not timed (%s)", job.id, unit.key, type(exc).__name__)
                    c.job.stats["align_failed"] = int(c.job.stats.get("align_failed", 0)) + 1
                    return
                meta = store.read_json(meta_rel) or meta
                meta.update(word_times=[[w["start"], w["end"], w["t0"], w["t1"]] for w in words],
                            timing_rev=TIMING_REV)
                store.write_json(meta_rel, meta)
            yield Step("align", f"align:{section.id}:{unit.key}", align, "tts")

        def finish(c: JobContext):
            if self.s.aligner is not None:
                runtime.submit("studio:align-unload", self.s.aligner.unload, lane="batch", priority=1).future.result()
            failed = int(c.job.stats.get("align_failed", 0))
            if failed:
                c.emit(f"{failed} of {len(units)} paragraphs could not be timed; opening the chapter again retries them")
        yield Step("align", f"align:{section.id}:unload", finish, "none")


# ---- calibration -----------------------------------------------------------------------

PROBES = [
    ("The wallowing ascent had taken nearly all day, the descent only about a minute.", "the descent", "only about a minute"),
    ("Then my hopes were reduced to getting up in time to see the sunset.", "to see the sunset", "to see the sunset"),
]
# Lowest Expressiveness level for each cue. Timing-first: only cues that change timing are on the slider
# (monotone 0-20 < natural 21-60 < lively 61-100); tone cues stay at "theatrical", which it no longer reaches.
CANDIDATES = {
    "point": {"pause": "monotone", "long pause": "natural", "sighs": "theatrical", "laughs softly": "theatrical",
              "gasps": "theatrical", "clears throat": "theatrical"},
    "span": {"emphasis": "theatrical", "slow": "lively", "whisper": "theatrical", "soft": "theatrical", "fast": "lively"},
    "line": {"with quiet wonder": "natural", "with rising excitement": "lively", "solemnly": "natural",
             "calm and warm": "natural", "tense and urgent": "lively"},
}
LINE_MIN_LEVEL = "theatrical"   # tone-of-voice lines: tone, not timing
BASELINE_TAKES, CUE_TAKES = 3, 2
MEASURED = {"point:pause": ("max_gap_s", "up"), "point:long pause": ("max_gap_s", "up"),
            "span:slow": ("duration_s", "up"), "span:fast": ("duration_s", "down"),
            "span:whisper": ("rms_db", "down"), "span:soft": ("rms_db", "down")}
STOPWORDS = {"with", "and", "the", "a", "of", "to", "in"}


def _cued_text(kind: str, name: str, probe: tuple[str, str, str]) -> tuple[str, list[Cue]]:
    text, point_before, span = probe
    if kind == "line":
        return text, [Cue("line", name, 0, 0)]
    if kind == "point":
        at = text.index(point_before)
        return text, [Cue("point", name, at, at)]
    at = text.index(span)
    return text, [Cue("span", name, at, at + len(span))]


def signal_metrics(audio: np.ndarray, sr: int, region: tuple[float, float] = (0.0, 1.0)) -> dict:
    frame = max(1, int(sr * 0.01))
    n = len(audio) // frame
    if n < 3:
        return {"duration_s": len(audio) / sr, "max_gap_s": 0.0, "rms_db": -100.0}
    energy = np.sqrt(np.mean(audio[: n * frame].reshape(n, frame) ** 2, axis=1))
    db = 20 * np.log10(energy + 1e-10)
    voiced = db > max(float(db.max()) - 35.0, -60.0)
    idx = np.nonzero(voiced)[0]
    gaps, run = [], 0
    for v in voiced[idx[0]: idx[-1] + 1] if idx.size else []:
        if v:
            if run:
                gaps.append(run)
            run = 0
        else:
            run += 1
    a, b = int(region[0] * n), max(int(region[0] * n) + 1, int(region[1] * n))
    seg = energy[a:b]
    return {"duration_s": round(len(audio) / sr, 3), "max_gap_s": round(max(gaps, default=0) * 0.01, 3),
            "rms_db": round(float(20 * np.log10(np.sqrt(np.mean(seg ** 2)) + 1e-10)), 2)}


def calibration_verdicts(rows: list[dict]) -> dict[str, dict]:
    base = [r for r in rows if r["cue"] is None]
    out: dict[str, dict] = {}
    for cue in sorted({r["cue"] for r in rows if r["cue"]}):
        rs = [r for r in rows if r["cue"] == cue]
        if any(r["spoken"] for r in rs):
            out[cue] = {"pass": False, "effect": "n/a", "reason": "read aloud"}
            continue
        if any(r["wer"] > 0.15 for r in rs):
            out[cue] = {"pass": False, "effect": "n/a", "reason": f"word errors (max WER {max(r['wer'] for r in rs):.2f})"}
            continue
        if cue in MEASURED and base:
            # Compare within each probe sentence (their natural pauses and lengths differ),
            # and require the effect on every probe.
            metric, direction = MEASURED[cue]
            parts, ok = [], True
            for probe in sorted({r.get("probe", 0) for r in rs}):
                b = [r[metric] for r in base if r.get("probe", 0) == probe]
                values = [r[metric] for r in rs if r.get("probe", 0) == probe]
                if not b or not values:
                    continue
                hit = min(values) > max(b) if direction == "up" else max(values) < min(b)
                ok = ok and hit
                parts.append(f"probe {probe}: {min(values):.2f}–{max(values):.2f} vs. no-cue {min(b):.2f}–{max(b):.2f}"
                             + ("" if hit else " (no effect)"))
            out[cue] = {"pass": ok, "effect": "measured", "reason": f"{metric} " + "; ".join(parts)}
            continue
        out[cue] = {"pass": True, "effect": "unmeasured", "reason": "not read aloud; effect judged by ear"}
    return out


class CalibratePipeline:
    def __init__(self, services: StudioServices):
        self.s = services

    def _plan(self) -> list[tuple[str, str, int, int]]:
        plan = [("", "", p, t) for p in range(len(PROBES)) for t in range(BASELINE_TAKES)]
        for kind, names in CANDIDATES.items():
            for name in names:
                plan += [(kind, name, p, t) for p in range(len(PROBES)) for t in range(CUE_TAKES)]
        return plan

    def _run_dir(self, job: JobRecord) -> Path:
        return self.s.results_dir / "cues" / time.strftime("%Y%m%d-%H%M", time.localtime(job.created_at))

    def phases(self, ctx: JobContext) -> dict[str, int]:
        return {"narrate": len(self._plan()), "package": 1}

    def steps(self, ctx: JobContext):
        job = ctx.job
        run_dir = self._run_dir(job)
        voice_id = (job.payload.get("settings") or {}).get("voice")
        plan = self._plan()
        for i, (kind, name, p, t) in enumerate(plan):
            def clip(c: JobContext, kind=kind, name=name, p=p, t=t, i=i):
                probe = PROBES[p]
                text, cues = (probe[0], []) if not kind else _cued_text(kind, name, probe)
                tts = normalize_protected(render_tts_text(text, cues), _normalizer(self.s.settings, text))
                voice = self.s.voice(voice_id)
                rt = self.s.runtime

                def synth():
                    engine = rt.engine(voice.model)
                    return engine.synthesize_unit(tts, voice, pinned=None, previous=None, should_stop=rt.preempt_requested)

                result = rt.submit(f"studio:cal:{i}", synth, lane="batch", priority=2).future.result()
                sr = result.sample_rate
                audio = audiolib.trim_silence(result.audio, sr, 20, 60)
                hyp = rt.submit("studio:asr", lambda: self.s.checker.transcribe(audio, sr), lane="batch",
                                priority=2).future.result()
                region = (0.0, 1.0)
                if kind == "span":
                    at = cues[0].start
                    region = (at / len(text), min(1.0, (cues[0].end + 2) / len(text)))
                cue_words = [w for w in re.findall(r"[a-z]+", name.lower()) if w not in STOPWORDS]
                hyp_words = set(re.findall(r"[a-z]+", hyp.lower()))
                text_words = set(re.findall(r"[a-z]+", text.lower()))
                spoken = any(w in hyp_words and w not in text_words for w in cue_words)
                stem = f"{kind or 'none'}-{re.sub(r'[^a-z]+', '_', name) or 'baseline'}-p{p}-t{t}"
                run_dir.mkdir(parents=True, exist_ok=True)
                (run_dir / f"{stem}.mp3").write_bytes(audiolib.encode(audio, sr, "mp3"))
                row = {"cue": f"{kind}:{name}" if kind else None, "probe": p, "take": t, "text": tts,
                       "transcript": hyp, "wer": word_error_rate(text, hyp), "spoken": spoken, "clip": f"{stem}.mp3",
                       **signal_metrics(audio, sr, region)}
                (run_dir / f"{stem}.json").write_text(json.dumps(row))
                c.set_current(f"Calibrating {kind + ' ' + name if kind else 'baseline'} ({i + 1}/{len(plan)})")
            yield Step("narrate", f"clip:{i}", clip, "tts")

        def analyze(c: JobContext):
            rows = [json.loads(p.read_text()) for p in sorted(run_dir.glob("*.json"))]
            verdicts = calibration_verdicts(rows)
            write_palette(self.s.palette_path, verdicts)
            from .report import write_calibration_report
            write_calibration_report(run_dir, rows, verdicts)
            archive = run_dir.parent / "_archive"
            for old in run_dir.parent.iterdir():
                if old.is_dir() and old != run_dir and old.name != "_archive":
                    archive.mkdir(exist_ok=True)
                    shutil.move(str(old), str(archive / old.name))
            self.s.reload_palette()
            c.job.output = {"folder": str(run_dir), "m4b": None}
            self.s.runtime.submit("studio:asr-unload", lambda: self.s.checker.unload(), lane="batch").future.result()
        yield Step("package", "analyze", analyze, "none")


def write_palette(path: Path, verdicts: dict[str, dict]) -> None:
    passed = {k for k, v in verdicts.items() if v["pass"]}
    lines = ["# Drama 3 cue palette for the Audiobook Studio (see docs/DRAMA3-CUES.md).",
             "# Written by `lectern studio calibrate` on " + time.strftime("%Y-%m-%d %H:%M") + ": only cues that were never",
             "# read aloud and (where measurable) changed the audio are kept. Values = lowest Expressiveness level:",
             "#   monotone (0-20) < natural (21-60) < lively (61-100); theatrical is off the slider (tone cues).",
             "version = 2", "calibrated = true", "", "[point]"]
    lines += [f'"{n}" = "{lv}"' for n, lv in CANDIDATES["point"].items() if f"point:{n}" in passed]
    lines += ["", "[span]"] + [f'"{n}" = "{lv}"' for n, lv in CANDIDATES["span"].items() if f"span:{n}" in passed]
    lines_ok = [n for n in CANDIDATES["line"] if f"line:{n}" in passed]
    lines += ["", "[line]", f"free_form = {'true' if len(lines_ok) >= 3 else 'false'}", f'min_level = "{LINE_MIN_LEVEL}"',
              "examples = [" + ", ".join(f'"{n}"' for n in lines_ok) + "]", "", "[notes]"]
    lines += [f'"{k}" = "{("pass" if v["pass"] else "fail")}: {v["reason"]}"' for k, v in sorted(verdicts.items())]
    path.write_text("\n".join(lines) + "\n")
