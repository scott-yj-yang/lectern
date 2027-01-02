"""Pipelines end to end with the fake engine: a take (sample) and a render (book) run
through the real runtime's batch lane and the job manager."""

from __future__ import annotations

import json
import logging
from pathlib import Path
import re
import subprocess
import threading
import time
import unicodedata

import pytest
from conftest import FakeEngine

from lectern.runtime import ModelUnavailable, Runtime
from lectern.studio.align import TIMING_REV
from lectern.studio.assemble import audio_encoding
from lectern.studio.cues import Cue
from lectern.studio.jobs import JobManager
from lectern.studio.pipelines import (AlignPipeline, CalibratePipeline, RenderPipeline, RepackagePipeline,
                                           StudioServices, TakePipeline, calibration_verdicts, plan_units)
from lectern.studio.store import Store
from lectern.studio.textmodel import Paragraph, Section

from .conftest import make_epub

FIXTURES = Path(__file__).parent / "fixtures"

P1 = ("Few Yosemite visitors ever see snow avalanches and fewer still know the exhilaration of riding on them. "
      "In all my mountaineering I have enjoyed only one avalanche ride.")
P2 = "The wallowing ascent had taken nearly all day, the descent only about a minute. This was a fine experience."


class FakeLLM:
    model_key = "fake"

    def __init__(self):
        self.loaded = False

    def is_loaded(self):
        return self.loaded

    def load(self):
        self.loaded = True
        return 0.0

    def unload(self):
        was, self.loaded = self.loaded, False
        return was

    def reachable(self):
        return True

    def chat_json(self, system, user, schema, **kw):
        return {"edits": [{"sentence": 1, "kind": "line", "cue": "with quiet wonder", "phrase": ""},
                          {"sentence": 3, "kind": "pause", "cue": "pause", "phrase": "the descent only"}]}, {}


class FakeChecker:
    def __init__(self, answers=None):
        self.answers = list(answers or [])
        self.calls = 0

    def installed(self):
        return True

    def transcribe(self, audio, sr):
        self.calls += 1
        return self.answers.pop(0) if self.answers else ""

    def unload(self):
        pass


class FakeAligner:
    """Spreads its items evenly over the unit audio. The items are cut the way the real aligner cuts
    the text: split at spaces, only letters, numbers and apostrophes kept, each Han character its own."""

    HAN = re.compile("([\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff])")

    def __init__(self, fail: bool = False):
        self.fail = fail
        self.calls = []
        self.unloaded = 0

    def align(self, audio, sr, text, language=None):
        from lectern.studio.align import map_alignment

        self.calls.append(text)
        if self.fail:
            raise RuntimeError("aligner exploded")
        words = []
        for token in text.split():
            kept = "".join(c for c in token if c == "'" or unicodedata.category(c)[0] in "LN")
            words += [w for w in self.HAN.split(kept) if w]
        step = len(audio) / sr / max(1, len(words))
        return map_alignment(text, [(w, i * step, (i + 0.9) * step) for i, w in enumerate(words)],
                             duration_s=len(audio) / sr)

    def unload(self):
        self.unloaded += 1


@pytest.fixture
def studio(settings, tmp_path):
    settings.studio.update({"batch_holdoff_s": 0, "enrich_holdoff_s": 0, "asr_check": False,
                            "output_dir": str(tmp_path / "Audiobooks")})
    rt = Runtime(settings)
    rt.batch_holdoff_s = 0
    rt.start()
    store = Store(tmp_path / "studio")
    llm = FakeLLM()
    services = StudioServices(store=store, runtime=rt, settings=settings, llm=llm, checker=FakeChecker(),
                              palette_path=FIXTURES / "cues.toml")
    manager = JobManager(store, rt, settings, llm, {"take": TakePipeline(services), "render": RenderPipeline(services),
                                                    "calibrate": CalibratePipeline(services),
                                                    "align": AlignPipeline(services),
                                                    "repackage": RepackagePipeline(services)}, keep_awake=False)
    services.manager = manager
    manager.start()
    yield services, manager, tmp_path
    manager.stop()
    rt.stop(5)


def wait_done(manager, job_id, timeout=30):
    t0 = time.monotonic()
    while time.monotonic() - t0 < timeout:
        job = manager.job(job_id)
        if job.status in ("done", "failed", "paused", "cancelled"):
            return job
        time.sleep(0.005)
    raise AssertionError(f"job still {manager.job(job_id).status}")


def book_with(tmp_path, store):
    path = make_epub(tmp_path, [("Chapter 1<br/>Snow", [P1, P2]), ("Chapter 2<br/>Rain", [P2, P1])])
    return store.import_book(path)


def test_take_pipeline_produces_take_json(studio):
    services, manager, tmp_path = studio
    book = book_with(tmp_path, services.store)
    take, job = services.create_take(book.id, {"section_id": "s01", "start": 0, "end": 2},
                                     {"voice": "drama3-narrator", "expressiveness": 100, "direction": "Calm."})
    job = wait_done(manager, job.id)  # top of the slider: cap = round(~50 words * 12/1000) = 1 edit (the first)
    assert job.status == "done", job.message
    data = services.take(take["id"])
    assert set(data) >= {"id", "book_id", "number", "status", "settings", "passage", "duration_s", "audio_url",
                         "segments", "checks", "favorite"}
    assert data["status"] == "done" and data["number"] == 1
    seg = data["segments"]
    assert [s["paragraph_id"] for s in seg] == ["s01.p001", "s01.p002"]
    assert seg[0]["start_s"] == 0.0 and seg[1]["start_s"] > seg[0]["end_s"] > 0
    assert abs(seg[-1]["end_s"] - data["duration_s"]) < 0.5
    assert {"kind": "line", "name": "with quiet wonder", "start": 0, "end": 0} in seg[0]["cues"]
    assert data["checks"]["fidelity_ok"] is True and data["checks"]["cues"] == 1
    assert (services.store.take_dir(take["id"]) / "take.m4a").exists()
    assert "[with quiet wonder]" in FakeEngine.unit_calls[0]["text"]


def test_history_passed_between_units(studio):
    services, manager, tmp_path = studio
    book = book_with(tmp_path, services.store)
    _, job = services.create_take(book.id, {"section_id": "s01", "start": 0, "end": 2},
                                  {"voice": "drama3-narrator", "expressiveness": 0, "direction": ""})
    assert wait_done(manager, job.id).status == "done"
    calls = FakeEngine.unit_calls
    assert len(calls) == 2 and calls[0]["previous"] is None
    assert calls[1]["previous"] == calls[0]["text"] and calls[1]["pinned"] == calls[0]["text"]


