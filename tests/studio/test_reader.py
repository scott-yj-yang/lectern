"""The Reader's service side: a rendered chapter's text with times that line up with its .m4a,
word timings for a rendered chapter (an align job, or renders that align as they go)."""

from __future__ import annotations

import json
import os
import threading

import pytest

from academic_tts.studio.assemble import flac_samples, probe_duration, read_flac
from academic_tts.studio.pipelines import assemble_units, unit_spans

from .test_pipelines import P1, P2, FakeAligner, book_with, studio, wait_done  # noqa: F401 (fixture)

STYLE = {"voice": "drama3-narrator", "expressiveness": 0, "direction": ""}


def _render(studio, sections=("s01",), settings=None):
    services, manager, tmp_path = studio
    book = book_with(tmp_path, services.store)
    job = wait_done(manager, services.start_render(book.id, settings or STYLE, list(sections), None).id, 60)
    assert job.status == "done", job.message
    return book, job


def _metas(services, job, sid="s01"):
    units_dir = services.store.root / "jobs" / job.id / "units" / sid
    return {p.stem: json.loads(p.read_text()) for p in sorted(units_dir.glob("*.json"))}


# ---- where each unit sits in the chapter's audio ---------------------------------------------

def test_flac_headers_give_the_decoded_length(studio):
    services = studio[0]
    _book, job = _render(studio)
    for flac in (services.store.root / "jobs" / job.id / "units" / "s01").glob("*.flac"):
        audio, sr = read_flac(flac)
        assert flac_samples(flac) == (len(audio), sr)


def test_unit_spans_match_the_assembled_chapter(studio):
    services = studio[0]
    book, job = _render(studio)
    section = services.store.book(book.id).section("s01")
    units, _cues, units_dir = services.render_plan(job, section)
    audio, sr, spans = assemble_units(units, units_dir)
    assert [u.key for u in units] == ["s01.title", "s01.p001#0", "s01.p002#0"]
    assert unit_spans(units, units_dir) == spans
    assert spans[-1][1] == pytest.approx(len(audio) / sr)


# ---- GET reading ------------------------------------------------------------------------------

def test_reading_a_rendered_chapter_lines_up_with_its_audio(studio):
    services = studio[0]
    book, job = _render(studio)
    r = services.reading(book.id, "s01")
    assert set(r) == {"section_id", "rendered", "audio", "timing", "aligning", "segments"}
    assert r["section_id"] == "s01" and r["rendered"] is True and r["aligning"] is False
    audio = r["audio"]
    assert audio["file"] == job.chapters[0]["file"] and audio["job_id"] == job.id
    assert audio["url"] == f"/studio/books/{book.id}/chapters/s01/audio"
    assert audio["duration_s"] == pytest.approx(probe_duration(audio["file"]), abs=0.05)
    assert audio["duration_s"] == pytest.approx(job.chapters[0]["duration_s"], abs=0.06)
    segs = r["segments"]
    assert [s["paragraph_id"] for s in segs] == ["s01.title", "s01.p001", "s01.p002"]
    title = segs[0]
    assert title["kind"] == "heading" and title["text"] == "Chapter 1. Snow." and title["start_s"] == 0.0
    assert segs[-1]["end_s"] == audio["duration_s"]
    assert all(a["end_s"] < b["start_s"] for a, b in zip(segs, segs[1:]))         # gaps between units
    assert {"paragraph_id", "kind", "start_s", "end_s", "text", "cues", "words", "sentences"} <= set(segs[1])
    assert segs[1]["text"] == P1 and segs[2]["text"] == P2


def test_unaligned_chapters_time_sentences_by_their_paragraph(studio):
    services = studio[0]
    book, _job = _render(studio)
    r = services.reading(book.id, "s01")
    assert r["timing"] == "paragraphs"
    for seg in r["segments"]:
        assert seg["words"] == [] and seg["sentences"]
        assert all((s["t0"], s["t1"]) == (seg["start_s"], seg["end_s"]) for s in seg["sentences"])
        assert all(seg["text"][s["start"]:s["end"]].strip() for s in seg["sentences"])
    p1 = r["segments"][1]
    assert [(s["start"], s["end"]) for s in p1["sentences"]] == [(0, P1.index(" In all")), (P1.index("In all"), len(P1))]


