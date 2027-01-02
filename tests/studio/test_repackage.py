"""Repackaging a rendered book: its chapter files and .m4b rebuilt from the stored narrated units with
the current pauses (2026-12-09-chapter-pauses-design.md). Nothing is narrated again; the words, the
units and the output paths stay as they are."""

from __future__ import annotations

import hashlib
import json
import subprocess
import threading
import time
from pathlib import Path

import pytest
from conftest import FakeEngine

from lectern.studio.assemble import audio_encoding, build_m4b, probe_duration

from .conftest import make_epub
from .test_assemble import _never
from .test_pipelines import P1, P2, studio, wait_done  # noqa: F401 (fixture)
from .test_reader import STYLE, _decoded, _old_layout, _silence_at

ORNAMENT = '<img src="orn.gif" alt=""/>'


def _rendered_book(studio):
    """Two chapters packaged the old way (before 2026-12-09), the .m4b built from them."""
    services, manager, tmp_path = studio
    path = make_epub(tmp_path, [("Chapter 1<br/>Snow", [P1, P2, ORNAMENT, P1]), ("Chapter 2<br/>Rain", [P2, P1])])
    book = services.store.import_book(path)
    render = wait_done(manager, services.start_render(book.id, STYLE, None, None).id, 60)
    assert render.status == "done", render.message
    for sid in ("s01", "s02"):
        _old_layout(services, render, sid)
    files = [(Path(c["file"]), c["title"]) for c in render.chapters]
    build_m4b(files, Path(render.output["m4b"]), title="Test Book", author="A. Writer")
    return book, render


def _rendered_book3(studio):
    """Three chapters packaged the old way, the .m4b built from them."""
    services, manager, tmp_path = studio
    path = make_epub(tmp_path, [("Chapter 1<br/>Snow", [P1, P2]), ("Chapter 2<br/>Rain", [P2]),
                                ("Chapter 3<br/>Wind", [P1])], name="three.epub")
    book = services.store.import_book(path)
    render = wait_done(manager, services.start_render(book.id, STYLE, None, None).id, 60)
    assert render.status == "done", render.message
    for sid in ("s01", "s02", "s03"):
        _old_layout(services, render, sid)
    files = [(Path(c["file"]), c["title"]) for c in render.chapters]
    build_m4b(files, Path(render.output["m4b"]), title="Test Book", author="A. Writer")
    return book, render


def _digests(folder: Path) -> dict[str, str]:
    return {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(folder.glob("*.flac"))}


def _gaps(reading) -> list[float]:
    segs = reading["segments"]
    return [round(b["start_s"] - a["end_s"], 2) for a, b in zip(segs, segs[1:])]


def test_repackaging_lays_out_old_chapters_with_the_pauses_without_narrating(studio):
    services, manager, tmp_path = studio
    book, render = _rendered_book(studio)
    units = services.store.root / "jobs" / render.id / "units"
    flacs = {sid: _digests(units / sid) for sid in ("s01", "s02")}
    folder = Path(render.output["folder"])
    listing = sorted(p.name for p in folder.iterdir())
    old = services.reading(book.id, "s01")
    assert _gaps(old) == [1.8, 0.75, 0.75] and old["segments"][-1]["end_s"] == old["audio"]["duration_s"]
    narrated = len(FakeEngine.unit_calls)

    job = services.start_repackage(book.id)
    assert job.kind == "repackage" and job.payload == {"sections": ["s01", "s02"]}
    job = wait_done(manager, job.id, 60)
    assert job.status == "done", job.message
    assert job.done == ["repackage:s01", "repackage:s02", "repackage:m4b"]

    assert len(FakeEngine.unit_calls) == narrated                          # nothing narrated again
    assert {sid: _digests(units / sid) for sid in ("s01", "s02")} == flacs  # the units are untouched
    assert sorted(p.name for p in folder.iterdir()) == listing             # same files, nothing left over
    new = services.reading(book.id, "s01")
    assert _gaps(new) == [1.8, 0.75, 1.2]                                  # the section break
    assert [s["text"] for s in new["segments"]] == [s["text"] for s in old["segments"]]   # the same words
    path = new["audio"]["file"]
    assert path == old["audio"]["file"]
    assert new["audio"]["duration_s"] == pytest.approx(probe_duration(path), abs=0.05)
    audio, sr = _decoded(path)
    assert 2.5 <= _silence_at(audio, sr, len(audio) / sr - 0.01) <= 2.7    # the chapter's end
    chapter = next(c for c in services.manager.job(render.id).chapters if c["section_id"] == "s01")
    assert chapter["duration_s"] == pytest.approx(new["audio"]["duration_s"], abs=0.1)
    tags = json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_format", "-of", "json", path],
                                     capture_output=True, text=True).stdout)["format"]["tags"]
    assert (tags["title"], tags["album"], tags["artist"], tags["track"]) == ("Chapter 1. Snow.", "Test Book",
                                                                             "A. Writer", "1")
    m4b = render.output["m4b"]
    assert job.output == {"folder": render.output["folder"], "m4b": m4b}
    marks = json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_chapters", "-of", "json", m4b],
                                      capture_output=True, text=True).stdout)["chapters"]
    assert [c["tags"]["title"] for c in marks] == ["Chapter 1. Snow.", "Chapter 2. Rain."]
    audio, sr = _decoded(m4b)
    assert _silence_at(audio, sr, float(marks[1]["start_time"]) - 0.05) >= 2.5


