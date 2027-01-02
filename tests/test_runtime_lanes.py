"""The GPU runtime's two lanes: Zotero (interactive) always goes first; Studio work
(batch) waits for a quiet period, yields when Zotero asks, and the runtime asks
registered hooks to free memory before refusing a model load."""

from __future__ import annotations

import threading
import time

import pytest
from conftest import FakeEngine

from lectern import runtime as runtime_mod
from lectern.runtime import MemoryBudgetExceeded, Preempted, QueueFull, Runtime


@pytest.fixture
def rt(settings):
    r = Runtime(settings)
    r.batch_holdoff_s = 0.0
    r.start()
    yield r
    r.stop(5)


def _blocker(rt, lane="interactive"):
    release = threading.Event()
    started = threading.Event()

    def fn():
        started.set()
        release.wait(5)
        return "blocker"

    job = rt.submit("blocker", fn, lane=lane)
    assert started.wait(2)
    return job, release


def test_interactive_runs_before_queued_batch(rt):
    order = []
    blocker, release = _blocker(rt)
    a = rt.submit("A", lambda: order.append("A"), lane="batch")
    b = rt.submit("B", lambda: order.append("B"))
    release.set()
    a.future.result(5)
    b.future.result(5)
    assert order == ["B", "A"]


def test_batch_waits_for_holdoff(rt):
    rt.batch_holdoff_s = 0.2
    rt.submit("zotero", lambda: None).future.result(5)
    done_at = time.monotonic()
    started = []
    rt.submit("book", lambda: started.append(time.monotonic()), lane="batch").future.result(5)
    assert started[0] - done_at >= 0.18


def test_preempt_flag_set_while_batch_runs(rt):
    def book_unit():
        while not rt.preempt_requested():
            time.sleep(0.01)
        raise Preempted("zotero asked")

    batch = rt.submit("book", book_unit, lane="batch")
    time.sleep(0.1)
    t0 = time.monotonic()
    zotero = rt.submit("zotero", lambda: "audio")
    with pytest.raises(Preempted):
        batch.future.result(2)
    assert time.monotonic() - t0 < 0.3
    assert zotero.future.result(2) == "audio"


def test_batch_priority_order(rt):
    order = []
    blocker, release = _blocker(rt)
    jobs = [rt.submit(f"p{p}", (lambda p=p: order.append(p)), lane="batch", priority=p) for p in (2, 0, 1)]
    release.set()
    for job in jobs:
        job.future.result(5)
    assert order == [0, 1, 2]


def test_memory_yield_hook_called_before_refusing(rt, monkeypatch):
    available = {"gb": 10.0}
    monkeypatch.setattr(runtime_mod.psutil, "virtual_memory",
                        lambda: type("VM", (), {"available": available["gb"] * 1e9, "total": 137e9})())
    calls = []

    def hook(missing_gb: float) -> bool:
        calls.append(missing_gb)
        available["gb"] = 200.0
        return True

    rt.add_memory_yield_hook(hook)
    t0 = time.monotonic()
    assert rt.load("drama3-bf16").future.result(10) == "drama3-bf16"
    assert len(calls) == 1 and calls[0] > 0
    assert time.monotonic() - t0 < 5


def test_existing_queue_full_still_503(settings):
    settings.runtime["max_queue"] = 2
    r = Runtime(settings)
    r.start()
    try:
        blocker, release = _blocker(r)
        r.submit("q1", lambda: None)
        r.submit("q2", lambda: None)
        with pytest.raises(QueueFull):
            r.submit("q3", lambda: None)
        for i in range(5):  # the batch lane does not count against the interactive limit
            r.submit(f"b{i}", lambda: None, lane="batch")
        release.set()
    finally:
        r.stop(5)


def test_status_reports_lanes(rt):
    rt.submit("zotero", lambda: None).future.result(5)
    st = rt.status()
    assert st["batch_depth"] == 0
    assert st["busy_lane"] is None
    assert 0 <= st["interactive_idle_s"] < 5


def test_studio_settings_defaults(settings):
    assert settings.studio["batch_holdoff_s"] == 60
    assert settings.studio["enrich_holdoff_s"] == 300
    assert settings.studio["llm_identifier"] == "atts-enricher"


def test_yield_hook_offered_on_every_model_load(rt):
    """The Studio's LLM must never stay resident next to Drama 3, even when macOS still
    reports enough free memory (the LLM ~29.5 GB + Drama 3 ~77 GB would push it into swap)."""
    calls = []
    rt.add_memory_yield_hook(lambda missing_gb: calls.append(missing_gb) or False)
    assert rt.load("drama3-bf16").future.result(10) == "drama3-bf16"
    assert len(calls) == 1 and calls[0] <= 0   # plenty of memory in the fixture: offered anyway


def test_design_jobs_wait_for_interactive_work(rt, tmp_path):
    """Making voices is batch work: a Zotero request that arrives meanwhile goes first."""
    order = []
    blocker, release = _blocker(rt)
    d = rt.design_voice("drama3-bf16", "A calm reading of a short passage.", 3)
    v = rt.revoice("drama3-bf16", tmp_path / "q0001-src.wav", "A passage.", "A calm reading of a short passage.", 4)
    for job, name in ((d, "design"), (v, "revoice")):
        job.future.add_done_callback(lambda f, name=name: order.append(name))
    b = rt.submit("B", lambda: order.append("B"))
    release.set()
    d.future.result(10), v.future.result(10), b.future.result(10)
    assert order == ["B", "design", "revoice"]


