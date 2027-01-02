"""Making voices as a Studio job (kind `voices`): `make_voices` chooses the ids and queues it, `VoicePipeline` makes one
candidate a step. How a take is made, checked and recorded is in `voicemaking.py`, as for `lectern voices design`; here
the models run in this process, on the batch lane, and stop for OpenReader.

A step is redone from its start when it was interrupted, and does nothing when its candidate is recorded: the record is
written last, so a take without one was never offered. Logs carry ids and counts, never descriptions."""

from __future__ import annotations

import logging
import threading
import time
from concurrent.futures import wait
from itertools import count as count_from
from itertools import cycle, islice
from statistics import median
from typing import Iterator, Sequence

import numpy as np

from .. import audio as audiolib
from ..runtime import DESIGN_PRIORITY, Job
from ..voicemaking import (FIRST_SEED, MODELS, NO_WHISPER, QWEN, TAKE_PAD_MS, CandidateStore, candidate_id, make_drama, make_qwen,
                           passage, voice_id)
from .jobs import JobContext, JobRecord, Step, StepInterrupted
from .voices import VoiceError

log = logging.getLogger("lectern.studio.voices")

_choosing = threading.Lock()   # two jobs asked for at once must not choose the same ids
_clock = time.monotonic
USUAL_S = {"drama": 15, "qwen": 24}   # seconds a voice, before any was made here: what the app's New voices sheet says


def make_voices(services, language: str, method: str, count: int, descriptions: Sequence[str] | None = None) -> JobRecord:
    """Queue `count` new candidates in all: by Drama 3's own choice ("drama"), or from the descriptions, in turn
    ("qwen"). VoiceError when that can't be done."""
    if method == "drama" and descriptions:
        raise VoiceError(400, "description_not_used", "Drama 3 picks the voices itself and takes no description.")
    if method == "qwen" and not descriptions:
        raise VoiceError(400, "description_missing", "Describe the voice to make.")
    if descriptions and count < len(descriptions):
        raise VoiceError(400, "too_few_voices", f"Ask for at least {len(descriptions)} voices: one for each description.")
    missing = [model for model in MODELS[method] if not services.voice_library.installed(model)]
    if missing:
        name = "Qwen VoiceDesign, which makes a voice from a description," if QWEN in missing else "Drama 3"
        raise VoiceError(409, "model_missing", f"{name} isn't installed on this Mac. Run `lectern doctor` to see what is.")
    if services.checker is None or not services.checker.installed():
        raise VoiceError(409, "model_missing", NO_WHISPER)

    def choose(taken: set[str]) -> list[int]:
        return list(islice(_unused(services, language, method, taken), count))
    with _choosing:
        store = services.voice_library.candidates()
        numbers = store.reserve_qwen(language, choose) if method == "qwen" else choose(set(store.records))
        takes = [{"id": candidate_id(method, n, language), "seed": n} for n in numbers]
        for take, description in zip(takes, cycle(descriptions or ())):
            take["description"] = description
        return services.manager.submit("voices", None, {"language": language, "method": method, "takes": takes},
                                       phases={"voices": count})


def seconds_left(job: JobRecord, jobs: Sequence[JobRecord]) -> float:
    """What a voices job still takes: as long a voice as its own took, else those of the last job of its method (`jobs`, the
    newest first), else the usual."""
    if job.status == "running" and job.eta_s is not None:
        return max(0.0, job.eta_s - (time.time() - job.eta_at))
    method, left = job.payload["method"], len(job.payload["takes"]) - sum(key.startswith("voice:") for key in job.done)
    took = next((j.stats["voice_s"] for j in (job, *jobs) if j.kind == "voices" and j.payload["method"] == method
                 and j.stats.get("voice_s")), [USUAL_S[method]])
    return max(0, left) * median(took)


def _unused(services, language: str, method: str, taken: set[str]) -> Iterator[int]:
    """The seeds (Drama 3's) or numbers (Qwen's) that no take (`taken`), no voice and no other job in this language has.
    A seed that a cancelled job didn't make is free again; a failed job may be resumed."""
    taken = set(taken)
    for job in services.manager.jobs():
        if job.kind == "voices" and job.status not in ("done", "cancelled"):
            taken |= {take["id"] for take in job.payload["takes"]}
    for n in count_from(FIRST_SEED if method == "drama" else 1):
        cid = candidate_id(method, n, language)
        if cid not in taken and voice_id(cid) not in services.settings.voices:
            yield n


