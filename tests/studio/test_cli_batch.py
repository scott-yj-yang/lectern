"""`lectern studio …` batch control (docs/AGENTS.md, spec 2026-12-08-agent-cli-design): several books,
jobs and sections at a time, `--json` everywhere, against an in-memory fake of the /studio API."""

from __future__ import annotations

import io
import json
import stat
import sys

import pytest
from fake_studio import BOOK_TEXT, FakeStudio, _job

from lectern import cli, control


@pytest.fixture
def studio(tmp_path, monkeypatch):
    fake = FakeStudio(tmp_path)
    monkeypatch.setattr(cli, "api", fake)
    monkeypatch.setattr(cli, "POLL_S", 0)
    return fake


def run_json(capsys, *argv):
    rc = cli.main(["studio", *argv, "--json"])
    out = capsys.readouterr().out
    return rc, json.loads(out)


# ---- listings ------------------------------------------------------------------------------

def test_books_count_what_is_left_to_do(studio, capsys):
    rc, body = run_json(capsys, "books")
    assert rc == 0
    ace = next(b for b in body["books"] if b["id"] == "b_aaaa1111")
    assert {k: ace[k] for k in ("sections", "included", "rendered", "todo", "attention")} == {
        "sections": 7, "included": 6, "rendered": 2, "todo": 3, "attention": 3}
    assert ace["output"]["m4b"].endswith("Ace of Spades.m4b") and "sections_list" not in ace
    assert cli.main(["studio", "books"]) == 0
    out = capsys.readouterr().out
    assert "b_aaaa1111" in out and "Ace of Spades" in out and "3 to do" in out


def test_sections_say_each_state_like_the_app(studio, capsys):
    rc, body = run_json(capsys, "sections", "b_aaaa1111")
    assert rc == 0 and body["book_id"] == "b_aaaa1111"
    states = {s["id"]: s["state"] for s in body["sections"]}
    assert states == {"s01": "excluded", "s02": "rendered", "s03": "issues", "s04": "queued", "s05": "not_rendered",
                      "s06": "failed", "s07": "missing"}
    assert [s["id"] for s in body["sections"] if s["todo"]] == ["s05", "s06", "s07"]
    assert [s["id"] for s in body["sections"] if s["attention"]] == ["s03", "s06", "s07"]
    s04 = next(s for s in body["sections"] if s["id"] == "s04")
    assert (s04["job_id"], s04["position"]) == ("j_2", 2)
    s02 = next(s for s in body["sections"] if s["id"] == "s02")
    assert s02["file"].endswith("01 – Snow.m4a") and s02["failed_units"] == 0
    assert "paragraphs" not in s02
    assert cli.main(["studio", "sections", "b_aaaa1111"]) == 0
    out = capsys.readouterr().out
    assert "s04" in out and "queued #2" in out and "front matter" in out


def test_section_selections_take_ranges_and_lists():
    order = ["s01", "s02", "s03", "s04", "s05", "s10"]
    assert control.resolve_sections(["s02-s04", "s10"], order) == ["s02", "s03", "s04", "s10"]
    assert control.resolve_sections(["S01,s03", "s01"], order) == ["s01", "s03"]
    assert control.resolve_sections(["s05-s10"], order) == ["s05", "s10"]
    for bad in (["s09"], ["s04-s02"], ["s01-s99"], [","]):
        with pytest.raises(control.ControlError):
            control.resolve_sections(bad, order)


def test_include_and_exclude_ranges(studio, capsys):
    rc, body = run_json(capsys, "exclude", "b_aaaa1111", "s05-s07")
    assert rc == 0
    assert studio.calls[-1] == ("PATCH", "/studio/books/b_aaaa1111/sections",
                                {"include": {"s05": False, "s06": False, "s07": False}})
    assert body["changed"] == ["s05", "s06", "s07"] and body["included"] == 3
    rc, body = run_json(capsys, "include", "b_aaaa1111", "s01,s05", "s02")
    assert studio.calls[-1][2] == {"include": {"s01": True, "s05": True, "s02": True}}
    assert body["changed"] == ["s01", "s05"]
    patches = len([c for c in studio.calls if c[0] == "PATCH"])
    assert cli.main(["studio", "include", "b_aaaa1111", "s09"]) == 1
    assert "s09" in capsys.readouterr().out
    assert len([c for c in studio.calls if c[0] == "PATCH"]) == patches


