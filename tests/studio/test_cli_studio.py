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


@pytest.mark.parametrize("left, code", [(0, 0), (2, 1), (None, 1)])
def test_align_takes_counts_a_take_as_timed_only_when_nothing_is_left(monkeypatch, capsys, left, code):
    """It asks the service which takes need it. One that is partly timed afterwards has failed, and is listed again."""
    import json

    words = [{"start": 0, "end": 5, "t0": 0.0, "t1": 0.2}]
    take = {"id": "t_1", "status": "done", "passage": {"title": "Ch. 1"}, "segments": [{"text": "Hello there.", "words": []}]}
    asked = []

    def api(method, path, body=None, timeout=30):
        asked.append(path)
        if path == "/studio/books":
            return 200, {"books": [{"id": "b_x"}]}
        if method == "GET":
            return 200, {"takes": [take]}
        if left is None:
            return 409, {"error": {"message": "Word timing is turned off"}}
        return 200, {**take, "segments": [{"text": "Hello there.", "words": words}], "untimed": left}

    monkeypatch.setattr(cli, "api", api)
    assert cli.main(["studio", "align-takes", "--json"]) == code
    out = json.loads(capsys.readouterr().out)
    assert asked[1:] == ["/studio/books/b_x/takes?untimed=true", "/studio/takes/t_1/align"]
    assert out["aligned"] == ([{"take_id": "t_1", "words": 1}] if code == 0 else [])
    assert [t["take_id"] for t in out["failed"]] == (["t_1"] if code else [])
    if left:
        assert "2 parts" in out["failed"][0]["error"]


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