def test_repackaging_again_leaves_chapters_already_laid_out_alone(studio):
    services, manager, _ = studio
    book, render = _rendered_book(studio)
    assert wait_done(manager, services.start_repackage(book.id).id, 60).status == "done"
    files = [Path(c["file"]) for c in render.chapters]
    stamps = [p.stat().st_mtime_ns for p in files]
    again = wait_done(manager, services.start_repackage(book.id).id, 60)
    assert again.status == "done", again.message
    assert [p.stat().st_mtime_ns for p in files] == stamps


def test_repackaging_reencodes_chapters_laid_out_with_an_older_encoding(studio):
    """A chapter packaged with the pauses but an earlier encoding (64 kb/s, before the record named it) is
    encoded again; one packaged with today's encoding is left alone."""
    services, manager, _ = studio
    book, render = _rendered_book(studio)
    assert wait_done(manager, services.start_repackage(book.id).id, 60).status == "done"
    for sid in ("s01", "s02"):
        assert services.package_record(render.id, sid)["encoding"] == audio_encoding()
    older = services.package_record(render.id, "s01")
    older.pop("encoding")
    services.store.write_json(f"jobs/{render.id}/package/s01.json", older)
    files = {Path(c["file"]).name: Path(c["file"]) for c in render.chapters}
    stamps = {n: p.stat().st_mtime_ns for n, p in files.items()}
    again = wait_done(manager, services.start_repackage(book.id).id, 60)
    assert again.status == "done", again.message
    changed = sorted(n for n, p in files.items() if p.stat().st_mtime_ns != stamps[n])
    assert len(changed) == 1 and services.package_record(render.id, "s01")["encoding"] == audio_encoding()


def test_a_chapter_whose_units_are_gone_is_kept_and_the_rest_repackaged(studio):
    services, manager, _ = studio
    book, render = _rendered_book(studio)
    next((services.store.root / "jobs" / render.id / "units" / "s01").glob("s01.p002*.flac")).unlink()
    s01 = Path(render.chapters[0]["file"])
    before = s01.read_bytes()
    job = wait_done(manager, services.start_repackage(book.id).id, 60)
    assert job.status == "done", job.message
    assert s01.read_bytes() == before
    assert any("s01" in e["text"] and "kept" in e["text"] for e in job.events)
    assert services.reading(book.id, "s02")["audio"]["duration_s"] == pytest.approx(
        probe_duration(render.chapters[1]["file"]), abs=0.05)


def test_what_cannot_be_repackaged(studio):
    from lectern.studio.pipelines import NotRendered

    services, _manager, tmp_path = studio
    book = services.store.import_book(make_epub(tmp_path, [("Chapter 1<br/>Snow", [P1])], name="new.epub"))
    with pytest.raises(NotRendered):
        services.start_repackage(book.id)
    with pytest.raises(KeyError):
        services.start_repackage("b_nope")


