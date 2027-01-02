"""`lectern mcp`: the Studio's batch operations as MCP tools (JSON-RPC 2.0, one message per line on
stdin/stdout), against an in-memory fake of the /studio API; nothing reaches the live service."""

from __future__ import annotations

import io
import json
import stat

import pytest
from fake_studio import BOOK_TEXT, FakeStudio

from lectern import cli, mcp_server

DESTRUCTIVE = {"lectern_cancel_jobs", "lectern_delete"}


@pytest.fixture
def studio(tmp_path, monkeypatch):
    fake = FakeStudio(tmp_path)
    monkeypatch.setattr(cli, "api", fake)       # the server reaches the service only through cli.api
    return fake


@pytest.fixture
def server(tmp_path, studio):
    return mcp_server.Server(home=tmp_path, poll_s=0)


def session(server, *messages, raw: str = "") -> list[dict]:
    stdin = io.StringIO(raw + "".join(json.dumps(m) + "\n" for m in messages))
    stdout = io.StringIO()
    assert mcp_server.serve(stdin, stdout, server=server) == 0
    return [json.loads(line) for line in stdout.getvalue().splitlines()]


def call(server, name, arguments=None, id_=7) -> dict:
    [reply] = session(server, {"jsonrpc": "2.0", "id": id_, "method": "tools/call",
                               "params": {"name": name, "arguments": arguments or {}}})
    assert reply["id"] == id_ and "result" in reply, reply
    return reply["result"]


# ---- protocol --------------------------------------------------------------------------------

def test_handshake_and_ping(server):
    replies = session(server,
                      {"jsonrpc": "2.0", "id": 1, "method": "initialize",
                       "params": {"protocolVersion": "2025-06-18", "capabilities": {},
                                  "clientInfo": {"name": "test", "version": "0"}}},
                      {"jsonrpc": "2.0", "method": "notifications/initialized"},
                      {"jsonrpc": "2.0", "id": 2, "method": "ping"})
    assert [r["id"] for r in replies] == [1, 2]                 # a notification gets no reply
    init = replies[0]["result"]
    assert init["protocolVersion"] == "2025-06-18"
    assert init["serverInfo"]["name"] == "lectern" and init["capabilities"] == {"tools": {"listChanged": False}}
    assert "confirm" in init["instructions"]
    assert replies[1] == {"jsonrpc": "2.0", "id": 2, "result": {}}
    [newer] = session(server, {"jsonrpc": "2.0", "id": 3, "method": "initialize",
                               "params": {"protocolVersion": "2999-01-01", "capabilities": {}}})
    assert newer["result"]["protocolVersion"] == mcp_server.PROTOCOL_VERSIONS[0]


