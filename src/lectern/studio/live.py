"""Live reading (live-reading round): any chapter of a book read aloud on demand, the way
OpenReader reads a paper in Zotero. No enrichment, no LLM, no job: the book's words (brackets
escaped, normalized like a render) go straight to Drama 3 on the runtime's interactive lane, so
they go before Studio work exactly like OpenReader's requests (CLAUDE.md invariant 1), and the
memory-yield hook frees a render's LLM when Drama 3 has to load (invariant 2).

The app asks for a *piece*: whole sentences of one paragraph (or the spoken title). Each sentence
is its own Drama 3 chunk (`synth.generate_unit(pieces=…)`), so the time of every sentence comes
from the synthesis itself, with no alignment. A piece ends with the pause a render would leave
after it, so the app can play pieces back to back. Pieces are kept in the OpenReader audio cache
(keyed by a hash of the voice, the text and the settings: no text in file names) so going back is
instant. Nothing here is a render: no files in the Studio, no jobs, no queue.
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import json
import logging
import re
import time
from dataclasses import dataclass

import numpy as np

from .. import audio as audiolib
from ..cache import AudioCache, cache_key
from ..normalize import NORMALIZER_VERSION
from .cues import escape_book_text, normalize_protected
from .synth import has_words
from .textmodel import Book, Section

log = logging.getLogger("lectern.studio.live")

LIVE_SCHEMA = 1
LIVE_FORMAT = "mp3"
# The pauses a render leaves (pipelines.plan_units), so a chapter read live sounds like one rendered.
GAP_AFTER_TITLE = 1.8
GAP_BEFORE_HEADING = 1.2
GAP_AFTER_HEADING = 1.2
GAP_CHAPTER_END = 2.5


@dataclass
class LivePiece:
    """Sentences [start_sentence, end_sentence) of a paragraph (or the spoken title, `sNN.title`):
    their offsets in the paragraph's text, their words, and the pause after them."""

    section_id: str
    paragraph_id: str
    kind: str
    start_sentence: int
    end_sentence: int
    spans: list[tuple[int, int]]
    texts: list[str]
    pause_after_s: float


def live_piece(section: Section, paragraph_id: str, start_sentence: int, end_sentence: int | None, *,
               sentence_pause_s: float, paragraph_pause_s: float) -> LivePiece:
    """The piece the app asks for. KeyError: no such paragraph in this section; ValueError: the
    sentences are outside it (they index `Paragraph.sentence_spans`, as `GET …/sections/{sid}` sends)."""
    title_id = f"{section.id}.title"
    if paragraph_id == title_id:
        title = section.spoken_title
        if not title:
            raise KeyError(paragraph_id)
        spans, kind, index = [(0, len(title))], "title", -1
        texts = [title]
    else:
        index = next((i for i, p in enumerate(section.paragraphs) if p.id == paragraph_id), None)
        if index is None:
            raise KeyError(paragraph_id)
        para = section.paragraphs[index]
        spans, kind = list(para.sentence_spans), para.kind
        if kind != "text":   # a heading is read as a sentence of its own, ending like one (plan_units)
            texts = [para.text if re.search(r"[.!?…:]$", para.text) else para.text + "."]
        else:
            texts = [para.text[a:b] for a, b in spans]
    end = len(spans) if end_sentence is None else end_sentence
    if not spans or not 0 <= start_sentence < end <= len(spans):
        raise ValueError(f"sentences {start_sentence}–{end} are outside paragraph {paragraph_id} ({len(spans)} sentences)")
    if kind == "title":
        pause = GAP_AFTER_TITLE
    elif end < len(spans):
        pause = sentence_pause_s
    elif kind != "text":
        pause = GAP_AFTER_HEADING
    else:
        pause = paragraph_pause_s
    following = section.paragraphs[index + 1:] if end == len(spans) else []
    if kind != "title" and end == len(spans) and not following:
        pause = GAP_CHAPTER_END
    elif following and following[0].kind != "text":
        pause = max(pause, GAP_BEFORE_HEADING)
    return LivePiece(section.id, paragraph_id, kind, start_sentence, end, spans[start_sentence:end],
                     texts[start_sentence:end] if kind == "text" else texts, float(pause))


def spoken_pieces(piece: LivePiece, normalizer) -> list[str]:
    """What Drama 3 is given for each sentence: the book's words with its brackets escaped (read as
    text, never as cues), normalized like a render's units."""
    return [normalize_protected(escape_book_text(text), normalizer) for text in piece.texts]


