"""Job manager: one job at a time by priority (take > render > calibrate), Zotero
hold-off before model phases, the LLM yields memory to Zotero, and jobs resume after a
crash without redoing finished steps."""

from __future__ import annotations

import threading
import time
from concurrent.futures import Future

import pytest

from lectern.studio.jobs import JobManager, JobRecord, Step
from lectern.studio.llm import LLMError
from lectern.studio.store import Store


class FakeRuntime:
    """`idle`: seconds since anything was asked for; `reading`: since somebody read (None: the same). `sampling`: a
    voice's sample is being made now."""

    def __init__(self):
        self.idle = 1e9
        self.reading = None
        self.sampling = False
        self.batch_holdoff_s = 0.0
        self.hooks = []
        self.unloads = []

    def interactive_idle_s(self):
        return self.idle

    def reading_idle_s(self):
        return self.idle if self.reading is None else self.reading

    def add_memory_yield_hook(self, hook):
        self.hooks.append(hook)

    def submit(self, label, fn, deadline=None, *, lane="interactive", priority=0):
        fut = Future()
        try:
            fut.set_result(fn())
        except BaseException as exc:  # noqa: BLE001
            fut.set_exception(exc)
        return type("Job", (), {"future": fut})()

    def unload(self, key=None, reason="", *, lane="interactive", priority=0):
        self.unloads.append((key, lane))
        return self.submit("unload", lambda: [], lane=lane)


class FakeLLM:
    """Thread-safe like the real one (two `lms unload` calls: one unloads, the other is a no-op)."""

    def __init__(self, fail=None):
        self.loaded = False
        self.loads = 0
        self.unloads = 0
        self.fail = fail
        self._lock = threading.Lock()

    def is_loaded(self):
        return self.loaded

    def load(self):
        if self.fail:
            raise self.fail
        with self._lock:
            self.loads += 1
            self.loaded = True
        return 0.0

    def unload(self):
        with self._lock:
            was = self.loaded
            self.loaded = False
            self.unloads += was
            return was


class SimulatedCrash(BaseException):
    pass


class FakePipeline:
    def __init__(self, n=5, needs="none", delay=0.0, crash_at=None, log=None, name="p", block=None):
        self.n, self.needs, self.delay, self.crash_at, self.name, self.block = n, needs, delay, crash_at, name, block
        self.log = log if log is not None else []

    def phases(self, ctx):
        return {"narrate": self.n}

    def steps(self, ctx):
        for i in range(self.n):
            def run(c, i=i):
                if self.crash_at == i:
                    raise SimulatedCrash()
                if self.block is not None and i == 0:
                    self.block.wait(5)
                time.sleep(self.delay)
                self.log.append(f"{self.name}{i}")
                c.set_progress("narrate", i + 1, self.n)
            yield Step("narrate", f"{self.name}:{i}", run, self.needs)


def manager(tmp_path, pipelines, runtime=None, llm=None, **studio):
    settings = type("S", (), {"studio": {"batch_holdoff_s": 0.0, "enrich_holdoff_s": 0.0, **studio}})()
    m = JobManager(Store(tmp_path / "studio"), runtime or FakeRuntime(), settings, llm or FakeLLM(), pipelines,
                   keep_awake=False)
    m.start()
    return m


def wait_for(cond, timeout=5.0):
    t0 = time.monotonic()
    while time.monotonic() - t0 < timeout:
        if cond():
            return True
        time.sleep(0.01)
    return False


def test_job_runs_steps_in_order(tmp_path):
    log = []
    m = manager(tmp_path, {"render": FakePipeline(log=log)})
    try:
        job = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(job.id).status == "done")
        assert log == ["p0", "p1", "p2", "p3", "p4"]
        s = m.summary(m.job(job.id))
        assert s["phases"]["narrate"] == {"done": 5, "total": 5} and s["progress"] == 1.0
    finally:
        m.stop()


@pytest.mark.filterwarnings("ignore::pytest.PytestUnhandledThreadExceptionWarning")
def test_resume_after_crash_skips_done_units(tmp_path):
    log = []
    m = manager(tmp_path, {"render": FakePipeline(crash_at=3, log=log)})
    job = m.submit("render", "b_1", {"settings": {}})
    assert wait_for(lambda: len(log) == 3)
    m.stop(timeout=1)
    log2 = []
    m2 = manager(tmp_path, {"render": FakePipeline(log=log2)})
    try:
        assert wait_for(lambda: m2.job(job.id).status == "done")
        assert log2 == ["p3", "p4"]
    finally:
        m2.stop()


def test_take_preempts_render_between_steps(tmp_path):
    log = []
    m = manager(tmp_path, {"render": FakePipeline(n=10, delay=0.03, log=log, name="r"),
                           "take": FakePipeline(n=3, log=log, name="t")})
    try:
        render = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: len(log) >= 2)
        take = m.submit("take", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(render.id).status == "done" and m.job(take.id).status == "done")
        first_t, last_t = log.index("t0"), log.index("t2")
        assert last_t - first_t == 2                      # the take ran without interleaving
        assert 2 <= first_t < 10 and log[-1] == "r9"      # inside the render, which then finished
        assert any("sample" in e["text"] for e in m.job(render.id).events)
    finally:
        m.stop()