def test_a_take_can_be_told_to_stop_for_openreader(rt, tmp_path, monkeypatch):
    """What a Studio job asks for: the take ends within a frame when a request arrives, and is made again later. (Over
    HTTP, for `lectern voices`, a take that has started is finished.)"""
    started = threading.Event()

    def frames(self, text, voice):
        started.set()
        while not self.stop():
            time.sleep(0.005)
        raise Preempted("an interactive request is waiting")

    def keep_stop(name):
        def call(self, *a, should_stop=None, **kw):
            self.stop = should_stop
            return self.synthesize(a[0], None)
        monkeypatch.setattr(FakeEngine, name, call)
    monkeypatch.setattr(FakeEngine, "synthesize", frames)
    keep_stop("design"), keep_stop("clone")
    text = "A calm reading of a short passage."
    for make in (lambda: rt.design_voice("drama3-bf16", text, 3, should_stop=rt.preempt_requested),
                 lambda: rt.revoice("drama3-bf16", tmp_path / "x.wav", text, text, 4, should_stop=rt.preempt_requested)):
        started.clear()
        job = make()
        assert started.wait(5)
        assert rt.submit("B", lambda: "read").future.result(5) == "read"
        with pytest.raises(Preempted):
            job.future.result(5)


def test_a_job_cancelled_from_outside_never_stops_the_worker(rt):
    """`asyncio.wrap_future` hands a cancelled wait on to the job's Future: the worker then has nobody to answer, also
    when the job's time in the queue is over or its `cancel` is set."""
    blocker, release = _blocker(rt)
    late = rt.submit("late", lambda: "never", deadline=time.monotonic() - 1)
    dropped = rt.submit("dropped", lambda: "never")
    dropped.cancel.set()
    assert late.future.cancel() and dropped.future.cancel()
    release.set()
    assert rt.submit("next", lambda: "heard").future.result(5) == "heard" and rt.alive


def test_a_sample_never_unloads_a_model_for_want_of_free_memory(rt, settings, monkeypatch):
    """Room in the budget, but not in the Mac: another request would take the other model's memory. A sample doesn't,
    and it doesn't keep the worker waiting for memory either: whoever reads may ask for the next sentence."""
    settings.runtime["memory_budget_gb"] = 200
    rt.load("drama3-bf16").future.result(10)
    monkeypatch.setattr(runtime_mod.psutil, "virtual_memory", lambda: type("VM", (), {"available": 10e9, "total": 137e9})())
    sample = rt.synth(settings.voices["drama3-narrator-int8"], "A sample.", None, for_sample=True)
    with pytest.raises(MemoryBudgetExceeded):
        sample.future.result(5)
    assert list(rt.engines) == ["drama3-bf16"]


def test_a_sample_gives_memory_it_just_freed_a_moment(rt, settings, monkeypatch):
    """macOS reports what was freed a little later: without waiting for that, a sample would be refused for want of room
    that is there."""
    settings.runtime["memory_budget_gb"] = 200
    rt.load("drama3-bf16").future.result(10)
    freed = []
    monkeypatch.setattr(runtime_mod.psutil, "virtual_memory", lambda: type("VM", (), {
        "available": (200e9 if freed and time.monotonic() - freed[0] > 0.3 else 10e9), "total": 137e9})())
    rt.add_memory_yield_hook(lambda missing_gb: not freed and (freed.append(time.monotonic()) or True))
    rt.synth(settings.voices["drama3-narrator-int8"], "A sample.", None, for_sample=True).future.result(5)
    assert set(rt.engines) == {"drama3-bf16", "drama3-int8"}


def test_a_sample_is_told_apart_from_reading(rt, settings):
    """Both go first, and batch work waits a moment after either; only reading earns a render's long hold-off."""
    seen = []
    rt.add_memory_yield_hook(lambda missing_gb: seen.append(rt.sampling) or False)
    rt.synth(settings.voices["drama3-narrator"], "A sample.", None, for_sample=True).future.result(10)
    assert rt.interactive_idle_s() < 5 and rt.reading_idle_s() == float("inf")
    rt.unload(None, lane="batch").future.result(10)
    rt.synth(settings.voices["drama3-narrator"], "A sentence.", None).future.result(10)
    assert rt.reading_idle_s() < 5
    assert seen == [True, False] and rt.sampling is False


def test_a_model_is_never_shown_as_gone_without_the_reason(rt, monkeypatch):
    rt.load("drama3-bf16").future.result(10)
    seen = []
    monkeypatch.setattr(FakeEngine, "unload", lambda self: seen.append((list(rt.engines), rt.last_unload)))
    rt.unload("drama3-bf16", "idle for 30 min").future.result(10)
    (engines, last), = seen                                  # what /health and the Studio answer while it is let go
    assert engines == [] and last is not None and (last["model"], last["reason"]) == ("drama3-bf16", "idle for 30 min")
