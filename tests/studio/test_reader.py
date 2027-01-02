"""The Reader's service side: a rendered chapter's text with times that line up with its .m4a,
word timings for a rendered chapter (an align job, or renders that align as they go)."""

from __future__ import annotations

import json
import os
import subprocess
import threading
from pathlib import Path

import numpy as np
import pytest

from lectern.studio.align import TIMING_REV
from lectern.studio.assemble import flac_samples, probe_duration, read_flac
from lectern.studio.pipelines import assemble_units, unit_spans

from .conftest import make_epub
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


def test_unit_layout_is_the_assembled_chapter_to_the_last_float(tmp_path):
    """The reader's times come from FLAC headers, the file from decoding: the sums must be the same
    sums in the same order (Ace's s16 differed in the last bits when they were not). These lengths
    and gaps tell the two orders apart."""
    from lectern.studio.assemble import write_flac
    from lectern.studio.pipelines import Unit, unit_layout

    lengths = [188373, 46214, 68734, 184981, 97696, 51690, 107214]
    gaps = [2.5, 1.8, 2.5, 0.75, 1.2, 1.2, 2.5]
    units = [Unit(f"s01.p{i:03d}#0", f"s01.p{i:03d}", "text", "x", "x", 0.75) for i in range(len(lengths))]
    for u, n in zip(units, lengths):
        write_flac(tmp_path / f"{u.file_stem}.flac", np.full(n, 0.1, np.float32), 24000)
    audio, sr, spans = assemble_units(units, tmp_path, gaps=gaps)
    layout, length = unit_layout(units, tmp_path, gaps)
    assert layout == spans
    assert length == pytest.approx(len(audio) / sr, abs=1e-9)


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
    assert segs[-1]["end_s"] == pytest.approx(audio["duration_s"] - 2.5, abs=0.001)   # then the chapter's end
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


# ---- pauses in a chapter's file (2026-12-09-chapter-pauses-design.md) --------------------------

def _decoded(path):
    audio, sr = read_flac(Path(path))          # ffmpeg decodes any file, the .m4a and .m4b too
    return audio, sr


def _silence_at(audio, sr, t: float) -> float:
    """Seconds of silence (10 ms frames below -50 dBFS) in the run around time t."""
    frame = sr // 100
    n = len(audio) // frame
    db = 20 * np.log10(np.sqrt(np.mean(audio[: n * frame].reshape(n, frame) ** 2, axis=1)) + 1e-10)
    i = min(int(t * 100), n - 1)
    if db[i] >= -50:
        return 0.0
    a, b = i, i
    while a > 0 and db[a - 1] < -50:
        a -= 1
    while b < n - 1 and db[b + 1] < -50:
        b += 1
    return (b - a + 1) / 100


def test_a_chapter_file_ends_with_the_chapter_end_pause(studio):
    """Ace: every chapter file ended 0.05-0.08 s after its last word, so the next chapter followed at once."""
    services = studio[0]
    book, job = _render(studio)
    path = job.chapters[0]["file"]
    audio, sr = _decoded(path)
    assert 2.5 <= _silence_at(audio, sr, len(audio) / sr - 0.01) <= 2.7
    r = services.reading(book.id, "s01")
    assert r["audio"]["duration_s"] == pytest.approx(probe_duration(path), abs=0.05)
    assert r["segments"][-1]["end_s"] == pytest.approx(r["audio"]["duration_s"] - 2.5, abs=0.001)


def test_the_m4b_pauses_between_chapters(studio):
    """Ace's .m4b: 0.10-0.20 s of silence where one chapter ends and the next begins."""
    services = studio[0]
    _book, job = _render(studio, sections=("s01", "s02"))
    m4b = job.output["m4b"]
    chapters = json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_chapters", "-of", "json", m4b],
                                         capture_output=True, text=True).stdout)["chapters"]
    audio, sr = _decoded(m4b)
    assert _silence_at(audio, sr, float(chapters[1]["start_time"]) - 0.05) >= 2.5


def test_a_section_break_is_a_pause_in_the_chapter_file(studio):
    services, manager, tmp_path = studio
    path = make_epub(tmp_path, [("Chapter 1<br/>Snow", [P1, P2, '<img src="orn.gif" alt=""/>', P1, P2])],
                     name="ornament.epub")
    book = services.store.import_book(path)
    job = wait_done(manager, services.start_render(book.id, STYLE, ["s01"], None).id, 60)
    assert job.status == "done", job.message
    segs = services.reading(book.id, "s01")["segments"]
    gaps = [round(b["start_s"] - a["end_s"], 2) for a, b in zip(segs, segs[1:])]
    assert gaps == [1.8, 0.75, 1.2, 0.75]                 # title, paragraph, the break, paragraph
    audio, sr = _decoded(job.chapters[0]["file"])
    assert 1.2 <= _silence_at(audio, sr, (segs[2]["end_s"] + segs[3]["start_s"]) / 2) <= 1.4