# ---- render --------------------------------------------------------------------------------

def test_render_what_is_still_to_do_in_several_books(studio, capsys):
    rc, body = run_json(capsys, "render", "b_aaaa1111", "b_bbbb2222", "--todo", "--expr", "50")
    assert rc == 0
    posts = studio.posts("/studio/books/")
    assert [(p, b["sections"]) for p, b in posts] == [("/studio/books/b_aaaa1111/renders", ["s05", "s06", "s07"]),
                                                      ("/studio/books/b_bbbb2222/renders", ["s01", "s02"])]
    assert posts[0][1]["settings"]["expressiveness"] == 50 and posts[0][1]["from_take"] is None
    assert [j["book_id"] for j in body["jobs"]] == ["b_aaaa1111", "b_bbbb2222"] and body["skipped"] == []


def test_render_todo_within_a_selection_and_nothing_left(studio, capsys):
    rc, body = run_json(capsys, "render", "b_aaaa1111", "--todo", "--sections", "s02-s05")
    assert rc == 0 and studio.posts()[-1][1]["sections"] == ["s05"]
    rc, body = run_json(capsys, "render", "b_aaaa1111", "--todo", "--sections", "s02-s04")
    assert rc == 0 and body["jobs"] == [] and [s["book_id"] for s in body["skipped"]] == ["b_aaaa1111"]
    assert body["skipped"][0]["reason"].startswith("nothing still to do") and "--todo" in body["skipped"][0]["reason"]


def test_render_covers_what_is_still_to_do_unless_told_otherwise(studio, capsys):
    """It used to read finished chapters again, and the new files took the old ones' place."""
    def sent(*argv):
        rc, body = run_json(capsys, "render", "b_aaaa1111", *argv)
        assert rc == 0 and len(body["jobs"]) == 1
        return studio.posts("/studio/books/")[-1][1]["sections"]
    assert sent() == sent("--todo") == ["s05", "s06", "s07"]
    assert sent("--again") == ["s02", "s03", "s05", "s06", "s07"]                 # not s04: a render has it already
    assert sent("--sections", "s01-s03") == ["s01", "s02", "s03"]                 # named: finished or left out, all the same
    assert cli.main(["studio", "render", "b_aaaa1111", "--again", "--todo"]) == 2


def test_render_with_nothing_to_do_says_how_to_render_again(studio, capsys):
    for s in studio.books["b_bbbb2222"]["sections"]:
        s["rendered"] = {"file": "/x.m4a"}
    assert cli.main(["studio", "render", "b_bbbb2222"]) == 0
    out = capsys.readouterr().out
    assert "nothing still to do" in out and "--again" in out and studio.posts() == []


# ---- the style of a render ----

STYLE = {"voice": "drama3-warm", "expressiveness": 60, "direction": "Slow.", "advanced": {"paragraph_pause_s": 1.0}}


def _sent(studio):
    return {k: studio.posts("/studio/books/")[-1][1][k] for k in ("settings", "from_take")}