def test_render_pipeline_outputs_m4b(studio):
    services, manager, tmp_path = studio
    book = book_with(tmp_path, services.store)
    job = services.start_render(book.id, {"voice": "drama3-narrator", "expressiveness": 35, "direction": ""}, None, None)
    job = wait_done(manager, job.id, timeout=60)
    assert job.status == "done", job.message
    folder = tmp_path / "Audiobooks" / "A. Writer – Test Book"
    assert sorted(p.name for p in folder.glob("*.m4a")) == ["01 – Snow.m4a", "02 – Rain.m4a"]
    m4b = folder / "A. Writer – Test Book.m4b"
    info = json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_chapters", "-of", "json", str(m4b)],
                                     capture_output=True, text=True).stdout)
    assert [c["tags"]["title"] for c in info["chapters"]] == ["Chapter 1. Snow.", "Chapter 2. Rain."]
    assert job.output["m4b"] == str(m4b)
    assert [c["status"] for c in job.chapters] == ["done", "done"]
    assert services.store.book_meta(book.id)["status"] == "done"
    titles = [c["text"] for c in FakeEngine.unit_calls if c["text"].startswith("Chapter")]
    assert titles == ["Chapter 1. Snow.", "Chapter 2. Rain."]


def test_asr_failure_regenerates_once(studio):
    services, manager, tmp_path = studio
    services.settings.studio["asr_check"] = True
    services.checker.answers = ["completely different words here", P1]
    book = book_with(tmp_path, services.store)
    take, job = services.create_take(book.id, {"section_id": "s01", "start": 0, "end": 1},
                                     {"voice": "drama3-narrator", "expressiveness": 0, "direction": ""})
    assert wait_done(manager, job.id).status == "done"
    meta = json.loads(next((services.store.take_dir(take["id"]) / "units").glob("*.json")).read_text())
    assert meta["attempts"] == 2 and meta["wer"] == 0.0
    assert services.checker.calls == 2


def test_long_paragraph_splits_into_units():
    sentence = "The glacier moved slowly down the long valley, carving the granite walls as it went. "
    text = (sentence * 160).strip()
    section = Section("s01", 1, "Chapter 1", "Ice", "chapter", True, None, [Paragraph("s01.p001", "text", text)])
    at = text.index("carving", 3000)
    units = plan_units(section, {"s01.p001": [Cue("point", "pause", at, at)]}, read_titles=False)
    assert len(units) >= 10
    assert all(len(u.tts_text.encode()) <= 1200 for u in units)
    assert " ".join(u.plain_text for u in units) == text
    assert sum(u.tts_text.count("[pause]") for u in units) == 1
    assert units[-1].gap_after_s == 2.5 and units[0].gap_after_s < 0.75


def test_calibration_pass_rule():
    base = [{"cue": None, "spoken": False, "wer": 0.0, "max_gap_s": g, "duration_s": d, "rms_db": -20.0}
            for g, d in ((0.20, 5.0), (0.25, 5.2), (0.22, 5.1))]

    def rows(cue, **m):
        return [{"cue": cue, "spoken": False, "wer": 0.0, "max_gap_s": 0.2, "duration_s": 5.1, "rms_db": -20.0, **m}
                for _ in range(2)]

    data = (base + rows("point:pause", max_gap_s=0.6) + rows("point:long pause", max_gap_s=0.24)
            + rows("point:sighs", spoken=True) + rows("span:whisper", rms_db=-30.0) + rows("line:solemnly")
            + rows("span:slow", wer=0.3, duration_s=6.0))
    verdicts = calibration_verdicts(data)
    assert verdicts["point:pause"]["pass"] and verdicts["point:pause"]["effect"] == "measured"
    assert not verdicts["point:long pause"]["pass"]           # no effect beyond baseline
    assert not verdicts["point:sighs"]["pass"]                # read aloud
    assert verdicts["span:whisper"]["pass"]
    assert verdicts["line:solemnly"]["pass"] and verdicts["line:solemnly"]["effect"] == "unmeasured"
    assert not verdicts["span:slow"]["pass"]                  # WER too high


def test_calibration_compares_within_each_probe():
    """Probes differ in their natural pauses; pooling them hid real effects (2026-12-04 run)."""
    def row(cue, probe, gap, dur=5.0):
        return {"cue": cue, "probe": probe, "spoken": False, "wer": 0.0, "max_gap_s": gap, "duration_s": dur, "rms_db": -20.0}
    data = ([row(None, 0, g) for g in (0.51, 0.59, 0.57)] + [row(None, 1, g) for g in (0.06, 0.05, 0.06)]
            + [row("point:pause", 0, g) for g in (0.69, 0.74)] + [row("point:pause", 1, g) for g in (0.31, 0.21)]
            + [row(None, 0, 0.5, d) for d in ()]
            + [row("span:fast", 0, 0.5, d) for d in (5.97, 6.06)] + [row("span:fast", 1, 0.05, d) for d in (3.78, 3.80)])
    for r in data:
        if r["cue"] is None:
            r["duration_s"] = 5.8 if r["probe"] == 0 else 4.1
    v = calibration_verdicts(data)
    assert v["point:pause"]["pass"] is True              # above the no-cue range on both probes
    assert v["span:fast"]["pass"] is False                # shorter on probe 1 only


def test_partial_render_keeps_chapter_numbers(studio):
    services, manager, tmp_path = studio
    book = book_with(tmp_path, services.store)
    job = services.start_render(book.id, {"voice": "drama3-narrator", "expressiveness": 0, "direction": ""}, ["s02"], None)
    assert wait_done(manager, job.id, timeout=60).status == "done"
    folder = tmp_path / "Audiobooks" / "A. Writer – Test Book"
    assert [p.name for p in folder.glob("*.m4a")] == ["02 – Rain.m4a"]


def test_spaceless_text_keeps_every_character():
    """Forced cuts in a run without spaces (CJK, URLs) must not drop characters."""
    text = "字" * 900 + "。"
    section = Section("s01", 1, "", "CJK", "chapter", True, None, [Paragraph("s01.p001", "text", text)])
    units = plan_units(section, {}, read_titles=False)
    assert len(units) > 1 and "".join(u.plain_text for u in units) == text


