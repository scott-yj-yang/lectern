"""The GPU runtime: one worker thread owns every MLX model and runs every job.

MLX inference is not meant to run concurrently from several threads, and two
models generating at once on one GPU would not be faster anyway, so all model
loads, unloads and syntheses are serialized here behind a bounded queue.
"""

from __future__ import annotations

import logging
import queue
import subprocess
import threading
import time
from collections import Counter
from concurrent.futures import Future
from dataclasses import dataclass, field
from typing import Any, Callable

import mlx.core as mx
import numpy as np
import psutil

from .config import Settings, VoiceSpec
from .engines import Engine, make_engine

log = logging.getLogger("academic_tts.runtime")


class QueueFull(Exception):
    pass


class JobCancelled(Exception):
    pass


class ModelUnavailable(Exception):
    pass


class MemoryBudgetExceeded(Exception):
    pass


@dataclass
class Job:
    label: str
    fn: Callable[[], Any]
    future: Future = field(default_factory=Future)
    deadline: float | None = None
    cancel: threading.Event = field(default_factory=threading.Event)
    enqueued: float = field(default_factory=time.monotonic)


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
        self.busy: str | None = None
        self.busy_since: float | None = None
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
        while True:
            try:
                job = self.queue.get_nowait()
            except queue.Empty:
                break
            if job is not _STOP and not job.future.done():
                job.future.set_exception(JobCancelled("server shutting down"))
        self.queue.put(_STOP)
        self._thread.join(timeout)

    @property
    def alive(self) -> bool:
        return self._thread.is_alive()

    def submit(self, label: str, fn: Callable[[], Any], deadline: float | None = None) -> Job:
        job = Job(label=label, fn=fn, deadline=deadline)
        try:
            self.queue.put_nowait(job)
        except queue.Full:
            self.stats["rejected_queue_full"] += 1
            raise QueueFull(f"GPU queue is full ({self.queue.maxsize} jobs)")
        return job

    def _run(self) -> None:
        while True:
            job = self.queue.get()
            if job is _STOP:
                return
            if job.cancel.is_set():
                self.stats["cancelled_before_start"] += 1
                job.future.set_exception(JobCancelled("client went away before the job started"))
                continue
            if job.deadline is not None and time.monotonic() > job.deadline:
                self.stats["expired_in_queue"] += 1
                job.future.set_exception(JobCancelled("job waited past its deadline"))
                continue
            if not job.future.set_running_or_notify_cancel():
                continue
            self.busy, self.busy_since = job.label, time.monotonic()
            try:
                job.future.set_result(job.fn())
            except BaseException as exc:  # noqa: BLE001 - surfaced through the future
                if isinstance(exc, (ModelUnavailable, MemoryBudgetExceeded, ValueError)):
                    log.warning("job %s refused: %s", job.label, exc)
                else:
                    log.exception("job %s failed", job.label)
                self.stats["job_errors"] += 1
                job.future.set_exception(exc)
            finally:
                self.busy, self.busy_since = None, None

    # ---- model management (worker thread only) -------------------------------

    def _resident_estimate(self) -> float:
        return sum(self.settings.models[k].est_memory_gb for k in self.engines)

    def _unload(self, key: str, reason: str = "requested") -> None:
        engine = self.engines.pop(key, None)
        if engine is not None:
            engine.unload()
            self.stats[f"unloads:{key}"] += 1
            self.last_unload = {"model": key, "reason": reason, "at": time.time()}
            log.info("unloaded %s (%s)", key, reason)

    def _make_room(self, key: str) -> None:
        spec = self.settings.models[key]
        budget = float(self.settings.runtime["memory_budget_gb"])
        # Evict idle, unpinned, least-recently-used models first; pinned ones last.
        victims = sorted(
            (k for k in self.engines if k != key),
            key=lambda k: (self.settings.models[k].pinned, self.last_used.get(k, 0.0)),
        )
        while self._resident_estimate() + spec.est_memory_gb > budget and victims:
            self._unload(victims.pop(0), f"making room for {key}")
        if self._resident_estimate() + spec.est_memory_gb > budget:
            raise MemoryBudgetExceeded(
                f"{key} needs ~{spec.est_memory_gb:.0f} GB; budget is {budget:.0f} GB"
            )
        need = spec.est_memory_gb + float(self.settings.runtime["min_free_system_gb"])
        while self._available_after_release(need) < need and victims:
            self._unload(victims.pop(0), f"making room for {key}")
        available = self._available_after_release(need)
        if available < need:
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

    def engine(self, key: str) -> Engine:
        engine = self.engines.get(key)
        if engine is None:
            spec = self.settings.models[key]
            path = spec.local_path()
            if path is None:
                raise ModelUnavailable(f"weights for {key} ({spec.identity}) are not installed")
            self._make_room(key)
            engine = make_engine(spec, path)
            engine.load()
            self.engines[key] = engine
            self.preload_pending.discard(key)
            self.stats[f"loads:{key}"] += 1
        self.last_used[key] = time.monotonic()
        return engine

    def _synth(self, voice: VoiceSpec, text: str) -> tuple[np.ndarray, int, float]:
        engine = self.engine(voice.model)
        t0 = time.perf_counter()
        audio = engine.synthesize(text, voice)
        elapsed = time.perf_counter() - t0
        self.last_used[voice.model] = time.monotonic()
        self.stats[f"synth:{voice.id}"] += 1
        return audio, engine.sample_rate, elapsed

    # ---- API used by the web layer (any thread) -------------------------------

    def synth(self, voice: VoiceSpec, text: str, deadline: float | None) -> Job:
        return self.submit(f"synth:{voice.id}", lambda: self._synth(voice, text), deadline)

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

    def design_voice(self, key: str, text: str, seed: int) -> Job:
        def run():
            engine = self.engine(key)
            if not hasattr(engine, "design"):
                raise ValueError(f"{key} cannot design voices")
            return engine.design(text, seed), engine.sample_rate

        return self.submit(f"design:{key}:{seed}", run)

    def unload(self, key: str | None, reason: str = "requested") -> Job:
        def run():
            keys = list(self.engines) if key is None else [key]
            for k in keys:
                self._unload(k, reason)
            return keys

        return self.submit(f"unload:{key or 'all'}", run)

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
        if self.busy is not None or not self.queue.empty():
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