def test_render_uses_the_style_of_the_books_newest_render(studio, capsys):
    """Whatever became of it, as in the app; not a sample's or another book's."""
    studio.jobs["j_6"] = _job("j_6", "render", "b_aaaa1111", "Ace of Spades", "cancelled", created_at=9e9, settings=STYLE)
    studio.jobs["j_7"] = _job("j_7", "take", "b_aaaa1111", "Ace of Spades", "done", created_at=9.1e9)
    studio.jobs["j_8"] = _job("j_8", "render", "b_bbbb2222", "Book of Rain", "done", created_at=9.2e9)
    rc, body = run_json(capsys, "render", "b_aaaa1111")
    assert rc == 0 and _sent(studio) == {"settings": STYLE, "from_take": None}
    assert body["jobs"][0]["style"] == {"voice": "drama3-warm", "expressiveness": 60, "direction": "Slow.",
                                        "source": "last_render", "id": "j_6", "changed": []}
    rc, body = run_json(capsys, "render", "b_aaaa1111", "--expr", "20", "--direction", "")
    assert _sent(studio) == {"settings": {**STYLE, "expressiveness": 20, "direction": ""}, "from_take": None}
    assert body["jobs"][0]["style"]["changed"] == ["expressiveness", "direction"]


def test_render_without_an_earlier_one_uses_a_favourite_take_and_else_the_default(studio, capsys):
    studio.jobs = {k: j for k, j in studio.jobs.items() if j["kind"] != "render"}
    for n in (2, 3):
        studio.takes[f"t_aaaa1111_00{n}"].update(favorite=True, settings=STYLE)            # the third isn't finished
    rc, body = run_json(capsys, "render", "b_aaaa1111")
    assert rc == 0 and _sent(studio) == {"settings": None, "from_take": "t_aaaa1111_002"}   # so the app names the take
    assert (body["jobs"][0]["style"]["source"], body["jobs"][0]["style"]["id"]) == ("take", "t_aaaa1111_002")
    studio.jobs = {k: j for k, j in studio.jobs.items() if j["kind"] != "render"}
    rc, body = run_json(capsys, "render", "b_aaaa1111", "--voice", "drama3-calm")
    assert _sent(studio) == {"settings": {**STYLE, "voice": "drama3-calm"}, "from_take": None}
    rc, body = run_json(capsys, "render", "b_bbbb2222")
    assert _sent(studio) == {"settings": {"voice": None, "expressiveness": 35, "direction": ""}, "from_take": None}
    assert (body["jobs"][0]["style"]["source"], body["jobs"][0]["style"]["id"]) == ("default", None)


def test_render_from_a_take_comes_before_the_books_own_style(studio, capsys):
    studio.takes["t_aaaa1111_002"]["settings"] = STYLE
    assert cli.main(["studio", "render", "b_aaaa1111", "--from-take", "t_aaaa1111_002", "--expr", "10"]) == 0
    assert _sent(studio) == {"settings": {**STYLE, "expressiveness": 10}, "from_take": None}
    before = len(studio.posts())
    assert cli.main(["studio", "render", "b_aaaa1111", "--from-take", "t_nope"]) == 1
    assert "No take" in capsys.readouterr().out and len(studio.posts()) == before


def test_render_says_which_style_it_uses_and_where_it_is_from(studio, capsys):
    studio.jobs["j_6"] = _job("j_6", "render", "b_aaaa1111", "Ace of Spades", "done", created_at=9e9, settings=STYLE)
    assert cli.main(["studio", "render", "b_aaaa1111", "--expr", "20"]) == 0
    style = next(line for line in capsys.readouterr().out.splitlines() if "style" in line)
    for said in ("drama3-warm", "expressiveness 20", "“Slow.”", "newest render", "j_6", "--expr"):
        assert said in style, style


def test_render_checks_every_book_before_queueing_any(studio, capsys):
    assert cli.main(["studio", "render", "b_bbbb2222", "b_nope", "--todo"]) == 1
    assert cli.main(["studio", "render", "b_bbbb2222", "b_aaaa1111", "--sections", "s01,s07"]) == 1
    assert "s07" in capsys.readouterr().out
    assert studio.posts() == []


def test_render_from_a_take_names_it_to_the_service(studio, capsys):
    assert cli.main(["studio", "render", "b_bbbb2222", "--from-take", "t_aaaa1111_001"]) == 0
    assert studio.posts()[-1][1] == {"settings": None, "sections": ["s01", "s02"], "from_take": "t_aaaa1111_001"}
    assert "queued" in capsys.readouterr().out