def test_a_chapter_rendered_without_its_title_has_no_title_segment(studio):
    services = studio[0]
    book, _job = _render(studio, settings={**STYLE, "advanced": {"read_titles": False}})
    r = services.reading(book.id, "s01")
    assert [s["paragraph_id"] for s in r["segments"]] == ["s01.p001", "s01.p002"]
    assert r["segments"][0]["start_s"] == 0.0


def test_reading_a_chapter_that_is_not_rendered(studio):
    services = studio[0]
    book, _job = _render(studio)
    assert services.reading(book.id, "s02") == {"section_id": "s02", "rendered": False, "audio": None,
                                                 "timing": "paragraphs", "aligning": False, "segments": []}
    with pytest.raises(KeyError):
        services.reading(book.id, "s99")


def test_reading_says_when_a_chapters_units_are_gone(studio):
    services = studio[0]
    book, job = _render(studio)
    next((services.store.root / "jobs" / job.id / "units" / "s01").glob("s01.p002*.flac")).unlink()
    with pytest.raises(ValueError, match="narrated paragraphs"):
        services.reading(book.id, "s01")


# ---- renders that align as they go (studio.align_renders) --------------------------------------

def test_renders_do_not_time_words_by_default(studio):
    services = studio[0]
    assert services.studio["align_renders"] is False         # until bench/align_cost.py says it's cheap
    services.aligner = FakeAligner()
    _book, job = _render(studio)
    assert services.aligner.calls == []
    assert all(m["word_times"] is None for m in _metas(services, job).values())


def test_renders_time_words_when_align_renders_is_on(studio):
    services = studio[0]
    services.aligner = FakeAligner()
    services.studio["align_renders"] = True
    book, job = _render(studio)
    assert len(services.aligner.calls) == 3
    assert all(m["word_times"] for m in _metas(services, job).values())
    r = services.reading(book.id, "s01")
    assert r["timing"] == "words"
    for seg in r["segments"]:
        words = seg["words"]
        assert [seg["text"][w["start"]:w["end"]] for w in words] == seg["text"].split()
        assert all(seg["start_s"] <= w["t0"] <= w["t1"] <= seg["end_s"] + 1e-6 for w in words)
        sentences = seg["sentences"]
        assert sentences[0]["t0"] == words[0]["t0"] and sentences[-1]["t1"] == words[-1]["t1"]
    p1 = r["segments"][1]["sentences"]
    assert p1[0]["t1"] <= p1[1]["t0"]


# ---- POST align: word timings for a rendered chapter -------------------------------------------

class GatedAligner(FakeAligner):
    """Holds every alignment until the test opens the gate."""

    def __init__(self):
        super().__init__()
        self.gate = threading.Event()

    def align(self, audio, sr, text, language=None):
        assert self.gate.wait(20)
        return super().align(audio, sr, text, language)


def test_an_align_job_times_a_rendered_chapter(studio):
    services, manager, _ = studio
    book, render = _render(studio)
    assert services.reading(book.id, "s01")["timing"] == "paragraphs"
    services.aligner = FakeAligner()
    job = services.align_chapter(book.id, "s01")
    assert job.kind == "align" and job.payload == {"section_id": "s01", "render_job_id": render.id}
    job = wait_done(manager, job.id)
    assert job.status == "done", job.message
    assert job.done == ["align:s01:s01.title", "align:s01:s01.p001#0", "align:s01:s01.p002#0", "align:s01:unload"]
    assert len(services.aligner.calls) == 3 and services.aligner.unloaded == 1
    units_dir = services.store.root / "jobs" / render.id / "units" / "s01"
    for path in units_dir.glob("*.json"):
        assert json.loads(path.read_text())["word_times"]
        assert os.stat(path).st_mode & 0o777 == 0o600
    r = services.reading(book.id, "s01")
    assert r["timing"] == "words" and r["aligning"] is False
    assert all(seg["words"] for seg in r["segments"])
    again = wait_done(manager, services.align_chapter(book.id, "s01").id)    # nothing left to time
    assert again.status == "done" and again.id != job.id and len(services.aligner.calls) == 3