def test_llm_step_waits_for_zotero_holdoff(tmp_path):
    rt, llm = FakeRuntime(), FakeLLM()
    rt.idle = 0.0
    m = manager(tmp_path, {"render": FakePipeline(n=2, needs="llm")}, runtime=rt, llm=llm, enrich_holdoff_s=300)
    try:
        job = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(job.id).status == "waiting")
        assert m.job(job.id).pause_reason == "zotero" and llm.loads == 0
        rt.idle = 1e9
        assert wait_for(lambda: m.job(job.id).status == "done")
        assert llm.loads == 1 and rt.unloads and rt.unloads[0][1] == "batch"
    finally:
        m.stop()


def test_after_a_voices_sample_an_llm_step_waits_a_minute_not_five(tmp_path):
    """Somebody hearing voices isn't reading: the long hold-off, renewed by each sample, would keep a render still."""
    rt, llm = FakeRuntime(), FakeLLM()
    rt.idle, rt.reading = 5, 1e9                    # a sample a moment ago; nobody has read
    m = manager(tmp_path, {"render": FakePipeline(n=1, needs="llm")}, runtime=rt, llm=llm, batch_holdoff_s=60,
                enrich_holdoff_s=300)
    try:
        job = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(job.id).status == "waiting")
        assert m.job(job.id).pause_reason == "zotero" and "sample" in m.job(job.id).message and llm.loads == 0
        rt.idle = 61
        assert wait_for(lambda: m.job(job.id).status == "done")
        texts = " ".join(e["text"] for e in m.job(job.id).events)
        assert "sample" in texts and "Zotero" not in texts and m.job(job.id).message is None
    finally:
        m.stop()


def test_reading_after_a_sample_still_gets_the_long_holdoff(tmp_path):
    rt, llm = FakeRuntime(), FakeLLM()
    rt.idle = rt.reading = 61
    m = manager(tmp_path, {"render": FakePipeline(n=1, needs="llm")}, runtime=rt, llm=llm, batch_holdoff_s=60,
                enrich_holdoff_s=300)
    try:
        job = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(job.id).status == "waiting")
        assert m.job(job.id).message is None and llm.loads == 0
        rt.idle, rt.reading = 1e9, 1e9
        assert wait_for(lambda: m.job(job.id).status == "done")
    finally:
        m.stop()


def test_tts_step_unloads_llm_first(tmp_path):
    llm = FakeLLM()
    llm.loaded = True
    m = manager(tmp_path, {"render": FakePipeline(n=1, needs="tts")}, llm=llm)
    try:
        job = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(job.id).status == "done")
        assert llm.loaded is False
    finally:
        m.stop()


def test_llm_failure_pauses_job(tmp_path):
    llm = FakeLLM(fail=LLMError("unreachable", "LM Studio is not reachable"))
    m = manager(tmp_path, {"render": FakePipeline(n=2, needs="llm")}, llm=llm)
    try:
        job = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(job.id).status == "paused")
        j = m.job(job.id)
        assert j.pause_reason == "llm_unavailable" and "not reachable" in j.message
    finally:
        m.stop()


def test_memory_yield_interrupts_llm_step(tmp_path):
    rt, llm = FakeRuntime(), FakeLLM()
    gate = threading.Event()
    calls = []

    class LLMPipeline(FakePipeline):
        def steps(self, ctx):
            def run(c):
                calls.append(1)
                if len(calls) == 1:
                    gate.wait(5)
                    if c.should_stop():
                        raise LLMError("unreachable", "unloaded")
            yield Step("enrich", "enrich:0", run, "llm")

    m = manager(tmp_path, {"render": LLMPipeline()}, runtime=rt, llm=llm)
    try:
        job = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: llm.loaded and calls)
        assert rt.hooks[0](40.0) is True          # Zotero needs memory: the LLM goes away
        assert llm.loaded is False
        gate.set()
        assert wait_for(lambda: m.job(job.id).status == "done")
        assert len(calls) == 2 and llm.loads == 2
    finally:
        m.stop()


def test_pause_resume_cancel(tmp_path):
    block = threading.Event()
    log = []
    m = manager(tmp_path, {"render": FakePipeline(n=4, log=log, block=block)})
    try:
        job = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(job.id).status == "running")
        m.pause(job.id)
        block.set()
        assert wait_for(lambda: m.job(job.id).status == "paused")
        assert m.job(job.id).pause_reason == "user" and len(log) == 1
        m.resume(job.id)
        assert wait_for(lambda: m.job(job.id).status == "done") and len(log) == 4
        other = m.submit("render", "b_1", {"settings": {}})
        m.cancel(other.id)
        assert wait_for(lambda: m.job(other.id).status == "cancelled")
    finally:
        m.stop()


def test_step_interrupted_is_redone(tmp_path):
    from lectern.studio.jobs import StepInterrupted

    calls = []

    class Flaky(FakePipeline):
        def steps(self, ctx):
            def run(c):
                calls.append(1)
                if len(calls) == 1:
                    raise StepInterrupted("partial")
            yield Step("enrich", "enrich:0", run, "none")

    m = manager(tmp_path, {"render": Flaky()})
    try:
        job = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(job.id).status == "done")
        assert len(calls) == 2
    finally:
        m.stop()