def test_render_wait_follows_the_jobs_to_the_end(studio, capsys):
    studio.script["j_new_6"] = ["running", "done"]
    assert cli.main(["studio", "render", "b_bbbb2222", "--wait"]) == 0
    captured = capsys.readouterr()
    assert "running" in captured.err and "j_new_6" in captured.out


def test_repackage_queues_a_job_that_lays_the_book_out_again(studio, capsys):
    rc, body = run_json(capsys, "repackage", "b_aaaa1111")
    assert rc == 0 and body["kind"] == "repackage" and body["book_id"] == "b_aaaa1111"
    assert studio.posts("/studio/books/b_aaaa1111/repackage") == [("/studio/books/b_aaaa1111/repackage", None)]
    rc, body = run_json(capsys, "repackage", "b_bbbb2222")
    assert rc == 1 and "rendered" in body["error"]["message"]
    assert cli.main(["studio", "repackage", "b_nope"]) == 1
    assert "No book" in capsys.readouterr().out


def test_repackage_wait_follows_the_job_to_the_end(studio, capsys):
    studio.script["j_new_6"] = ["running", "done"]
    assert cli.main(["studio", "repackage", "b_aaaa1111", "--wait"]) == 0
    captured = capsys.readouterr()
    assert "repackage job j_new_6 queued" in captured.out and "running" in captured.err
    assert "Ace of Spades.m4b" in captured.out or "done" in captured.out


# ---- import --------------------------------------------------------------------------------

def test_import_several_paths_and_folders(studio, tmp_path, capsys):
    lib = tmp_path / "lib"
    (lib / "sub").mkdir(parents=True)
    (lib / "a.epub").write_bytes(b"PK")
    (lib / "Apple Book.epub").mkdir()                 # how Apple Books keeps a book: a folder
    (lib / "Apple Book.epub" / "mimetype").write_text("application/epub+zip")
    (lib / "notes.txt").write_text("x")
    (lib / ".hidden").mkdir()
    (lib / ".hidden" / "h.pdf").write_bytes(b"%PDF")
    (lib / "sub" / "c.pdf").write_bytes(b"%PDF")
    single = tmp_path / "single.pdf"
    single.write_bytes(b"%PDF")
    for n, p in enumerate([lib / "a.epub", lib / "Apple Book.epub", lib / "sub" / "c.pdf", single]):
        studio.importable[str(p)] = {**studio.books["b_bbbb2222"], "id": f"b_new{n}", "title": p.stem}
    rc, body = run_json(capsys, "import", str(lib), str(single))
    assert rc == 0
    assert [b["path"] for _p, b in studio.posts("/studio/books")] == [str(lib / "Apple Book.epub"),
                                                                       str(lib / "a.epub"), str(single)]
    assert [b["id"] for b in body["imported"]] == ["b_new1", "b_new0", "b_new3"] and body["failed"] == []
    rc, body = run_json(capsys, "import", "-r", str(lib))
    assert [b["title"] for b in body["imported"]] == ["Apple Book", "a", "c"]


def test_import_reports_what_failed(studio, tmp_path, capsys):
    bad = tmp_path / "bad.epub"
    bad.write_bytes(b"x")
    empty = tmp_path / "empty"
    empty.mkdir()
    rc, body = run_json(capsys, "import", str(bad), str(empty), str(tmp_path / "gone.pdf"))
    assert rc == 1 and body["imported"] == []
    errors = {f["path"]: f["error"] for f in body["failed"]}
    assert "No such file" in errors[str(bad)] and "No EPUB or PDF" in errors[str(empty)]
    assert "No such file" in errors[str(tmp_path / "gone.pdf")]
    assert len(studio.posts("/studio/books")) == 1          # only the file that exists was sent


# ---- jobs ----------------------------------------------------------------------------------

