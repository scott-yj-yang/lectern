"""`lectern studio sample` makes one take per expressiveness value and writes an HTML page
(enriched text with cue pills, audio players, checks) into results/audiobook-samples/."""

from __future__ import annotations

import pytest

from lectern import cli

TEXT = "Few Yosemite visitors ever see snow avalanches. The descent took only about a minute."


def fake_api(calls):
    takes = {}

    def api(method, path, body=None, timeout=30):
        calls.append((method, path, body))
        if method == "POST" and path.endswith("/takes"):
            n = len(takes) + 1
            tid = f"t_x_{n:03d}"
            takes[tid] = {"id": tid, "book_id": "b_x", "number": n, "status": "done", "settings": body["settings"],
                          "passage": {"section_id": "s05", "start": 0, "end": 1, "title": "Ch. 3 · A Ride", "words": 14},
                          "duration_s": 6.2, "audio_url": f"/studio/takes/{tid}/audio",
                          "segments": [{"paragraph_id": "s05.p001", "kind": "text", "start_s": 0, "end_s": 6.2,
                                        "text": TEXT, "cues": [{"kind": "point", "name": "pause", "start": 48, "end": 48}]}],
                          "checks": {"fidelity_ok": True, "cues": 1, "cues_per_1000": 71.4, "wer": 0.0}}
            return 200, {"id": f"j{n}", "take_id": tid, "status": "queued", "phase": "enrich", "progress": 0}
        if method == "GET" and path.startswith("/studio/jobs/"):
            return 200, {"id": path.rsplit("/", 1)[1], "status": "done", "phase": "package", "progress": 1.0,
                         "current": "", "message": None}
        if method == "GET" and path.endswith("/audio"):
            return 200, b"\x00\x00\x00\x18ftypM4A fake"
        if method == "GET" and path.startswith("/studio/takes/"):
            return 200, takes[path.rsplit("/", 1)[1]]
        return 404, {"error": {"message": "not found"}}
    return api


def test_sample_report(tmp_path, monkeypatch):
    calls = []
    monkeypatch.setattr(cli, "api", fake_api(calls))
    monkeypatch.setattr(cli, "SAMPLES_DIR", tmp_path / "samples")
    monkeypatch.setattr(cli, "POLL_S", 0)
    old = tmp_path / "samples" / "20260101-000000-s05-p0-1"      # same passage: superseded
    other = tmp_path / "samples" / "20260101-000000-s03-p2-3"    # another passage: stays
    old.mkdir(parents=True)
    other.mkdir(parents=True)
    rc = cli.main(["studio", "sample", "b_x", "--section", "S05", "--paras", "0:1", "--expr", "0,35,60,85",
                   "--direction", "Calm."])
    assert rc == 0
    posts = [b for m, p, b in calls if m == "POST"]
    assert [b["settings"]["expressiveness"] for b in posts] == [0, 35, 60, 85]
    assert posts[0]["passage"] == {"section_id": "s05", "start": 0, "end": 1}
    runs = [d for d in (tmp_path / "samples").iterdir() if d.name not in ("_archive", other.name)]
    assert len(runs) == 1 and runs[0].name.endswith("-s05-p0-1")
    assert (tmp_path / "samples" / "_archive" / old.name).exists() and other.exists()
    page = (runs[0] / "index.html").read_text()
    assert page.count("<audio") == 4
    for value in ("Expressiveness 0", "Expressiveness 35", "Expressiveness 60", "Expressiveness 85"):
        assert value in page
    assert "class='cue point'" in page and len(list(runs[0].glob("*.m4a"))) == 4
    assert "voice None" not in page and "voice default narrator" in page


def test_parse_paras():
    assert cli._parse_paras("0:1") == (0, 1)
    assert cli._parse_paras("3") == (3, 4)


def _seg(text: str, *words: str) -> dict:
    """A take segment as the service answers it, with `words` of `text` timed."""
    return {"text": text, "words": [{"start": text.index(w), "end": text.index(w) + len(w), "t0": 0.0, "t1": 0.2}
                                    for w in words]}


def test_align_takes_picks_finished_takes_without_words():
    from lectern.cli import takes_missing_words

    timed = _seg("Hello there.", "Hello", "there.")
    takes = [{"id": "a", "status": "done", "segments": [_seg("Hello there.")]},
             {"id": "b", "status": "done", "segments": [timed]},
             {"id": "c", "status": "running", "segments": []},
             {"id": "d", "status": "done", "segments": [timed, {"text": "More."}]}]
    assert [t["id"] for t in takes_missing_words(takes)] == ["a", "d"]


def test_align_takes_decides_by_the_services_own_rule():
    from lectern.cli import takes_missing_words

    takes = [{"id": "sparse", "status": "done", "segments": [_seg("月亮升起来他说 Python", "Python"),
                                                             _seg("她写了一页 Python", "Python")]},
             {"id": "ornament", "status": "done", "segments": [_seg("Hello.", "Hello."), _seg("* * *"), _seg("……")]},
             {"id": "half", "status": "done", "segments": [_seg("one two", "one")]}]
    assert [t["id"] for t in takes_missing_words(takes)] == ["sparse"]


@pytest.mark.parametrize("timed, code", [(False, 1), (True, 0)])
def test_align_takes_fails_a_take_nothing_was_timed_in(monkeypatch, capsys, timed, code):
    import json

    take = {"id": "t_1", "status": "done", "passage": {"title": "Ch. 1"}, "segments": [_seg("Hello there.")]}
    answer = {**take, "segments": [_seg("Hello there.", "Hello") if timed else _seg("Hello there.")]}

    def api(method, path, body=None, timeout=30):
        if path == "/studio/books":
            return 200, {"books": [{"id": "b_x"}]}
        return 200, {"takes": [take]} if method == "GET" else answer

    monkeypatch.setattr(cli, "api", api)
    assert cli.main(["studio", "align-takes", "--json"]) == code
    out = json.loads(capsys.readouterr().out)
    assert [t["take_id"] for t in out["aligned"]] == (["t_1"] if timed else [])
    assert [t["take_id"] for t in out["failed"]] == ([] if timed else ["t_1"])


def test_reingest_command(monkeypatch, capsys):
    calls = []

    def api(method, path, body=None, timeout=30):
        calls.append((method, path))
        if path == "/studio/books/b_x/reingest":
            return 200, {"id": "b_x", "title": "Ace", "author": "A. Chen", "sections": [{"id": "s01"}, {"id": "s02"}]}
        return 409, {"error": {"message": "2 chapter(s) of this book are rendered"}}

    monkeypatch.setattr(cli, "api", api)
    assert cli.main(["studio", "reingest", "b_x"]) == 0
    assert calls == [("POST", "/studio/books/b_x/reingest")]
    assert "b_x" in capsys.readouterr().out
    assert cli.main(["studio", "reingest", "b_y"]) == 1
    assert "rendered" in capsys.readouterr().out


def test_sample_json_prints_one_document(tmp_path, monkeypatch, capsys):
    import json

    monkeypatch.setattr(cli, "api", fake_api([]))
    monkeypatch.setattr(cli, "SAMPLES_DIR", tmp_path / "samples")
    monkeypatch.setattr(cli, "POLL_S", 0)
    assert cli.main(["studio", "sample", "b_x", "--section", "s05", "--expr", "0,35", "--json"]) == 0
    captured = capsys.readouterr()
    body = json.loads(captured.out)
    assert body["takes"] == ["t_x_001", "t_x_002"] and body["report"].endswith("index.html")
    assert "t_x_001" in captured.err      # progress goes to stderr