def test_tools_list_describes_every_tool(server):
    [reply] = session(server, {"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
    tools = {t["name"]: t for t in reply["result"]["tools"]}
    assert set(tools) >= {"lectern_status", "lectern_list_books", "lectern_list_sections", "lectern_include_sections",
                          "lectern_exclude_sections", "lectern_import", "lectern_render", "lectern_list_jobs",
                          "lectern_get_job", "lectern_wait_jobs", "lectern_pause_jobs", "lectern_resume_jobs",
                          "lectern_cancel_jobs", "lectern_get_queue", "lectern_reorder_queue", "lectern_hold_queue",
                          "lectern_release_queue", "lectern_list_takes", "lectern_export_takes", "lectern_delete",
                          "lectern_get_outputs", "lectern_export_transcripts"}
    for name, t in tools.items():
        assert t["description"] and t["inputSchema"]["type"] == "object", name
        assert t["inputSchema"].get("additionalProperties") is False, name
        notes = t["annotations"]
        assert notes["openWorldHint"] is False and notes["destructiveHint"] is (name in DESTRUCTIVE), name
        if name in DESTRUCTIVE:
            assert "confirm" in t["inputSchema"]["required"] and "confirm: true" in t["description"]
    assert tools["lectern_list_books"]["annotations"]["readOnlyHint"] is True
    assert tools["lectern_render"]["annotations"]["readOnlyHint"] is False


def test_protocol_errors(server):
    replies = session(server,
                      {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "lectern_nope"}},
                      {"jsonrpc": "2.0", "id": 2, "method": "resources/list"},
                      {"jsonrpc": "2.0", "method": "notifications/whatever"},
                      {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": "not an object"},
                      [1, 2],
                      raw="{not json\n\n")
    by_id = {r.get("id"): r for r in replies}
    assert by_id[None]["error"]["code"] in (-32700, -32600) and len([r for r in replies if r["id"] is None]) == 2
    assert by_id[1]["error"]["code"] == -32602 and "lectern_nope" in by_id[1]["error"]["message"]
    assert by_id[2]["error"]["code"] == -32601
    assert by_id[3]["error"]["code"] == -32602
    assert len(replies) == 5


# ---- calls -----------------------------------------------------------------------------------

def test_a_call_returns_structured_and_text_results(server):
    result = call(server, "lectern_list_books")
    assert result["isError"] is False
    assert json.loads(result["content"][0]["text"]) == result["structuredContent"]
    ace = next(b for b in result["structuredContent"]["books"] if b["id"] == "b_aaaa1111")
    assert ace["todo"] == 3 and ace["attention"] == 3


def test_render_the_todo_of_several_books(server, studio):
    result = call(server, "lectern_render", {"books": ["b_aaaa1111", "b_bbbb2222"], "todo": True,
                                             "expressiveness": 60})
    assert result["isError"] is False
    posts = studio.posts("/studio/books/")
    assert [b["sections"] for _p, b in posts] == [["s05", "s06", "s07"], ["s01", "s02"]]
    own = {"voice": "drama3-narrator", "direction": "", "advanced": {}}                   # the book's newest render's
    assert posts[0][1]["settings"] == {**own, "expressiveness": 60}
    assert [(j["style"]["source"], j["style"]["changed"]) for j in result["structuredContent"]["jobs"]] == [
        ("last_render", ["expressiveness"])] * 2


def test_render_reads_finished_chapters_again_only_when_asked(server, studio):
    call(server, "lectern_render", {"books": ["b_aaaa1111"]})
    call(server, "lectern_render", {"books": ["b_aaaa1111"], "again": True})
    assert [b["sections"] for _p, b in studio.posts("/studio/books/")] == [["s05", "s06", "s07"],
                                                                          ["s02", "s03", "s05", "s06", "s07"]]


def test_tool_results_never_carry_book_text(server):
    for name, args in [("lectern_list_takes", {"book": "b_aaaa1111"}), ("lectern_list_sections", {"book": "b_aaaa1111"}),
                       ("lectern_get_job", {"job": "j_1"}), ("lectern_status", {}), ("lectern_get_queue", {})]:
        result = call(server, name, args)
        assert result["isError"] is False, (name, result)
        assert BOOK_TEXT not in json.dumps(result), name


def test_argument_and_service_errors_are_tool_errors(server, studio):
    missing = call(server, "lectern_list_sections", {})
    assert missing["isError"] is True and "book" in missing["content"][0]["text"]
    typo = call(server, "lectern_list_jobs", {"satus": "running"})
    assert typo["isError"] is True and "satus" in typo["content"][0]["text"]
    wrong_type = call(server, "lectern_render", {"books": "b_aaaa1111"})
    assert wrong_type["isError"] is True and "array" in wrong_type["content"][0]["text"]
    too_long = call(server, "lectern_wait_jobs", {"jobs": ["j_1"], "timeout_s": 3600})
    assert too_long["isError"] is True and "300" in too_long["content"][0]["text"]
    refused = call(server, "lectern_list_sections", {"book": "b_nope"})
    assert refused["isError"] is True and "No book 'b_nope'" in refused["content"][0]["text"]
    studio.down = True
    down = call(server, "lectern_list_books")
    assert down["isError"] is True and "isn't reachable" in down["content"][0]["text"]


def test_wait_is_bounded(server, studio):
    result = call(server, "lectern_wait_jobs", {"jobs": ["j_4"], "timeout_s": 0})
    assert result["isError"] is False
    assert result["structuredContent"]["finished"] is False and result["structuredContent"]["timed_out"] is True
    studio.script["j_1"] = ["done"]
    result = call(server, "lectern_wait_jobs", {"jobs": ["j_1"]})
    assert result["structuredContent"]["ok"] is True


# ---- destructive tools need confirm: true ----------------------------------------------------

def test_cancel_and_delete_need_confirm(server, studio):
    for args in ({"all": True}, {"all": True, "confirm": False}):
        result = call(server, "lectern_cancel_jobs", args)
        assert result["isError"] is True and "confirm: true" in result["content"][0]["text"]
    assert studio.posts("/studio/jobs/") == []
    result = call(server, "lectern_delete", {"ids": ["b_bbbb2222"]})
    assert result["isError"] is True and "Book of Rain" in result["content"][0]["text"]   # says what it would delete
    assert not [c for c in studio.calls if c[0] == "DELETE"] and "b_bbbb2222" in studio.books
    result = call(server, "lectern_cancel_jobs", {"jobs": ["j_2"], "confirm": True})
    assert result["isError"] is False and result["structuredContent"]["jobs"][0]["status"] == "cancelled"
    result = call(server, "lectern_delete", {"ids": ["b_bbbb2222"], "confirm": True})
    assert result["structuredContent"]["deleted"] == ["b_bbbb2222"] and "b_bbbb2222" not in studio.books


# ---- files: absolute paths, inside home, 0600 ------------------------------------------------

def test_exports_go_to_absolute_paths_inside_home(server, studio, tmp_path):
    relative = call(server, "lectern_export_transcripts", {"book": "b_aaaa1111", "out": "ace.jsonl"})
    assert relative["isError"] is True and "absolute" in relative["content"][0]["text"]
    outside = call(server, "lectern_export_transcripts", {"book": "b_aaaa1111", "out": "/etc/ace.jsonl"})
    assert outside["isError"] is True and "home" in outside["content"][0]["text"]
    sneaky = call(server, "lectern_export_takes", {"book": "b_aaaa1111", "out_dir": str(tmp_path / ".." / "x")})
    assert sneaky["isError"] is True
    out = tmp_path / "data" / "ace.jsonl"
    result = call(server, "lectern_export_transcripts", {"book": "b_aaaa1111", "out": str(out)})
    assert result["isError"] is False and result["structuredContent"]["units"] == 2
    assert BOOK_TEXT not in json.dumps(result) and BOOK_TEXT in out.read_text()
    assert stat.S_IMODE(out.stat().st_mode) == 0o600
    again = call(server, "lectern_export_transcripts", {"book": "b_aaaa1111", "out": str(out)})
    assert again["isError"] is True and "overwrite" in again["content"][0]["text"]
    assert call(server, "lectern_export_transcripts", {"book": "b_aaaa1111", "out": str(out),
                                                       "overwrite": True})["isError"] is False
    imported = call(server, "lectern_import", {"paths": ["books/a.epub"]})
    assert imported["isError"] is True and "absolute" in imported["content"][0]["text"]


# ---- the token -------------------------------------------------------------------------------

def test_the_token_is_sent_but_never_shown(tmp_path, monkeypatch):
    secret = "SECRET-TOKEN-do-not-show"
    seen = []

    class Response:
        status = 200
        headers = {"content-type": "application/json"}

        def __enter__(self):
            return self

        def __exit__(self, *exc):
            return False

        def read(self):
            return json.dumps(FakeStudio(tmp_path)("GET", "/studio/status")[1]).encode()

    def urlopen(req, timeout=None):
        seen.append((req.full_url, req.get_header("Authorization")))
        return Response()

    monkeypatch.setattr(cli, "_token", lambda: secret)
    monkeypatch.setattr(cli.urllib.request, "urlopen", urlopen)
    stderr = io.StringIO()
    monkeypatch.setattr("sys.stderr", stderr)
    server = mcp_server.Server(home=tmp_path)                  # the real cli.api, with the token
    stdin = io.StringIO(json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                    "params": {"name": "lectern_status", "arguments": {}}}) + "\n")
    stdout = io.StringIO()
    assert mcp_server.serve(stdin, stdout, server=server) == 0
    assert seen == [("http://127.0.0.1:9/studio/status", f"Bearer {secret}")]
    reply = json.loads(stdout.getvalue())
    assert reply["result"]["isError"] is False and reply["result"]["structuredContent"]["models_loaded"] == ["drama3-bf16"]
    assert secret not in stdout.getvalue() + stderr.getvalue()


def test_lectern_mcp_command_serves_stdin(monkeypatch, studio):
    stdin = io.StringIO(json.dumps({"jsonrpc": "2.0", "id": 1, "method": "ping"}) + "\n")
    stdout = io.StringIO()
    monkeypatch.setattr("sys.stdin", stdin)
    monkeypatch.setattr("sys.stdout", stdout)
    assert cli.main(["mcp"]) == 0
    assert json.loads(stdout.getvalue()) == {"jsonrpc": "2.0", "id": 1, "result": {}}