def test_llm_interrupt_flag_cleared_before_tts(tmp_path):
    rt, llm = FakeRuntime(), FakeLLM()
    seen = []

    class TwoPhase(FakePipeline):
        def steps(self, ctx):
            def enrich(c):
                rt.hooks[0](0.0)            # Zotero takes the memory right after enrichment finished
            def narrate(c):
                seen.append(c.should_stop())
            yield Step("enrich", "enrich:0", enrich, "llm")
            yield Step("narrate", "narrate:0", narrate, "tts")

    m = manager(tmp_path, {"render": TwoPhase()}, runtime=rt, llm=llm)
    try:
        job = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(job.id).status == "done")
        assert seen == [False]
    finally:
        m.stop()


def test_zotero_during_llm_load_still_gets_the_memory(tmp_path):
    """2026-12-04 priority test C: a Zotero request arrived while `lms load` was still running; the
    hook saw no LLM of ours, Drama 3 loaded next to the LLM, first audio took 55 s."""
    rt = FakeRuntime()
    loading = threading.Event()

    class SlowLLM(FakeLLM):
        def load(self):
            loading.set()
            time.sleep(0 if self.loads else 0.4)       # only the load Zotero interrupts has to be slow
            return super().load()

    llm = SlowLLM()
    runs = []

    class OneLLMStep(FakePipeline):
        def steps(self, ctx):
            yield Step("enrich", "enrich:0", lambda c: runs.append(c.should_stop()), "llm")

    m = manager(tmp_path, {"render": OneLLMStep()}, runtime=rt, llm=llm, enrich_holdoff_s=300)
    try:
        job = m.submit("render", "b_1", {"settings": {}})
        assert loading.wait(2)
        rt.idle = 0.0                              # the Zotero request that needs the memory just arrived
        assert rt.hooks[0](10.0) is True          # waits for the load, then frees it
        assert llm.loaded is False and llm.unloads == 1
        assert wait_for(lambda: m.job(job.id).status == "waiting")   # no reload while Zotero is active
        assert llm.loads == 1
        rt.idle = 1e9                              # Zotero quiet again
        assert wait_for(lambda: m.job(job.id).status == "done")
        assert runs == [False] and llm.loads == 2   # the step ran only after a fresh load
    finally:
        m.stop()


# ---- final review fixes -------------------------------------------------------------------

def test_narration_runs_without_lm_studio(tmp_path):
    """C1: a TTS-only job must not need LM Studio to be running."""
    class DownLLM(FakeLLM):
        def is_loaded(self):
            raise LLMError("unreachable", "LM Studio is not reachable")

        def unload(self):
            raise LLMError("unreachable", "LM Studio is not reachable")

    m = manager(tmp_path, {"render": FakePipeline(n=3, needs="tts")}, llm=DownLLM())
    try:
        job = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(job.id).status in ("done", "paused", "failed"))
        assert m.job(job.id).status == "done", m.job(job.id).message
    finally:
        m.stop()


def test_memory_refusal_pauses_for_memory_and_resumes(tmp_path):
    """C2: Drama 3 not fitting is a pause (reason memory), not a terminal failure."""
    from lectern.runtime import MemoryBudgetExceeded

    log, fail = [], {"on": True}

    class Picky(FakePipeline):
        def steps(self, ctx):
            for i in range(3):
                def run(c, i=i):
                    if i == 1 and fail["on"]:
                        raise MemoryBudgetExceeded("drama3-bf16 needs ~77 GB")
                    log.append(i)
                yield Step("narrate", f"n:{i}", run, "none")

    m = manager(tmp_path, {"render": Picky()})
    try:
        job = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(job.id).status == "paused")
        assert m.job(job.id).pause_reason == "memory" and "77 GB" in m.job(job.id).message
        fail["on"] = False
        m.resume(job.id)
        assert wait_for(lambda: m.job(job.id).status == "done") and log == [0, 1, 2]
    finally:
        m.stop()


def test_failed_job_can_be_resumed(tmp_path):
    """C2: an unexpected error fails the job, but Resume continues from the next undone step."""
    log, fail = [], {"on": True}

    class Flaky(FakePipeline):
        def steps(self, ctx):
            for i in range(3):
                def run(c, i=i):
                    if i == 2 and fail["on"]:
                        raise OSError("No space left on device")
                    log.append(i)
                yield Step("package", f"p:{i}", run, "none")

    m = manager(tmp_path, {"render": Flaky()})
    try:
        job = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(job.id).status == "failed")
        fail["on"] = False
        m.resume(job.id)
        assert wait_for(lambda: m.job(job.id).status == "done") and log == [0, 1, 2]
    finally:
        m.stop()


def test_runtime_shutdown_keeps_render_resumable(tmp_path):
    """C2: JobCancelled from a stopping runtime must leave the render resumable, not failed."""
    from lectern.runtime import JobCancelled

    class Stopping(FakePipeline):
        def steps(self, ctx):
            def run(c):
                ctx.manager._stop.set()
                raise JobCancelled("server shutting down")
            yield Step("narrate", "n:0", run, "none")

    m = manager(tmp_path, {"render": Stopping()})
    job = m.submit("render", "b_1", {"settings": {}})
    assert wait_for(lambda: m.job(job.id).status != "running" and m.job(job.id).status != "queued" or m._stop.is_set())
    m.stop()
    assert m.job(job.id).status in ("queued",)  # resumes on next start


def test_unloads_orphaned_llm_on_start(tmp_path):
    """Minor (regraded): an atts-enricher left loaded by a crash must not sit next to Drama 3."""
    llm = FakeLLM()
    llm.loaded = True
    m = manager(tmp_path, {"render": FakePipeline()}, llm=llm)
    try:
        assert llm.loaded is False
    finally:
        m.stop()


