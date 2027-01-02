"""`lectern mcp`: the Audiobook Studio's batch operations as MCP tools, for an AI agent on this Mac.

Standard library only: JSON-RPC 2.0, one message per line on stdin/stdout (the MCP stdio transport);
`initialize`, `notifications/initialized`, `ping`, `tools/list`, `tools/call`. The tools are the
operations of `control.py` (the same ones `lectern studio …` runs) and reach the service only through
`lectern.cli.api`, which adds the bearer token: the token is never returned or logged. Results carry
ids, titles, counts, states and paths, never the book's text. Nothing but protocol messages goes to
stdout; stderr gets exception class names only. Register: `claude mcp add lectern -- lectern mcp`.
Guide: docs/AGENTS.md; design: docs/superpowers/specs/2026-12-08-agent-cli-design.md.
"""

from __future__ import annotations

import json
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

from . import cli, control
from .control import ControlError, UsageError

PROTOCOL_VERSIONS = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")   # newest first
WAIT_MAX_S = 300

INSTRUCTIONS = (
    "Lectern renders audiobooks from the user's EPUB and PDF books on this Mac (the Audiobook Studio). "
    "Usual flow: lectern_list_books, lectern_list_sections, lectern_render (the sections still to do, in "
    "the book's own style), then lectern_get_queue or lectern_wait_jobs. Renders run one at a time and take hours; "
    "reading in Zotero always goes first, so a job may sit 'waiting'. Results never contain the book's "
    "text. lectern_cancel_jobs and lectern_delete do nothing without confirm: true: ask the user first. "
    "Files are written only to absolute paths inside the user's home folder.")


def _version() -> str:
    try:
        from importlib.metadata import version
        return version("lectern")
    except Exception:
        return "0"


# ---- tools ------------------------------------------------------------------------------------

def _s(description: str) -> dict:
    return {"type": "string", "description": description}


def _a(description: str) -> dict:
    return {"type": "array", "items": {"type": "string"}, "description": description}


def _b(description: str) -> dict:
    return {"type": "boolean", "description": description}


BOOK = _s("A book id, e.g. b_1a2b3c4d (lectern_list_books).")
SECTIONS = _a('Section ids, ranges in book order and comma lists: ["s03-s07", "s09"].')
JOBS = _a("Job ids, e.g. j_20261208_101500_ab12.")
TARGETS = {"jobs": JOBS, "book": _s("Every job of this book that the action applies to."),
           "all": _b("Every job the action applies to.")}
CONFIRM = _b("Must be true, after the user agreed; otherwise nothing is done.")


@dataclass
class Tool:
    name: str
    title: str
    description: str
    properties: dict
    run: Callable[["Server", dict], dict]
    required: tuple = ()
    read_only: bool = False
    destructive: bool = False
    idempotent: bool = False

    def to_json(self) -> dict:
        return {"name": self.name, "title": self.title, "description": self.description,
                "inputSchema": {"type": "object", "properties": self.properties, "required": list(self.required),
                                "additionalProperties": False},
                "annotations": {"title": self.title, "readOnlyHint": self.read_only,
                                "destructiveHint": self.destructive, "idempotentHint": self.idempotent,
                                "openWorldHint": False}}


def check_args(tool: Tool, args) -> str | None:
    """A small JSON-schema check of the arguments (the schemas above use only these features).
    `confirm` is left to the tool, which says what it would do."""
    if not isinstance(args, dict):
        return "arguments must be an object."
    unknown = sorted(set(args) - set(tool.properties))
    if unknown:
        return f"Unknown argument(s): {', '.join(unknown)}. {tool.name} takes: {', '.join(tool.properties) or 'nothing'}."
    for name in tool.required:
        if name not in args and name != "confirm":
            return f"Missing argument: {name}."
    for name, value in args.items():
        spec = tool.properties[name]
        kind = spec["type"]
        ok = {"string": isinstance(value, str),
              "boolean": isinstance(value, bool),
              "integer": isinstance(value, int) and not isinstance(value, bool),
              "number": isinstance(value, (int, float)) and not isinstance(value, bool),
              "array": isinstance(value, list) and all(isinstance(x, str) for x in value)}[kind]
        if not ok:
            return f"{name} must be {'an array of strings' if kind == 'array' else ('an ' if kind == 'integer' else 'a ') + kind}."
        if "minimum" in spec and value < spec["minimum"]:
            return f"{name} must be at least {spec['minimum']}."
        if "maximum" in spec and value > spec["maximum"]:
            return f"{name} must be at most {spec['maximum']}."
    return None