def _old_layout(services, job, section_id):
    """Make a chapter look packaged before 2026-12-09: no pause after its last unit, 0.9 s after a
    heading, no section breaks, and no package record."""
    from lectern.studio.assemble import encode_m4a
    from lectern.studio.pipelines import legacy_gaps

    section = services.store.book(job.book_id).section(section_id)
    units, _cues, units_dir = services.render_plan(job, section)
    audio, sr, _spans = assemble_units(units, units_dir, gaps=legacy_gaps(units, 0.75))
    chapter = next(c for c in job.chapters if c["section_id"] == section_id)
    encode_m4a(audio, sr, chapter["file"], title=section.spoken_title, album="Test Book", artist="A. Writer",
               track=section.index)
    (services.store.root / "jobs" / job.id / "package" / f"{section_id}.json").unlink(missing_ok=True)
    return audio, sr


def test_a_chapter_packaged_before_the_pause_fix_keeps_its_timings(studio):
    services, manager, tmp_path = studio
    path = make_epub(tmp_path, [("Chapter 1<br/>Snow", [P1, "<h3>A Ride</h3>", P2])], name="heading.epub")
    book = services.store.import_book(path)
    job = wait_done(manager, services.start_render(book.id, STYLE, ["s01"], None).id, 60)
    assert job.status == "done", job.message
    segs = services.reading(book.id, "s01")["segments"]
    assert [round(b["start_s"] - a["end_s"], 2) for a, b in zip(segs, segs[1:])] == [1.8, 1.2, 1.2]
    _old_layout(services, job, "s01")
    r = services.reading(book.id, "s01")
    segs = r["segments"]
    assert [round(b["start_s"] - a["end_s"], 2) for a, b in zip(segs, segs[1:])] == [1.8, 1.2, 0.9]
    assert r["audio"]["duration_s"] == pytest.approx(probe_duration(job.chapters[0]["file"]), abs=0.05)
    assert segs[-1]["end_s"] == r["audio"]["duration_s"]
    audio, sr = _decoded(job.chapters[0]["file"])
    assert 0.9 <= _silence_at(audio, sr, (segs[2]["end_s"] + segs[3]["start_s"]) / 2) <= 1.05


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
    assert all(m["timing_rev"] == TIMING_REV for m in _metas(services, job).values())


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


def _lacks_memory(_manager, job):
    job.user_paused, job.pause_reason = False, "memory"


@pytest.mark.parametrize("stop", [lambda manager, job: manager.pause(job.id),
                                  _lacks_memory], ids=["by hand", "no memory"])
def test_asking_for_a_chapters_words_resumes_a_job_that_waits_for_it(studio, stop):
    """Else the chapter is never timed: the paused job stands for it for good."""
    services, manager, _ = studio
    book, _render_job = _render(studio)
    services.aligner = GatedAligner()
    job = services.align_chapter(book.id, "s01")
    manager.pause(job.id)
    services.aligner.gate.set()
    assert wait_done(manager, job.id).status == "paused"
    stop(manager, job)
    assert services.reading(book.id, "s01")["aligning"] is False              # so the app asks
    assert services.align_chapter(book.id, "s01").id == job.id
    assert services.reading(book.id, "s01")["aligning"] or job.status == "done"
    assert wait_done(manager, job.id).status == "done"
    assert services.reading(book.id, "s01")["timing"] == "words"


def test_align_requests_that_cannot_run(studio):
    from lectern.studio.pipelines import NotRendered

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
    from lectern.studio.jobs import JobRecord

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
    from lectern.studio.jobs import JobManager, JobRecord

    services, manager, _ = studio
    record = JobRecord(id="j_align", kind="align", book_id="b_x", payload={"section_id": "s01", "render_job_id": "j_r"},
                       status="running")
    services.store.write_json("jobs/j_align/state.json", record.to_state())
    again = JobManager(services.store, services.runtime, services.settings, services.llm, manager.pipelines,
                       keep_awake=False)
    assert again.job("j_align").status == "queued"


def test_a_render_paused_for_an_align_job_says_so(studio):
    from lectern.studio.jobs import JobManager, JobRecord

    services, manager, _ = studio
    idle = JobManager(services.store, services.runtime, services.settings, services.llm, manager.pipelines,
                      keep_awake=False)               # not started: nothing runs the jobs
    render = JobRecord(id="j_render", kind="render", book_id="b_x", payload={}, status="running")
    idle._jobs[render.id] = render
    idle._jobs["j_align"] = JobRecord(id="j_align", kind="align", book_id="b_x", payload={})
    assert idle._interrupt_reason(render) == "take"
    idle._suspend(render, "take")
    assert (render.status, render.pause_reason) == ("paused", "take")
    assert render.events[-1]["text"] == "Paused while a chapter is timed; goes on by itself"
    services.manager = idle                         # the chapter picker says the same
    assert services._render_state(render, {}, 1)["message"] == "Paused while a chapter is timed; goes on by itself"
    services.manager = manager