def test_llm_load_rechecks_zotero_after_the_unload(tmp_path):
    """Zotero activity that starts while Drama 3 is being evicted postpones the LLM load."""
    rt, llm = FakeRuntime(), FakeLLM()

    class Busy(FakeRuntime):
        pass

    def unload(key=None, reason="", *, lane="interactive", priority=0):
        rt.idle = 0.0          # a Zotero request arrives during the eviction
        return rt.submit("unload", lambda: [], lane=lane)

    rt.unload = unload
    m = manager(tmp_path, {"render": FakePipeline(n=1, needs="llm")}, runtime=rt, llm=llm, enrich_holdoff_s=300)
    try:
        job = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(job.id).status == "waiting")
        assert llm.loads == 0
        rt.unload = lambda key=None, reason="", *, lane="interactive", priority=0: rt.submit("u", lambda: [], lane=lane)
        rt.idle = 1e9
        assert wait_for(lambda: m.job(job.id).status == "done") and llm.loads == 1
    finally:
        m.stop()


# ---- the render queue: order, hold, estimates ------------------------------------------------

def test_reordered_queue_runs_in_the_new_order(tmp_path):
    log, gate = [], threading.Event()
    m = manager(tmp_path, {"render": FakePipeline(n=2, log=log, block=gate)})
    try:
        a = m.submit("render", "b_a", {"settings": {}})
        assert wait_for(lambda: m.job(a.id).status == "running")
        b = m.submit("render", "b_b", {"settings": {}})
        c = m.submit("render", "b_c", {"settings": {}})
        assert [j.id for j in m.queue_order()] == [a.id, b.id, c.id]
        m.reorder([c.id, b.id])
        assert [j.id for j in m.queue_order()] == [a.id, c.id, b.id]      # the running one stays first
        gate.set()
        assert wait_for(lambda: m.job(b.id).status == "done")
        order = [m.job(x).started_at for x in (a.id, c.id, b.id)]
        assert order == sorted(order)
    finally:
        gate.set()
        m.stop()


def test_reorder_rejects_unknown_or_finished_jobs(tmp_path):
    m = manager(tmp_path, {"render": FakePipeline(n=1)})
    try:
        a = m.submit("render", "b_a", {"settings": {}})
        assert wait_for(lambda: m.job(a.id).status == "done")
        with pytest.raises(ValueError):
            m.reorder([a.id])
        with pytest.raises(ValueError):
            m.reorder(["j_nope"])
    finally:
        m.stop()


def test_held_queue_stops_after_the_current_step_and_lets_takes_run(tmp_path):
    log = []
    render = FakePipeline(n=40, delay=0.02, log=log, name="r")      # slow enough to be held in the middle
    m = manager(tmp_path, {"render": render, "take": FakePipeline(n=2, log=log, name="t")})
    try:
        r = m.submit("render", "b_a", {"settings": {}})
        assert wait_for(lambda: len(log) >= 2)
        m.hold()
        assert wait_for(lambda: m.job(r.id).status == "queued" and m.job(r.id).pause_reason == "held")
        stopped_at = len(log)
        r2 = m.submit("render", "b_b", {"settings": {}})
        t = m.submit("take", "b_a", {"settings": {}})
        assert wait_for(lambda: m.job(t.id).status == "done")          # takes still run
        time.sleep(0.15)
        assert m.job(r2.id).status == "queued" and len([x for x in log if x.startswith("r")]) == stopped_at
        render.delay = 0
        m.release()
        assert wait_for(lambda: m.job(r.id).status == "done", timeout=10)
        assert m.job(r.id).pause_reason is None
    finally:
        m.stop()


def test_hold_survives_a_restart(tmp_path):
    m = manager(tmp_path, {"render": FakePipeline(n=1)})
    m.hold()
    m.stop()
    m2 = manager(tmp_path, {"render": FakePipeline(n=1)})
    try:
        assert m2.held
        job = m2.submit("render", "b_a", {"settings": {}})
        time.sleep(0.15)
        assert m2.job(job.id).status == "queued"
        m2.release()
        assert wait_for(lambda: m2.job(job.id).status == "done")
    finally:
        m2.stop()


def test_summary_reports_queue_position_eta_time_and_speed(tmp_path):
    m = manager(tmp_path, {"render": FakePipeline(n=1)})
    try:
        job = m.submit("render", "b_a", {"settings": {}})
        assert wait_for(lambda: m.job(job.id).status == "done")
        s = m.summary(m.job(job.id))
        assert s["queue_pos"] > 0 and "eta_at" in s and set(s["stats"]) >= {"narrate_s", "narrate_words"}
    finally:
        m.stop()


# ---- the current job ----------------------------------------------------------------------------

def _standing(tmp_path, *jobs, held=False):
    """A manager that runs nothing, with these jobs: (id, kind, status, pause_reason), the oldest first."""
    store = Store(tmp_path / "studio")
    store.write_json("queue.json", {"held": held})
    for i, (jid, kind, status, reason) in enumerate(jobs, 1):
        job = JobRecord(id=jid, kind=kind, book_id="b_1", payload={}, status=status, pause_reason=reason, created_at=float(i),
                        started_at=1.0, user_paused=reason == "user")
        store.write_json(f"jobs/{jid}/state.json", job.to_state())
    return JobManager(store, FakeRuntime(), type("S", (), {"studio": {}})(), FakeLLM(), {}, keep_awake=False)