def test_jobs_filter_by_book_status_and_kind(studio, capsys):
    rc, body = run_json(capsys, "jobs", "--book", "b_aaaa1111", "--status", "unfinished", "--kind", "render")
    assert rc == 0 and [j["id"] for j in body["jobs"]] == ["j_1", "j_2"]
    assert set(body["jobs"][0]) >= {"id", "kind", "status", "book_id", "book_title", "progress", "eta_s", "output"}
    assert "events" not in body["jobs"][0] and "chapters" not in body["jobs"][0]
    rc, body = run_json(capsys, "jobs", "--status", "paused,done", "--limit", "2")
    assert [j["id"] for j in body["jobs"]] == ["j_3", "j_4"]
    assert cli.main(["studio", "jobs", "--status", "sleeping"]) == 2      # a usage error


def test_jobs_that_make_voices_are_listed(studio, capsys):
    studio.jobs["j_v"] = _job("j_v", "voices", None, "", "running", progress=0.25, phase="voices", current="Voice 4 of 12")
    rc, body = run_json(capsys, "jobs", "--kind", "voices")
    assert rc == 0 and [(j["id"], j["current"]) for j in body["jobs"]] == [("j_v", "Voice 4 of 12")]
    assert cli.main(["studio", "job", "j_v"]) == 0
    line = capsys.readouterr().out.splitlines()[0]
    assert "voices" in line and "25%" in line and "Voice 4 of 12" in line


def test_job_details_events_and_eta(studio, capsys):
    rc, body = run_json(capsys, "job", "j_1", "--events", "3")
    assert rc == 0
    assert [e["text"] for e in body["events"]] == ["event 12", "event 13", "event 14"]
    assert 3500 <= body["eta"]["remaining_s"] <= 3600 and body["eta"]["position"] == 1
    assert [c["section_id"] for c in body["chapters"]] == ["s05", "s04"]
    assert body["chapters"][0]["file"].endswith("04 – Fog.m4a") and "issues" not in body["chapters"][0]
    rc, body = run_json(capsys, "job", "j_2")
    assert body["eta"]["position"] == 2 and body["eta"]["start_at"] is not None
    assert cli.main(["studio", "job", "j_1"]) == 0
    out = capsys.readouterr().out
    assert "ETA" in out and "event 14" in out
    assert cli.main(["studio", "job", "j_nope"]) == 1


def test_pause_and_resume_many_jobs(studio, capsys):
    rc, body = run_json(capsys, "pause", "--all")
    assert rc == 0
    assert [p for p, _ in studio.posts("/studio/jobs/")] == ["/studio/jobs/j_1/pause", "/studio/jobs/j_2/pause"]
    assert {j["status"] for j in body["jobs"]} == {"paused"} and body["action"] == "pause"
    rc, body = run_json(capsys, "resume", "--book", "b_bbbb2222")
    assert [j["id"] for j in body["jobs"]] == ["j_4"]
    rc, body = run_json(capsys, "pause", "j_1", "j_nope")
    assert rc == 1 and body["failed"] == [{"id": "j_nope", "error": "No job 'j_nope'."}]
    assert cli.main(["studio", "pause"]) == 2
    assert cli.main(["studio", "pause", "j_1", "--all"]) == 2


def test_cancel_asks_first(studio, capsys, monkeypatch):
    monkeypatch.setattr(sys, "stdin", io.StringIO("y\n"))    # not a terminal: nobody to ask
    assert cli.main(["studio", "cancel", "--all"]) == 1
    assert "--yes" in capsys.readouterr().out and studio.posts("/studio/jobs/") == []
    monkeypatch.setattr(cli.studio_cli, "confirm", lambda question: "j_1" in question)
    assert cli.main(["studio", "cancel", "--book", "b_aaaa1111"]) == 0
    assert [p for p, _ in studio.posts("/studio/jobs/")] == ["/studio/jobs/j_1/cancel", "/studio/jobs/j_2/cancel"]
    capsys.readouterr()
    rc, body = run_json(capsys, "cancel", "j_4", "--yes")
    assert rc == 0 and body["jobs"][0]["status"] == "cancelled"