def test_render_uses_its_plan_after_resume(studio):
    """I1: once extract ran, include flags changed later must not change the render's sections."""
    from lectern.studio.jobs import JobContext, JobRecord

    services, manager, tmp_path = studio
    book = book_with(tmp_path, services.store)
    job = JobRecord(id="j_plan", kind="render", book_id=book.id, payload={"settings": {}, "sections": None})
    services.store.write_json("jobs/j_plan/plan.json", {"sections": ["s01", "s02"]})
    b = services.store.book(book.id)
    b.sections[0].include = False
    services.store.save_book(b)
    ctx = JobContext(job, manager, services.store, services.runtime, services.settings, services.llm)
    _book, sections = RenderPipeline(services)._sections(ctx)
    assert [s.id for s in sections] == ["s01", "s02"]


def test_partial_renders_build_the_whole_book(studio):
    """I2: rendering chapters separately must not leave a one-chapter .m4b in place of the book."""
    services, manager, tmp_path = studio
    book = book_with(tmp_path, services.store)
    style = {"voice": "drama3-narrator", "expressiveness": 0, "direction": ""}
    assert wait_done(manager, services.start_render(book.id, style, ["s01"], None).id, 60).status == "done"
    assert services.store.book_meta(book.id)["status"] != "done"
    assert wait_done(manager, services.start_render(book.id, style, ["s02"], None).id, 60).status == "done"
    m4b = tmp_path / "Audiobooks" / "A. Writer – Test Book" / "A. Writer – Test Book.m4b"
    info = json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_chapters", "-of", "json", str(m4b)],
                                     capture_output=True, text=True).stdout)
    assert [c["tags"]["title"] for c in info["chapters"]] == ["Chapter 1. Snow.", "Chapter 2. Rain."]
    assert services.store.book_meta(book.id)["status"] == "done"


# ---- word and sentence timings, sentence pauses ----------------------------------------------

def _take(studio, settings=None, end=2):
    services, manager, tmp_path = studio
    book = book_with(tmp_path, services.store)
    take, job = services.create_take(book.id, {"section_id": "s01", "start": 0, "end": end},
                                     settings or {"voice": "drama3-narrator", "expressiveness": 0, "direction": ""})
    job = wait_done(manager, job.id)
    assert job.status == "done", job.message
    return services.take(take["id"])


def test_take_segments_carry_word_and_sentence_timings(studio):
    services = studio[0]
    services.aligner = FakeAligner()
    data = _take(studio)
    for seg in data["segments"]:
        words, text = seg["words"], seg["text"]
        assert [text[w["start"]:w["end"]] for w in words] == text.split()
        assert all(seg["start_s"] <= w["t0"] <= w["t1"] <= seg["end_s"] + 1e-6 for w in words)
        assert all(a["t0"] <= b["t0"] for a, b in zip(words, words[1:]))
        sentences = seg["sentences"]
        assert len(sentences) == 2 and sentences[0]["start"] == 0 and sentences[-1]["end"] == len(text)
        assert sentences[0]["t0"] == words[0]["t0"] and sentences[-1]["t1"] == words[-1]["t1"]
    assert services.aligner.unloaded >= 1      # unloaded with Whisper when the take is packaged


def test_take_without_aligner_still_has_sentence_timings(studio):
    services = studio[0]
    services.aligner = None
    data = _take(studio)
    seg = data["segments"][0]
    assert seg["words"] == []
    assert [(s["start"], s["end"]) for s in seg["sentences"]] == [(0, P1.index(" In all")), (P1.index("In all"), len(P1))]
    assert seg["sentences"][0]["t0"] == seg["start_s"] and seg["sentences"][-1]["t1"] <= seg["end_s"] + 1e-6


def test_aligner_failure_never_fails_the_take(studio):
    services = studio[0]
    services.aligner = FakeAligner(fail=True)
    data = _take(studio)
    assert data["status"] == "done"
    assert all(seg["words"] == [] and seg["sentences"] for seg in data["segments"])


def test_sentence_pause_reaches_the_engine(studio):
    FakeEngine.unit_calls.clear()
    _take(studio, end=1)
    assert FakeEngine.unit_calls[-1]["sentence_pause_s"] == 0.6           # default
    FakeEngine.unit_calls.clear()
    _take(studio, {"voice": "drama3-narrator", "expressiveness": 0, "direction": "",
                   "advanced": {"sentence_pause_s": 0.9}}, end=1)
    assert FakeEngine.unit_calls[-1]["sentence_pause_s"] == 0.9


def test_unit_parts_know_where_they_start_in_the_paragraph():
    sentence = "The glacier moved slowly down the long valley, carving the granite walls as it went. "
    text = (sentence * 40).strip()
    section = Section("s01", 1, "Chapter 1", "Ice", "chapter", True, None, [Paragraph("s01.p001", "text", text)])
    units = plan_units(section, {}, read_titles=False)
    assert len(units) > 1
    for u in units:
        assert text[u.char_start:u.char_start + len(u.plain_text)] == u.plain_text


# ---- pauses between units (2026-12-09-chapter-pauses-design.md) ---------------------------------

def _gaps(units) -> dict[str, float]:
    return {u.key: u.gap_after_s for u in units}


def test_a_heading_is_set_apart_from_the_paragraphs_around_it():
    """Ace: the pause after a heading measured 0.99 s against 0.84 s between paragraphs, and the
    owner asked for a pause between the sub-chapter header and the content."""
    section = Section("s01", 1, "Chapter 1", "Ice", "chapter", True, None,
                      [Paragraph("s01.p001", "text", P1), Paragraph("s01.p002", "subheading", "A Ride"),
                       Paragraph("s01.p003", "text", P2)])
    gaps = _gaps(plan_units(section, {}))
    assert gaps == {"s01.title": 1.8, "s01.p001#0": 1.2, "s01.p002#0": 1.2, "s01.p003#0": 2.5}