def _targets(server: "Server", action: str, args: dict) -> tuple[list, list]:
    return control.job_targets(server.api, action, args.get("jobs") or (), args.get("book"), bool(args.get("all")))


def _cancel(server: "Server", args: dict) -> dict:
    targets = _targets(server, "cancel", args)
    if targets[0] and args.get("confirm") is not True:
        listing = "; ".join(f"{j['id']} ({j['kind']} · {j.get('book_title') or ''}, {j['status']})" for j in targets[0])
        raise ControlError(f"Nothing was done. This would cancel {len(targets[0])} job(s): {listing}. A cancelled "
                           "render can't be resumed (chapters already finished stay). Ask the user, then call "
                           "again with confirm: true.")
    return control.job_action(server.api, "cancel", targets)


def _delete(server: "Server", args: dict) -> dict:
    targets = control.delete_targets(server.api, args.get("ids") or ())
    if args.get("confirm") is not True:
        listing = "; ".join(f"{t['id']} ({t['kind']}: {t['title']})" for t in targets)
        raise ControlError(f"Nothing was done. This would delete, for good: {listing}. A book goes with its takes "
                           "and jobs (finished audiobook files stay). Ask the user, then call again with "
                           "confirm: true.")
    return control.delete(server.api, targets)


def _render(server: "Server", args: dict) -> dict:
    style = {k: args[k] for k in ("voice", "expressiveness", "direction") if k in args}
    return control.render(server.api, args["books"], sections=args.get("sections"), todo=bool(args.get("todo")),
                          settings=style, from_take=args.get("from_take"), again=bool(args.get("again")))


def _import(server: "Server", args: dict) -> dict:
    paths = [str(server.absolute(p, "Each path")) for p in args["paths"]]
    return control.import_books(server.api, paths, recursive=bool(args.get("recursive")))