def test_asking_again_while_a_book_is_repackaged_returns_the_same_job(studio, monkeypatch):
    from lectern.studio import pipelines

    services, manager, _ = studio
    book, _render = _rendered_book(studio)
    gate, started, real = threading.Event(), threading.Event(), pipelines.package_chapter_file

    def held(*a, **kw):
        started.set()
        assert gate.wait(20)
        return real(*a, **kw)

    monkeypatch.setattr(pipelines, "package_chapter_file", held)
    job = services.start_repackage(book.id)
    assert started.wait(20)
    assert services.start_repackage(book.id).id == job.id
    gate.set()
    assert wait_done(manager, job.id, 60).status == "done"
    assert services.start_repackage(book.id).id != job.id      # finished: a new one


def test_asking_again_resumes_a_repackage_that_a_restart_left_paused(studio):
    from lectern.studio.jobs import JobRecord

    services, manager, _ = studio
    book, _render = _rendered_book(studio)
    manager._jobs["j_rp"] = JobRecord(id="j_rp", kind="repackage", book_id=book.id, payload={"sections": ["s01", "s02"]},
                                      status="paused", pause_reason="user", message="Interrupted by a restart")
    assert services.start_repackage(book.id).id == "j_rp"
    assert wait_done(manager, "j_rp", 60).status == "done"


def test_chapters_are_repackaged_in_parallel_up_to_package_workers(studio, monkeypatch):
    from lectern.studio import pipelines

    services, manager, _ = studio
    services.settings.studio["package_workers"] = 2          # before anything creates the pool
    book, render = _rendered_book3(studio)
    lock, running, peak, real = threading.Lock(), [0], [0], pipelines.package_chapter_file
    together = threading.Event()

    def spy(*a, **kw):
        with lock:
            running[0] += 1
            peak[0] = max(peak[0], running[0])
            if running[0] == 2:
                together.set()
        try:
            together.wait(20)
            time.sleep(0.1)                               # a third one at once would have started by now
            return real(*a, **kw)
        finally:
            with lock:
                running[0] -= 1

    monkeypatch.setattr(pipelines, "package_chapter_file", spy)
    pool, keys = services.package_pool(), []
    rebuild_now = pool.rebuild_now

    def recorded(key, fn):
        keys.append(key)
        return rebuild_now(key, fn)

    monkeypatch.setattr(pool, "rebuild_now", recorded)
    job = wait_done(manager, services.start_repackage(book.id).id, 60)
    assert job.status == "done", job.message
    assert peak[0] == 2
    assert job.done == ["repackage:s01", "repackage:s02", "repackage:s03", "repackage:m4b"]
    for sid in ("s01", "s02", "s03"):
        record = services.package_record(render.id, sid)
        assert record["layout"] == 2 and record["encoding"] == audio_encoding()
        assert record["loudness"]["method"] == "bs1770" and len(record["loudness"]["basis"]) == 64
    assert services.m4b_path(book) == Path(render.output["m4b"])
    assert keys == [render.output["m4b"]]                     # the .m4b is built under its per-file key


def test_repackaging_again_reuses_the_measured_gain(studio, monkeypatch):
    from lectern.studio import assemble

    services, manager, _ = studio
    book, render = _rendered_book(studio)
    assert wait_done(manager, services.start_repackage(book.id).id, 60).status == "done"
    first = services.package_record(render.id, "s01")
    services.store.write_json(f"jobs/{render.id}/package/s01.json", {k: v for k, v in first.items() if k != "encoding"})
    monkeypatch.setattr(assemble, "Loudness", _never)     # raises AssertionError("measured again")
    again = wait_done(manager, services.start_repackage(book.id).id, 60)
    assert again.status == "done", again.message
    record = services.package_record(render.id, "s01")
    assert record["encoding"] == audio_encoding() and record["loudness"] == first["loudness"]
    assert record["packaged_by"] == again.id