def test_a_section_break_pauses_like_a_heading():
    """Ace marks the sections inside a chapter with an ornament image, which ingest skips: the
    paragraph after it followed with the plain paragraph pause (0.84 s measured, as any other)."""
    text = " ".join([P2] * 30)
    section = Section("s01", 1, "Chapter 1", "Ice", "chapter", True, None,
                      [Paragraph("s01.p001", "text", P1), Paragraph("s01.p002", "text", text),
                       Paragraph("s01.p003", "text", P2)])
    units = plan_units(section, {}, breaks={"s01.p002"})
    gaps = _gaps(units)
    assert gaps["s01.p001#0"] == 1.2                         # before the break
    parts = [u for u in units if u.paragraph_id == "s01.p002"]
    assert len(parts) > 1 and all(gaps[u.key] == 0.25 for u in parts[:-1])
    assert gaps[parts[-1].key] == 0.75 and gaps["s01.p003#0"] == 2.5
    assert _gaps(plan_units(section, {}))["s01.p001#0"] == 0.75   # no break, no longer pause


def test_long_paragraph_words_map_onto_the_whole_paragraph(studio):
    services, manager, tmp_path = studio
    services.aligner = FakeAligner()
    long_text = " ".join([P1] * 8)
    path = make_epub(tmp_path, [("Chapter 1<br/>Snow", [long_text])])
    book = services.store.import_book(path)
    take, job = services.create_take(book.id, {"section_id": "s01", "start": 0, "end": 1},
                                     {"voice": "drama3-narrator", "expressiveness": 0, "direction": ""})
    assert wait_done(manager, job.id).status == "done"
    seg = services.take(take["id"])["segments"][0]
    assert [seg["text"][w["start"]:w["end"]] for w in seg["words"]] == seg["text"].split()
    assert all(a["t0"] <= b["t0"] for a, b in zip(seg["words"], seg["words"][1:]))
    assert len(seg["sentences"]) == 16


# ---- chapters report what needs attention ----------------------------------------------------

class EchoChecker(FakeChecker):
    """Hears what was synthesized, except text containing `garble` (that unit fails its check)."""

    def __init__(self, garble: str):
        super().__init__()
        self.garble = garble

    def transcribe(self, audio, sr):
        self.calls += 1
        text = FakeEngine.unit_calls[-1]["text"]
        return "completely different words here" if self.garble in text else text


def test_render_chapters_report_failed_paragraphs(studio):
    services, manager, tmp_path = studio
    services.studio["asr_check"] = True
    services.checker = EchoChecker(garble="Few Yosemite")
    book = book_with(tmp_path, services.store)
    job = services.start_render(book.id, {"voice": "drama3-narrator", "expressiveness": 0, "direction": ""},
                                ["s01"], None)
    job = wait_done(manager, job.id, timeout=60)
    assert job.status == "done", job.message
    ch = job.chapters[0]
    assert ch["units"] == 3 and ch["failed_units"] == 1 and ch["finished_at"] > 0
    assert ch["issues"] == [{"unit": "s01.p001#0", "problem": None, "wer": ch["issues"][0]["wer"]}]
    assert ch["issues"][0]["wer"] > 0.5 and 0 < ch["wer"] < 1


class DropFirstWordChecker(FakeChecker):
    """Hears what was synthesized, but misses the first word of short lines (Whisper on "Title: The
    Yosemite" heard "The Yosemite", 2026-12-08)."""

    def transcribe(self, audio, sr):
        self.calls += 1
        words = FakeEngine.unit_calls[-1]["text"].split()
        return " ".join(words[1:] if len(words) <= 4 else words)


def test_a_misheard_word_in_a_short_line_passes_and_units_keep_what_was_heard(studio):
    services, manager, tmp_path = studio
    services.studio["asr_check"] = True
    services.checker = DropFirstWordChecker()
    book = book_with(tmp_path, services.store)
    job = services.start_render(book.id, {"voice": "drama3-narrator", "expressiveness": 0, "direction": ""},
                                ["s01"], None)
    job = wait_done(manager, job.id, timeout=60)
    assert job.status == "done", job.message
    assert job.chapters[0]["failed_units"] == 0
    units = services.store.root / "jobs" / job.id / "units" / "s01"
    title = json.loads((units / "s01.title.json").read_text())
    assert title["ok"] and title["errors"] == 1 and title["wer"] > 0.12
    assert title["tts_text"] and title["heard"] == " ".join(title["tts_text"].split()[1:])
    para = json.loads(next(units.glob("s01.p001*.json")).read_text())
    assert para["errors"] == 0 and para["heard"] == para["tts_text"]


def test_the_m4b_grows_after_every_chapter(studio, monkeypatch):
    """A long book is listened to while it renders: the .m4b (title, author, cover, chapter marks)
    is rebuilt as soon as each chapter is packaged, and says it is incomplete until it isn't."""
    from lectern.studio import pipelines

    calls, lock, running, peak = [], threading.Lock(), [0], [0]
    real = pipelines.build_m4b

    def spy(chapters, out, **kw):
        with lock:
            calls.append((len(chapters), kw.get("comment")))
            running[0] += 1
            peak[0] = max(peak[0], running[0])
        try:
            return real(chapters, out, **kw)
        finally:
            with lock:
                running[0] -= 1

    monkeypatch.setattr(pipelines, "build_m4b", spy)
    services, manager, tmp_path = studio
    book = book_with(tmp_path, services.store)
    job = services.start_render(book.id, {"voice": "drama3-narrator", "expressiveness": 0, "direction": ""},
                                ["s01", "s02"], None)
    job = wait_done(manager, job.id, timeout=60)
    assert job.status == "done", job.message
    # Rebuilt in the background after each chapter (coalesced: requests during a rebuild make one more),
    # then once more, synchronously, at the end. A background rebuild that runs once chapter 2 is in place
    # sees the book complete, so it has no comment.
    assert calls[-1] == (2, None) and len(calls) >= 2, calls
    assert all(c in ((1, "Rendering: 1 of 2 chapters"), (2, None)) for c in calls[:-1]), calls
    assert peak[0] == 1                                     # never two builds of the .m4b at once
    m4b = Path(job.output["m4b"])
    tags = json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_format", "-of", "json", str(m4b)],
                                     capture_output=True, text=True).stdout)["format"]["tags"]
    assert tags["title"] == "Test Book" and "comment" not in {k.lower() for k in tags}


