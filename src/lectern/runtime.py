"""The GPU runtime: one worker thread owns every MLX model and runs every job.

MLX inference is not meant to run concurrently from several threads, and two
models generating at once on one GPU would not be faster anyway, so all model
loads, unloads and syntheses are serialized here.

Two lanes feed the worker. The interactive lane (Zotero/OpenReader and admin
commands) is a bounded FIFO and always goes first. The batch lane (Audiobook
Studio) is a priority queue that runs only after `batch_holdoff_s` without
interactive activity; a running batch job sees `preempt_requested()` turn true
as soon as an interactive job arrives and is expected to stop (raise Preempted)
and be re-queued by its owner.
"""

from __future__ import annotations

import heapq
import itertools
import logging
import queue
import subprocess
import threading
import time
from pathlib import Path
from collections import Counter
from concurrent.futures import Future
from dataclasses import dataclass, field
from typing import Any, Callable

import mlx.core as mx
import numpy as np
import psutil

from .config import Settings, VoiceSpec
from .engines import Engine, make_engine
from .logs import safe_error

log = logging.getLogger("lectern.runtime")
DESIGN_PRIORITY = -1   # making voices: batch work, ahead of Studio units (`lectern voices` refuses while the Studio works)


class QueueFull(Exception):
    pass


class JobCancelled(Exception):
    pass


class ModelUnavailable(Exception):
    pass


class MemoryBudgetExceeded(Exception):
    pass


class ModelInUse(MemoryBudgetExceeded):
    """A voice's sample needs a model that has no room beside one that is read with."""


class Preempted(Exception):
    """A batch job stopped early because an interactive job is waiting."""


@dataclass
class Job:
    label: str
    fn: Callable[[], Any]
    future: Future = field(default_factory=Future)
    deadline: float | None = None
    cancel: threading.Event = field(default_factory=threading.Event)
    enqueued: float = field(default_factory=time.monotonic)
    lane: str = "interactive"
    for_sample: bool = False   # a voice's sample: somebody hears voices, nobody reads


_STOP = object()


def memory_pressure_level() -> str:
    """macOS kernel memory pressure: normal / warn / critical."""
    try:
        out = subprocess.run(
            ["sysctl", "-n", "kern.memorystatus_vm_pressure_level"], capture_output=True, text=True, timeout=2
        ).stdout.strip()
        return {"1": "normal", "2": "warn", "4": "critical"}.get(out, out or "unknown")
    except Exception:
        return "unknown"