def test_asking_again_while_a_chapter_is_aligning_returns_the_same_job(studio):
    services, manager, _ = studio
    book, _render_job = _render(studio)
    services.aligner = GatedAligner()
    job = services.align_chapter(book.id, "s01")
    assert services.align_chapter(book.id, "s01").id == job.id
    assert services.reading(book.id, "s01")["aligning"] is True
    services.aligner.gate.set()
    assert wait_done(manager, job.id).status == "done"
    assert services.reading(book.id, "s01")["aligning"] is False


def test_align_requests_that_cannot_run(studio):
    from academic_tts.studio.pipelines import NotRendered

    services = studio[0]
    book, _render_job = _render(studio)
    services.aligner = FakeAligner()
    with pytest.raises(NotRendered, match="not been rendered"):
        services.align_chapter(book.id, "s02")
    with pytest.raises(KeyError):
        services.align_chapter(book.id, "s99")
    services.aligner = None
    with pytest.raises(ValueError, match="turned off"):
        services.align_chapter(book.id, "s01")


def test_aligner_failures_leave_paragraphs_untimed_but_finish_the_job(studio):
    services, manager, _ = studio
    book, render = _render(studio)
    services.aligner = FakeAligner(fail=True)
    job = wait_done(manager, services.align_chapter(book.id, "s01").id)
    assert job.status == "done"
    assert any("could not be timed" in e["text"] for e in job.events)
    assert all(m["word_times"] is None for m in _metas(services, render).values())
    assert services.reading(book.id, "s01")["timing"] == "paragraphs"
    services.aligner = FakeAligner()                                  # asking again retries them
    assert wait_done(manager, services.align_chapter(book.id, "s01").id).status == "done"
    assert services.reading(book.id, "s01")["timing"] == "words"


def test_align_jobs_go_before_renders_and_ignore_a_held_queue(studio):
    from academic_tts.studio.jobs import JobRecord

    services, manager, _ = studio
    take, align, render = (JobRecord(id=k, kind=k, book_id=None, payload={}) for k in ("take", "align", "render"))
    assert take.priority < align.priority < render.priority
    book, _render_job = _render(studio)
    services.aligner = FakeAligner()
    manager.hold()
    queued = services.start_render(book.id, STYLE, ["s02"], None)
    job = wait_done(manager, services.align_chapter(book.id, "s01").id)
    assert job.status == "done" and manager.job(queued.id).status == "queued"
    assert job.id not in [j.id for j in manager.queue_order()]
    manager.release()
    assert wait_done(manager, queued.id, 60).status == "done"


def test_an_align_job_interrupted_by_a_restart_resumes_by_itself(studio):
    from academic_tts.studio.jobs import JobManager, JobRecord

    services, manager, _ = studio
    record = JobRecord(id="j_align", kind="align", book_id="b_x", payload={"section_id": "s01", "render_job_id": "j_r"},
                       status="running")
    services.store.write_json("jobs/j_align/state.json", record.to_state())
    again = JobManager(services.store, services.runtime, services.settings, services.llm, manager.pipelines,
                       keep_awake=False)
    assert again.job("j_align").status == "queued"


def test_a_render_paused_for_an_align_job_says_so(studio):
    from academic_tts.studio.jobs import JobManager, JobRecord

    services, manager, _ = studio
    idle = JobManager(services.store, services.runtime, services.settings, services.llm, manager.pipelines,
                      keep_awake=False)               # not started: nothing runs the jobs
    render = JobRecord(id="j_render", kind="render", book_id="b_x", payload={}, status="running")
    idle._jobs[render.id] = render
    idle._jobs["j_align"] = JobRecord(id="j_align", kind="align", book_id="b_x", payload={})
    assert idle._interrupt_reason(render) == "take"
    idle._suspend(render, "take")
    assert (render.status, render.pause_reason) == ("paused", "take")
    assert render.events[-1]["text"] == "Paused while a chapter is timed for the reader"
    services.manager = idle                         # the chapter picker says the same
    assert services._render_state(render, {}, 1)["message"] == "Paused while a chapter is timed for the reader"
    services.manager = manager