def test_the_m4b_never_takes_another_chapters_file_with_the_same_number(studio):
    """Chapter numbers shift when the readable sections change: The Yosemite's Dec 4 test left
    "05 – The Trees of the Valley.m4a", and 05 is now Snow Banners. The .m4b uses the file each
    render recorded for each chapter, not whatever file carries the chapter's number."""
    import numpy as np
    from lectern.studio.assemble import encode_m4a

    services, manager, tmp_path = studio
    book = book_with(tmp_path, services.store)
    folder = tmp_path / "Audiobooks" / "A. Writer – Test Book"
    encode_m4a(np.zeros(16000, np.float32), 16000, folder / "02 – Some Other Chapter.m4a",
               title="Some Other Chapter", album="Test Book", artist="A. Writer")
    job = services.start_render(book.id, {"voice": "drama3-narrator", "expressiveness": 0, "direction": ""},
                                ["s01"], None)
    assert wait_done(manager, job.id, 60).status == "done", job.message
    info = json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_chapters", "-of", "json",
                                      str(folder / "A. Writer – Test Book.m4b")], capture_output=True, text=True).stdout)
    assert [c["tags"]["title"] for c in info["chapters"]] == ["Chapter 1. Snow."]


# ---- passages of whole sentences (passage picker) ---------------------------------------------

P3 = ("When the avalanche started I threw myself on my back. I spread my arms to try to keep from sinking. "
      "On no part of the rush was I buried. This was a fine experience.")
P3_SENTENCES = ["When the avalanche started I threw myself on my back.", "I spread my arms to try to keep from sinking.",
                "On no part of the rush was I buried.", "This was a fine experience."]
PLAIN = {"voice": "drama3-narrator", "expressiveness": 0, "direction": ""}


def _sentence_take(studio, passage, settings=None):
    services, manager, tmp_path = studio
    path = make_epub(tmp_path, [("Chapter 1<br/>Snow", [P1, P3, P2])], name="sentences.epub")
    book = services.store.import_book(path)
    take, job = services.create_take(book.id, {"section_id": "s01", **passage}, settings or PLAIN)
    job = wait_done(manager, job.id)
    assert job.status == "done", job.message
    return services.take(take["id"])


def test_a_take_of_two_sentences_narrates_exactly_them(studio):
    services = studio[0]
    services.aligner = FakeAligner()
    FakeEngine.unit_calls.clear()
    data = _sentence_take(studio, {"start": 1, "end": 2, "start_sentence": 1, "end_sentence": 3})
    expected = " ".join(P3_SENTENCES[1:3])
    assert [c["text"] for c in FakeEngine.unit_calls] == [expected]                 # nothing else was read
    p = data["passage"]
    assert (p["start"], p["end"], p["start_sentence"], p["end_sentence"]) == (1, 2, 1, 3)
    assert p["words"] == len(expected.split())
    [seg] = data["segments"]
    assert seg["paragraph_id"] == "s01.p002" and seg["text"] == expected and seg["text"] in P3
    assert [seg["text"][w["start"]:w["end"]] for w in seg["words"]] == expected.split()
    assert [seg["text"][s["start"]:s["end"]] for s in seg["sentences"]] == P3_SENTENCES[1:3]
    assert data["checks"]["fidelity_ok"] is True


def test_a_take_across_paragraphs_trims_the_first_and_last(studio):
    FakeEngine.unit_calls.clear()
    data = _sentence_take(studio, {"start": 0, "end": 3, "start_sentence": 1, "end_sentence": 1},
                          {"voice": "drama3-narrator", "expressiveness": 85, "direction": ""})
    texts = [s["text"] for s in data["segments"]]
    assert texts == ["In all my mountaineering I have enjoyed only one avalanche ride.", P3,
                     "The wallowing ascent had taken nearly all day, the descent only about a minute."]
    assert [s["paragraph_id"] for s in data["segments"]] == ["s01.p001", "s01.p002", "s01.p003"]
    assert data["passage"]["words"] == sum(len(t.split()) for t in texts)
    # Cues are offsets into the trimmed text, and the words still match the book.
    for seg in data["segments"]:
        assert all(0 <= c["start"] <= c["end"] <= len(seg["text"]) for c in seg["cues"])
    assert data["checks"]["fidelity_ok"] is True
    assert "[with quiet wonder] In all my mountaineering" in FakeEngine.unit_calls[0]["text"]


def test_a_sentence_bound_at_the_paragraph_end_is_the_whole_paragraph(studio):
    data = _sentence_take(studio, {"start": 1, "end": 2, "start_sentence": 0, "end_sentence": 4})
    assert data["passage"]["end_sentence"] is None and data["passage"]["start_sentence"] == 0
    assert [s["text"] for s in data["segments"]] == [P3]


def test_passages_without_sentence_bounds_read_whole_paragraphs_as_before(studio):
    FakeEngine.unit_calls.clear()
    data = _sentence_take(studio, {"start": 0, "end": 2})
    assert [s["text"] for s in data["segments"]] == [P1, P3]
    assert [c["text"] for c in FakeEngine.unit_calls] == [P1, P3]
    p = data["passage"]
    assert (p["start_sentence"], p["end_sentence"]) == (0, None)
    assert p["words"] == len(P1.split()) + len(P3.split())


def test_a_take_job_from_before_sentence_bounds_still_runs(studio):
    """A take queued by an older service (its job payload's passage has no sentence keys) resumes as
    whole paragraphs."""
    services, manager, tmp_path = studio
    book = book_with(tmp_path, services.store)
    take, _job = services.create_take(book.id, {"section_id": "s01", "start": 0, "end": 1}, PLAIN)
    old = {"section_id": "s01", "start": 0, "end": 2, "title": "Ch. 1 · Snow", "words": 41}
    job = manager.submit("take", book.id, {"passage": old, "settings": services.with_pauses(PLAIN)}, take_id=take["id"],
                         book_title=book.title, author=book.author)
    assert wait_done(manager, job.id).status == "done"
    assert [s["text"] for s in services.take(take["id"])["segments"]] == [P1, P2]


@pytest.mark.parametrize("bounds", [{"start_sentence": 2}, {"end_sentence": 5}, {"start_sentence": 1, "end_sentence": 1},
                                    {"start_sentence": -1}])
def test_sentence_bounds_outside_the_passage_are_refused_before_anything_is_queued(studio, bounds):
    services, manager, tmp_path = studio
    book = book_with(tmp_path, services.store)
    with pytest.raises(ValueError):
        services.create_take(book.id, {"section_id": "s01", "start": 0, "end": 1, **bounds}, PLAIN)
    assert manager.jobs() == [] and services.store.book_meta(book.id).get("takes", 0) == 0