TOOLS = [
    Tool("lectern_status", "Service status",
         "The service now: models loaded, whether the LLM is loaded, whether Zotero is being read (Studio work "
         "then waits), memory, and the running job.", {}, lambda s, a: control.status(s.api), read_only=True),
    Tool("lectern_list_books", "List books",
         "Every book in the library: id, title, author, status, and counts of sections: included, rendered, "
         "todo (still to render) and attention (last render failed, file missing, or paragraphs that failed "
         "the speech check).", {}, lambda s, a: control.list_books(s.api), read_only=True),
    Tool("lectern_list_sections", "List a book's sections",
         "A book's sections in order: id (s01…), label, title, words, include, state (rendering, queued, paused, "
         "failed, excluded, missing, not_rendered, issues, rendered), todo, attention, rendered file.",
         {"book": BOOK}, lambda s, a: control.list_sections(s.api, a["book"]), ("book",), read_only=True),
    Tool("lectern_include_sections", "Include sections",
         "Include sections in a book's audiobook (what a render without a selection covers).",
         {"book": BOOK, "sections": SECTIONS},
         lambda s, a: control.set_included(s.api, a["book"], a["sections"], True), ("book", "sections"),
         idempotent=True),
    Tool("lectern_exclude_sections", "Leave sections out",
         "Leave sections out of a book's audiobook (e.g. front matter, index).", {"book": BOOK, "sections": SECTIONS},
         lambda s, a: control.set_included(s.api, a["book"], a["sections"], False), ("book", "sections"),
         idempotent=True),
    Tool("lectern_import", "Import books",
         "Add books to the library: absolute paths of EPUB or PDF files, .epub folders (how Apple Books keeps "
         "books) or folders of books. Returns the books added and the paths that failed, with the reason.",
         {"paths": _a("Absolute paths."), "recursive": _b("Also search the folders' subfolders.")},
         _import, ("paths",)),
    Tool("lectern_render", "Queue renders",
         "Queue one render per book of the sections still to do (included, never rendered, in no unfinished "
         "render), in the book's own style: its newest render's, else its newest favorite take's, else the "
         "default one. voice, expressiveness and direction change only what they name in that style; each job's "
         "style says what it uses and where it is from. Sections you name are rendered even when finished, and "
         "their new files replace the old ones. Every book is checked before anything is queued; a book with "
         "nothing left is listed under skipped. Renders run one at a time and take hours: follow them with "
         "lectern_get_queue or lectern_wait_jobs.",
         {"books": _a("Book ids."), "sections": SECTIONS,
          "todo": _b("With sections: only those of them still to do."),
          "again": _b("Render finished sections again too. Ask the user first: the new files replace the old ones."),
          "expressiveness": {"type": "integer", "minimum": 0, "maximum": 100,
                             "description": "0 = plain reading. Default: as in the book's own style."},
          "voice": _s("A voice id. Default: as in the book's own style."),
          "direction": _s("A short style direction for the narrator. Default: as in the book's own style; \"\": none."),
          "from_take": _s("Start from this take's style (a take id, t_…) instead of the book's own.")},
         _render, ("books",)),
    Tool("lectern_list_jobs", "List jobs",
         "Jobs, newest first: id, kind, status, book, phase, progress, current step, ETA seconds, output.",
         {"book": BOOK, "status": _a("queued, running, waiting, paused, done, failed, cancelled, or unfinished."),
          "kind": _a("render, take, align, voices, calibrate, repackage."), "limit": {"type": "integer", "minimum": 1}},
         lambda s, a: control.list_jobs(s.api, a.get("book"), a.get("status"), a.get("kind"), a.get("limit")),
         read_only=True),
    Tool("lectern_get_job", "Job details",
         "One job: status, chapters (state, progress, file, failed paragraphs), recent events and the ETA "
         "(remaining seconds, finish time, queue position).",
         {"job": _s("A job id."), "events": {"type": "integer", "minimum": 0, "maximum": 200,
                                            "description": "How many recent events (default 10)."}},
         lambda s, a: control.job_detail(s.api, a["job"], a.get("events", 10)), ("job",), read_only=True),
    Tool("lectern_wait_jobs", "Wait for jobs",
         f"Wait up to timeout_s seconds (default 30, at most {WAIT_MAX_S}) for jobs to be done, failed or "
         "cancelled. Returns finished, ok (all done), timed_out and each job; call again to keep waiting.",
         {"jobs": JOBS, "timeout_s": {"type": "number", "minimum": 0, "maximum": WAIT_MAX_S}},
         lambda s, a: control.wait_jobs(s.api, a["jobs"], timeout=a.get("timeout_s", 30), poll_s=s.poll_s),
         ("jobs",), read_only=True),
    Tool("lectern_pause_jobs", "Pause jobs",
         "Pause jobs: name them, or book, or all: true (every queued, running or waiting job). A running render "
         "stops after its current paragraph and resumes from there.", TARGETS,
         lambda s, a: control.job_action(s.api, "pause", _targets(s, "pause", a)), idempotent=True),
    Tool("lectern_resume_jobs", "Resume jobs",
         "Resume jobs: name them (a failed job named by id is retried from where it stopped), or book, or all: "
         "true (every paused job).", TARGETS,
         lambda s, a: control.job_action(s.api, "resume", _targets(s, "resume", a)), idempotent=True),
    Tool("lectern_cancel_jobs", "Cancel jobs (destructive)",
         "DESTRUCTIVE: cancel jobs; a cancelled render can't be resumed (chapters already finished stay). "
         "Name them, or book, or all: true (every unfinished job). Does nothing unless confirm: true - ask "
         "the user first; without it, the result says what would be cancelled.",
         {**TARGETS, "confirm": CONFIRM}, _cancel, ("confirm",), destructive=True),
    Tool("lectern_get_queue", "Render queue",
         "The render queue in run order: held or not, and per job its position, words left, estimated "
         "remaining seconds, start and finish times.", {},
         lambda s, a: control.queue(s.api, "show"), read_only=True),
    Tool("lectern_reorder_queue", "Reorder the queue",
         "Run these queued jobs first, in this order (the running render is not interrupted).", {"jobs": JOBS},
         lambda s, a: control.queue(s.api, "order", a["jobs"]), ("jobs",), idempotent=True),
    Tool("lectern_hold_queue", "Hold the queue",
         "Pause the whole render queue: the running render stops after its current paragraph and nothing new "
         "starts (samples still run) until lectern_release_queue.", {},
         lambda s, a: control.queue(s.api, "hold"), idempotent=True),
    Tool("lectern_release_queue", "Release the queue", "Let the render queue run again.", {},
         lambda s, a: control.queue(s.api, "release"), idempotent=True),
    Tool("lectern_list_takes", "List takes",
         "A book's takes (short samples): id, number, name, status, favorite, passage title, voice, "
         "expressiveness, direction, checks.", {"book": BOOK},
         lambda s, a: control.list_takes(s.api, a["book"]), ("book",), read_only=True),
    Tool("lectern_export_takes", "Export takes",
         "Write finished takes' audio as <take_id>.m4a (0600) into out_dir, an absolute folder inside the "
         "home folder.", {"book": BOOK, "out_dir": _s("Absolute folder inside the home folder."),
                          "takes": _a("Only these take ids."), "favorites": _b("Only favourite takes.")},
         lambda s, a: control.export_takes(s.api, a["book"], s.in_home(a["out_dir"], "out_dir"), a.get("takes"),
                                           bool(a.get("favorites"))), ("book", "out_dir")),
    Tool("lectern_delete", "Delete books or takes (destructive)",
         "DESTRUCTIVE: delete books (b_…, with their takes and jobs; finished audiobook files stay) and takes "
         "(t_…), for good. Does nothing unless confirm: true - ask the user first; without it, the result says "
         "what would be deleted.", {"ids": _a("Book and take ids."), "confirm": CONFIRM}, _delete,
         ("ids", "confirm"), destructive=True),
    Tool("lectern_get_outputs", "Audiobook files",
         "Where a book's finished files are: its folder, the .m4b, and each rendered chapter's .m4a (and "
         "whether each file exists).", {"book": BOOK}, lambda s, a: control.outputs(s.api, a["book"]), ("book",),
         read_only=True),
    Tool("lectern_export_transcripts", "Export speech-check transcripts",
         "Write the speech-check transcripts of a book's rendered chapters as JSONL to out (an absolute path "
         "inside the home folder, created private, 0600): one row per narrated paragraph with the book's text, "
         "the text given to the TTS, what Whisper heard and the errors. The result has the path and counts, "
         "never the text.",
         {"book": BOOK, "out": _s("Absolute .jsonl path inside the home folder."), "sections": SECTIONS,
          "overwrite": _b("Replace the file if it exists.")},
         lambda s, a: control.transcripts(s.api, a["book"], s.in_home(a["out"], "out"), a.get("sections"),
                                          bool(a.get("overwrite"))), ("book", "out")),
]
TOOLS_BY_NAME = {t.name: t for t in TOOLS}


