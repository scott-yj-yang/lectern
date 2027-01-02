"""Studio jobs: takes (samples), new voices, renders (whole books) and cue calibration.

One job runs at a time, chosen by priority (take > voices > render > calibrate). A job is a
pipeline of *steps*, each with a stable key; finished keys are persisted, so a job resumed
after a pause, a priority switch or a crash skips them. Between steps the manager
honours cancel / pause / a higher-priority job. Before a step that needs a model it waits
for Zotero to be quiet and arranges memory: the LLM and Drama 3 are never resident
together, and Zotero can take the memory back at any time (the runtime calls our
memory-yield hook, which unloads the LLM; the interrupted step is retried later).
"""

from __future__ import annotations

import json
import logging
import os
import queue
import secrets
import subprocess
import threading
import time
from dataclasses import asdict, dataclass, field
from typing import Callable, Iterator, Protocol

from ..logs import safe_error
from ..runtime import JobCancelled, MemoryBudgetExceeded, ModelUnavailable, Preempted
from .llm import LLMError

log = logging.getLogger("lectern.studio.jobs")

# Takes, then a chapter's word timings for the reader and new voices (a render waits for them at a unit
# boundary, as for a take), then renders and calibration (the render queue).
KIND_PRIORITY = {"take": 0, "align": 0.5, "voices": 0.6, "render": 1, "calibrate": 2}
RESUMABLE_KINDS = ("render", "align", "voices")  # queued again by themselves after a restart
# What a job that stepped aside waits for, by the kind of the job that goes first (any other: a sample).
WAITS_FOR = {"align": "Paused while a chapter is timed; goes on by itself",
             "voices": "Paused while new voices are made; goes on by itself"}
WAITS_FOR_SAMPLE = "Paused for a voice's sample; goes on after a quiet minute"
QUEUE_KINDS = ("render", "calibrate")   # the render queue; takes always go first and are not queued
PHASE_WEIGHT = {"extract": 0.01, "enrich": 0.15, "narrate": 0.80, "package": 0.04}
TERMINAL = ("done", "failed", "cancelled")


class StepInterrupted(Exception):
    """A step stopped early (should_stop) with partial work; redo it later, never mark it done."""


@dataclass
class Step:
    phase: str
    key: str
    run: Callable[["JobContext"], None]
    needs: str = "none"  # none | llm | tts


@dataclass
class JobRecord:
    id: str
    kind: str
    book_id: str | None
    payload: dict
    status: str = "queued"
    pause_reason: str | None = None
    message: str | None = None
    phase: str = "extract"
    phases: dict = field(default_factory=dict)
    current: str = ""
    eta_s: float | None = None
    eta_at: float | None = None        # when eta_s was computed
    queue_pos: float = 0.0             # order in the render queue (0 = older job: created_at)
    audio_done_s: float = 0.0
    audio_total_s: float = 0.0
    created_at: float = field(default_factory=time.time)
    started_at: float | None = None
    finished_at: float | None = None
    take_id: str | None = None
    output: dict = field(default_factory=lambda: {"folder": None, "m4b": None})
    chapters: list = field(default_factory=list)
    events: list = field(default_factory=list)
    done: list = field(default_factory=list)
    book_title: str = ""
    author: str = ""
    user_paused: bool = False
    cancel_requested: bool = False
    stats: dict = field(default_factory=dict)

    @property
    def priority(self) -> float:
        return KIND_PRIORITY.get(self.kind, 9)

    @property
    def order_key(self) -> tuple:
        return (self.priority, self.queue_pos or self.created_at, self.created_at)

    @property
    def waits_for_resume(self) -> bool:
        """It goes on only when somebody asks: paused by you, or by a fault such as too little memory. Not one that
        stepped aside for another job, which goes on by itself."""
        return self.status not in TERMINAL and (self.user_paused or (self.status == "paused" and self.pause_reason != "take"))

    @property
    def progress(self) -> float:
        num = den = 0.0
        for phase, p in self.phases.items():
            w = PHASE_WEIGHT.get(phase, 0.1)
            if p.get("total"):
                num += w * min(1.0, p["done"] / p["total"])
                den += w
        if self.status == "done":
            return 1.0
        return round(num / den, 4) if den else 0.0

    def to_state(self) -> dict:
        return asdict(self)

    @classmethod
    def from_state(cls, d: dict) -> "JobRecord":
        known = {f for f in cls.__dataclass_fields__}
        return cls(**{k: v for k, v in d.items() if k in known})

    def to_summary(self, from_take: dict | None) -> dict:
        """What the app is told of the job. Only the manager can say `from_take`: ask `JobManager.summary`."""
        return {"id": self.id, "kind": self.kind, "book_id": self.book_id, "book_title": self.book_title,
                "author": self.author, "status": self.status, "pause_reason": self.pause_reason,
                "message": self.message, "phase": self.phase, "phases": self.phases, "progress": self.progress,
                "current": self.current, "eta_s": self.eta_s, "eta_at": self.eta_at,
                "queue_pos": self.queue_pos or self.created_at, "audio_done_s": round(self.audio_done_s, 1),
                "audio_total_s": round(self.audio_total_s, 1), "created_at": self.created_at,
                "started_at": self.started_at, "finished_at": self.finished_at,
                "settings": self.payload.get("settings"), "from_take": from_take, "take_id": self.take_id,
                "output": self.output, "chapters": self.chapters, "events": self.events[-20:],
                "stats": {"narrate_s": round(float(self.stats.get("narrate_s", 0.0)), 1),
                          "narrate_words": int(self.stats.get("narrate_words", 0))}}