def test_word_timings_backfill_a_take_of_sentences(studio):
    services = studio[0]
    services.aligner = None
    data = _sentence_take(studio, {"start": 1, "end": 2, "start_sentence": 2, "end_sentence": None})
    assert data["segments"][0]["words"] == []
    services.aligner = FakeAligner()
    seg = services.align_take(data["id"])["segments"][0]
    assert seg["text"] == " ".join(P3_SENTENCES[2:])
    assert [seg["text"][w["start"]:w["end"]] for w in seg["words"]] == seg["text"].split()


ZH_TAKE = "月亮升起来。他说：“你好！”"


class BrokenAligner(FakeAligner):
    def __init__(self, error: BaseException):
        super().__init__()
        self.error = error

    def align(self, audio, sr, text, language=None):
        self.calls.append(text)
        raise self.error


def _untimed_chinese_take(studio):
    services, manager, tmp_path = studio
    services.aligner = None
    book = book_with(tmp_path, services.store)
    book.language = "zh"
    book.sections[0].paragraphs[0].text = ZH_TAKE
    services.store.save_book(book)
    take, job = services.create_take(book.id, {"section_id": "s01", "start": 0, "end": 1}, PLAIN)
    job = wait_done(manager, job.id)
    assert job.status == "done", job.message
    path, = (services.store.take_dir(take["id"]) / "units").glob("*.json")
    return take["id"], path


def test_align_take_times_again_what_the_old_mapper_left_empty(studio):
    services = studio[0]
    take_id, path = _untimed_chinese_take(studio)
    meta = json.loads(path.read_text())
    meta["word_times"] = []
    meta.pop("timing_rev", None)
    path.write_text(json.dumps(meta, ensure_ascii=False))
    services.aligner = FakeAligner()
    seg, = services.align_take(take_id)["segments"]
    assert [seg["text"][w["start"]:w["end"]] for w in seg["words"]] == list("月亮升起来他说你好")
    assert json.loads(path.read_text())["timing_rev"] == TIMING_REV
    services.align_take(take_id)
    assert len(services.aligner.calls) == 1


def test_align_take_leaves_a_unit_the_aligner_fails_on_untimed(studio, caplog):
    services = studio[0]
    take_id, path = _untimed_chinese_take(studio)
    services.aligner = BrokenAligner(ImportError(f"cannot time {ZH_TAKE}"))
    with caplog.at_level(logging.WARNING):
        take = services.align_take(take_id)
    assert take["status"] == "done" and take["segments"][0]["words"] == []
    meta = json.loads(path.read_text())
    assert meta["word_times"] is None and "timing_rev" not in meta
    ours = [r.getMessage() for r in caplog.records if r.name.startswith("lectern.studio")]
    assert any("ImportError" in m and "s01.p001#0" in m for m in ours) and not any("月亮" in m for m in ours)


def test_a_take_needs_timing_until_every_part_of_it_was_timed(studio):
    """By the service's own rule for each narrated part: not by the words in the answer, where one part left out of a long
    paragraph is hard to see, and one that this mapper found little in looks untimed."""
    services, manager, tmp_path = studio
    services.aligner = FakeAligner()
    book = services.store.import_book(make_epub(tmp_path, [("Chapter 1<br/>Snow", [" ".join([P1] * 12)])]))
    take, job = services.create_take(book.id, {"section_id": "s01", "start": 0, "end": 1}, PLAIN)
    assert services.takes(book.id, untimed=True) == []                          # not while it is made
    assert wait_done(manager, job.id).status == "done"
    paths = sorted((services.store.take_dir(take["id"]) / "units").glob("*.json"))
    assert len(paths) == 2 and services.takes(book.id, untimed=True) == []

    def rewrite(path, **timing):
        meta = json.loads(path.read_text())
        meta.pop("timing_rev", None)
        path.write_text(json.dumps({**meta, **timing}))
    rewrite(paths[-1], word_times=None)
    assert [t["id"] for t in services.takes(book.id, untimed=True)] == [take["id"]]
    services.aligner = BrokenAligner(ImportError("no aligner"))
    assert services.align_take(take["id"])["untimed"] == 1
    assert [t["id"] for t in services.takes(book.id, untimed=True)] == [take["id"]]
    services.aligner = FakeAligner()
    assert services.align_take(take["id"])["untimed"] == 0 and len(services.aligner.calls) == 1
    rewrite(paths[0], word_times=[], timing_rev=TIMING_REV)                     # tried by this mapper: nothing more to get
    assert services.takes(book.id, untimed=True) == []
    rewrite(paths[0], word_times=[])                                            # left empty by the old one
    assert [t["id"] for t in services.takes(book.id, untimed=True)] == [take["id"]]
    services.store.delete_book(book.id)                                         # nothing to time it with
    assert services.takes(book.id, untimed=True) == []


def test_align_take_lets_runtime_control_errors_through(studio):
    services = studio[0]
    take_id, _path = _untimed_chinese_take(studio)
    services.aligner = BrokenAligner(ModelUnavailable("no aligner model"))
    with pytest.raises(ModelUnavailable):
        services.align_take(take_id)


def test_a_paragraph_without_letters_or_digits_is_not_sent_to_the_aligner(studio):
    services, manager, tmp_path = studio
    services.aligner = FakeAligner()
    book = book_with(tmp_path, services.store)
    book.sections[0].paragraphs[0].text = "* * *"
    services.store.save_book(book)
    take, job = services.create_take(book.id, {"section_id": "s01", "start": 0, "end": 2}, PLAIN)
    job = wait_done(manager, job.id)
    assert job.status == "done", job.message
    assert services.aligner.calls == [book.sections[0].paragraphs[1].text]


def test_a_failed_align_while_narrating_logs_no_text(studio, caplog):
    services, manager, tmp_path = studio
    services.aligner = BrokenAligner(ImportError(f"cannot time {ZH_TAKE}"))
    book = book_with(tmp_path, services.store)
    book.sections[0].paragraphs[0].text = ZH_TAKE
    services.store.save_book(book)
    with caplog.at_level(logging.WARNING):
        _take, job = services.create_take(book.id, {"section_id": "s01", "start": 0, "end": 1}, PLAIN)
        job = wait_done(manager, job.id)
    assert job.status == "done", job.message
    ours = [r.getMessage() for r in caplog.records if r.name.startswith("lectern.studio")]
    assert any("ImportError" in m and "s01.p001#0" in m for m in ours) and not any("月亮" in m for m in ours)


# ---- renders package in the background (2026-12-09-fast-packaging-design.md) --------------------

