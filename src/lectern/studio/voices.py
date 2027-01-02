"""The Studio's voice library: every voice with a sample in each language, the candidates to keep or discard, names, and
the default voice per language. Nothing here needs a restart: keeping or removing a voice gives `settings.voices` a new
dict (what is reading keeps the voice it has), and what was remembered of that voice is forgotten.

On disk, in the Studio's data folder (0700/0600): `voices/names.json` (names given to any voice) and `voices/samples/`
(`<fingerprint>-<language>-<rev>.wav`, never evicted, and `pitch.json`). Kept voices are where `lectern voices add` puts
them (`voicemaking.add_voice`): `voices/designed/` and `config/voices.local.toml`.

Logs carry ids and counts, never names, descriptions or text.
"""

from __future__ import annotations

import asyncio
import logging
import os
import re
import threading
import time
import unicodedata
from contextlib import suppress
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

from .. import audio as audiolib
from ..config import Settings, VoiceSpec, expand_path, voice_spec
from ..text_units import mostly_chinese
from ..voicelab import median_f0, pitch_band
from ..voicemaking import (MODELS, CandidateStore, add_voice, decode_wav, local_voices, pace, rejection, remove_voice,
                           voice_id, write_private)
from ..runtime import Job, JobCancelled, MemoryBudgetExceeded, ModelInUse, ModelUnavailable, QueueFull
from .jobs import TERMINAL

log = logging.getLogger("lectern.studio.voices")

LANGUAGES = ("english", "chinese")
# What a sample says. It is read before everything else, like OpenReader's requests, so: two short sentences at most.
SAMPLES = {"english": "The rain stopped just before sunrise. Shall we walk down to the river?",
           "chinese": "雨在天亮前停了。我们去河边走走，好吗？"}
SAMPLE_REV = 1        # in the samples' file names: raise it when SAMPLES change
NAME_MAX = 60
# Why a voice can't go, by the reason `VoiceLibrary._used` found.
IN_USE = {"render": "A render or take that isn't finished uses this voice: let it finish, or cancel it.",
          "failed": "A render that stopped with an error still has chapters to read in this voice: resume it, or render "
                    "those chapters again, first.",
          "default": "This is a default voice: choose another default first."}
# The voices of config/voices.toml as it comes. Any other one in it was put there by hand.
BUILTIN = {"drama3-narrator", "drama3-narrator-int8", "drama3-2005", "drama3-2008", "drama3-2009"}
_KEPT = re.compile(r"drama3-((?:zh-)?([dq])\d+)")   # `voicemaking.voice_id` of a candidate


class VoiceError(Exception):
    """What the API answers: a status, a code, a sentence for the person, and more fields for the error."""

    def __init__(self, status: int, code: str, message: str, **extra):
        super().__init__(message)
        self.status, self.code, self.extra = status, code, extra


# ---- which voice reads --------------------------------------------------------------------

def default_voice_for(settings: Settings, language: str = "english") -> str:
    """The voice for books in a language when none was chosen. A stored default that is gone falls back to the default
    voice, and that to the service's own."""
    studio = settings.studio
    wanted = [studio.get("default_voice_chinese")] if language == "chinese" else []
    wanted += [studio.get("default_voice"), settings.server["default_voice"]]
    return next((vid for vid in wanted if vid in settings.voices), settings.server["default_voice"])


_LANGUAGES: dict[str, tuple[tuple, str]] = {}   # book id -> what it was worked out from, and the answer


def book_language(book) -> str:
    """"chinese" when at least half of what the book reads is Han characters, else "english". Its own language tag is
    often wrong, so it isn't asked. The text is read once: the app asks with every listing of the books."""
    sections = [s for s in book.sections if s.include] or book.sections
    of = tuple((s.id, sum(len(p.text) for p in s.paragraphs)) for s in sections)
    known = _LANGUAGES.get(book.id)
    if known is None or known[0] != of:
        chinese = mostly_chinese("\n".join(p.text for s in sections for p in s.paragraphs))
        known = _LANGUAGES[book.id] = (of, "chinese" if chinese else "english")
    return known[1]