class Pipeline(Protocol):
    def phases(self, ctx: "JobContext") -> dict[str, int]: ...

    def steps(self, ctx: "JobContext") -> Iterator[Step]: ...


@dataclass
class JobContext:
    job: JobRecord
    manager: "JobManager"
    store: object
    runtime: object
    settings: object
    llm: object
    _touched: set = field(default_factory=set)

    def should_stop(self) -> bool:
        return self.manager._should_stop(self.job)

    def emit(self, text: str, *, log_it: bool = True) -> None:
        self.manager._event(self.job, text, log_it=log_it)

    def set_progress(self, phase: str, done: int, total: int) -> None:
        self.job.phase = phase
        self.job.phases[phase] = {"done": int(done), "total": int(total)}
        self._touched.add(phase)
        self.manager._save(self.job)

    def set_current(self, text: str) -> None:
        self.job.current = text

    def set_eta(self, seconds: float | None) -> None:
        self.job.eta_s = None if seconds is None else round(max(0.0, seconds))
        self.job.eta_at = time.time()

    def save(self) -> None:
        self.manager._save(self.job)


class JobManager:
    def __init__(self, store, runtime, settings, llm, pipelines: dict[str, Pipeline], *, keep_awake: bool = True):
        self.store, self.runtime, self.settings, self.llm = store, runtime, settings, llm
        self.pipelines = pipelines
        self.keep_awake = keep_awake
        self._cv = threading.Condition()
        self._stop = threading.Event()
        self._thread: threading.Thread | None = None
        self._active: str | None = None
        self._llm_ours = False
        self._llm_interrupted = threading.Event()
        self._llm_lock = threading.Lock()          # held while our LLM is being loaded
        self._save_lock = threading.Lock()         # job thread, API threads and the GPU worker all save
        self._publish_lock = threading.Lock()      # a job's last live event is its latest state
        self._subscribers: list[queue.Queue] = []
        self._caffeinate: subprocess.Popen | None = None
        self._jobs: dict[str, JobRecord] = {}
        self._held = bool((store.read_json("queue.json", default={}) or {}).get("held"))
        self._recover()
        runtime.add_memory_yield_hook(self._yield_memory)

    # ---- lifecycle -----------------------------------------------------------------

    def _recover(self) -> None:
        jobs_dir = self.store.path("jobs")
        for d in sorted(jobs_dir.iterdir()) if jobs_dir.exists() else []:
            state = self.store.read_json(f"jobs/{d.name}/state.json")
            if not state:
                continue
            job = JobRecord.from_state(state)
            self._settle(job)   # asked to stop just before the crash
            if job.status in ("running", "waiting"):
                if job.kind in RESUMABLE_KINDS:
                    job.status, job.pause_reason, job.message = "queued", None, None   # `message`: what it waited for
                    self._settle(job)   # the queue may be paused
                    job.events.append({"at": time.time(), "text": "Resumed after a restart"})
                else:
                    job.status, job.pause_reason, job.message = "paused", "user", "Interrupted by a restart"
            self._jobs[job.id] = job
            self.store.write_json(f"jobs/{job.id}/state.json", job.to_state())

    def start(self) -> None:
        # An atts-enricher instance left behind by a crash must not sit next to Drama 3.
        try:
            self.llm.unload()
        except LLMError:
            pass
        self._stop.clear()
        self._thread = threading.Thread(target=self._loop, name="studio-jobs", daemon=True)
        self._thread.start()

    def stop(self, timeout: float = 5) -> None:
        self._stop.set()
        with self._cv:
            self._cv.notify_all()
        if self._thread is not None:
            self._thread.join(timeout)
        self._set_awake(False)

    # ---- public API ----------------------------------------------------------------

    def submit(self, kind: str, book_id: str | None, payload: dict, *, take_id: str | None = None,
               book_title: str = "", author: str = "", phases: dict[str, int] | None = None) -> JobRecord:
        """`phases`: what the job will count (phase: total), for one that can say so before it starts."""
        if kind not in self.pipelines:
            raise ValueError(f"unknown job kind {kind!r}")
        job = JobRecord(id=f"j_{time.strftime('%Y%m%d_%H%M%S')}_{secrets.token_hex(2)}", kind=kind, book_id=book_id,
                        payload=payload, take_id=take_id, book_title=book_title, author=author, queue_pos=time.time())
        if phases:
            job.phase, job.phases = next(iter(phases)), {p: {"done": 0, "total": n} for p, n in phases.items()}
        with self._cv:
            self._jobs[job.id] = job
            self._write(job)
            self._cv.notify_all()
        self._publish(job)
        return job

    def job(self, job_id: str) -> JobRecord:
        return self._jobs[job_id]

    def summary(self, job: JobRecord) -> dict:
        """What every route says of a job, as its live events do."""
        return job.to_summary(self._from_take(job))

    def _from_take(self, job: JobRecord) -> dict | None:
        """The take a render was started from, as it is called now. Reads its file, so never under a lock."""
        take_id = job.payload.get("from_take") if job.kind == "render" else None
        return {"id": take_id, "name": self.store.take_name(take_id)} if take_id else None

    def publish_take(self, take_id: str) -> None:
        """The take was renamed or deleted: tell the event streams, for each render started from it. Reads its file, so
        never under a lock."""
        with self._cv:
            jobs = [j for j in self._jobs.values() if j.kind == "render" and j.payload.get("from_take") == take_id]
        self._publish(*jobs)

    def jobs(self) -> list[JobRecord]:
        return sorted(self._jobs.values(), key=lambda j: j.created_at, reverse=True)

    def active(self) -> JobRecord | None:
        """The job to show as the current one: the running one, else the next that will run by itself, else the first
        render (or calibration) that waits for Resume or for the queue. A sample, a timing or new voices that wait for
        Resume are never it: their own pages show them, and nothing is being rendered."""
        with self._cv:
            if self._active:
                return self._jobs.get(self._active)
            queue = [j for j in self._jobs.values() if j.kind in QUEUE_KINDS and j.status in ("queued", "paused")]
            return self._pick() or min(queue, key=lambda j: j.order_key, default=None)

    # ---- the render queue ----------------------------------------------------------

    @property
    def held(self) -> bool:
        return self._held

    def queue_order(self) -> list[JobRecord]:
        """Unfinished renders (and calibrations) in the order they will run, the running one first."""
        with self._cv:
            jobs = [j for j in self._jobs.values() if j.kind in QUEUE_KINDS and j.status not in TERMINAL]
            return sorted(jobs, key=lambda j: (j.id != self._active, j.order_key))

    def reorder(self, job_ids: list[str]) -> list[JobRecord]:
        """Put these unfinished queue jobs first, in this order; the others follow in their order.
        The running render is never interrupted: the order decides what runs next."""
        with self._cv:
            for jid in job_ids:
                job = self._jobs.get(jid)
                if job is None or job.kind not in QUEUE_KINDS or job.status in TERMINAL:
                    raise ValueError(f"{jid} is not waiting in the queue")
            current = [j for j in self._jobs.values() if j.kind in QUEUE_KINDS and j.status not in TERMINAL]
            current.sort(key=lambda j: j.order_key)
            first = [self._jobs[jid] for jid in dict.fromkeys(job_ids)]
            ordered = first + [j for j in current if j.id not in set(job_ids)]
            for i, job in enumerate(ordered):
                job.queue_pos = float(i + 1)
                self._write(job)
            self._cv.notify_all()
        self._publish(*ordered)
        return self.queue_order()

    def hold(self) -> None:
        """Pause the queue: the running render stops after its current paragraph; takes and new voices are still made. One
        midway that waits for another job is stopped already, and no longer waits for that."""
        with self._cv:
            self._held = True
            self.store.write_json("queue.json", {"held": True})
            waiting = [j for j in self._jobs.values() if j.kind in QUEUE_KINDS and j.id != self._active]
            stopped = [j for j in waiting if self._settle(j)]
            for job in stopped:
                self._write(job)
            self._cv.notify_all()
        self._publish(*stopped)

    def release(self) -> None:
        with self._cv:
            self._held = False
            self.store.write_json("queue.json", {"held": False})
            stopped = [j for j in self._jobs.values() if j.pause_reason == "held" and j.status == "queued"]
            for job in stopped:
                job.pause_reason = None
                self._write(job)
            self._cv.notify_all()
        self._publish(*stopped)

    def pause(self, job_id: str) -> JobRecord:
        job = self._jobs[job_id]
        with self._cv:
            if job.status in TERMINAL:
                return job
            job.user_paused = True
            if job.id != self._active:
                self._settle(job)
            self._write(job)
            self._cv.notify_all()
        self._publish(job)
        return job

    def resume(self, job_id: str) -> JobRecord:
        """One that stepped aside for another job goes on by itself, and still says so."""
        job = self._jobs[job_id]
        with self._cv:
            if job.status in ("done", "cancelled") or (job.status == "paused" and not job.waits_for_resume):
                return job
            job.user_paused = False
            if job.status in ("paused", "failed"):   # a failed job resumes from its next undone step
                job.status, job.pause_reason, job.message, job.finished_at = "queued", None, None, None
                if job.id != self._active:
                    self._settle(job)   # the queue may be paused
            self._write(job)
            self._cv.notify_all()
        self._publish(job)
        return job

    def cancel(self, job_id: str) -> JobRecord:
        job = self._jobs[job_id]
        with self._cv:
            if job.status in TERMINAL:
                return job
            job.cancel_requested = True
            if job.id != self._active:
                self._settle(job)
            self._write(job)
            self._cv.notify_all()
        self._publish(job)
        return job

    def forget(self, job_id: str) -> None:
        """Drop a finished/cancelled job from the manager (its files are removed by the caller)."""
        with self._cv:
            if job_id != self._active:
                self._jobs.pop(job_id, None)

    def subscribe(self) -> queue.Queue:
        q: queue.Queue = queue.Queue(maxsize=200)
        self._subscribers.append(q)
        return q

    def unsubscribe(self, q: queue.Queue) -> None:
        if q in self._subscribers:
            self._subscribers.remove(q)

    def llm_is_ours(self) -> bool:
        return self._llm_ours

    # ---- internals -----------------------------------------------------------------

    def _save(self, job: JobRecord) -> None:
        """Not while holding `_cv`: there, `_write` under it and `_publish` after it."""
        self._write(job)
        self._publish(job)

    def _write(self, job: JobRecord) -> None:
        with self._save_lock:
            state = job.to_state()
            self.store.write_json(f"jobs/{job.id}/state.json", state)

    def _publish(self, *jobs: JobRecord) -> None:
        """Send the jobs as they are now to the event streams."""
        if not self._subscribers:
            return
        for job in jobs:
            from_take = self._from_take(job)
            with self._publish_lock:
                summary = job.to_summary(from_take)
                for q in list(self._subscribers):
                    try:
                        q.put_nowait(summary)
                    except queue.Full:
                        pass

    def _event(self, job: JobRecord, text: str, *, log_it: bool = True) -> None:
        """`log_it=False`: the text holds an error's, which the log must not (invariant 4); the caller logged its kind."""
        entry = {"at": time.time(), "text": text}
        job.events.append(entry)
        del job.events[:-200]
        path = self.store.job_dir(job.id) / "events.jsonl"
        with open(path, "a") as fh:
            fh.write(json.dumps(entry) + "\n")
        if log_it:
            log.info("job %s: %s", job.id, text)
        self._save(job)

    def _runnable(self) -> list[JobRecord]:
        return [j for j in self._jobs.values() if not j.cancel_requested and not j.user_paused
                and not (self._held and j.kind in QUEUE_KINDS)
                and (j.status == "queued" or (j.status == "paused" and j.pause_reason == "take"))]

    def _stepped_aside(self) -> list[JobRecord]:
        return [j for j in self._jobs.values() if j.status == "paused" and j.pause_reason == "take"
                and not j.user_paused and not j.cancel_requested]

    def _settle(self, job: JobRecord) -> bool:
        """A job the worker is not on stands as it was asked to: cancelled, paused by you, or, once it has begun, stopped with
        the queue, with no word of what it waited for. Whether that changed it. Under `_cv`; the caller writes and publishes."""
        if job.status in TERMINAL:
            return False
        waits = job.pause_reason == "take" or (job.status == "queued" and job.started_at)
        if job.cancel_requested:
            now = ("cancelled", None)
            job.finished_at = time.time()
        elif job.user_paused:
            now = ("paused", "user")
        elif self._held and job.kind in QUEUE_KINDS and waits:
            now = ("queued", "held")
        else:
            return False
        changed = now != (job.status, job.pause_reason)
        job.status, job.pause_reason, job.message = *now, None
        return changed

    def _tell_who_waits(self, first: JobRecord) -> None:
        """The jobs that stepped aside say for which job: after a sample, new voices may go before them too. Behind another
        render they wait their turn."""
        now = ("queued", None, None) if first.kind in QUEUE_KINDS else ("paused", "take", WAITS_FOR.get(first.kind))
        with self._cv:
            changed = [j for j in self._stepped_aside() if j is not first and (j.status, j.pause_reason, j.message) != now]
            for job in changed:
                job.status, job.pause_reason, job.message = now
                self._write(job)
        self._publish(*changed)

    def _pick(self) -> JobRecord | None:
        runnable = self._runnable()
        return min(runnable, key=lambda j: j.order_key) if runnable else None

    def _interrupt_reason(self, job: JobRecord, mid_step: bool = False) -> str | None:
        if job.cancel_requested:
            return "cancel"
        if job.user_paused:
            return "user"
        if self._held and job.kind in QUEUE_KINDS and not mid_step:   # a held queue lets the paragraph finish
            return "held"
        if any(j.priority < job.priority for j in self._runnable() if j.id != job.id):
            return "take"
        if self._stop.is_set():
            return "stop"
        return None

    def _should_stop(self, job: JobRecord) -> bool:
        return self._interrupt_reason(job, mid_step=True) is not None or self._llm_interrupted.is_set()

    def _suspend(self, job: JobRecord, reason: str) -> None:
        job.message = None   # what it waited for until now
        if reason == "cancel":
            job.status, job.finished_at, job.pause_reason = "cancelled", time.time(), None
            self._event(job, "Cancelled")
        elif reason == "user":
            job.status, job.pause_reason = "paused", "user"
            self._event(job, "Paused")
        elif reason == "take":   # a shorter job goes first (pause_reason stays "take" for the app)
            with self._cv:   # all at once: Pause Queue may come right after
                first = self._pick()
                why = WAITS_FOR.get(first.kind if first is not None else "")   # the app's own words are for a sample
                job.status, job.pause_reason, job.message = "paused", "take", why
            self._event(job, why or "Paused while a sample is made in Tune")
        elif reason == "held":
            job.status, job.pause_reason = "queued", "held"
            self._event(job, "Queue paused")
        else:  # service stopping: leave it resumable
            job.status = "queued" if job.kind in RESUMABLE_KINDS else "paused"
            job.pause_reason = None if job.kind in RESUMABLE_KINDS else "user"

    def _holdoff(self, job: JobRecord, needs: str) -> float:
        studio = getattr(self.settings, "studio", {}) or {}
        if needs == "llm" and job.kind == "render":
            return float(studio.get("enrich_holdoff_s", 300))
        return float(studio.get("batch_holdoff_s", 60))

    def _waits_for(self, holdoff: float) -> str | None:
        """What a step that needs a model still waits for: "reading", or "sample". After a voice's sample the short
        hold-off of all batch work is enough: somebody hearing voices isn't reading."""
        if self.runtime.reading_idle_s() < holdoff:
            return "reading"
        short = float((getattr(self.settings, "studio", {}) or {}).get("batch_holdoff_s", 60))
        return "sample" if self.runtime.interactive_idle_s() < min(holdoff, short) else None

    def _wait_zotero(self, job: JobRecord, holdoff: float) -> bool:
        why = self._waits_for(holdoff)
        if why is None:
            return True
        started, reading, said = time.time(), False, None
        while why is not None:
            if why != said:   # to the app either is "zotero"; the message says when it is a sample
                reading, said = reading or why == "reading", why
                job.status, job.pause_reason, job.message = "waiting", "zotero", WAITS_FOR_SAMPLE if why == "sample" else None
                self._save(job)
            if self._interrupt_reason(job):
                return False
            with self._cv:
                self._cv.wait(0.05)
            why = self._waits_for(holdoff)
        minutes = (time.time() - started) / 60
        job.status, job.pause_reason, job.message = "running", None, None
        if not reading:
            self._event(job, "Waited after a voice's sample was made")
        else:
            self._event(job, f"Paused {minutes:.0f} min: you were reading in Zotero" if minutes >= 1
                        else "Waited for Zotero to finish")
        return True

    def _release_llm(self) -> None:
        if self._llm_ours:
            try:
                self.llm.unload()
            finally:
                self._llm_ours = False

    def _prepare(self, job: JobRecord, needs: str) -> bool:
        if needs == "none":
            return True
        if not self._wait_zotero(job, self._holdoff(job, needs)):
            return False
        if needs == "llm":
            if not (self._llm_ours and self.llm.is_loaded()):
                job.current = job.current or "Loading the LLM…"
                self.runtime.unload(None, "audiobook: making room for the LLM", lane="batch", priority=-1).future.result()
                if self._waits_for(self._holdoff(job, needs)):
                    return False  # Zotero started while Drama 3 was being evicted: wait again
                with self._llm_lock:
                    # Ours from the moment the load starts: a Zotero request may arrive while
                    # `lms load` is still running, and the memory-yield hook must then free it.
                    self._llm_interrupted.clear()
                    self._llm_ours = True
                    try:
                        self.llm.load()
                    except BaseException:
                        self._llm_ours = False
                        raise
                if self._llm_interrupted.is_set():   # Zotero asked for the memory during the load
                    self._release_llm()
                    return False
        else:  # tts: the LLM must be gone before Drama 3 loads; LM Studio itself is not needed
            try:
                if self._llm_ours or self.llm.is_loaded():
                    self.llm.unload()
            except LLMError:
                pass  # LM Studio not running: nothing of ours can be loaded there
            self._llm_ours = False
            self._llm_interrupted.clear()  # a yield after enrichment finished no longer matters
        return True

    def _yield_memory(self, missing_gb: float) -> bool:
        """Runtime hook (GPU worker thread): Zotero needs memory for Drama 3."""
        if not self._llm_ours:
            return False
        self._llm_interrupted.set()
        with self._llm_lock:  # if our LLM is still loading, wait for the load, then free it
            self.llm.unload()     # (the job thread may already have freed it: both are fine)
            self._llm_ours = False
        job = self._jobs.get(self._active or "")
        if job is not None:
            who = "A voice's sample" if self.runtime.sampling else "Zotero"
            self._event(job, f"{who} needed the memory: the LLM was unloaded; enrichment continues later")
        return True

    def _set_awake(self, on: bool) -> None:
        if not self.keep_awake:
            return
        if on and self._caffeinate is None:
            try:
                self._caffeinate = subprocess.Popen(["caffeinate", "-i", "-w", str(os.getpid())])
            except OSError:
                self._caffeinate = None
        elif not on and self._caffeinate is not None:
            self._caffeinate.terminate()
            self._caffeinate = None

    def _loop(self) -> None:
        while not self._stop.is_set():
            with self._cv:
                job = self._pick()
                if job is None:
                    self._set_awake(False)
                    self._cv.wait(0.5)
                    continue
                self._active = job.id
            self._set_awake(True)
            try:
                self._tell_who_waits(job)
                self._run_job(job)
            finally:
                with self._cv:
                    self._active = None
                    settled = self._settle(job)   # Pause, Cancel or Pause Queue, pressed as the worker let go of it
                    if settled:
                        self._write(job)
                if settled:
                    self._publish(job)

    def _run_job(self, job: JobRecord) -> None:
        pipeline = self.pipelines[job.kind]
        ctx = JobContext(job, self, self.store, self.runtime, self.settings, self.llm)
        at = None   # the step it is at

        def log_stop(level: int, how: str, exc: Exception) -> None:
            log.log(level, "job %s %s in %s, step %s: %s", job.id, how, at.phase if at else job.phase,
                    at.key if at else "none", safe_error(exc))
        job.status, job.pause_reason, job.message = "running", None, None
        job.started_at = job.started_at or time.time()
        self._save(job)
        try:
            for phase, total in pipeline.phases(ctx).items():
                job.phases[phase] = {"done": job.phases.get(phase, {}).get("done", 0), "total": int(total)}
            done = set(job.done)
            for step in pipeline.steps(ctx):
                at = step
                if step.key in done:
                    continue
                while True:
                    reason = self._interrupt_reason(job)
                    if reason:
                        self._suspend(job, reason)
                        return
                    if not self._prepare(job, step.needs):
                        continue
                    ctx._touched.discard(step.phase)
                    try:
                        step.run(ctx)
                        break
                    except (Preempted, StepInterrupted):
                        continue  # Zotero, a sample or a pause interrupted it: re-check, then redo this step
                    except LLMError:
                        if self._llm_interrupted.is_set():
                            self._llm_interrupted.clear()
                            continue  # we gave the memory to Zotero: redo after the hold-off
                        raise
                job.done.append(step.key)
                done.add(step.key)
                job.phase = step.phase
                if step.phase not in ctx._touched and step.phase in job.phases:
                    p = job.phases[step.phase]
                    p["done"] = min(p["total"], p["done"] + 1)
                self._save(job)
            job.status, job.finished_at, job.eta_s, job.pause_reason = "done", time.time(), 0, None
            job.current = ""
            self._event(job, "Finished")
            self._release_llm()
        except LLMError as exc:
            job.status = "paused"
            job.pause_reason = "memory" if exc.reason == "memory" else "llm_unavailable"
            job.message = str(exc)
            log_stop(logging.WARNING, "paused", exc)
            self._event(job, f"Paused: {exc}", log_it=False)
            self._release_llm()
        except (MemoryBudgetExceeded, ModelUnavailable) as exc:
            job.status, job.pause_reason, job.message = "paused", "memory", str(exc)
            log_stop(logging.WARNING, "paused", exc)
            self._event(job, f"Paused: {exc}", log_it=False)
            self._release_llm()
        except JobCancelled:
            self._suspend(job, "stop" if self._stop.is_set() else "user")  # service stopping: resumable
            self._release_llm()
        except Exception as exc:  # noqa: BLE001 - reported on the job; Resume continues it
            log_stop(logging.ERROR, "failed", exc)
            job.status, job.finished_at = "failed", time.time()
            job.message = f"{type(exc).__name__}: {exc}"
            self._event(job, f"Failed: {job.message}", log_it=False)
            self._release_llm()
        finally:
            self._save(job)