def _hold_packaging(monkeypatch, name_prefix, *, fail_once=None):
    """Holds the packaging of chapter files whose name starts with `name_prefix` until `gate` is set
    (then, with `fail_once`, the first such call fails); the others are packaged as usual."""
    from lectern.studio import pipelines

    started, gate, calls, real = threading.Event(), threading.Event(), [], pipelines.package_chapter_file

    def spy(paths, gaps, out, **kw):
        name = Path(out).name
        calls.append(name)
        if name.startswith(name_prefix):
            started.set()
            if not gate.wait(20):
                raise RuntimeError("the gate was never opened")
            if fail_once is not None and sum(1 for c in calls if c.startswith(name_prefix)) == 1:
                raise RuntimeError(fail_once)
        return real(paths, gaps, out, **kw)

    monkeypatch.setattr(pipelines, "package_chapter_file", spy)
    return started, gate, calls


def _waited(event: threading.Event, what: str, missed: list[str]) -> None:
    """A test hook's bounded wait. It runs on the job's or a pool thread, where a raise may be swallowed, so a
    timeout is also noted in `missed` (the test asserts it empty): the test never goes on in a simpler order."""
    if not event.wait(20):
        missed.append(what)
        raise AssertionError(f"timed out waiting until {what}")


def test_narration_goes_on_while_a_chapter_is_packaged(studio, monkeypatch):
    services, manager, tmp_path = studio
    started, gate, _ = _hold_packaging(monkeypatch, "01")
    book = book_with(tmp_path, services.store)
    before = len(FakeEngine.unit_calls)
    job = services.start_render(book.id, PLAIN, None, None)
    assert started.wait(20)
    deadline = time.monotonic() + 20       # chapter 2 is narrated while chapter 1 is held
    while not any(c["text"].startswith("Chapter 2") for c in FakeEngine.unit_calls[before:]):
        assert time.monotonic() < deadline
        time.sleep(0.02)
    ch = manager.job(job.id).chapters[0]
    assert (ch["status"], ch["progress"]) == ("running", 1.0)
    assert services.package_record(job.id, "s01") is None
    gate.set()
    job = wait_done(manager, job.id, 60)
    assert job.status == "done", job.message
    assert [c["status"] for c in job.chapters] == ["done", "done"]
    assert all(Path(c["file"]).exists() and services.package_record(job.id, c["section_id"]) for c in job.chapters)


def test_a_chapter_is_marked_done_only_after_its_file_and_record(studio, monkeypatch):
    services, manager, tmp_path = studio
    folder = tmp_path / "Audiobooks" / "A. Writer – Test Book"
    names = {"s01": "01 – Snow.m4a", "s02": "02 – Rain.m4a"}
    seen, problems, real = [], [], services.write_package_record

    def spy(job_id, section_id, *a, **kw):          # a pool thread: note problems, never raise
        seen.append(section_id)
        ch = next(c for c in manager.job(job_id).chapters if c["section_id"] == section_id)
        if not (folder / names[section_id]).exists() or ch["status"] == "done":
            problems.append((section_id, ch["status"]))
        return real(job_id, section_id, *a, **kw)

    monkeypatch.setattr(services, "write_package_record", spy)
    book = book_with(tmp_path, services.store)
    job = wait_done(manager, services.start_render(book.id, PLAIN, None, None).id, 60)
    assert problems == []
    assert sorted(seen) == ["s01", "s02"] and job.status == "done", job.message


def test_a_background_packaging_failure_fails_the_render_and_resume_finishes_it(studio, monkeypatch):
    services, manager, tmp_path = studio
    started, gate, _ = _hold_packaging(monkeypatch, "01", fail_once="ffmpeg failed: boom")
    gate.set()
    book = book_with(tmp_path, services.store)
    before = len(FakeEngine.unit_calls)
    job = wait_done(manager, services.start_render(book.id, PLAIN, None, None).id, 60)
    assert job.status == "failed" and job.message.startswith("PackagingFailed") and "boom" in job.message
    assert any("Packaging chapter 1 (s01) failed" in e["text"] for e in job.events)
    manager.resume(job.id)
    job = wait_done(manager, job.id, 60)
    assert job.status == "done", job.message
    assert [c["status"] for c in job.chapters] == ["done", "done"]
    assert len(FakeEngine.unit_calls) - before == 6             # every unit narrated once
    assert services.package_record(job.id, "s01")["loudness"]["method"] == "bs1770"


@pytest.mark.parametrize("locked", ["output folder", "book folder"])
def test_a_background_packaging_failure_names_no_title_or_path(studio, caplog, locked):
    """Invariant 4. The output folder can't be written: the OSError names the book's folder (author – title). The
    book's folder can't: ffmpeg names the chapter's file. Neither reaches the job's message, its events or the log."""
    services, manager, tmp_path = studio
    caplog.set_level(logging.DEBUG)
    epub = make_epub(tmp_path, [("Chapter 1<br/>Secret Snow", [P1]), ("Chapter 2<br/>Secret Rain", [P2])],
                     title="Secret Title", author="Secret Author", name="secret.epub")
    book = services.store.import_book(epub)
    output = tmp_path / "Audiobooks"
    lock = output if locked == "output folder" else output / "Secret Author – Secret Title"
    lock.mkdir(parents=True)
    lock.chmod(0o500)
    try:
        job = wait_done(manager, services.start_render(book.id, PLAIN, None, None).id, 60)
    finally:
        lock.chmod(0o700)
    assert job.status == "failed" and job.message.startswith("PackagingFailed: Packaging chapter"), job.message
    assert "Permission denied" in job.message
    for text in [job.message, *(e["text"] for e in job.events), caplog.text]:
        assert "Secret" not in text and str(tmp_path) not in text, text


def test_resume_packages_a_narrated_chapter_that_was_never_packaged(studio):
    services, manager, tmp_path = studio
    book = book_with(tmp_path, services.store)
    job = wait_done(manager, services.start_render(book.id, PLAIN, None, None).id, 60)
    assert job.status == "done", job.message
    path = Path(job.chapters[0]["file"])
    # the state a crash leaves: hand-off recorded, no file, no record, chapter running, book not finished
    path.unlink()
    (services.store.root / "jobs" / job.id / "package" / "s01.json").unlink()
    job.chapters[0] = {k: v for k, v in job.chapters[0].items() if k not in ("file", "finished_at")} | {"status": "running"}
    job.done.remove("package:m4b")
    job.status, job.pause_reason = "paused", "user"
    calls = len(FakeEngine.unit_calls)
    manager.resume(job.id)
    job = wait_done(manager, job.id, 60)
    assert job.status == "done", job.message
    assert job.chapters[0]["status"] == "done" and path.exists()
    assert services.package_record(job.id, "s01")["encoding"] == audio_encoding()
    assert len(FakeEngine.unit_calls) == calls
    marks = json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_chapters", "-of", "json", job.output["m4b"]],
                                      capture_output=True, text=True).stdout)["chapters"]
    assert len(marks) == 2


