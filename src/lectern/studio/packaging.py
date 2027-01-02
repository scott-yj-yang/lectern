"""A small bounded pool for packaging work (stdlib only).

Daemon worker threads read one FIFO queue. `submit` tracks tasks per (job, key) so a job can
wait for its own tasks; `rebuild` / `rebuild_now` coalesce rebuilds of one shared file (an .m4b)
so two runs of a key never overlap. Daemon threads let the service exit without draining the
queue: files are written atomically and a resumed job packages what is missing.

Never call `wait` or `rebuild_now` from a pool task: it would hold a worker while waiting for
work that may need that worker.
"""

from __future__ import annotations

import hashlib
import logging
import queue
import threading
from collections.abc import Callable
from concurrent.futures import Future, wait as _wait
from dataclasses import dataclass
from typing import Any, TypeVar

from ..logs import safe_error

log = logging.getLogger("lectern.studio.packaging")

T = TypeVar("T")


@dataclass
class _Rebuild:
    fn: Callable[[], Any] | None = None
    busy: bool = False    # a run is queued, running, or rebuild_now holds the key
    again: bool = False   # another request arrived while busy


class PackagePool:
    def __init__(self, workers: int, name: str = "studio-package") -> None:
        self.workers = max(1, int(workers))
        self._queue: queue.Queue = queue.Queue()
        self._tasks: dict[tuple[str, str], Future] = {}
        self._tasks_lock = threading.Lock()
        self._cond = threading.Condition()
        self._rebuilds: dict[str, _Rebuild] = {}
        for i in range(self.workers):
            threading.Thread(target=self._work, name=f"{name}-{i}", daemon=True).start()

    def _work(self) -> None:
        while True:
            fut, fn = self._queue.get()
            try:
                if not fut.set_running_or_notify_cancel():
                    continue
                try:
                    result = fn()
                except BaseException as exc:  # always complete the future; never kill the worker
                    fut.set_exception(exc)
                else:
                    fut.set_result(result)
            except BaseException as exc:
                log.error("packaging worker error: %s", safe_error(exc))

    def submit(self, job_id: str, key: str, fn: Callable[[], Any]) -> Future:
        """Queue `fn` for (job_id, key); while that task is not done, return its future instead."""
        with self._tasks_lock:
            fut = self._tasks.get((job_id, key))
            if fut is not None and not fut.done():
                return fut
            fut = Future()
            self._tasks[(job_id, key)] = fut
            self._queue.put((fut, fn))
            return fut

    def wait(self, job_id: str, timeout: float | None = None) -> bool:
        """True once every task submitted for `job_id` so far is done; False on timeout."""
        with self._tasks_lock:
            futures = [f for (j, _), f in self._tasks.items() if j == job_id]
        _, pending = _wait(futures, timeout=timeout)
        return not pending

    def rebuild(self, key: str, fn: Callable[[], Any]) -> None:
        """Run `fn` in the background, coalesced per key; exceptions are logged and swallowed."""
        with self._cond:
            st = self._rebuilds.setdefault(key, _Rebuild())
            st.fn = fn
            if st.busy:
                st.again = True
                return
            st.busy = True
        self._enqueue_drain(key)

    def rebuild_now(self, key: str, fn: Callable[[], T]) -> T:
        """Run `fn` in the caller's thread once no run of `key` is queued or running."""
        with self._cond:
            st = self._rebuilds.setdefault(key, _Rebuild())
            while st.busy:
                self._cond.wait()
            st.busy = True
        try:
            return fn()
        finally:
            with self._cond:
                again = st.again
                if not again:
                    st.busy = False
                    self._cond.notify_all()
            if again:
                self._enqueue_drain(key)  # busy stays True; the drain clears it

    def _enqueue_drain(self, key: str) -> None:
        self._queue.put((Future(), lambda: self._drain(key)))

    def _drain(self, key: str) -> None:
        st = self._rebuilds[key]
        while True:
            with self._cond:
                st.again = False
                fn = st.fn
            try:
                fn()
            except BaseException as exc:
                log.error("rebuild %s failed: %s", hashlib.sha1(key.encode()).hexdigest()[:10], safe_error(exc))
            with self._cond:
                if not st.again:
                    st.busy = False
                    self._cond.notify_all()
                    return
