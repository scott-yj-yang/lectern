"""Time estimates: one narration pace a language (results/NARRATION_PACE.md), a book's own once enough of it is finished,
and the render queue's start and finish times."""

from __future__ import annotations

import time

import pytest

from lectern.studio.jobs import JobRecord
from lectern.studio.textmodel import HAN_PER_MINUTE, WORDS_PER_MINUTE, Paragraph, Section, measured_pace

from .test_api_studio import P1, _import, _wait_job, api  # noqa: F401 (fixture)
from .conftest import make_epub

HAN = "落日映在水面。山间微风吹过松林，小船慢慢靠岸。"     # 20 characters


def section(*texts, sid="s01", include=True) -> Section:
    return Section(sid, 1, "", sid, "chapter", include, None, [Paragraph(f"{sid}.{i}", "text", t) for i, t in enumerate(texts)])


def test_one_pace_a_language():
    assert (WORDS_PER_MINUTE, HAN_PER_MINUTE) == (117, 183)
    assert section("word " * 234).est_audio_s == 120.0
    assert section("山" * 366).est_audio_s == 120.0
    assert section("山" * 183 + " word" * 117).est_audio_s == 120.0                # mixed text by its parts
    assert section("山" * 183 + " word" * 117).words == 300


def test_a_books_own_pace_once_ten_minutes_of_it_are_finished():
    sections = [section("word " * 1170, sid="s01"), section("word " * 1170, sid="s02")]     # ten minutes each
    assert measured_pace(sections, {}) == 1.0
    assert measured_pace(sections, {"s01": 660.0}) == pytest.approx(1.1)
    assert measured_pace(sections, {"s01": 660.0, "s02": 540.0}) == pytest.approx(1.0)
    assert measured_pace(sections, {"s01": None, "gone": 9.0}) == 1.0
    assert measured_pace([section("word " * 1000, sid="s01")], {"s01": 900.0}) == 1.0       # too little to go by


def test_a_books_estimate_follows_its_language_and_its_finished_chapters(api, monkeypatch):  # noqa: F811
    c, tmp_path = api
    book = _import(c, tmp_path)
    words = sum(s["words"] for s in book["sections"])
    assert book["est_audio_s"] == pytest.approx(words / 117 * 60, abs=0.2)
    path = make_epub(tmp_path, [("第一章", [HAN * 5])], title="Chinese", name="zh.epub")
    chinese = c.post("/studio/books", json={"path": str(path)}).json()
    assert chinese["text_language"] == "chinese" and chinese["words_included"] == 100
    assert chinese["est_audio_s"] == chinese["sections"][0]["est_audio_s"] == pytest.approx(100 / 183 * 60, abs=0.1)

    services = c.app.state.studio
    monkeypatch.setattr("lectern.studio.textmodel.MIN_MEASURED_S", 1)
    first = book["sections"][0]
    monkeypatch.setattr(services, "section_states", lambda _bid: ({first["id"]: {"duration_s": 2 * first["est_audio_s"]}}, {}))
    again = c.get(f"/studio/books/{book['id']}").json()
    assert again["est_audio_s"] == pytest.approx(2 * book["est_audio_s"], abs=0.2)
    assert again["sections"][1]["est_audio_s"] == pytest.approx(2 * book["sections"][1]["est_audio_s"], abs=0.1)


def _narrated(services, book_id: str, words: int, seconds: float) -> None:
    job = JobRecord(id=f"j_{book_id}_{words}", kind="render", book_id=book_id, payload={}, status="done",
                    stats={"narrate_words": words, "narrate_s": seconds})
    services.manager._jobs[job.id] = job


def test_the_queue_goes_by_each_language_as_it_was_measured(api):  # noqa: F811
    c, tmp_path = api
    english = _import(c, tmp_path)
    path = make_epub(tmp_path, [("第一章", [HAN * 5])], title="Chinese", name="zh.epub")
    chinese = c.post("/studio/books", json={"path": str(path)}).json()
    services = c.app.state.studio
    guess = {lang: services.seconds_per_word(lang) for lang in ("english", "chinese")}
    assert guess["english"] / guess["chinese"] == pytest.approx(183 / 117, rel=0.05)          # characters go faster
    _narrated(services, english["id"], 1000, 400.0)
    assert services.seconds_per_word("chinese") == guess["chinese"]                          # says nothing of Chinese
    assert services.seconds_per_word("english") == pytest.approx(0.4 * 1.07)
    _narrated(services, chinese["id"], 1000, 200.0)
    assert services.seconds_per_word("chinese") == pytest.approx(0.2 * 1.07)
    assert services.seconds_per_word() == pytest.approx(0.3 * 1.07)                          # what an older app reads
    view = services.queue_view()                                                             # and this one
    assert view["seconds_per_word"] == pytest.approx(0.3 * 1.07, abs=1e-3)
    assert view["seconds_per_word_in"] == {"english": pytest.approx(0.4 * 1.07, abs=1e-3), "chinese": pytest.approx(0.2 * 1.07, abs=1e-3)}
    c.post("/studio/queue/hold")
    for book in (english, chinese):
        c.post(f"/studio/books/{book['id']}/renders", json={"settings": {"expressiveness": 0}})
    jobs = c.get("/studio/queue").json()["jobs"]
    enrich = [j["words"] / 60 + 60 for j in jobs]
    assert [j["est_remaining_s"] - e for j, e in zip(jobs, enrich)] == [
        pytest.approx(j["words"] * s * 1.07, abs=1) for j, s in zip(jobs, (0.4, 0.2))]