def test_a_paused_repackage_starts_no_more_chapters_and_resume_finishes(studio, monkeypatch):
    from lectern.studio import pipelines

    services, manager, _ = studio
    services.settings.studio["package_workers"] = 1
    book, render = _rendered_book3(studio)
    calls, started, gate, real = [], threading.Event(), threading.Event(), pipelines.package_chapter_file

    def spy(paths, gaps, out, **kw):
        calls.append(Path(out).name)
        if len(calls) == 1:
            started.set()
            if not gate.wait(20):
                raise RuntimeError("the gate was never opened")
        return real(paths, gaps, out, **kw)

    monkeypatch.setattr(pipelines, "package_chapter_file", spy)
    job = services.start_repackage(book.id)
    assert started.wait(20)
    manager.pause(job.id)
    gate.set()
    assert wait_done(manager, job.id, 60).status == "paused"
    assert len(calls) == 1 and job.done == ["repackage:s01"]
    manager.resume(job.id)
    job = wait_done(manager, job.id, 60)
    assert job.status == "done" and len(calls) == 3, (job.status, job.message, calls)
    assert sorted(calls) == sorted(Path(c["file"]).name for c in render.chapters)
    assert job.done == ["repackage:s01", "repackage:s02", "repackage:s03", "repackage:m4b"]


def test_a_chapter_skipped_by_a_pause_resumed_before_its_step_is_handed_out_again(studio, monkeypatch):
    """Paused and resumed while chapter 1 is packaged: chapter 3, skipped in between, is packaged when its
    step comes (not re-run forever on its finished future)."""
    from lectern.studio import pipelines
    from lectern.studio.jobs import StepInterrupted

    services, manager, _ = studio
    services.settings.studio["package_workers"] = 2
    book, render = _rendered_book3(studio)
    calls, real = [], pipelines.package_chapter_file
    started = {n: threading.Event() for n in ("01", "02")}
    gates = {n: threading.Event() for n in ("01", "02")}

    def spy(paths, gaps, out, **kw):
        name = Path(out).name[:2]
        calls.append(name)
        if name in gates:
            started[name].set()
            if not gates[name].wait(20):
                raise RuntimeError("the gate was never opened")
        return real(paths, gaps, out, **kw)

    monkeypatch.setattr(pipelines, "package_chapter_file", spy)
    pool, futures = services.package_pool(), {}
    submit = pool.submit

    def recorded(job_id, key, fn):
        futures[key] = submit(job_id, key, fn)
        return futures[key]

    monkeypatch.setattr(pool, "submit", recorded)
    job = services.start_repackage(book.id)
    assert started["01"].wait(20) and started["02"].wait(20)
    manager.pause(job.id)                       # the job is still in its first step
    gates["02"].set()                           # chapter 2 finishes; chapter 3 is skipped
    deadline = time.monotonic() + 20
    while not ("s03" in futures and futures["s03"].done()):
        assert time.monotonic() < deadline
        time.sleep(0.02)
    assert isinstance(futures["s03"].exception(), StepInterrupted) and sorted(calls) == ["01", "02"]
    manager.resume(job.id)                      # before chapter 3's step runs
    gates["01"].set()
    job = wait_done(manager, job.id, 60)
    assert job.status == "done", job.message
    assert sorted(calls) == ["01", "02", "03"]
    assert job.done == ["repackage:s01", "repackage:s02", "repackage:s03", "repackage:m4b"]
    assert services.package_record(render.id, "s03")["encoding"] == audio_encoding()


def test_a_failing_chapter_fails_the_repackage_and_resume_finishes_it(studio, monkeypatch):
    from lectern.studio import pipelines

    services, manager, _ = studio
    book, render = _rendered_book(studio)
    failed, real = [], pipelines.package_chapter_file

    def spy(paths, gaps, out, **kw):
        if Path(out).name == "02 – Rain.m4a" and not failed:
            failed.append(out)
            raise RuntimeError("ffmpeg failed: boom")
        return real(paths, gaps, out, **kw)

    monkeypatch.setattr(pipelines, "package_chapter_file", spy)
    job = wait_done(manager, services.start_repackage(book.id).id, 60)
    assert job.status == "failed" and "boom" in job.message and "repackage:s02" not in job.done
    manager.resume(job.id)
    job = wait_done(manager, job.id, 60)
    assert job.status == "done", job.message
    assert services.package_record(render.id, "s02")["encoding"] == audio_encoding()