class LiveReader:
    """Reads pieces for the Read page: from the cache, or with Drama 3 on the interactive lane."""

    def __init__(self, services, cache: AudioCache | None):
        self.services = services
        self.cache = cache
        self._fingerprints: dict[str, str] = {}
        self._inflight: dict[str, asyncio.Task] = {}

    # -- what to read ---------------------------------------------------------------------

    def book_voice(self, book: Book) -> str:
        """The voice of the book's newest render or take (whichever is newer), else the default voice
        for the language of its text."""
        services = self.services
        found: list[tuple[float, str]] = []
        for job in services.manager.jobs():
            voice = ((job.payload or {}).get("settings") or {}).get("voice")
            if job.kind == "render" and job.book_id == book.id and voice:
                found.append((job.created_at, voice))
        for take in services.takes(book.id):
            voice = (take.get("settings") or {}).get("voice")
            if voice:
                found.append((float(take.get("created_at") or 0.0), voice))
        for _at, voice in sorted(found, reverse=True):
            if voice in services.settings.voices:
                return voice
        return services.voice(None, book).id

    def forget(self, voice_id: str) -> None:
        """The voice was removed, or is another recording now."""
        self._fingerprints.pop(voice_id, None)

    def plan(self, book_id: str, section_id: str, paragraph_id: str, start_sentence: int,
             end_sentence: int | None, voice_id: str | None) -> dict:
        """Everything a request needs before synthesis: the piece, the voice, what Drama 3 reads
        and the cache key. KeyError: no such book, section or paragraph; ValueError: bad sentences
        or a voice that can't read live."""
        from .pipelines import _normalizer

        services = self.services
        book = services.store.book(book_id)
        section = book.section(section_id)
        studio = services.studio
        piece = live_piece(section, paragraph_id, start_sentence, end_sentence,
                           sentence_pause_s=float(studio.get("sentence_pause_s", 0.6)),
                           paragraph_pause_s=float(studio.get("paragraph_pause_s", 0.75)))
        voice = services.voice(voice_id or self.book_voice(book))
        if services.settings.models[voice.model].engine != "drama3":
            raise ValueError(f"Voice '{voice.id}' can't read live: the Studio reads with Drama 3 voices.")
        paragraph = next((p.text for p in section.paragraphs if p.id == paragraph_id), section.spoken_title)
        spoken = spoken_pieces(piece, _normalizer(services.settings, paragraph))
        audio_cfg = services.settings.audio
        normalized = bool(services.settings.normalization.get("enabled", False))
        key = cache_key("studio-live", LIVE_SCHEMA, self._fingerprint(voice), spoken,
                        float(studio.get("sentence_pause_s", 0.6)), piece.pause_after_s,
                        NORMALIZER_VERSION if normalized else 0, LIVE_FORMAT, audio_cfg["mp3_bitrate"],
                        audio_cfg.get("peak_limit"))
        return {"piece": piece, "voice": voice, "spoken": spoken, "key": key,
                "sentence_pause_s": float(studio.get("sentence_pause_s", 0.6))}

    def _fingerprint(self, voice) -> str:
        if voice.id not in self._fingerprints:
            self._fingerprints[voice.id] = voice.fingerprint(self.services.settings.model_for(voice))
        return self._fingerprints[voice.id]

    # -- reading --------------------------------------------------------------------------

    async def read(self, plan: dict, is_disconnected) -> dict | None:
        """The piece as the API returns it (None: the client left first). Raises the runtime's
        QueueFull / ModelUnavailable / MemoryBudgetExceeded / JobCancelled, or ValueError."""
        t0 = time.perf_counter()
        key, piece = plan["key"], plan["piece"]
        digest = hashlib.sha256("\x00".join(piece.texts).encode()).hexdigest()[:10]
        cached = await asyncio.to_thread(self.cache.get, key) if self.cache is not None else None
        if cached is not None:
            payload = json.loads(cached)
            payload["cached"] = True
            self._log(plan, digest, "hit", time.perf_counter() - t0, payload["duration_s"], None)
            return payload
        task = self._inflight.get(key)   # the same piece already on its way (a prefetch, then a click)
        if task is None:
            holder: dict = {}
            task = asyncio.create_task(self._produce(plan, holder))
            task.holder, task.waiters = holder, 0   # type: ignore[attr-defined]
            self._inflight[key] = task
            task.add_done_callback(lambda t, key=key: self._done(key, t))
        task.waiters += 1   # type: ignore[attr-defined]
        try:
            while not task.done():
                if await is_disconnected():
                    job = task.holder.get("job")   # type: ignore[attr-defined]
                    if task.waiters == 1 and job is not None and not job.future.running() and not job.future.done():
                        job.cancel.set()   # still queued and nobody else wants it (the reader jumped elsewhere)
                    return None
                await asyncio.wait({task}, timeout=0.2)
        finally:
            task.waiters -= 1   # type: ignore[attr-defined]
        payload, gen_s = task.result()
        self._log(plan, digest, "miss", time.perf_counter() - t0, payload["duration_s"], gen_s)
        return payload

    def _done(self, key: str, task: asyncio.Task) -> None:
        self._inflight.pop(key, None)
        if not task.cancelled():
            task.exception()   # never "exception was never retrieved" when every client left

    def _log(self, plan: dict, digest: str, cache: str, total_s: float, audio_s: float, gen_s: float | None) -> None:
        piece = plan["piece"]
        log.info("live section=%s para=%s sentences=%d-%d voice=%s chars=%d text=%s cache=%s audio=%.2fs total=%.2fs%s",
                 piece.section_id, piece.paragraph_id, piece.start_sentence, piece.end_sentence, plan["voice"].id,
                 sum(len(t) for t in piece.texts), digest, cache, audio_s, total_s,
                 "" if gen_s is None else f" gen={gen_s:.2f}s")

    async def _produce(self, plan: dict, holder: dict) -> tuple[dict, float]:
        """Synthesize on the interactive lane, then trim, level, pad, encode and cache. Runs as its
        own task: a piece that has started on the GPU is finished and cached even if the reader
        jumped elsewhere, so coming back to it is instant."""
        services, voice, piece = self.services, plan["voice"], plan["piece"]
        runtime, settings = services.runtime, services.settings
        audio_cfg = settings.audio
        gen_s = 0.0
        if any(has_words(t) for t in plan["spoken"]):   # "* * *" says nothing: silence, no Drama 3
            def run():
                engine = runtime.engine(voice.model)
                if not hasattr(engine, "synthesize_pieces"):
                    raise ValueError(f"Voice '{voice.id}' can't read live.")
                started = time.perf_counter()
                unit = engine.synthesize_pieces(plan["spoken"], voice, sentence_pause_s=plan["sentence_pause_s"])
                return unit, time.perf_counter() - started

            deadline = time.monotonic() + float(settings.server["request_timeout_s"])
            attempts = 2 if settings.runtime.get("retry_implausible", True) else 1
            for attempt in range(1, attempts + 1):
                job = runtime.submit(f"live:{voice.id}", run, deadline)   # the interactive lane: Zotero's
                holder["job"] = job
                unit, gen_s = await asyncio.wrap_future(job.future)
                sr = unit.sample_rate
                lead, end = audiolib.trim_bounds(unit.audio, sr, 20, 60)
                trimmed = unit.audio[lead:end]
                problem = audiolib.plausibility(trimmed, sr, " ".join(piece.texts)) if trimmed.size else None
                if problem is None:
                    break
                log.warning("live piece %s: implausible audio (attempt %d): %s", plan["key"][:10], attempt, problem)
            spans = [(max(0.0, a - lead / sr), min(len(trimmed) / sr, max(0.0, b - lead / sr))) for a, b in unit.piece_spans]
            if len(spans) != len(piece.texts):   # an engine without spans: spread the sentences by length
                spans = _spread(piece.texts, len(trimmed) / sr)
        else:
            sr, trimmed, problem = 44100, np.zeros(0, dtype=np.float32), None
            spans = [(0.0, 0.0) for _ in piece.texts]
        audio = audiolib.apply_gain(trimmed, voice.gain_db, float(audio_cfg["peak_limit"])) if trimmed.size else trimmed
        pad = np.zeros(int(round(piece.pause_after_s * sr)), dtype=np.float32)
        audio = np.concatenate([audio, pad])
        data = await asyncio.to_thread(audiolib.encode, audio, sr, LIVE_FORMAT, mp3_bitrate=audio_cfg["mp3_bitrate"])
        payload = {
            "key": plan["key"], "section_id": piece.section_id, "paragraph_id": piece.paragraph_id,
            "start_sentence": piece.start_sentence, "end_sentence": piece.end_sentence, "voice": voice.id,
            "cached": False, "format": LIVE_FORMAT, "duration_s": round(len(audio) / sr, 3),
            "pause_after_s": piece.pause_after_s,
            "sentences": [{"start": a, "end": b, "t0": round(t0, 3), "t1": round(t1, 3)}
                          for (a, b), (t0, t1) in zip(piece.spans, spans)],
            "audio": base64.b64encode(data).decode("ascii"),
        }
        if problem is None and self.cache is not None:
            await asyncio.to_thread(self.cache.put, plan["key"], json.dumps(payload).encode())
        return payload, gen_s


def _spread(texts: list[str], seconds: float) -> list[tuple[float, float]]:
    total = max(1, sum(len(t) for t in texts))
    out, t = [], 0.0
    for text in texts:
        d = seconds * len(text) / total
        out.append((t, t + d))
        t += d
    return out