def test_a_chapter_that_waits_for_a_voices_sample_does_not_name_zotero(studio):
    from lectern.studio.jobs import WAITS_FOR_SAMPLE, JobRecord

    services, _manager, _ = studio
    job = JobRecord(id="j_render", kind="render", book_id="b_x", payload={}, status="waiting", pause_reason="zotero")
    chapter = {"status": "running"}
    assert services._render_state(job, chapter, 1)["message"] == "Waiting while you read in Zotero"
    job.message = WAITS_FOR_SAMPLE
    assert services._render_state(job, chapter, 1)["message"] == WAITS_FOR_SAMPLE


# ---- Chinese, and timings the old word mapper left empty ---------------------------------------

ZH = "月亮升起来。他说：“你好！”"


def _render_with(studio, first_paragraph, language="en"):
    """Chapter 1 rendered without timings, its first paragraph replaced."""
    services, manager, tmp_path = studio
    services.aligner = None
    book = book_with(tmp_path, services.store)
    book.language = language
    book.sections[0].paragraphs[0].text = first_paragraph
    services.store.save_book(book)
    job = wait_done(manager, services.start_render(book.id, STYLE, ["s01"], None).id, 60)
    assert job.status == "done", job.message
    return book, job


def _align(studio, book):
    services, manager, _ = studio
    job = wait_done(manager, services.align_chapter(book.id, "s01").id)
    assert job.status == "done", job.message


def _rewrite_metas(services, job, change):
    for path in (services.store.root / "jobs" / job.id / "units" / "s01").glob("*.json"):
        meta = json.loads(path.read_text())
        change(meta)
        path.write_text(json.dumps(meta, ensure_ascii=False))


class SilentAligner(FakeAligner):
    """Aligns, and finds nothing."""

    def align(self, audio, sr, text, language=None):
        self.calls.append(text)
        return []


def test_a_chinese_chapter_is_timed_by_character(studio):
    services = studio[0]
    book, _job = _render_with(studio, ZH, "zh")
    services.aligner = FakeAligner()
    _align(studio, book)
    r = services.reading(book.id, "s01")
    assert r["timing"] == "words"
    seg = r["segments"][1]
    assert seg["text"] == ZH
    words = seg["words"]
    assert [ZH[w["start"]:w["end"]] for w in words] == list("月亮升起来他说你好")
    assert all(seg["start_s"] <= w["t0"] <= w["t1"] <= seg["end_s"] + 1e-6 for w in words)
    assert all(a["t0"] < b["t0"] for a, b in zip(words, words[1:]))
    first, second = seg["sentences"]
    assert seg["start_s"] <= first["t0"] < first["t1"] <= second["t0"] < second["t1"] <= seg["end_s"] + 1e-6


def test_a_chapter_the_old_mapper_left_empty_is_timed_again_once(studio):
    services = studio[0]
    book, job = _render_with(studio, ZH, "zh")
    services.aligner = FakeAligner()

    def old_mapper(meta):
        meta["word_times"] = []
        meta.pop("timing_rev", None)

    _rewrite_metas(services, job, old_mapper)
    assert services.reading(book.id, "s01")["timing"] == "paragraphs"
    _align(studio, book)
    assert len(services.aligner.calls) == 3
    assert all(m["word_times"] and m["timing_rev"] == TIMING_REV for m in _metas(services, job).values())
    assert services.reading(book.id, "s01")["timing"] == "words"
    _align(studio, book)
    assert len(services.aligner.calls) == 3


def test_a_sparse_result_is_not_retried_forever(studio):
    services = studio[0]
    book, job = _render_with(studio, ZH, "zh")
    services.aligner = SilentAligner()
    _align(studio, book)
    assert len(services.aligner.calls) == 3
    assert all(m["word_times"] == [] and m["timing_rev"] == TIMING_REV for m in _metas(services, job).values())
    assert services.reading(book.id, "s01")["timing"] == "words"
    _align(studio, book)
    assert len(services.aligner.calls) == 3


def test_a_unit_without_letters_never_blocks_word_timing(studio):
    services = studio[0]
    book, job = _render_with(studio, "* * *")
    services.aligner = FakeAligner()
    _align(studio, book)
    metas = _metas(services, job)
    assert [m["word_times"] for m in metas.values() if m["paragraph_id"] == "s01.p001"] == [None]
    assert "* * *" not in services.aligner.calls
    assert services.reading(book.id, "s01")["timing"] == "words"