def test_wait_blocks_until_the_jobs_finish(studio, capsys):
    studio.script.update({"j_1": ["running", "running", "done"], "j_2": ["running", "done"]})
    rc, body = run_json(capsys, "wait", "j_1", "j_2")
    assert rc == 0 and body["ok"] is True and [j["status"] for j in body["jobs"]] == ["done", "done"]
    studio.script["j_2"] = ["failed"]
    assert cli.main(["studio", "wait", "j_2"]) == 1
    captured = capsys.readouterr()
    assert "failed" in captured.out and "j_2" in captured.err
    rc, body = run_json(capsys, "wait", "j_4", "--timeout", "0")
    assert rc == 124 and body["timed_out"] is True and body["finished"] is False
    assert cli.main(["studio", "wait", "j_nope"]) == 1


# ---- the queue -----------------------------------------------------------------------------

def test_queue_show_order_hold_release(studio, capsys):
    rc, body = run_json(capsys, "queue")
    assert rc == 0 and body["held"] is False
    assert [(j["position"], j["id"]) for j in body["jobs"]] == [(1, "j_1"), (2, "j_2"), (3, "j_4")]
    assert set(body["jobs"][0]) >= {"est_remaining_s", "est_start_at", "est_finish_at", "words"}
    rc, body = run_json(capsys, "queue", "order", "j_4", "j_2")
    assert studio.posts("/studio/queue")[-1] == ("/studio/queue/order", {"job_ids": ["j_4", "j_2"]})
    rc, body = run_json(capsys, "queue", "hold")
    assert body["held"] is True and studio.posts()[-1][0] == "/studio/queue/hold"
    rc, body = run_json(capsys, "queue", "release")
    assert body["held"] is False
    assert cli.main(["studio", "queue", "order"]) == 2
    assert cli.main(["studio", "queue"]) == 0
    assert "j_4" in capsys.readouterr().out


# ---- takes, delete -------------------------------------------------------------------------

def test_takes_list_without_their_text(studio, capsys):
    rc, body = run_json(capsys, "takes", "b_aaaa1111")
    assert rc == 0 and [t["id"] for t in body["takes"]] == ["t_aaaa1111_001", "t_aaaa1111_002", "t_aaaa1111_003"]
    first = body["takes"][0]
    assert (first["name"], first["favorite"], first["expressiveness"], first["passage_title"]) == (
        "calm", True, 35, "Ch. 1 · Snow")
    assert BOOK_TEXT not in json.dumps(body)


def test_takes_export_writes_finished_audio(studio, tmp_path, capsys):
    out = tmp_path / "exported"
    rc, body = run_json(capsys, "takes", "b_aaaa1111", "--export", str(out), "--favorites")
    assert rc == 0 and [f["take_id"] for f in body["files"]] == ["t_aaaa1111_001"]
    path = out / "t_aaaa1111_001.m4a"
    assert path.read_bytes().startswith(b"ftypM4A") and stat.S_IMODE(path.stat().st_mode) == 0o600
    rc, body = run_json(capsys, "takes", "b_aaaa1111", "--export", str(out))
    assert len(body["files"]) == 2 and body["skipped"][0]["take_id"] == "t_aaaa1111_003"
    rc, body = run_json(capsys, "takes", "b_aaaa1111", "--export", str(out), "--ids", "t_aaaa1111_002")
    assert [f["take_id"] for f in body["files"]] == ["t_aaaa1111_002"]
    assert cli.main(["studio", "takes", "b_aaaa1111", "--export", str(out), "--ids", "t_zz"]) == 1


def test_delete_asks_and_needs_known_ids(studio, capsys, monkeypatch):
    asked = []
    monkeypatch.setattr(cli.studio_cli, "confirm", lambda question: asked.append(question) or False)
    assert cli.main(["studio", "delete", "b_bbbb2222", "t_aaaa1111_002"]) == 1
    assert "Book of Rain" in asked[0] and "take 2" in asked[0]
    assert not [c for c in studio.calls if c[0] == "DELETE"]
    assert cli.main(["studio", "delete", "j_1", "--yes"]) == 1
    assert cli.main(["studio", "delete", "b_nope", "--yes"]) == 1
    assert not [c for c in studio.calls if c[0] == "DELETE"]
    capsys.readouterr()
    rc, body = run_json(capsys, "delete", "b_bbbb2222", "t_aaaa1111_002", "t_aaaa1111_003", "--yes")
    assert rc == 1 and body["deleted"] == ["b_bbbb2222", "t_aaaa1111_002"]
    assert body["failed"][0]["id"] == "t_aaaa1111_003" and "cancel it first" in body["failed"][0]["error"]
    assert "b_bbbb2222" not in studio.books