@pytest.mark.parametrize("reason", ["user", "memory"])
@pytest.mark.parametrize("kind", ["take", "align", "voices", "repackage"])
def test_a_job_outside_the_queue_that_waits_for_resume_is_not_the_current_one(tmp_path, kind, reason):
    """A chapter's timing paused by hand stood as the current job for six days after every render had finished."""
    assert _standing(tmp_path, ("j_1", kind, "paused", reason), ("j_2", "render", "done", None)).active() is None


@pytest.mark.parametrize("kind", ["render", "calibrate"])
def test_a_render_that_waits_for_resume_is_the_current_job_when_nothing_else_will_run(tmp_path, kind):
    m = _standing(tmp_path, ("j_1", "align", "paused", "user"), ("j_2", kind, "paused", "user"))
    assert m.active().id == "j_2"


def test_what_runs_next_by_itself_comes_before_what_waits_for_resume(tmp_path):
    jobs = [("j_1", "align", "paused", "user"), ("j_2", "render", "paused", "user"), ("j_3", "render", "paused", "take")]
    assert _standing(tmp_path / "a", *jobs).active().id == "j_3"
    assert _standing(tmp_path / "b", *jobs, ("j_4", "voices", "queued", None)).active().id == "j_4"


def test_a_paused_queues_renders_keep_their_order(tmp_path):
    m = _standing(tmp_path, ("j_1", "take", "paused", "user"), ("j_2", "render", "paused", "user"),
                  ("j_3", "render", "queued", "held"), held=True)
    assert m.active().id == "j_2"
    m.reorder(["j_3"])
    assert m.active().id == "j_3"


# ---- making voices ------------------------------------------------------------------------------

def test_voices_go_after_takes_and_timings_and_before_renders(tmp_path):
    log, gate = [], threading.Event()
    kinds = ("calibrate", "render", "voices", "align")
    m = manager(tmp_path, {"take": FakePipeline(n=1, log=log, name="take", block=gate),
                           **{k: FakePipeline(n=1, log=log, name=k) for k in kinds}})
    try:
        m.submit("take", "b_a", {})
        assert wait_for(lambda: m.active() is not None and m.active().status == "running")
        waiting = [m.submit(k, None, {}) for k in kinds]                 # asked for in the opposite order
        gate.set()
        assert wait_for(lambda: all(m.job(j.id).status == "done" for j in waiting))
        assert log == ["take0", "align0", "voices0", "render0", "calibrate0"]
    finally:
        gate.set()
        m.stop()


def test_a_render_steps_aside_for_voices_and_says_so(tmp_path):
    log, gate = [], threading.Event()
    m = manager(tmp_path, {"render": FakePipeline(n=10, delay=0.02, log=log, name="r"),
                           "voices": FakePipeline(n=2, log=log, name="v", block=gate)})
    try:
        render = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: len(log) >= 2)
        voices = m.submit("voices", None, {})
        assert wait_for(lambda: m.job(voices.id).status == "running")
        assert (m.job(render.id).status, m.job(render.id).pause_reason) == ("paused", "take")
        assert m.job(render.id).events[-1]["text"] == "Paused while new voices are made; goes on by itself"
        assert m.active().id == voices.id
        gate.set()
        assert wait_for(lambda: m.job(render.id).status == "done")
        assert log.index("v1") - log.index("v0") == 1 and log[-1] == "r9"
        assert sorted(x for x in log if x[0] == "r") == [f"r{i}" for i in range(10)]   # nothing read twice
    finally:
        gate.set()
        m.stop()


def test_resume_leaves_a_render_that_stepped_aside_as_it_is_and_it_says_that_it_goes_on(tmp_path):
    """Else it says "queued" and no longer what it waits for, and nothing else has changed."""
    block = threading.Event()
    m = manager(tmp_path, {"render": FakePipeline(n=10, delay=0.01), "voices": FakePipeline(n=1, block=block, name="v")})

    def says(job):
        return job.status, job.pause_reason, job.message
    try:
        render = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(render.id).status == "running")
        voices = m.submit("voices", None, {})
        assert wait_for(lambda: m.job(voices.id).status == "running")
        aside = ("paused", "take", "Paused while new voices are made; goes on by itself")
        assert says(m.job(render.id)) == aside and says(m.resume(render.id)) == aside
        block.set()
        assert wait_for(lambda: m.job(render.id).status == "done")
    finally:
        block.set()
        m.stop()


@pytest.mark.parametrize("action", ["pause", "resume", "cancel"])
@pytest.mark.parametrize("status", ["done", "cancelled"])
def test_a_button_pressed_on_a_finished_job_changes_and_sends_nothing(tmp_path, action, status):
    m = _standing(tmp_path, ("j_1", "render", status, None))
    live, before = m.subscribe(), m.store.read_json("jobs/j_1/state.json")
    assert getattr(m, action)("j_1").status == status
    assert live.empty() and m.store.read_json("jobs/j_1/state.json") == before