def test_deleting_a_book_waits_for_its_background_packaging(studio, monkeypatch):
    """The chapter held in the background writes its record before the job is forgotten (a delete that did not
    wait would forget it first, and the late record would bring the job's folder back)."""
    services, manager, tmp_path = studio
    started, gate, _ = _hold_packaging(monkeypatch, "01")
    order, real_record, real_forget = [], services.write_package_record, manager.forget
    monkeypatch.setattr(services, "write_package_record",
                        lambda jid, sid, *a, **kw: (order.append(f"record {sid}"), real_record(jid, sid, *a, **kw))[1])
    monkeypatch.setattr(manager, "forget", lambda jid: (order.append("forget"), real_forget(jid))[1])
    book = book_with(tmp_path, services.store)
    job = services.start_render(book.id, PLAIN, None, None)
    assert started.wait(20)
    opener = threading.Timer(0.4, gate.set)     # late enough that a delete that doesn't wait forgets first
    opener.start()
    try:
        services.delete_book(book.id)
    finally:
        opener.cancel()
        gate.set()
    assert order[:2] == ["record s01", "forget"], order
    assert not (services.store.root / "jobs" / job.id).exists()


def test_a_chapter_failing_after_the_last_check_fails_the_render_and_resume_finishes_it(studio, monkeypatch):
    """Chapter 2's packaging fails just after package:m4b checked for failures, and is still being reported
    while that step hands chapter 2 out again (and gets its task back): the job fails, never finishes with
    chapter 2 unpackaged; Resume packages it."""
    services, manager, tmp_path = studio
    _started, gate, _ = _hold_packaging(monkeypatch, "02", fail_once="ffmpeg failed: boom")
    render, pool = manager.pipelines["render"], services.package_pool()
    stored, handed, missed = threading.Event(), threading.Event(), []
    real_raise, real_event, real_wait = render._raise_failures, manager._event, pool.wait

    def raise_failures(job_id):                     # the job thread, at the start of every step
        real_raise(job_id)
        if "package:s02" in manager.job(job_id).done and not gate.is_set():    # package:m4b's first check
            gate.set()                  # chapter 2's packaging fails now ...
            _waited(stored, "chapter 2's failure is kept", missed)     # ... before the step hands chapter 2 out

    def event(job, text, **kw):
        if text.startswith("Packaging chapter 2") and not handed.is_set():
            stored.set()
            # its task is still running while package:m4b hands chapter 2 out
            _waited(handed, "package:m4b hands chapter 2 out", missed)
        return real_event(job, text, **kw)

    def wait(job_id, timeout=None):
        handed.set()
        return real_wait(job_id, timeout)

    monkeypatch.setattr(render, "_raise_failures", raise_failures)
    monkeypatch.setattr(manager, "_event", event)
    monkeypatch.setattr(pool, "wait", wait)
    book = book_with(tmp_path, services.store)
    before = len(FakeEngine.unit_calls)
    job = wait_done(manager, services.start_render(book.id, PLAIN, None, None).id, 60)
    assert not missed, missed
    assert job.status == "failed" and "Packaging chapter 2 (s02) failed" in job.message, (job.status, job.message)
    manager.resume(job.id)
    job = wait_done(manager, job.id, 60)
    assert job.status == "done", job.message
    assert [c["status"] for c in job.chapters] == ["done", "done"]
    assert len(FakeEngine.unit_calls) - before == 6             # every unit narrated once


def test_a_chapter_left_unpackaged_fails_the_render_and_resume_finishes_it(studio, monkeypatch):
    """Paused while chapter 1 is packaged; its packaging fails while the job is paused and is still being
    reported when Resume hands chapter 1 out again (the same task comes back, its failure already cleared by
    the new run): package:m4b finds chapter 1 not packaged and fails the job; Resume then packages it."""
    services, manager, tmp_path = studio
    _started, gate, _ = _hold_packaging(monkeypatch, "01", fail_once="ffmpeg failed: boom")
    render, pool = manager.pipelines["render"], services.package_pool()
    pausing, stored, released, missed = [], threading.Event(), threading.Event(), []
    real_raise, real_event, real_wait = render._raise_failures, manager._event, pool.wait

    def raise_failures(job_id):                     # the job thread, at the start of every step
        real_raise(job_id)
        if "package:s01" in manager.job(job_id).done and not pausing:          # chapter 2's first step
            pausing.append(job_id)
            manager.pause(job_id)                   # the job pauses after this step

    def event(job, text, **kw):
        if text.startswith("Packaging chapter 1") and not released.is_set():
            stored.set()
            # still being reported when Resume hands chapter 1 out again
            _waited(released, "Resume hands chapter 1 out again", missed)
        return real_event(job, text, **kw)

    def wait(job_id, timeout=None):
        released.set()
        return real_wait(job_id, timeout)

    monkeypatch.setattr(render, "_raise_failures", raise_failures)
    monkeypatch.setattr(manager, "_event", event)
    monkeypatch.setattr(pool, "wait", wait)
    book = book_with(tmp_path, services.store)
    before = len(FakeEngine.unit_calls)
    job = wait_done(manager, services.start_render(book.id, PLAIN, None, None).id, 60)
    assert job.status == "paused", (job.status, job.message)
    gate.set()                                      # chapter 1's packaging fails while the job is paused
    assert stored.wait(20)
    manager.resume(job.id)
    job = wait_done(manager, job.id, 60)
    assert not missed, missed
    assert job.status == "failed" and "Chapter 1 (s01) was not packaged" in job.message, (job.status, job.message)
    manager.resume(job.id)
    job = wait_done(manager, job.id, 60)
    assert job.status == "done", job.message
    assert [c["status"] for c in job.chapters] == ["done", "done"]
    assert len(FakeEngine.unit_calls) - before == 6             # every unit narrated once