def test_repackaging_goes_after_renders_and_waits_paused_after_a_restart(studio):
    """What docs/AUDIOBOOKS.md says about when a repackage job runs (jobs.py gives an unlisted kind the
    lowest priority and does not resume it by itself)."""
    from lectern.studio.jobs import JobManager, JobRecord

    services, manager, _ = studio
    idle = JobManager(services.store, services.runtime, services.settings, services.llm, manager.pipelines,
                      keep_awake=False)               # not started: nothing runs the jobs
    repackage = JobRecord(id="j_rp", kind="repackage", book_id="b_x", payload={"sections": []}, status="running")
    render = JobRecord(id="j_r", kind="render", book_id="b_y", payload={})
    idle._jobs.update({repackage.id: repackage, render.id: render})
    assert idle._interrupt_reason(repackage) == "take"          # a queued render goes first
    repackage.status = "queued"
    assert idle._pick().id == "j_r"
    idle.hold()
    assert idle._pick().id == "j_rp"                            # a held queue doesn't hold it
    idle.release()
    record = JobRecord(id="j_rp2", kind="repackage", book_id="b_x", payload={"sections": []}, status="running")
    services.store.write_json("jobs/j_rp2/state.json", record.to_state())
    again = JobManager(services.store, services.runtime, services.settings, services.llm, manager.pipelines,
                       keep_awake=False)
    assert (again.job("j_rp2").status, again.job("j_rp2").pause_reason) == ("paused", "user")


def test_a_repackage_waits_for_the_chapters_a_paused_render_still_packages(studio, monkeypatch):
    """A new render of the book is paused while its chapter 1 is still packaged in the background. A repackage of
    the book hands nothing out until that is done: two packagings of one chapter file at once would leave the last
    rename's, maybe the old narration under the new render's record."""
    from lectern.studio import pipelines

    from .test_pipelines import _hold_packaging

    services, manager, _ = studio
    book, _first = _rendered_book(studio)           # packaged the old way: a repackage has work on every chapter
    started, gate, _ = _hold_packaging(monkeypatch, "01")
    held, lock, running, seen = pipelines.package_chapter_file, threading.Lock(), [], []

    def tracked(paths, gaps, out, **kw):            # a pool thread: note what ran at once, never raise
        if not Path(out).name.startswith("01"):
            return held(paths, gaps, out, **kw)
        with lock:
            seen.append(f"start with {len(running)} running")
            running.append(out)
            if len(running) > 1:
                gate.set()                          # a second writer: let both go (the test fails below)
        try:
            return held(paths, gaps, out, **kw)
        finally:
            with lock:
                running.remove(out)
                seen.append("end")

    monkeypatch.setattr(pipelines, "package_chapter_file", tracked)
    render, real_raise = manager.pipelines["render"], manager.pipelines["render"]._raise_failures

    def raise_failures(job_id):                     # the render's job thread, at the start of every step
        real_raise(job_id)
        if "package:s01" in manager.job(job_id).done:
            manager.pause(job_id)                   # chapter 1 handed out: the render pauses after this step

    monkeypatch.setattr(render, "_raise_failures", raise_failures)
    again = services.start_render(book.id, STYLE, None, None)
    assert started.wait(20)
    assert wait_done(manager, again.id, 60).status == "paused"
    opener = threading.Timer(0.5, gate.set)         # late enough that a repackage that doesn't wait starts first
    opener.start()
    try:
        job = wait_done(manager, services.start_repackage(book.id).id, 60)
    finally:
        opener.cancel()
        gate.set()
    assert job.status == "done", job.message
    assert seen[:2] == ["start with 0 running", "end"] and "start with 1 running" not in seen, seen
    newest = services.section_states(book.id)[0]["s01"]
    assert newest["job_id"] == again.id
    assert services.package_record(again.id, "s01")["encoding"] == audio_encoding()