@pytest.mark.parametrize("action, status", [("pause", "paused"), ("cancel", "cancelled")])
def test_a_render_that_stepped_aside_forgets_why_once_you_stop_it(tmp_path, action, status):
    block = threading.Event()
    m = manager(tmp_path, {"render": FakePipeline(n=50, delay=0.01), "voices": FakePipeline(n=1, block=block, name="v")})
    try:
        render = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(render.id).status == "running")
        m.submit("voices", None, {})
        assert wait_for(lambda: m.job(render.id).message == "Paused while new voices are made; goes on by itself")
        getattr(m, action)(render.id)   # the worker may still be letting go of it, and settles it then
        assert wait_for(lambda: (m.job(render.id).status, m.job(render.id).message) == (status, None))
    finally:
        block.set()
        m.stop()


def test_a_held_queue_doesnt_hold_voices(tmp_path):
    m = manager(tmp_path, {"render": FakePipeline(n=1), "voices": FakePipeline(n=2)})
    try:
        m.hold()
        render, voices = m.submit("render", "b_1", {"settings": {}}), m.submit("voices", None, {})
        assert wait_for(lambda: m.job(voices.id).status == "done")
        assert m.job(render.id).status == "queued" and [j.id for j in m.queue_order()] == [render.id]
        other = m.submit("voices", None, {})
        with pytest.raises(ValueError):
            m.reorder([other.id])                                        # not in the render queue
    finally:
        m.stop()


def test_pausing_the_queue_while_voices_are_made_stops_the_render_that_waits_for_them(tmp_path):
    """Else it would say that voices are being made long after they were."""
    gate = threading.Event()
    m = manager(tmp_path, {"render": FakePipeline(n=20, delay=0.01), "voices": FakePipeline(n=1, block=gate, name="v")})
    try:
        render = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(render.id).status == "running")
        voices = m.submit("voices", None, {})
        assert wait_for(lambda: m.job(voices.id).status == "running")
        assert m.job(render.id).message == "Paused while new voices are made; goes on by itself"
        live = m.subscribe()
        m.hold()
        assert m.job(voices.id).status == "running"
        assert "held" in [e["pause_reason"] for e in list(live.queue) if e["id"] == render.id]
        gate.set()
        assert wait_for(lambda: m.job(voices.id).status == "done")
        job = m.job(render.id)
        assert (job.status, job.pause_reason, job.message) == ("queued", "held", None)
        m.release()
        assert wait_for(lambda: m.job(render.id).status == "done")
    finally:
        gate.set()
        m.stop()


def test_a_render_midway_is_stopped_each_time_the_queue_is_paused(tmp_path):
    """Pause Queue, Resume Queue and Pause Queue again while voices are made. Without the reason the app takes it for one
    that hasn't begun: "Next up", and others can be moved before it."""
    gate = threading.Event()
    m = manager(tmp_path, {"render": FakePipeline(n=20, delay=0.01), "voices": FakePipeline(n=1, block=gate, name="v")})

    def says(job):
        return job.status, job.pause_reason, job.message
    try:
        render, waiting = (m.submit("render", b, {"settings": {}}) for b in ("b_1", "b_2"))
        assert wait_for(lambda: m.job(render.id).status == "running")
        voices = m.submit("voices", None, {})
        assert wait_for(lambda: m.job(voices.id).status == "running")
        for _ in range(2):
            live = m.subscribe()
            m.hold()
            assert says(m.job(render.id)) == ("queued", "held", None)
            assert [e["pause_reason"] for e in list(live.queue) if e["id"] == render.id] == ["held"]
            assert says(m.job(waiting.id)) == ("queued", None, None)            # it hasn't begun: nothing was stopped
            m.release()
            assert says(m.job(render.id)) == ("queued", None, None)
        m.hold()
        m.pause(render.id)
        assert says(m.resume(render.id)) == ("queued", "held", None)            # yours to go on, the queue still paused
        gate.set()
        assert wait_for(lambda: m.job(voices.id).status == "done")
        assert m.store.read_json(f"jobs/{render.id}/state.json")["pause_reason"] == "held"
        m.release()
        assert wait_for(lambda: all(m.job(j.id).status == "done" for j in (render, waiting)))
    finally:
        gate.set()
        m.stop()


@pytest.mark.parametrize("status, started, reason", [("running", 1.0, "held"), ("queued", 1.0, "held"), ("queued", None, None)])
def test_a_paused_queue_still_says_so_after_a_restart(tmp_path, status, started, reason):
    store = Store(tmp_path / "studio")
    job = JobRecord(id="j_1", kind="render", book_id="b_1", payload={}, status=status, started_at=started)
    store.write_json("jobs/j_1/state.json", job.to_state())
    store.write_json("queue.json", {"held": True})
    settings = type("S", (), {"studio": {}})()
    job = JobManager(store, FakeRuntime(), settings, FakeLLM(), {}, keep_awake=False).job("j_1")
    assert (job.status, job.pause_reason) == ("queued", reason)


@pytest.mark.parametrize("moment", ["before", "after"])
@pytest.mark.parametrize("action, state", [("pause", ("paused", "user", None)), ("cancel", ("cancelled", None, None)),
                                           ("hold", ("queued", "held", None))])