# ---- the server ---------------------------------------------------------------------------------

def _error(id_, code: int, message: str) -> dict:
    return {"jsonrpc": "2.0", "id": id_, "error": {"code": code, "message": message}}


def _result(id_, result: dict) -> dict:
    return {"jsonrpc": "2.0", "id": id_, "result": result}


class Server:
    """`api`: (method, path, body, timeout) -> (status, body); default `lectern.cli.api`, looked up per call.
    `home`: exports must land inside it (default: the user's home folder)."""

    def __init__(self, api=None, *, home: Path | None = None, poll_s: float = 2.0):
        self._api, self.home, self.poll_s = api, home, poll_s

    def api(self, method, path, body=None, timeout=30):
        return (self._api or cli.api)(method, path, body, timeout=timeout)

    def absolute(self, value: str, what: str) -> Path:
        path = Path(value).expanduser()
        if not path.is_absolute():
            raise UsageError(f"{what} must be an absolute path (got {value!r}).")
        return path

    def in_home(self, value: str, what: str) -> Path:
        path = self.absolute(value, what).resolve()
        home = Path(self.home or Path.home()).resolve()
        if not path.is_relative_to(home):
            raise UsageError(f"{what} must be inside the home folder ({home}).")
        return path

    def call_tool(self, name: str, args: dict) -> dict:
        tool = TOOLS_BY_NAME[name]
        problem = check_args(tool, args)
        if problem:
            return self._tool_error(problem)
        try:
            result = tool.run(self, args)
        except ControlError as exc:
            return self._tool_error(str(exc))
        except Exception as exc:     # a bug, not the agent's mistake: say what kind, log no details
            print(f"lectern mcp: {name} failed ({type(exc).__name__})", file=sys.stderr, flush=True)
            return self._tool_error(f"Internal error in {name} ({type(exc).__name__}).")
        return {"content": [{"type": "text", "text": json.dumps(result, ensure_ascii=False)}],
                "structuredContent": result, "isError": False}

    @staticmethod
    def _tool_error(message: str) -> dict:
        return {"content": [{"type": "text", "text": message}], "isError": True}

    def handle(self, msg) -> dict | None:
        """The reply to one message, or None (notifications, and replies to us, get none)."""
        if not isinstance(msg, dict):
            return _error(None, -32600, "Invalid Request: expected a JSON object.")
        if "method" not in msg and ("result" in msg or "error" in msg):
            return None
        method, id_ = msg.get("method"), msg.get("id")
        if msg.get("jsonrpc") != "2.0" or not isinstance(method, str):
            return _error(id_, -32600, "Invalid Request: needs jsonrpc \"2.0\" and a method.")
        if "id" not in msg:
            return None                      # notifications/initialized, notifications/cancelled, …
        params = msg.get("params") or {}
        if not isinstance(params, dict):
            return _error(id_, -32602, "Invalid params: expected an object.")
        if method == "initialize":
            asked = params.get("protocolVersion")
            return _result(id_, {"protocolVersion": asked if asked in PROTOCOL_VERSIONS else PROTOCOL_VERSIONS[0],
                                 "capabilities": {"tools": {"listChanged": False}},
                                 "serverInfo": {"name": "lectern", "title": "Lectern Audiobook Studio",
                                                "version": _version()},
                                 "instructions": INSTRUCTIONS})
        if method == "ping":
            return _result(id_, {})
        if method == "tools/list":
            return _result(id_, {"tools": [t.to_json() for t in TOOLS]})
        if method == "tools/call":
            name = params.get("name")
            if name not in TOOLS_BY_NAME:
                return _error(id_, -32602, f"Unknown tool: {name}")
            return _result(id_, self.call_tool(name, params.get("arguments") or {}))
        return _error(id_, -32601, f"Method not found: {method}")


def serve(stdin, stdout, server: Server | None = None) -> int:
    """Read one JSON-RPC message per line until stdin closes; write one reply per line."""
    server = server or Server()
    while True:
        line = stdin.readline()
        if not line:
            return 0
        if not line.strip():
            continue
        try:
            msg = json.loads(line)
        except json.JSONDecodeError:
            reply = _error(None, -32700, "Parse error: each line must be one JSON-RPC message.")
        else:
            reply = (_error(None, -32600, "Batches are not supported: send one message per line.")
                     if isinstance(msg, list) else server.handle(msg))
        if reply is not None:
            stdout.write(json.dumps(reply) + "\n")
            stdout.flush()