def clean_name(name: str) -> str:
    """One line, trimmed, no control characters (or halves of a character, which no file can hold), something to see."""
    name = "".join(c for c in " ".join(name.split()) if unicodedata.category(c) not in ("Cc", "Cs")).strip()
    if not any(unicodedata.category(c)[0] in "LNPS" for c in name) or len(name) > NAME_MAX:
        raise VoiceError(400, "invalid_name", f"Give the voice a name of 1 to {NAME_MAX} characters.")
    return name


def _discarded(rec: dict) -> dict:
    """A take's record once it is discarded; it remembers what the take was before."""
    return rec if rec.get("status") == "discarded" else {**rec, "status": "discarded", "discarded_from": rec.get("status")}


def _used_by(reasons: list[str]) -> list[str]:
    """As the API says it: a failed render is a render."""
    return list(dict.fromkeys("render" if why == "failed" else why for why in reasons))


@dataclass
class _Now:
    """What the listing needs to know once, not once per voice."""
    names: dict[str, str]
    local: set[str]                  # the ids in voices.local.toml: made here, removable
    records: dict[str, dict]
    defaults: dict[str, str]
    used: dict[str, list[str]]       # reasons: keys of IN_USE
    books: dict[str, list[str]]      # the titles of the books whose renders and takes are among them


@dataclass
class _Making:
    """A sample on its way, shared by everyone who asked for it."""
    task: asyncio.Task | None = None
    job: Job | None = None           # its synthesis, once it is this sample's turn
    waiters: int = 0


