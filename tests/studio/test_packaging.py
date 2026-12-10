"""PackagePool: bounded daemon workers, per-job task tracking, coalesced per-key rebuilds."""

import threading
import time

from lectern.studio.packaging import PackagePool

T = 5


def _until(cond, timeout=2.0):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if cond():
            return True
        time.sleep(0.005)
    return cond()


def test_no_more_tasks_run_at_once_than_there_are_workers():
    pool = PackagePool(2)
    lock = threading.Lock()
    state = {"running": 0, "max": 0}

    def task(i):
        def run():
            with lock:
                state["running"] += 1
                state["max"] = max(state["max"], state["running"])
            time.sleep(0.05)
            with lock:
                state["running"] -= 1
            return i
        return run

    futures = [pool.submit("j", f"k{i}", task(i)) for i in range(6)]
    assert sorted(f.result(timeout=T) for f in futures) == list(range(6))
    assert state["max"] == 2


def test_a_task_still_pending_is_not_submitted_twice():
    pool = PackagePool(2)
    gate = threading.Event()
    first = pool.submit("j", "a", lambda: gate.wait(T) and "first")
    second = pool.submit("j", "a", lambda: "other")
    gate.set()
    assert first.result(timeout=T) == "first"
    assert _until(lambda: first.done())
    third = pool.submit("j", "a", lambda: "other")
    assert second is first and third is not first and third.result(timeout=2) == "other"


def test_wait_covers_only_that_jobs_tasks():
    pool = PackagePool(2)
    gate = threading.Event()
    pool.submit("A", "a", lambda: gate.wait(T))
    pool.submit("B", "b", lambda: 1)
    assert pool.wait("B", timeout=2) is True and pool.wait("A", timeout=0.1) is False
    gate.set()
    assert pool.wait("A", timeout=2) is True


def test_a_failing_task_keeps_its_exception_and_the_pool_goes_on():
    pool = PackagePool(1)

    def boom():
        raise RuntimeError("bad")

    bad = pool.submit("j", "bad", boom)
    good = pool.submit("j", "good", lambda: 1)
    assert isinstance(bad.exception(timeout=2), RuntimeError) and good.result(timeout=2) == 1


def test_rebuilds_of_one_key_never_overlap_and_coalesce():
    pool = PackagePool(4)
    lock = threading.Lock()
    state = {"running": 0, "max": 0}
    calls = []
    started = threading.Event()
    gate = threading.Event()

    def fn():
        with lock:
            state["running"] += 1
            state["max"] = max(state["max"], state["running"])
            calls.append(1)
            first = len(calls) == 1
        if first:
            started.set()
            gate.wait(T)
        with lock:
            state["running"] -= 1

    pool.rebuild("m", fn)
    assert started.wait(2)
    for _ in range(3):
        pool.rebuild("m", fn)
    gate.set()
    assert _until(lambda: len(calls) == 2)
    time.sleep(0.1)
    assert len(calls) == 2 and state["max"] == 1


def test_a_queued_rebuild_runs_the_newest_fn():
    pool = PackagePool(1)
    gate = threading.Event()
    blocker = pool.submit("j", "block", lambda: gate.wait(T))  # occupy the only worker
    ran = []
    pool.rebuild("m", lambda: ran.append("old"))
    pool.rebuild("m", lambda: ran.append("new"))
    gate.set()
    assert blocker.result(timeout=T)
    assert _until(lambda: ran == ["new"])


def test_rebuild_now_waits_for_the_background_run_and_its_follow_up():
    pool = PackagePool(4)
    order = []
    started = threading.Event()
    gate = threading.Event()

    def bg():
        order.append("bg")
        if len(order) == 1:
            started.set()
            gate.wait(T)

    pool.rebuild("m", bg)
    assert started.wait(2)
    pool.rebuild("m", bg)  # one follow-up request
    threading.Timer(0.1, gate.set).start()
    final_thread = []
    result = []

    def final():
        order.append("final")
        final_thread.append(threading.get_ident())
        return "final"

    helper = threading.Thread(target=lambda: result.append(pool.rebuild_now("m", final)), daemon=True)
    helper.start()
    helper.join(T)
    assert not helper.is_alive()
    assert result == ["final"] and order == ["bg", "bg", "final"]
    assert final_thread == [helper.ident]  # ran in the caller's thread, not a pool worker


def test_a_rebuild_asked_for_during_rebuild_now_runs_once_after_it():
    pool = PackagePool(4)
    lock = threading.Lock()
    state = {"running": 0, "max": 0}
    order = []
    inside = threading.Event()
    gate = threading.Event()

    def track(name, hold=None):
        def run():
            with lock:
                state["running"] += 1
                state["max"] = max(state["max"], state["running"])
            order.append(name)
            if hold:
                inside.set()
                hold.wait(T)
            with lock:
                state["running"] -= 1
        return run

    helper = threading.Thread(target=lambda: pool.rebuild_now("m", track("final", gate)), daemon=True)
    helper.start()
    assert inside.wait(2)
    pool.rebuild("m", track("bg"))
    pool.rebuild("m", track("bg"))
    time.sleep(0.15)
    assert order == ["final"]
    gate.set()
    helper.join(T)
    assert _until(lambda: order == ["final", "bg"])
    time.sleep(0.1)
    assert order == ["final", "bg"] and state["max"] == 1


def test_a_failing_rebuild_does_not_stop_the_next_one():
    pool = PackagePool(2)
    failed = threading.Event()
    later_ran = threading.Event()

    def boom():
        failed.set()
        raise RuntimeError("bad")

    pool.rebuild("m", boom)
    assert failed.wait(2)
    got = []
    helper = threading.Thread(target=lambda: got.append(pool.rebuild_now("m", lambda: True)), daemon=True)
    helper.start()
    helper.join(T)
    assert not helper.is_alive() and got == [True]  # a failed run must not leave the key busy
    pool.rebuild("m", later_ran.set)
    assert later_ran.wait(2)


def test_workers_are_named_daemon_threads():
    pool = PackagePool(3, name="studio-package-test")
    pool.submit("j", "k", lambda: 1).result(timeout=T)
    ours = [t for t in threading.enumerate() if t.name.startswith("studio-package-test")]
    assert len(ours) == 3 and all(t.daemon for t in ours)


def test_the_pool_size_comes_from_the_settings(settings):
    from lectern.config import STUDIO_DEFAULTS
    from lectern.studio.pipelines import StudioServices

    assert STUDIO_DEFAULTS["package_workers"] == 6
    for value, workers in ((3, 3), (0, 1), (99, 16)):
        settings.studio["package_workers"] = value
        s = StudioServices(store=None, runtime=None, settings=settings, llm=None, checker=None)
        assert s.package_pool().workers == workers and s.package_pool() is s.package_pool()