class Runtime:
    def __init__(self, settings: Settings):
        self.settings = settings
        self.queue: queue.Queue = queue.Queue(maxsize=int(settings.runtime["max_queue"]))
        self.engines: dict[str, Engine] = {}
        self.last_used: dict[str, float] = {}
        self._for_samples: set[str] = set()   # loaded models that nothing but voices' samples has used
        self.busy: str | None = None
        self.busy_since: float | None = None
        self.busy_lane: str | None = None
        self._batch: list[tuple[int, int, Job]] = []  # heap: (priority, sequence, job)
        self._seq = itertools.count()
        self._cv = threading.Condition()
        self._preempt = threading.Event()
        self.last_interactive: float | None = None
        self.last_reading: float | None = None   # the same, but for voices' samples
        self.sampling = False                    # the job running now makes one
        self.batch_holdoff_s = float(getattr(settings, "studio", {}).get("batch_holdoff_s", 60))
        self._yield_hooks: list[Callable[[float], bool]] = []
        self.stats: Counter = Counter()
        # Start-up preloads not yet done (retried if they fail); a model unloaded on
        # purpose (idle, pressure, by hand) is never brought back automatically.
        self.preload_pending: set[str] = {k for k, m in settings.models.items() if m.preload}
        self.last_unload: dict | None = None
        self._lock = threading.Lock()
        self._thread = threading.Thread(target=self._run, name="mlx-gpu-worker", daemon=True)

    # ---- lifecycle -----------------------------------------------------------

    def start(self) -> None:
        mx.set_cache_limit(int(float(self.settings.runtime["mlx_cache_limit_gb"]) * 1e9))
        self._thread.start()

    def stop(self, timeout: float = 30) -> None:
        # Fail queued jobs fast, let the running one finish, then exit.
        with self._cv:
            pending = []
            while True:
                try:
                    pending.append(self.queue.get_nowait())
                except queue.Empty:
                    break
            pending += [job for _, _, job in self._batch]
            self._batch.clear()
            for job in pending:
                if job is not _STOP and not job.future.done():
                    job.future.set_exception(JobCancelled("server shutting down"))
            self.queue.put_nowait(_STOP)
            self._preempt.set()
            self._cv.notify_all()
        self._thread.join(timeout)

    @property
    def alive(self) -> bool:
        return self._thread.is_alive()

    def submit(self, label: str, fn: Callable[[], Any], deadline: float | None = None, *,
               lane: str = "interactive", priority: int = 0, for_sample: bool = False) -> Job:
        """Queue a job. Interactive jobs (bounded FIFO) always run first; batch jobs
        (unbounded, lowest `priority` first, FIFO within a priority) wait for the hold-off."""
        if lane not in ("interactive", "batch"):
            raise ValueError(f"unknown lane {lane!r}")
        job = Job(label=label, fn=fn, deadline=deadline, lane=lane, for_sample=for_sample)
        with self._cv:
            if lane == "interactive":
                try:
                    self.queue.put_nowait(job)
                except queue.Full:
                    self.stats["rejected_queue_full"] += 1
                    raise QueueFull(f"GPU queue is full ({self.queue.maxsize} jobs)")
                self._asked_now(job)
                if self.busy_lane == "batch":
                    self._preempt.set()
            else:
                heapq.heappush(self._batch, (priority, next(self._seq), job))
            self._cv.notify_all()
        return job

    def preempt_requested(self) -> bool:
        """True while an interactive job waits behind a running batch job."""
        return self._preempt.is_set()

    def _asked_now(self, job: Job) -> None:
        self.last_interactive = time.monotonic()
        if not job.for_sample:
            self.last_reading = self.last_interactive

    def interactive_idle_s(self) -> float:
        """Seconds since the last interactive job arrived or finished (inf if never)."""
        last = self.last_interactive
        return float("inf") if last is None else time.monotonic() - last

    def reading_idle_s(self) -> float:
        """The same, of what is read: a voice's sample doesn't count."""
        last = self.last_reading
        return float("inf") if last is None else time.monotonic() - last

    def add_memory_yield_hook(self, hook: Callable[[float], bool]) -> None:
        """hook(missing_gb) -> released anything? Called before a model load is refused
        for lack of memory (the Studio unloads its LLM here when Zotero needs Drama 3)."""
        self._yield_hooks.append(hook)

    def _next_job(self) -> Job:
        with self._cv:
            while True:
                try:
                    return self.queue.get_nowait()
                except queue.Empty:
                    pass
                timeout = 1.0
                if self._batch:
                    wait = self.batch_holdoff_s - self.interactive_idle_s()
                    if wait <= 0:
                        return heapq.heappop(self._batch)[2]
                    timeout = min(timeout, wait)
                self._cv.wait(timeout)

    def _run(self) -> None:
        while True:
            job = self._next_job()
            if job is _STOP:
                return
            if not job.future.set_running_or_notify_cancel():
                continue   # cancelled by whoever waited; from here on it can't be, so every answer below is taken
            if job.cancel.is_set():
                self.stats["cancelled_before_start"] += 1
                job.future.set_exception(JobCancelled("client went away before the job started"))
                continue
            if job.deadline is not None and time.monotonic() > job.deadline:
                self.stats["expired_in_queue"] += 1
                job.future.set_exception(JobCancelled("job waited past its deadline"))
                continue
            with self._cv:
                self.busy, self.busy_since, self.busy_lane = job.label, time.monotonic(), job.lane
                self.sampling = job.for_sample
                if job.lane == "batch":
                    # Only an interactive job queued from now on should stop this one.
                    self._preempt.clear()
                    if not self.queue.empty():
                        self._preempt.set()
            try:
                job.future.set_result(job.fn())
            except BaseException as exc:  # noqa: BLE001 - surfaced through the future
                if isinstance(exc, Preempted):
                    self.stats["batch_preempted"] += 1
                elif isinstance(exc, (ModelUnavailable, MemoryBudgetExceeded, ValueError)):
                    log.warning("job %s refused: %s", job.label, safe_error(exc))
                    self.stats["job_errors"] += 1
                else:
                    log.error("job %s failed: %s", job.label, safe_error(exc))
                    self.stats["job_errors"] += 1
                job.future.set_exception(exc)
            finally:
                with self._cv:
                    if job.lane == "interactive":
                        self._asked_now(job)
                    self.busy, self.busy_since, self.busy_lane, self.sampling = None, None, None, False

    # ---- model management (worker thread only) -------------------------------

    def _resident_estimate(self) -> float:
        return sum(self.settings.models[k].est_memory_gb for k in self.engines)

    def _unload(self, key: str, reason: str = "requested") -> None:
        if key in self.engines:
            self.last_unload = {"model": key, "reason": reason, "at": time.time()}   # before the status shows it gone
        engine = self.engines.pop(key, None)
        self._for_samples.discard(key)
        if engine is not None:
            engine.unload()
            self.stats[f"unloads:{key}"] += 1
            log.info("unloaded %s (%s)", key, reason)

    def _read_with(self) -> list[str]:
        """The loaded models that more than voices' samples have used."""
        return [k for k in list(self.engines) if k not in self._for_samples]

    def _check_sample(self, key: str) -> None:
        """A sample may not unload a model that is read with: OpenReader's next sentence, or a render's, would wait
        for it to load again. Any thread; the worker's answer is the one that counts."""
        kept, budget = self._read_with(), float(self.settings.runtime["memory_budget_gb"])
        if key not in self.engines and kept and sum(self.settings.models[k].est_memory_gb for k in (key, *kept)) > budget:
            raise ModelInUse(f"{key} has no room beside {', '.join(kept)}")

    def _make_room(self, key: str, for_sample: bool = False) -> None:
        spec = self.settings.models[key]
        budget = float(self.settings.runtime["memory_budget_gb"])
        if for_sample:
            self._check_sample(key)
        spared = self._read_with() if for_sample else []
        # Evict idle, unpinned, least-recently-used models first; pinned ones last.
        victims = sorted(
            (k for k in self.engines if k != key and k not in spared),
            key=lambda k: (self.settings.models[k].pinned, self.last_used.get(k, 0.0)),
        )
        released = False
        while self._resident_estimate() + spec.est_memory_gb > budget and victims:
            self._unload(victims.pop(0), f"making room for {key}")
            released = True
        if self._resident_estimate() + spec.est_memory_gb > budget:
            raise MemoryBudgetExceeded(
                f"{key} needs ~{spec.est_memory_gb:.0f} GB; budget is {budget:.0f} GB"
            )
        need = spec.est_memory_gb + float(self.settings.runtime["min_free_system_gb"])
        # Offered on every load, not only when memory is short: the Studio's LLM must never
        # stay resident next to Drama 3 even if macOS still reports enough free memory.
        now_available = psutil.virtual_memory().available / 1e9
        if self._yield_hooks:
            for hook in list(self._yield_hooks):
                try:
                    if hook(need - now_available):
                        released = True
                        log.info("a memory-yield hook released memory for %s", key)
                except Exception as exc:
                    log.error("memory-yield hook failed: %s", safe_error(exc))
        # A sample doesn't hold up whoever reads with those: it waits only for what was freed for it just now, and briefly.
        wait_s = 15.0 if not spared else 2.0 if released else 0.0
        while self._available_after_release(need, wait_s) < need and victims:
            self._unload(victims.pop(0), f"making room for {key}")
            wait_s = max(wait_s, 2.0)
        available = self._available_after_release(need, wait_s)
        if available < need:
            log.warning("no room for %s: %.0f GB needed, %.0f GB available", key, need, available)
            raise MemoryBudgetExceeded(
                f"{key} needs ~{spec.est_memory_gb:.0f} GB plus {self.settings.runtime['min_free_system_gb']} GB headroom; "
                f"only {available:.0f} GB is available. Close other applications or unload models."
            )

    @staticmethod
    def _available_after_release(need: float, wait_s: float = 15.0) -> float:
        """macOS reports memory freed by an unload as available only after a delay
        (observed: 68 -> 72 GB over ~0.1 s right after unloading 72 GB, still rising).
        Wait up to wait_s for it to reach `need` before deciding there is no room."""
        deadline = time.monotonic() + wait_s
        while True:
            available = psutil.virtual_memory().available / 1e9
            if available >= need or time.monotonic() >= deadline:
                return available
            time.sleep(0.5)

    def engine(self, key: str, *, for_sample: bool = False) -> Engine:
        engine = self.engines.get(key)
        if engine is None:
            spec = self.settings.models[key]
            path = spec.local_path()
            if path is None:
                raise ModelUnavailable(f"weights for {key} ({spec.identity}) are not installed")
            self._make_room(key, for_sample)
            engine = make_engine(spec, path)
            engine.load()
            if for_sample:
                self._for_samples.add(key)
            self.engines[key] = engine
            self.preload_pending.discard(key)
            self.stats[f"loads:{key}"] += 1
        if not for_sample:
            self._for_samples.discard(key)
        self.last_used[key] = time.monotonic()
        return engine

    def _synth(self, voice: VoiceSpec, text: str, for_sample: bool = False) -> tuple[np.ndarray, int, float]:
        engine = self.engine(voice.model, for_sample=for_sample)
        t0 = time.perf_counter()
        audio = engine.synthesize(text, voice)
        elapsed = time.perf_counter() - t0
        self.last_used[voice.model] = time.monotonic()
        self.stats[f"synth:{voice.id}"] += 1
        return audio, engine.sample_rate, elapsed

    # ---- API used by the web layer (any thread) -------------------------------

    def synth(self, voice: VoiceSpec, text: str, deadline: float | None, *, for_sample: bool = False) -> Job:
        """`for_sample`: a voice's sample, which never unloads a model that is read with. ModelInUse, at once when that
        is plain already (nothing is queued, so a render's paragraph isn't stopped for it), else from the job."""
        if for_sample:
            self._check_sample(voice.model)
        return self.submit(f"synth:{voice.id}", lambda: self._synth(voice, text, for_sample), deadline,
                           for_sample=for_sample)

    def load(self, key: str) -> Job:
        return self.submit(f"load:{key}", lambda: self.engine(key).spec.key)

    def warmup(self, voice: VoiceSpec) -> Job:
        """Load the voice's model and run a short synthesis so kernels and the
        reference-voice cache are warm before real reading starts."""

        def run():
            t0 = time.perf_counter()
            audio, sr, gen = self._synth(voice, "Warming up the narrator.")
            return {"voice": voice.id, "seconds": round(time.perf_counter() - t0, 2), "audio_s": round(len(audio) / sr, 2)}

        return self.submit(f"warmup:{voice.id}", run)

    def design_voice(self, key: str, text: str, seed: int, instruct: str | None = None,
                     language: str = "english", *, should_stop: Callable[[], bool] | None = None) -> Job:
        """A take in a voice the model picks (Drama 3, by seed) or is told (Qwen VoiceDesign, `instruct`), to make a
        new reference voice. Batch work: OpenReader requests always go first. A take that has started is finished,
        unless `should_stop` (`preempt_requested`) ends it: Preempted, for whoever makes it again later."""
        def run():
            engine = self.engine(key)
            if not hasattr(engine, "design"):
                raise ValueError(f"{key} cannot design voices")
            return engine.design(text, seed, instruct, language, should_stop=should_stop), engine.sample_rate

        return self.submit(f"design:{key}:{seed}", run, lane="batch", priority=DESIGN_PRIORITY)

    def revoice(self, key: str, ref_audio: Path, ref_text: str, text: str, seed: int, *,
                should_stop: Callable[[], bool] | None = None) -> Job:
        """`text` read by Drama 3 in the voice of a candidate take, at 44.1 kHz (a designed voice's full-band
        reference). Batch work, as `design_voice`."""
        def run():
            engine = self.engine(key)
            if not hasattr(engine, "clone"):
                raise ValueError(f"{key} cannot re-voice")
            return engine.clone(text, ref_audio, ref_text, seed, should_stop=should_stop), engine.sample_rate

        return self.submit(f"revoice:{key}:{seed}", run, lane="batch", priority=DESIGN_PRIORITY)

    def forget_reference(self, ref_audio: Path) -> Job:
        """The loaded engines drop a reference recording, on their own thread. Batch work: nobody waits for it, and an
        interactive job would stop a render's paragraph and start its hold-off."""
        def run():
            for engine in self.engines.values():
                engine.forget(ref_audio)

        return self.submit("forget-reference", run, lane="batch", priority=DESIGN_PRIORITY)

    def unload(self, key: str | None, reason: str = "requested", *, lane: str = "interactive", priority: int = 0) -> Job:
        def run():
            keys = list(self.engines) if key is None else [key]
            for k in keys:
                self._unload(k, reason)
            return keys

        return self.submit(f"unload:{key or 'all'}", run, lane=lane, priority=priority)

    def set_policy(self, key: str, idle_unload_s: float | None = None, pinned: bool | None = None) -> dict:
        """Change a model's residency at run time (the CLI and menu bar also persist it)."""
        spec = self.settings.models[key]
        if idle_unload_s is not None:
            spec.idle_unload_s = float(idle_unload_s)
        if pinned is not None:
            spec.pinned = bool(pinned)
        return {"model": key, "idle_unload_s": spec.idle_unload_s, "pinned": spec.pinned}

    def idle_sweep(self) -> None:
        """Release memory nobody is using:
        - a model idle longer than its idle_unload_s (unless pinned or 0 = never);
        - any model idle 10 min under macOS memory pressure "warn", 1 min under "critical".
        Never while a job runs or waits. Also retries start-up preloads that failed."""
        if self.busy is not None or not self.queue.empty() or self._batch:
            return
        now = time.monotonic()
        pressure = memory_pressure_level() if self.settings.runtime.get("release_under_pressure", True) else "normal"
        pressure_idle = {
            "warn": float(self.settings.runtime.get("pressure_warn_unload_idle_s", 600)),
            "critical": float(self.settings.runtime.get("pressure_critical_unload_idle_s", 60)),
        }.get(pressure)
        for key in list(self.engines):
            spec = self.settings.models[key]
            idle = now - self.last_used.get(key, now)
            try:
                if not spec.pinned and spec.idle_unload_s > 0 and idle > spec.idle_unload_s:
                    self.unload(key, f"idle for {idle / 60:.0f} min")
                    return
                if pressure_idle is not None and idle > pressure_idle:
                    self.unload(key, f"macOS memory pressure '{pressure}', idle for {idle:.0f} s")
                    return
            except QueueFull:
                return
        for key in list(self.preload_pending):
            if key not in self.engines and self.settings.models[key].local_path() is not None:
                try:
                    self.load(key)
                except QueueFull:
                    pass
                return

    def status(self) -> dict:
        vm, sw = psutil.virtual_memory(), psutil.swap_memory()
        return {
            "worker_alive": self.alive,
            "busy": self.busy,
            "busy_for_s": round(time.monotonic() - self.busy_since, 1) if self.busy_since else None,
            "queue_depth": self.queue.qsize(),
            "queue_max": self.queue.maxsize,
            "busy_lane": self.busy_lane,
            "batch_depth": len(self._batch),
            "interactive_idle_s": (None if self.last_interactive is None else round(self.interactive_idle_s(), 1)),
            "batch_holdoff_s": self.batch_holdoff_s,
            "loaded_models": {
                k: {
                    "load_seconds": round(e.load_seconds, 1),
                    "resident_gb": round(e.resident_gb, 1),
                    "idle_s": round(time.monotonic() - self.last_used.get(k, time.monotonic()), 0),
                    "pinned": self.settings.models[k].pinned,
                    "unloads_in_s": (None if self.settings.models[k].pinned or self.settings.models[k].idle_unload_s <= 0 else
                                     max(0, round(self.settings.models[k].idle_unload_s - (time.monotonic() - self.last_used.get(k, time.monotonic()))))),
                }
                for k, e in list(self.engines.items())
            },
            "memory": {
                "mlx_active_gb": round(mx.get_active_memory() / 1e9, 2),
                "mlx_peak_gb": round(mx.get_peak_memory() / 1e9, 2),
                "mlx_cache_gb": round(mx.get_cache_memory() / 1e9, 2),
                "budget_gb": self.settings.runtime["memory_budget_gb"],
                "system_total_gb": round(vm.total / 1e9, 1),
                "system_available_gb": round(vm.available / 1e9, 1),
                "swap_used_gb": round(sw.used / 1e9, 2),
                "pressure": memory_pressure_level(),
            },
            "last_unload": self.last_unload,
            "policy": {k: {"idle_unload_s": m.idle_unload_s, "pinned": m.pinned, "preload": m.preload}
                       for k, m in self.settings.models.items()},
            "release_under_pressure": bool(self.settings.runtime.get("release_under_pressure", True)),
            "counters": dict(self.stats),
        }