class _Here:
    """What `voicemaking` makes a take with, in this process: the service's two design endpoints as batch work, and the
    Studio's Whisper, on the GPU worker like every model."""

    def __init__(self, services, ctx: JobContext, store: CandidateStore):
        self.services, self.ctx, self.store = services, ctx, store
        self.queued_s = 0.0      # how long its work waited for the GPU: nothing that the next voice will take

    def post_wav(self, path: str, body: dict) -> bytes:
        """A take as a WAV. Preempted when OpenReader needs the GPU, or the job is paused or cancelled meanwhile;
        StepInterrupted when that came, or a sample waits, since the take before."""
        if self.ctx.should_stop():
            raise StepInterrupted("the job stops here")
        runtime, model, text, seed = self.services.runtime, body["model"], body["text"], body["seed"]
        record = self.ctx.job

        def should_stop() -> bool:   # a take in Tune waits for the end of this one, which is soon; you don't
            return runtime.preempt_requested() or record.cancel_requested or record.user_paused
        if path == "/admin/design-voice":
            job = runtime.design_voice(model, text, seed, body.get("instruct"), body.get("language", "english"),
                                       should_stop=should_stop)
        else:
            job = runtime.revoice(model, self.store.folder / body["candidate"], body["ref_text"], text, seed,
                                  should_stop=should_stop)
        audio, sr = self._answer(job)
        return audiolib.encode(audiolib.trim_silence(audio, sr, *TAKE_PAD_MS), sr, "wav")

    def transcribe(self, audio: np.ndarray, sr: int, *, language: str) -> str:
        checker = self.services.checker
        return self._answer(self.services.runtime.submit(
            "studio:asr", lambda: checker.transcribe(audio, sr, language=language), lane="batch", priority=DESIGN_PRIORITY))

    def _answer(self, job: Job):
        """What the GPU worker answers. While somebody reads in Zotero the work isn't begun, for a minute or for an hour:
        a job that is to stop takes it back then. Work that has begun (a model that loads, a take that Whisper hears) is
        left to end by itself when the job is paused or cancelled: nobody needs its answer."""
        record = self.ctx.job
        while not wait([job.future], timeout=0.2).done:
            if not job.future.running():
                self.queued_s += 0.2
            if self.ctx.should_stop() and (job.future.cancel() or record.cancel_requested or record.user_paused):
                raise StepInterrupted("the job stops here")
        return job.future.result()


class VoicePipeline:
    """One step for each candidate (`voice:<candidate id>`), in the order its ids were chosen."""

    def __init__(self, services):
        self.s = services

    def phases(self, ctx: JobContext) -> dict[str, int]:
        return {"voices": len(ctx.job.payload["takes"])}

    def steps(self, ctx: JobContext) -> Iterator[Step]:
        takes = ctx.job.payload["takes"]
        try:
            for i, take in enumerate(takes, 1):
                def make(c: JobContext, take=take, i=i):
                    c.set_current(f"Voice {i} of {len(takes)}")
                    self._set_eta(c, len(takes) - i + 1)   # again: it may have been paused since the last one
                    c.save()
                    self._make(c, take)
                    self._set_eta(c, len(takes) - i)
                yield Step("voices", f"voice:{take['id']}", make, "tts")
        finally:
            # Whisper's memory. Also when the job is paused, cancelled or fails: the worker then lets go of these steps.
            # Nobody waits for it, also while OpenReader is reading.
            self.s.runtime.submit("studio:asr-unload", self.s.checker.unload, lane="batch", priority=DESIGN_PRIORITY)

    def _set_eta(self, c: JobContext, left: int) -> None:
        """Nothing until this job has made a voice."""
        if took := c.job.stats.get("voice_s"):
            c.set_eta(left * median(took))

    def _make(self, c: JobContext, take: dict) -> None:
        language, store, started = c.job.payload["language"], self.s.voice_library.candidates(), _clock()
        if take["id"] in store.records:
            return
        store.ensure()
        here, text = _Here(self.s, c, store), passage(language)
        if c.job.payload["method"] == "drama":
            rec = make_drama(here, store, here.transcribe, text, take["seed"], language)
        else:
            rec = make_qwen(here, store, here.transcribe, text, take["description"], take["seed"], language)
        c.job.stats.setdefault("voice_s", []).append(round(max(0.0, _clock() - started - here.queued_s), 1))
        log.info("voices: made %s (%s)", rec["id"], rec["status"])