class VoiceLibrary:
    def __init__(self, services):
        self.services = services
        self.settings: Settings = services.settings
        self.store = services.store
        self.forgetters: list[Callable[[str], None]] = []   # called with the id of a voice that was kept or removed
        for sub in ("voices", "voices/samples"):
            self.store.path(sub).mkdir(parents=True, exist_ok=True)
            os.chmod(self.store.path(sub), 0o700)
        self._change = threading.Lock()                     # one change at a time, from what is on disk by then
        self._installed: set[str] = set()
        self._unusable: set[str] = set()                    # in the list, but not readable: said once in the log
        self._fingerprints: dict[str, str] = {}
        self._pitch: dict[str, float | None] = dict(self.store.read_json("voices/samples/pitch.json", default={}) or {})
        self._pitch_lock = threading.Lock()
        self._measuring: threading.Thread | None = None
        self._making: dict[str, _Making] = {}
        self._one_sample = asyncio.Lock()                   # the GPU's interactive lane never holds two of them

    # -- voices ---------------------------------------------------------------------------

    def installed(self, model: str) -> bool:
        """Asked again while it is missing: it may be downloaded meanwhile."""
        if model not in self._installed:
            spec = self.settings.models.get(model)
            if spec is None or spec.local_path() is None:
                return False
            self._installed.add(model)
        return True

    def offered(self) -> list[VoiceSpec]:
        return [v for v in self.settings.voices.values() if self.installed(v.model)]

    def voice(self, vid: str) -> VoiceSpec:
        voice = self.settings.voices.get(vid)
        if voice is None or not self.installed(voice.model):
            raise VoiceError(404, "voice_not_found", "No such voice. It may have been removed.")
        return voice

    def names(self) -> dict[str, str]:
        """The name of every offered voice: the one it was given, else its label."""
        given = self.store.read_json("voices/names.json", default={}) or {}
        return {v.id: given.get(v.id) or v.label for v in self.offered()}

    def _fingerprint(self, voice: VoiceSpec) -> str:
        if voice.id not in self._fingerprints:
            self._fingerprints[voice.id] = voice.fingerprint(self.settings.model_for(voice))
        return self._fingerprints[voice.id]

    # -- listing --------------------------------------------------------------------------

    def view(self) -> dict:
        """`GET /studio/voices`. A pitch that isn't known yet is measured afterwards, never waited for."""
        self.take_in()
        now, voices = self._now(), self.offered()
        listed = [self._voice_json(v, now) for v in voices]
        self._measure_pitch(voices)
        candidates = sorted(now.records.items(), key=lambda kv: -(kv[1].get("made_at") or 0))   # the newest first
        return {"voices": listed, "candidates": [self._candidate_json(cid, rec, now) for cid, rec in candidates],
                "defaults": now.defaults, "languages": list(LANGUAGES),
                "can_design": {method: all(map(self.installed, models)) for method, models in MODELS.items()}}

    def take_in(self) -> None:
        """Offer the voices that were added to voices.local.toml since (`lectern voices add`, or by hand)."""
        settings = self.settings
        with self._change:
            try:
                listed = local_voices(self._local_toml)
            except ValueError:   # half edited: what is offered stays
                return
            for vid in listed.keys() - settings.voices.keys():
                try:
                    voice = voice_spec(vid, listed[vid], settings.models, settings.voice_overrides.get(vid))
                except Exception as exc:  # noqa: BLE001 - written by hand: the others are offered all the same
                    if vid not in self._unusable:
                        log.warning("voices: %s can't be used as it is in the list (%s)", vid, type(exc).__name__)
                    self._unusable.add(vid)
                    continue
                self._forget(voice)
                settings.voices = {**settings.voices, vid: voice}
                log.info("voices: %s was added to the list", vid)

    def voice_json(self, vid: str) -> dict:
        return self._voice_json(self.voice(vid), self._now())

    def _now(self) -> _Now:
        try:
            records = self.candidates().records
        except VoiceError:   # edited by hand, or cut short: the voices are still there to hear
            log.warning("voices: the candidates file can't be read")
            records = {}
        try:
            local = set(local_voices(self._local_toml))
        except ValueError:
            local = set()
        defaults = {lang: default_voice_for(self.settings, lang) for lang in LANGUAGES}
        return _Now(self.names(), local, records, defaults, *self._used(set(defaults.values())))

    def _used(self, defaults: set[str]) -> tuple[dict[str, list[str]], dict[str, list[str]]]:
        """Which voices can't go, and why: those of an unfinished render or sample, those of a failed render that
        Resume would read on with, and the defaults (OpenReader's too). And for which books."""
        ids: dict[str, set] = {"render": set(), "failed": set(), "default": {*defaults, self.settings.server["default_voice"]}}
        books: dict[str, dict[str, None]] = {}               # titles, each once, the newest job's first
        for job in self.services.manager.jobs():
            voice = ((job.payload or {}).get("settings") or {}).get("voice")
            known = voice in ids["failed"] and job.book_title in books.get(voice, ())
            if job.status not in TERMINAL:
                ids["render"].add(voice)
            elif not known and self._left_to_read(job):
                ids["failed"].add(voice)
            else:
                continue
            if job.book_title:
                books.setdefault(voice, {})[job.book_title] = None
        return ({vid: [why for why in IN_USE if vid in ids[why]] for vid in set().union(*ids.values()) - {None}},
                {vid: list(titles) for vid, titles in books.items()})

    def _left_to_read(self, job) -> bool:
        """A failed render with a chapter that it hasn't read to its end and that no later render has made."""
        if job.kind != "render" or job.status != "failed":
            return False
        left = [sid for sid in self.services.job_sections(job) if f"package:{sid}" not in job.done]
        rendered = self.services.section_states(job.book_id)[0] if left else {}
        return any(rendered.get(sid, {}).get("finished_at", 0) <= (job.finished_at or 0) for sid in left)

    def _voice_json(self, voice: VoiceSpec, now: _Now) -> dict:
        f0 = self._pitch.get(self._fingerprint(voice))
        kept = _KEPT.fullmatch(voice.id)
        return {"id": voice.id, "name": now.names.get(voice.id, voice.label), "language": voice.language,
                "band": pitch_band(f0), "f0_hz": f0,
                "made": {"d": "drama", "q": "qwen"}[kept[2]] if kept else (
                    "builtin" if voice.id in BUILTIN or voice.id in now.local else "hand"),
                "description": (now.records.get(kept[1]) or {}).get("description") or "" if kept else "",
                "default_for": [lang for lang, vid in now.defaults.items() if vid == voice.id],
                "removable": voice.id in now.local, "used_by": _used_by(now.used.get(voice.id, [])),
                "used_by_books": now.books.get(voice.id, []),
                "samples": {lang: "ready" if self._sample(voice, lang) else "missing" for lang in LANGUAGES},
                "short_sample": "ready" if self._sample(voice, voice.language, short=True) else "missing"}

    def _candidate_json(self, cid: str, rec: dict, now: _Now) -> dict:
        speed, unit = pace(rec)
        return {"id": cid, "language": rec.get("language", "english"), "method": rec.get("method"),
                "seed": rec.get("seed"), "description": rec.get("description") or "", "band": rec.get("band", "unknown"),
                "f0_hz": rec.get("f0_hz"), "pace": speed, "pace_unit": unit, "seconds": rec.get("seconds"),
                "status": "kept" if voice_id(cid) in now.local else rec.get("status"),
                "reason": rec.get("reason") or rejection(rec), "made_at": rec.get("made_at")}

    # -- pitch ------------------------------------------------------------------------------

    def _measure_pitch(self, voices: list[VoiceSpec]) -> None:
        """Measure what isn't known yet from the reference recordings, in the background, once."""
        with self._pitch_lock:
            todo = [(self._fingerprint(v), v.ref_audio) for v in voices
                    if v.ref_audio is not None and self._fingerprint(v) not in self._pitch]
            if not todo or (self._measuring is not None and self._measuring.is_alive()):
                return
            self._measuring = threading.Thread(target=self._measure_all, args=(todo,), name="voice-pitch", daemon=True)
            self._measuring.start()

    def _measure_all(self, todo: list[tuple[str, Path]]) -> None:
        for fingerprint, path in todo:
            try:
                f0 = median_f0(*decode_wav(path.read_bytes()))
            except Exception as exc:  # noqa: BLE001 - a recording that isn't a WAV: its band stays unknown
                log.warning("voices: a pitch was not measured (%s)", type(exc).__name__)
                f0 = None
            self._keep_pitch(fingerprint, None if f0 is None else round(f0, 1))

    def _keep_pitch(self, fingerprint: str, f0: float | None) -> None:
        with self._pitch_lock:
            self._pitch[fingerprint] = f0
            self.store.write_json("voices/samples/pitch.json", self._pitch)

    # -- samples ----------------------------------------------------------------------------

    def _sample_path(self, voice: VoiceSpec, language: str) -> Path:
        return self.store.path(f"voices/samples/{self._fingerprint(voice)}-{language}-{SAMPLE_REV}.wav")

    def _sample(self, voice: VoiceSpec, language: str, short: bool = False) -> Path | None:
        """The recording to play: the reference itself in the voice's own language, else the stored sample. `short`: the
        stored one (the sentences in `SAMPLES`) in every language, so that two voices can say the same words."""
        own = voice.ref_audio if voice.language == language and not short else None
        return next((p for p in (own, self._sample_path(voice, language)) if p is not None and p.is_file()), None)

    def sample(self, vid: str, language: str | None = None, short: bool = False) -> Path:
        """`language` None: the voice's own."""
        voice = self.voice(vid)
        path = self._sample(voice, language or voice.language, short)
        if path is None:
            raise VoiceError(404, "sample_missing", "This voice has no sample in this language yet.")
        return path

    async def make_sample(self, vid: str, language: str, is_disconnected, short: bool = False) -> dict | None:
        """The voice, once its sample is there: made now if it wasn't, on the interactive lane (someone is waiting to
        hear it), after any other sample. None: the client left first; then a sample that hasn't started is dropped.
        It never unloads a model that is read with (409 `model_in_use`)."""
        voice = self.voice(vid)
        if await asyncio.to_thread(self._sample, voice, language, short) is None:
            path = self._sample_path(voice, language)
            making = self._making.get(path.name)
            if making is None:
                making = self._making[path.name] = _Making()
                making.task = asyncio.create_task(self._make_sample(voice, language, path, making))
                making.task.add_done_callback(lambda _task: self._made(path.name, making))
            making.waiters += 1
            try:
                while not making.task.done():
                    if await is_disconnected():
                        waiting = making.job is None or not (making.job.future.running() or making.job.future.done())
                        if making.waiters == 1 and waiting:
                            self._made(path.name, making)   # someone who asks from now on starts afresh
                            if making.job is None:
                                making.task.cancel()
                            else:
                                making.job.cancel.set()     # as live reading does: the worker answers it
                        return None
                    await asyncio.wait({making.task}, timeout=0.2)
            finally:
                making.waiters -= 1
            making.task.result()
        return await asyncio.to_thread(self.voice_json, vid)

    def _made(self, name: str, making: _Making) -> None:
        if self._making.get(name) is making:
            del self._making[name]
        if making.task.done() and not making.task.cancelled():
            making.task.exception()   # never "exception was never retrieved" when every client left

    async def _make_sample(self, voice: VoiceSpec, language: str, path: Path, making: _Making) -> None:
        settings, text = self.settings, SAMPLES[language]
        async with self._one_sample:
            for _attempt in range(2):
                deadline = time.monotonic() + float(settings.server["request_timeout_s"])
                try:
                    making.job = self.services.runtime.synth(voice, text, deadline, for_sample=True)
                    audio, sr, gen_s = await asyncio.wrap_future(making.job.future)
                except ModelInUse:
                    raise VoiceError(409, "model_in_use", "This voice uses another model, and there is no room for it "
                                     "beside the one that is loaded for reading. Unload that one first, or try again "
                                     "once it has been unloaded.") from None
                except (QueueFull, MemoryBudgetExceeded, ModelUnavailable, JobCancelled):
                    raise
                except Exception as exc:  # noqa: BLE001 - its voice may have been removed meanwhile
                    log.warning("voices: a sample of %s broke off (%s)", voice.id, type(exc).__name__)
                    raise VoiceError(503, "sample_failed", "The sample couldn't be made. Try again.") from None
                problem = audiolib.plausibility(audio, sr, text)
                if problem is None:
                    break
                log.warning("voices: a sample of %s came out wrong: %s", voice.id, problem)
        if problem is not None:
            raise VoiceError(503, "sample_failed", "The sample didn't come out right. Try again.")
        audio = audiolib.trim_silence(audio, sr, settings.audio["lead_pad_ms"], settings.audio["tail_pad_ms"])
        audio = audiolib.apply_gain(audio, voice.gain_db, float(settings.audio["peak_limit"]))
        data = await asyncio.to_thread(audiolib.encode, audio, sr, "wav")
        part = path.with_suffix(".part")
        write_private(part, data)
        os.replace(part, path)
        log.info("voices: sample of %s in %s, gen=%.2fs", voice.id, language, gen_s)

    # -- candidates ---------------------------------------------------------------------------

    @property
    def _local_toml(self) -> Path:
        return self.settings.config_dir / "voices.local.toml"

    def candidates(self) -> CandidateStore:
        """Read again each time: `lectern voices` and a job write it too."""
        try:
            return CandidateStore(expand_path(str(self.settings.studio["voice_candidates_dir"])))
        except ValueError:
            raise VoiceError(409, "candidates_unreadable", "The list of new voices (candidates.json) can't be read: correct "
                                                           "it, then try again.") from None

    def _candidate(self, cid: str) -> tuple[CandidateStore, dict]:
        store = self.candidates()
        if cid not in store.records:
            raise VoiceError(404, "candidate_not_found", "No such new voice. It may have been cleared away.")
        return store, store.records[cid]

    def candidate_audio(self, cid: str) -> Path:
        path = self._candidate(cid)[0].audio(cid)
        if path is None:
            raise VoiceError(404, "candidate_audio_missing", "This new voice's recording is gone.")
        return path

    def discard(self, cid: str) -> dict:
        """The take stays in the candidates folder; it is only marked."""
        with self._change:
            store, rec = self._candidate(cid)
            now = self._now()
            if voice_id(cid) in now.local:
                raise VoiceError(409, "already_kept", "This new voice is kept already. Remove the voice instead.")
            store.put(rec := _discarded(rec))
        log.info("voices: discarded %s", cid)
        return self._candidate_json(cid, rec, now)

    def restore(self, cid: str) -> dict:
        """Undo `discard`: the candidate as it was."""
        with self._change:
            store, rec = self._candidate(cid)
            now = self._now()
            if rec.get("status") != "discarded" or voice_id(cid) in now.local:
                raise VoiceError(409, "candidate_not_discarded", "This new voice isn't discarded: there is nothing to undo.")
            was = rec.get("discarded_from") or (   # discarded before that was remembered: its checks still say
                "candidate" if rec.get("usable", True) else "revoice_failed" if "revoice_tries" in rec else "rejected")
            store.put(rec := {**{k: v for k, v in rec.items() if k != "discarded_from"}, "status": was})
        log.info("voices: restored %s", cid)
        return self._candidate_json(cid, rec, now)

    # -- changes to the voices ------------------------------------------------------------------

    def keep(self, cid: str, name: str) -> dict:
        """Make a candidate a voice, named, and offer it at once."""
        name, vid, settings = clean_name(name), voice_id(cid), self.settings
        with self._change:
            store, rec = self._candidate(cid)
            try:
                if vid in settings.voices or vid in local_voices(self._local_toml):
                    raise VoiceError(409, "already_kept", "This new voice is kept already. If it isn't in the list, "
                                                          "restart the service (`lectern restart`).")
                if rec.get("status") != "candidate":
                    raise VoiceError(409, "candidate_not_usable", "Only a new voice that passed its checks can be kept.")
                self.candidate_audio(cid)
                add_voice(store, cid, None, name, designed_dir=self._designed, local_toml=self._local_toml,
                          in_use=settings.voices)
            except ValueError as exc:
                raise VoiceError(409, "voice_list_unreadable", f"The voice wasn't kept: {exc}.") from None
            voice = voice_spec(vid, local_voices(self._local_toml)[vid], settings.models, settings.voice_overrides.get(vid))
            self._name(vid, None)
            self._forget(voice)
            self._keep_pitch(self._fingerprint(voice), rec.get("f0_hz"))   # the same recording, measured when made
            settings.voices = {**settings.voices, vid: voice}
        return self.voice_json(vid)

    def rename(self, vid: str, name: str) -> dict:
        name = clean_name(name)
        with self._change:
            self.voice(vid)
            self._name(vid, name)
        log.info("voices: renamed %s", vid)
        return self.voice_json(vid)

    def remove(self, vid: str) -> None:
        """Only a voice made here, and only when nothing needs it. Its files are set aside, not deleted."""
        settings = self.settings
        with self._change:
            voice = self.voice(vid)
            try:
                if vid not in local_voices(self._local_toml):
                    raise VoiceError(409, "voice_not_removable", "This voice comes with Lectern and can't be removed."
                                     if vid in BUILTIN else "This voice was put into config/voices.toml by hand: take it out "
                                     "there, then run `lectern restart`.")
                if used := self._now().used.get(vid):
                    raise VoiceError(409, "voice_in_use", " ".join(IN_USE[why] for why in used), used_by=_used_by(used))
                remove_voice(vid, designed_dir=self._designed, local_toml=self._local_toml)
            except ValueError as exc:
                raise VoiceError(409, "voice_list_unreadable", f"The voice wasn't removed: {exc}.") from None
            settings.voices = {k: v for k, v in settings.voices.items() if k != vid}
            self._name(vid, None)
            for language in LANGUAGES:   # they can be made again, and nothing would ever list them
                self._sample_path(voice, language).unlink(missing_ok=True)
            self._forget(voice)
            if kept := _KEPT.fullmatch(vid):   # else its take would come back as one to keep
                with suppress(VoiceError):     # a candidates file that can't be read: the voice is gone all the same
                    store = self.candidates()
                    if kept[1] in store.records:
                        store.put(_discarded(store.records[kept[1]]))

    @property
    def _designed(self) -> Path:
        return expand_path(str(self.settings.studio["designed_voices_dir"]))

    def _name(self, vid: str, name: str | None) -> None:
        """Give a voice a name, or (None) take the given one away."""
        names = self.store.read_json("voices/names.json", default={}) or {}
        if names.get(vid) != name:
            names = {k: v for k, v in names.items() if k != vid} | ({vid: name} if name else {})
            self.store.write_json("voices/names.json", names)

    def _forget(self, voice: VoiceSpec) -> None:
        """Its id and its file may come to mean another recording: nothing remembered of them may be used again."""
        self._fingerprints.pop(voice.id, None)
        self.services.live.forget(voice.id)
        for forget in self.forgetters:
            forget(voice.id)
        if voice.ref_audio is not None:
            self.services.runtime.forget_reference(voice.ref_audio)