def test_a_button_pressed_as_a_render_steps_aside_counts(tmp_path, monkeypatch, action, state, moment):
    """The worker has decided on it but is still at the render: just before it says so, and just after."""
    gate, pressed = threading.Event(), []
    m = manager(tmp_path, {"render": FakePipeline(n=30, delay=0.01), "voices": FakePipeline(n=1, block=gate, name="v")})
    m.stop()

    def press(job):
        if not pressed:
            pressed.append(job.id)
            m.hold() if action == "hold" else getattr(m, action)(job.id)

    suspend, event = m._suspend, m._event

    def suspending(job, reason):
        if moment == "before" and reason == "take":
            press(job)
        suspend(job, reason)

    def telling(job, text):
        event(job, text)
        if moment == "after" and text == "Paused while new voices are made; goes on by itself":
            press(job)

    monkeypatch.setattr(m, "_suspend", suspending)
    monkeypatch.setattr(m, "_event", telling)
    m.start()

    def says(job):
        return job.status, job.pause_reason, job.message
    try:
        render = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: len(m.job(render.id).done) >= 2)
        live = m.subscribe()
        voices = m.submit("voices", None, {})
        assert wait_for(lambda: m.job(voices.id).status == "running")
        assert pressed == [render.id] and says(m.job(render.id)) == state
        last = [e for e in list(live.queue) if e["id"] == render.id][-1]
        assert (last["status"], last["pause_reason"], last["message"]) == state
        assert m.store.read_json(f"jobs/{render.id}/state.json")["status"] == state[0]
        gate.set()
        assert wait_for(lambda: m.job(voices.id).status == "done")
        m.release()
        other = m.submit("render", "b_2", {"settings": {}})
        assert wait_for(lambda: m.job(other.id).status == "done")
        if action == "hold":
            assert m.job(render.id).status == "done"                     # before the other one
        else:
            assert says(m.job(render.id)) == state
        if action == "pause":
            m.resume(render.id)
            assert wait_for(lambda: m.job(render.id).status == "done")
    finally:
        gate.set()
        m.stop()


@pytest.mark.parametrize("flag, state", [("user_paused", ("paused", "user", None)), ("cancel_requested", ("cancelled", None, None))])
@pytest.mark.parametrize("status, reason", [("running", None), ("paused", "take")])
def test_what_was_asked_for_before_a_crash_still_counts(tmp_path, status, reason, flag, state):
    """Else the render waits in the queue for good: it never runs, and nothing says why."""
    store = Store(tmp_path / "studio")
    job = JobRecord(id="j_1", kind="render", book_id="b_1", payload={}, status=status, pause_reason=reason,
                    message="Paused while new voices are made; goes on by itself" if reason else None, **{flag: True})
    store.write_json("jobs/j_1/state.json", job.to_state())
    settings = type("S", (), {"studio": {}})()
    job = JobManager(store, FakeRuntime(), settings, FakeLLM(), {}, keep_awake=False).job("j_1")
    assert (job.status, job.pause_reason, job.message) == state
    assert store.read_json("jobs/j_1/state.json")["status"] == state[0]


def test_a_render_that_stepped_aside_says_what_goes_first_now(tmp_path):
    """First a sample in Tune, then the voices asked for meanwhile, then a render put before it."""
    take, voices, other = threading.Event(), threading.Event(), threading.Event()
    m = manager(tmp_path, {"render": FakePipeline(n=20, delay=0.01), "take": FakePipeline(n=1, block=take, name="t"),
                           "voices": FakePipeline(n=1, block=voices, name="v")})
    render = m.submit("render", "b_1", {"settings": {}})

    def says():
        job = m.job(render.id)
        return job.status, job.pause_reason, job.message
    try:
        assert wait_for(lambda: m.job(render.id).status == "running")
        m.submit("take", "b_1", {})
        assert wait_for(lambda: says() == ("paused", "take", None))          # the app's own words are for a sample
        m.submit("voices", None, {})
        live = m.subscribe()
        take.set()
        assert wait_for(lambda: says() == ("paused", "take", "Paused while new voices are made; goes on by itself"))
        assert wait_for(lambda: any(e["id"] == render.id and e["message"] for e in list(live.queue)))
        m.pipelines["render"] = FakePipeline(n=1, block=other)
        first = m.submit("render", "b_2", {"settings": {}})
        m.reorder([first.id])
        voices.set()
        assert wait_for(lambda: m.job(first.id).status == "running")
        assert says() == ("queued", None, None)
        other.set()
        assert wait_for(lambda: m.job(render.id).status == "done")
    finally:
        for event in (take, voices, other):
            event.set()
        m.stop()


def test_after_a_crash_a_job_no_longer_says_what_it_waited_for(tmp_path):
    store = Store(tmp_path / "studio")
    waited = JobRecord(id="j_1", kind="render", book_id="b_1", payload={}, status="waiting", pause_reason="zotero",
                       message="Paused for a voice's sample; goes on after a quiet minute")
    store.write_json("jobs/j_1/state.json", waited.to_state())
    settings = type("S", (), {"studio": {}})()
    job = JobManager(store, FakeRuntime(), settings, FakeLLM(), {}, keep_awake=False).job("j_1")
    assert (job.status, job.pause_reason, job.message) == ("queued", None, None)


def test_a_job_can_say_what_it_counts_before_it_starts(tmp_path):
    m = manager(tmp_path, {"render": FakePipeline(n=1), "voices": FakePipeline(n=3)})
    m.stop()                                                             # nothing runs
    s = m.summary(m.submit("voices", None, {}, phases={"voices": 3}))
    assert (s["phase"], s["phases"], s["progress"]) == ("voices", {"voices": {"done": 0, "total": 3}}, 0.0)
    # A render can't. It is at its first phase from the start: the app tells by `status` and `started_at` that nothing has begun.
    s = m.summary(m.submit("render", "b_1", {"settings": {}}))
    assert (s["status"], s["started_at"], s["phase"], s["phases"], s["current"]) == ("queued", None, "extract", {}, "")


