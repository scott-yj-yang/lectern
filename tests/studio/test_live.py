"""Live reading (live-reading round): any chapter read aloud on demand with Drama 3, on the
interactive lane like OpenReader, with every sentence's time in the piece it returns."""

from __future__ import annotations

import base64
import logging

import pytest
from conftest import FakeEngine

from lectern.studio.live import live_piece
from lectern.studio.textmodel import Paragraph, Section

from .test_api_studio import P1, P2, _import, _wait_job, api  # noqa: F401 (fixture)


def _base(book):
    return f"/studio/books/{book['id']}/sections"


def _sentences(c, book, sid="s01"):
    return {p["id"]: p for p in c.get(f"{_base(book)}/{sid}").json()["paragraphs"]}


# ---- POST …/live --------------------------------------------------------------------------

def test_a_paragraph_is_read_with_the_time_of_each_sentence(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    r = c.post(f"{_base(book)}/s01/live", json={"paragraph_id": "s01.p001"})
    assert r.status_code == 200, r.text
    live = r.json()
    assert set(live) == {"key", "section_id", "paragraph_id", "start_sentence", "end_sentence", "voice", "cached",
                         "format", "duration_s", "pause_after_s", "sentences", "audio"}
    assert (live["section_id"], live["paragraph_id"], live["start_sentence"], live["end_sentence"]) == ("s01", "s01.p001", 0, 2)
    assert live["voice"] == "drama3-narrator" and live["cached"] is False and live["format"] == "mp3"
    spans = _sentences(c, book)["s01.p001"]["sentences"]
    assert [[s["start"], s["end"]] for s in live["sentences"]] == spans
    t = [(s["t0"], s["t1"]) for s in live["sentences"]]
    assert 0 <= t[0][0] < t[0][1] < t[1][0] < t[1][1] <= live["duration_s"]
    assert live["duration_s"] == pytest.approx(t[1][1] + live["pause_after_s"], abs=0.08)
    audio = base64.b64decode(live["audio"])
    assert audio[:3] == b"ID3" or audio[0] == 0xFF                     # an MP3 stream
    assert len(live["key"]) == 64
    # One call, each sentence its own piece: the book's words, nothing added (no cues, no LLM).
    assert [call["pieces"] for call in FakeEngine.piece_calls] == [[P1[:P1.index(" In all")], P1[P1.index("In all"):]]]
    assert FakeEngine.piece_calls[0]["sentence_pause_s"] == pytest.approx(0.6)


def test_the_same_piece_again_comes_from_the_audio_cache(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    body = {"paragraph_id": "s01.p002", "start_sentence": 1}
    first = c.post(f"{_base(book)}/s01/live", json=body).json()
    again = c.post(f"{_base(book)}/s01/live", json=body).json()
    assert again["cached"] is True and len(FakeEngine.piece_calls) == 1
    assert {k: v for k, v in again.items() if k != "cached"} == {k: v for k, v in first.items() if k != "cached"}
    assert list((tmp_path / "cache").glob("*/*.bin"))                  # the OpenReader cache, keyed by hash


def test_a_range_of_sentences(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    r = c.post(f"{_base(book)}/s01/live", json={"paragraph_id": "s01.p002", "start_sentence": 1, "end_sentence": 2}).json()
    assert (r["start_sentence"], r["end_sentence"]) == (1, 2)
    assert [[s["start"], s["end"]] for s in r["sentences"]] == _sentences(c, book)["s01.p002"]["sentences"][1:]
    assert FakeEngine.piece_calls[-1]["pieces"] == ["This was a fine experience."]
    r = c.post(f"{_base(book)}/s01/live", json={"paragraph_id": "s01.p002", "start_sentence": 0, "end_sentence": 1}).json()
    assert r["pause_after_s"] == pytest.approx(0.6)                    # the sentence pause inside a paragraph


def test_the_spoken_title(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    r = c.post(f"{_base(book)}/s01/live", json={"paragraph_id": "s01.title"})
    assert r.status_code == 200, r.text
    live = r.json()
    assert FakeEngine.piece_calls[-1]["pieces"] == ["Chapter 1. Snow."]
    assert [(s["start"], s["end"]) for s in live["sentences"]] == [(0, len("Chapter 1. Snow."))]
    assert live["pause_after_s"] == pytest.approx(1.8)                 # the pause a render leaves after the title


def test_bad_requests(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    base = _base(book)
    assert c.post(f"{base}/s01/live", json={"paragraph_id": "s01.p999"}).status_code == 404
    assert c.post(f"{base}/s99/live", json={"paragraph_id": "s99.p001"}).status_code == 404
    assert c.post("/studio/books/b_nope/sections/s01/live", json={"paragraph_id": "s01.p001"}).status_code == 404
    assert c.post(f"{base}/s01/live", json={"paragraph_id": "s02.p001"}).status_code == 404   # another chapter's
    for bad in ({"start_sentence": 2}, {"start_sentence": 1, "end_sentence": 1}, {"end_sentence": 3}):
        r = c.post(f"{base}/s01/live", json={"paragraph_id": "s01.p001", **bad})
        assert r.status_code == 400, bad
    r = c.post(f"{base}/s01/live", json={"paragraph_id": "s01.p001", "voice": "nobody"})
    assert r.status_code == 400 and "voice" in r.json()["error"]["message"]
    assert c.post(f"{base}/s01/live", json={"paragraph_id": "s01.p001"},
                  headers={"tailscale-user-login": "owner@example.com"}).status_code == 403   # the Zotero key, remotely
    assert FakeEngine.piece_calls == []


def test_the_books_voice_is_its_last_render_or_take(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    base = _base(book)
    assert c.post(f"{base}/s01/live", json={"paragraph_id": "s01.p001"}).json()["voice"] == "drama3-narrator"
    job = c.post(f"/studio/books/{book['id']}/renders",
                 json={"sections": ["s02"], "settings": {"voice": "drama3-2008", "expressiveness": 0}}).json()
    assert _wait_job(c, job["id"], timeout=60)["status"] == "done"
    assert c.post(f"{base}/s01/live", json={"paragraph_id": "s01.p001"}).json()["voice"] == "drama3-2008"
    take = c.post(f"/studio/books/{book['id']}/takes",
                  json={"passage": {"section_id": "s01", "start": 0, "end": 1},
                        "settings": {"voice": "drama3-2009", "expressiveness": 0}}).json()
    assert _wait_job(c, take["id"], timeout=60)["status"] == "done"
    assert c.post(f"{base}/s01/live", json={"paragraph_id": "s01.p001"}).json()["voice"] == "drama3-2009"
    r = c.post(f"{base}/s01/live", json={"paragraph_id": "s01.p001", "voice": "drama3-2005"}).json()
    assert r["voice"] == "drama3-2005" and r["key"] != c.post(f"{base}/s01/live", json={"paragraph_id": "s01.p001"}).json()["key"]


def test_it_runs_on_the_interactive_lane_and_frees_the_llm_first(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    runtime, services = c.app.state.runtime, c.app.state.studio
    c.post("/admin/unload", json={})
    manager = services.manager
    services.llm.loaded, manager._llm_ours = True, True                # a render's LLM is loaded
    before = runtime.stats.get("loads:drama3-bf16", 0)
    r = c.post(f"{_base(book)}/s01/live", json={"paragraph_id": "s01.p001"})
    assert r.status_code == 200, r.text
    assert services.llm.loaded is False and manager._llm_ours is False   # the memory-yield hook let it go
    assert runtime.stats["loads:drama3-bf16"] == before + 1
    assert runtime.interactive_idle_s() < 5                             # renders now wait out the hold-off


def test_logs_carry_no_book_text(api, caplog):
    c, tmp_path = api
    book = _import(c, tmp_path)
    with caplog.at_level(logging.DEBUG, logger="lectern"):
        assert c.post(f"{_base(book)}/s01/live", json={"paragraph_id": "s01.p001"}).status_code == 200
    logged = "\n".join(r.getMessage() for r in caplog.records)
    assert "live" in logged and "avalanche" not in logged.lower() and "Yosemite" not in logged


def test_a_paragraph_with_nothing_to_say_is_silence(api, tmp_path):
    c, _ = api
    from .conftest import make_epub

    path = make_epub(tmp_path, [("Chapter 1<br/>Snow", [P1, "* * *", P2])], name="breaks.epub")
    book = c.post("/studio/books", json={"path": str(path)}).json()
    r = c.post(f"{_base(book)}/s01/live", json={"paragraph_id": "s01.p002"})
    assert r.status_code == 200, r.text
    live = r.json()
    assert FakeEngine.piece_calls == [] and live["duration_s"] == pytest.approx(live["pause_after_s"], abs=0.05)


# ---- pauses between pieces, as a render leaves them ------------------------------------------

def _section() -> Section:
    paras = [Paragraph("s01.p001", "text", P1), Paragraph("s01.p002", "subheading", "Avalanches"),
             Paragraph("s01.p003", "text", P2)]
    return Section("s01", 0, "Chapter 1", "Snow", "chapter", True, None, paras)


def test_the_pause_after_a_piece():
    s = _section()
    pause = dict(sentence_pause_s=0.6, paragraph_pause_s=0.75)
    assert live_piece(s, "s01.title", 0, None, **pause).pause_after_s == 1.8
    assert live_piece(s, "s01.p001", 0, 1, **pause).pause_after_s == 0.6       # more of the paragraph follows
    assert live_piece(s, "s01.p001", 1, None, **pause).pause_after_s == 1.2    # a subheading follows
    assert live_piece(s, "s01.p002", 0, None, **pause).pause_after_s == 1.2    # after a subheading (as a render)
    assert live_piece(s, "s01.p003", 0, 1, **pause).pause_after_s == 0.6
    assert live_piece(s, "s01.p003", 0, None, **pause).pause_after_s == 2.5    # the chapter's end


def test_live_pauses_are_the_pauses_a_render_leaves():
    from lectern.studio import live, pipelines

    for name in ("GAP_AFTER_TITLE", "GAP_BEFORE_HEADING", "GAP_AFTER_HEADING", "GAP_CHAPTER_END"):
        assert getattr(live, name) == getattr(pipelines, name), name


def test_a_piece_is_the_books_words():
    s = _section()
    piece = live_piece(s, "s01.p002", 0, None, sentence_pause_s=0.6, paragraph_pause_s=0.75)
    assert piece.texts == ["Avalanches."] and piece.spans == [(0, len("Avalanches"))]   # a heading ends like one
    piece = live_piece(s, "s01.p001", 0, None, sentence_pause_s=0.6, paragraph_pause_s=0.75)
    assert " ".join(piece.texts) == P1
    with pytest.raises(KeyError):
        live_piece(s, "s01.p009", 0, None, sentence_pause_s=0.6, paragraph_pause_s=0.75)
    with pytest.raises(ValueError):
        live_piece(s, "s01.p001", 0, 5, sentence_pause_s=0.6, paragraph_pause_s=0.75)


def test_book_brackets_are_read_as_text():
    s = Section("s01", 0, "", "T", "chapter", True, None, [Paragraph("s01.p001", "text", "He wrote [sic] it down.")])
    from lectern.studio.live import spoken_pieces

    piece = live_piece(s, "s01.p001", 0, None, sentence_pause_s=0.6, paragraph_pause_s=0.75)
    assert spoken_pieces(piece, lambda t: t) == ["He wrote (sic) it down."]   # never a cue