# ---- outputs, transcripts ------------------------------------------------------------------

def test_outputs_say_where_the_files_are(studio, tmp_path, capsys):
    folder = tmp_path / "Audiobooks" / "A. Chen – Ace of Spades"
    folder.mkdir(parents=True)
    (folder / "Ace of Spades.m4b").write_bytes(b"m4b")
    (folder / "01 – Snow.m4a").write_bytes(b"m4a")
    rc, body = run_json(capsys, "outputs", "b_aaaa1111")
    assert rc == 0 and body["folder"] == str(folder) and body["m4b_exists"] is True
    assert [(c["section_id"], c["exists"]) for c in body["chapters"]] == [("s02", True), ("s03", False)]
    rc, body = run_json(capsys, "outputs", "b_bbbb2222")
    assert body["m4b"] is None and body["chapters"] == []


def test_transcripts_go_only_to_the_file_you_name(studio, tmp_path, capsys, monkeypatch):
    monkeypatch.chdir(tmp_path)
    rc = cli.main(["studio", "transcripts", "b_aaaa1111", "--out", "data/ace.jsonl"])
    captured = capsys.readouterr()
    assert rc == 0 and BOOK_TEXT not in captured.out + captured.err
    path = tmp_path / "data" / "ace.jsonl"
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    rows = [json.loads(line) for line in path.read_text().splitlines()]
    assert [r["section_id"] for r in rows] == ["s02", "s03"] and rows[0]["text"] == BOOK_TEXT
    assert "wrote 2" in captured.out
    assert cli.main(["studio", "transcripts", "b_aaaa1111", "--out", str(path)]) == 1   # exists
    assert "--force" in capsys.readouterr().out
    rc, body = run_json(capsys, "transcripts", "b_aaaa1111", "--out", str(path), "--force", "--sections", "s03")
    assert rc == 0 and body == {"book_id": "b_aaaa1111", "out": str(path), "units": 1, "sections": ["s03"],
                                "failed_units": 1, "missing": 0}
    assert studio.calls[-1][1] == "/studio/books/b_aaaa1111/transcripts?sections=s03"
    assert cli.main(["studio", "transcripts", "b_aaaa1111", "--out", str(tmp_path / "x.jsonl"),
                     "--sections", "s05"]) == 1                                  # nothing rendered there
    assert not (tmp_path / "x.jsonl").exists()


# ---- every command speaks JSON, including when the service is down -------------------------

def test_errors_are_json_too(studio, capsys):
    studio.down = True
    rc, body = run_json(capsys, "books")
    assert rc == 1 and "isn't reachable" in body["error"]["message"]
    studio.down = False
    rc, body = run_json(capsys, "sections", "b_nope")
    assert rc == 1 and body == {"error": {"message": "No book 'b_nope'."}}


@pytest.mark.parametrize("argv", [["status"], ["calibrate"], ["reingest", "b_bbbb2222"], ["align-takes"]])
def test_the_older_commands_speak_json(studio, capsys, argv):
    rc, body = run_json(capsys, *argv)
    assert rc == 0 and isinstance(body, dict)


def test_resume_says_why_a_render_that_stepped_aside_stays_paused(studio, capsys):
    studio.jobs["j_1"].update(status="running", message="Paused while new voices are made; goes on by itself")   # the fake leaves it
    assert cli.main(["studio", "resume", "j_1"]) == 0
    assert "goes on by itself" in capsys.readouterr().out