# ---- the take a render was started from --------------------------------------------------------

def test_a_take_that_cannot_be_read_has_no_name(tmp_path):
    """However broken its file is, the job is still saved, listed and sent to the app."""
    m = manager(tmp_path, {"render": FakePipeline(n=1)})
    m.hold()
    take = m.store.path("takes/t_ab_001/take.json")
    try:
        m.store.write_json("takes/t_ab_001/take.json", {"id": "t_ab_001", "number": 1, "name": "Warm"})
        job = m.submit("render", "b_a", {"settings": {}, "from_take": "t_ab_001"})
        live = m.subscribe()
        assert m.summary(job)["from_take"] == {"id": "t_ab_001", "name": "Warm"}
        for broken in (b"", b'{"name": "Wa', b"\xff\xfe\x00", b"[1]", b"null", b"{}", b'{"name": 7, "number": "x"}',
                       b'{"name": "  ", "number": null}', b"[" * 200_000):
            take.write_bytes(broken)
            m._save(job)
            assert live.get(timeout=5)["from_take"] == {"id": "t_ab_001", "name": None}, broken[:20]
        take.unlink()
        take.mkdir()
        assert m.summary(job)["from_take"] == {"id": "t_ab_001", "name": None}
        m.store.write_json("takes/t_cd_002/take.json", {"id": "t_cd_002", "number": 2, "name": "  "})
        assert m.store.take_name("t_cd_002") == "Take 2"
    finally:
        m.stop()


@pytest.mark.parametrize("take_id", ["../takes/t_ab_001", "t_ab_001/../t_ab_001", "/etc", "..", "t_ab\x00", "t_" + "a" * 5000])
def test_an_odd_take_id_reads_no_file(tmp_path, monkeypatch, take_id):
    m = manager(tmp_path, {"render": FakePipeline(n=1)})
    m.hold()
    try:
        m.store.write_json("takes/t_ab_001/take.json", {"id": "t_ab_001", "number": 1, "name": "Warm"})
        job = m.submit("render", "b_a", {"settings": {}, "from_take": take_id})
        read = []
        monkeypatch.setattr(m.store, "read_json", lambda rel, default=None: read.append(rel))
        assert m.summary(job)["from_take"] == {"id": take_id, "name": None} and read == []
    finally:
        m.stop()


def test_takes_are_read_with_no_lock_held(tmp_path, monkeypatch):
    """A route waits for these locks: reading a file must not hold one, whatever saved the job."""
    m = manager(tmp_path, {"render": FakePipeline(n=1)})
    m.hold()
    held, read = [], m.store.read_json

    def try_lock(name):
        lock = getattr(m, name)
        if lock.acquire(timeout=0.5):
            lock.release()
        else:
            held.append(name)

    def reading(rel, default=None):
        if str(rel).startswith("takes/"):
            for name in ("_cv", "_save_lock", "_publish_lock"):
                other = threading.Thread(target=try_lock, args=(name,))   # the thread that holds it could take it again
                other.start()
                other.join()
        return read(rel, default)

    try:
        m.store.write_json("takes/t_ab_001/take.json", {"id": "t_ab_001", "number": 1, "name": "Warm"})
        monkeypatch.setattr(m.store, "read_json", reading)
        live = m.subscribe()

        def said(action, *args):
            action(*args)
            assert live.get(timeout=5)["from_take"]["name"] == "Warm" and held == [], action.__name__

        payload = {"settings": {}, "from_take": "t_ab_001"}
        said(m.submit, "render", "b_a", payload)
        job = m.jobs()[0]
        said(m.pause, job.id)
        said(m.resume, job.id)
        said(m.reorder, [job.id])
        job.pause_reason = "held"
        job.user_paused = True          # stays where it is once the queue goes on
        said(m.release)
        said(m._event, job, "Something happened")
        said(m.publish_take, "t_ab_001")
        said(m.cancel, job.id)
    finally:
        m.stop()


def test_the_last_live_event_is_the_newest(tmp_path, monkeypatch):
    """Two threads save one job at once: an event built before the other's change is not sent after it."""
    m = manager(tmp_path, {"render": FakePipeline(n=1)})
    m.hold()
    built, go, to_summary = threading.Event(), threading.Event(), JobRecord.to_summary

    def slow(job, from_take):
        summary = to_summary(job, from_take)
        if threading.current_thread().name == "early":
            built.set()
            go.wait(5)
        return summary

    try:
        job = m.submit("render", "b_a", {"settings": {}})
        live = m.subscribe()
        monkeypatch.setattr(JobRecord, "to_summary", slow)
        threads = [threading.Thread(target=m._save, args=(job,), name="early"), threading.Thread(target=m.pause, args=(job.id,))]
        threads[0].start()
        assert built.wait(5)
        threads[1].start()
        assert wait_for(lambda: job.status == "paused")
        time.sleep(0.1)          # long enough to send its event, if nothing holds it
        go.set()
        for t in threads:
            t.join(5)
        assert [live.get(timeout=5)["status"] for _ in range(2)] == ["queued", "paused"]
    finally:
        go.set()
        m.stop()
