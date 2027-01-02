"""`lectern studio …`: the Audiobook Studio from a terminal or an agent — several books, sections and jobs
at a time. The operations are in `control.py` (shared with `lectern mcp`); this module parses the
arguments and prints the results, for people or, with `--json`, as one JSON document on stdout
(progress lines go to stderr). Exit status: 0 ok, 1 refused or failed, 2 usage, 124 `wait` timed out.
Guide: docs/AGENTS.md.
"""

from __future__ import annotations

import json
import sys
import time

from . import control
from .control import ControlError, UsageError

TIMED_OUT = 124
COMMANDS = ("import", "books", "reingest", "repackage", "sections", "include", "exclude", "render", "jobs", "job",
            "wait", "pause", "resume", "cancel", "queue", "takes", "delete", "outputs", "transcripts", "calibrate",
            "status")
PAST = {"pause": "paused", "resume": "resumed", "cancel": "cancelled"}


# ---- arguments ----------------------------------------------------------------------------------

def add_parsers(ss) -> None:
    """The batch commands, each with --json (`sample` and `align-takes` are added by cli.py)."""
    def cmd(name: str, help: str):
        x = ss.add_parser(name, help=help, description=help)
        x.add_argument("--json", action="store_true", help="print one JSON document (fields: docs/AGENTS.md)")
        return x

    x = cmd("import", "add books: EPUB or PDF files, .epub folders (Apple Books) and folders of books")
    x.add_argument("paths", nargs="+", metavar="PATH")
    x.add_argument("-r", "--recursive", action="store_true", help="also search the folders' subfolders")
    cmd("books", "the library: each book's status and how many sections are rendered, to do, need attention")
    cmd("reingest", "read a book again from its stored copy (after a fix to how books are read)").add_argument("book")
    x = cmd("repackage", "rebuild a rendered book's chapter files and .m4b with the current pauses (nothing is "
                         "narrated again)")
    x.add_argument("book")
    x.add_argument("--wait", action="store_true", help="wait for the job to finish")
    x.add_argument("--timeout", type=float, help="with --wait: give up after this many seconds (exit 124)")
    cmd("sections", "a book's sections: id, title, words, included, state, still to do").add_argument("book")
    for name, verb in (("include", "include"), ("exclude", "leave out")):
        x = cmd(name, f"{verb} sections of a book (ids, ranges like s03-s07, comma lists)")
        x.add_argument("book")
        x.add_argument("sections", nargs="+", metavar="SECTION")
    x = cmd("render", "queue renders of one or more books: what is still to do, in each book's own style (its newest "
                      "render's, else its newest favorite take's, else the default one)")
    x.add_argument("books", nargs="+", metavar="BOOK")
    x.add_argument("--sections", help="ids and ranges, e.g. s03-s07,s09: these, finished ones too (default: what is still to do)")
    x.add_argument("--again", action="store_true", help="finished sections too; their new files replace the old ones")
    x.add_argument("--todo", action="store_true", help="with --sections: only those of them still to do")
    x.add_argument("--from-take", dest="from_take", help="use this take's style instead of the book's own")
    x.add_argument("--voice", help="another voice in that style")
    x.add_argument("--expr", type=int, help="another expressiveness in that style, 0-100")
    x.add_argument("--direction", help="another direction in that style (\"\": none)")
    x.add_argument("--wait", action="store_true", help="wait for the renders to finish")
    x.add_argument("--timeout", type=float, help="with --wait: give up after this many seconds (exit 124)")
    x = cmd("jobs", "jobs, newest first")
    x.add_argument("--book")
    x.add_argument("--status", help="comma list: queued, running, waiting, paused, done, failed, cancelled, unfinished")
    x.add_argument("--kind", help="comma list: render, take, align, voices, calibrate, repackage")
    x.add_argument("--limit", type=int)
    x = cmd("job", "one job: chapters, recent events, ETA")
    x.add_argument("job")
    x.add_argument("--events", type=int, default=10, help="how many recent events (default 10)")
    x = cmd("wait", "wait until jobs are done (exit 1 if one fails or is cancelled)")
    x.add_argument("jobs", nargs="+", metavar="JOB")
    x.add_argument("--timeout", type=float, help="give up after this many seconds (exit 124)")
    for action in ("pause", "resume", "cancel"):
        x = cmd(action, f"{action} jobs: name them, or --book BOOK / --all" + (" (asks first)" if action == "cancel" else ""))
        x.add_argument("jobs", nargs="*", metavar="JOB")
        x.add_argument("--book", help=f"every job of this book that can be {PAST[action]}")
        x.add_argument("--all", dest="all_jobs", action="store_true", help=f"every job that can be {PAST[action]}")
        if action == "cancel":
            x.add_argument("--yes", action="store_true", help="don't ask")
    x = cmd("queue", "the render queue: show it, `order JOB…` (run these first), `hold`, `release`")
    x.add_argument("action", nargs="?", default="show", choices=("show", "order", "hold", "release"))
    x.add_argument("jobs", nargs="*", metavar="JOB")
    x = cmd("takes", "a book's takes; --export DIR writes their audio")
    x.add_argument("book")
    x.add_argument("--export", metavar="DIR", help="write each finished take as DIR/<take_id>.m4a")
    x.add_argument("--ids", help="only these takes (comma list)")
    x.add_argument("--favorites", action="store_true", help="only favourite takes")
    x = cmd("delete", "delete books (b_…) and takes (t_…); asks first")
    x.add_argument("ids", nargs="+", metavar="ID")
    x.add_argument("--yes", action="store_true", help="don't ask")
    cmd("outputs", "where a book's finished audiobook and chapter files are").add_argument("book")
    x = cmd("transcripts", "export the speech-check transcripts of the rendered chapters as JSONL (0600)")
    x.add_argument("book")
    x.add_argument("--out", required=True, metavar="FILE.jsonl", help="the file to write (book text goes only here)")
    x.add_argument("--sections", help="ids and ranges (default: every rendered chapter)")
    x.add_argument("--force", action="store_true", help="replace the file if it exists")
    cmd("calibrate", "measure which cues Drama 3 honours on this Mac").add_argument("--wait", action="store_true")
    cmd("status", "models, LLM, Zotero activity and the running job")


# ---- running ------------------------------------------------------------------------------------

def run(a, api, poll_s: float = 2.0) -> int:
    try:
        return HANDLERS[a.studio_cmd](a, api, poll_s)
    except UsageError as exc:
        return fail(a, str(exc), 2)
    except ControlError as exc:
        return fail(a, str(exc), 1)


def emit(obj) -> None:
    print(json.dumps(obj, indent=2, ensure_ascii=False))


def fail(a, message: str, code: int = 1) -> int:
    if getattr(a, "json", False):
        emit({"error": {"message": message}})
    else:
        print(message)
    return code


def confirm(question: str) -> bool:
    """Ask on the terminal (on stderr, so --json output stays clean); False when there is none."""
    if not sys.stdin.isatty():
        return False
    sys.stderr.write(f"{question} [y/N] ")
    sys.stderr.flush()
    return sys.stdin.readline().strip().lower() in ("y", "yes")


def progress(message: str) -> None:
    print(message, file=sys.stderr, flush=True)


def _dur(seconds) -> str:
    if seconds is None:
        return "?"
    s = float(seconds)
    if s < 60:
        return f"{s:.0f} s"
    if s < 3600:
        return f"{s / 60:.0f} min"
    return f"{int(s // 3600)} h {int(s % 3600 // 60)} min"


def _clock(ts) -> str:
    if ts is None:
        return "?"
    same_day = time.strftime("%Y%m%d", time.localtime(ts)) == time.strftime("%Y%m%d")
    return time.strftime("%H:%M" if same_day else "%a %H:%M", time.localtime(ts))


def _job_line(j: dict) -> str:
    return (f"{j['id']}  {j.get('kind') or '':9} {j['status']:9} {j.get('phase') or '':8} "
            f"{float(j.get('progress') or 0):.0%}  {j.get('book_title') or ''}")


# ---- books and sections ---------------------------------------------------------------------------

def _book_line(b: dict) -> str:
    parts = [f"{b['rendered']}/{b['included']} rendered", f"{b['todo']} to do"]
    if b["attention"]:
        parts.append(f"{b['attention']} need{'s' if b['attention'] == 1 else ''} attention")
    return (f"{b['id']}  {b.get('status') or '':9} {b['title']} — {b['author']} "
            f"({int(b.get('words_included') or 0):,} words; {', '.join(parts)})")


def _state_label(s: dict) -> str:
    st = s["state"]
    if st == "rendering":
        return f"rendering {float(s.get('progress') or 0):.0%}"
    if st == "queued":
        return f"queued #{s['position']}" if s.get("position") else "queued"
    if st == "issues":
        return f"{s.get('failed_units')} para. failed"
    return st.replace("_", " ")


def _print_sections(body: dict) -> None:
    print(f"{body['title']} — {body['author']} ({body['book_id']})")
    for s in body["sections"]:
        name = f"{s['label']} · {s['title']}" if s["label"] else s["title"]
        extra = (s["reason"] or "") if s["state"] == "excluded" else ("to do" if s["todo"] else "")
        print(f"  {s['id']:5} {_state_label(s):16} {name[:50]:50} {int(s['words'] or 0):>7,} words  {extra}".rstrip())


def h_import(a, api, _poll) -> int:
    res = control.import_books(api, a.paths, a.recursive)
    if a.json:
        emit(res)
    else:
        for b in res["imported"]:
            print(f"{b['id']}  {b['title']} — {b['author']}: {b['included']} of {b['sections']} sections, "
                  f"{int(b.get('words_included') or 0):,} words, ≈ {float(b.get('est_audio_s') or 0) / 3600:.1f} h of audio")
        if len(res["imported"]) == 1 and not res["failed"]:
            _print_sections(control.list_sections(api, res["imported"][0]["id"]))
        for f in res["failed"]:
            print(f"  ✗ {f['path']}: {f['error']}")
    return 1 if res["failed"] else 0


def h_books(a, api, _poll) -> int:
    res = control.list_books(api)
    if a.json:
        emit(res)
    else:
        for b in res["books"]:
            print(_book_line(b))
    return 0


def h_reingest(a, api, _poll) -> int:
    b = control.shape_book(control.call(api, "POST", f"/studio/books/{control._q(a.book)}/reingest", timeout=120))
    if a.json:
        emit(b)
    else:
        print(f"{b['id']}  {b['title']} — {b['author']}: read again ({b['sections']} sections)")
    return 0


def h_repackage(a, api, poll_s) -> int:
    job = control.shape_job(control.call(api, "POST", f"/studio/books/{control._q(a.book)}/repackage"))
    if not a.json:
        print(f"repackage job {job['id']} queued: {job.get('book_title') or job['book_id']}")
    if not a.wait:
        if a.json:
            emit(job)
        return 0
    res = _wait(api, [job["id"]], a.timeout, poll_s)
    if a.json:
        emit({**job, "wait": res})
    else:
        _print_finished(res)
    return _wait_code(res)


def h_sections(a, api, _poll) -> int:
    res = control.list_sections(api, a.book)
    if a.json:
        emit(res)
    else:
        _print_sections(res)
    return 0


def h_include(a, api, _poll) -> int:
    include = a.studio_cmd == "include"
    res = control.set_included(api, a.book, a.sections, include)
    if a.json:
        emit(res)
    else:
        changed = ", ".join(res["changed"]) or "nothing changed"
        print(f"{res['book_id']}: {'included' if include else 'left out'} {changed} "
              f"(now {res['included']} included, {int(res.get('words_included') or 0):,} words)")
    return 0


# ---- renders and jobs -----------------------------------------------------------------------------

def _wait(api, ids, timeout, poll_s) -> dict:
    last: dict[str, str] = {}

    def show(jobs):
        for j in jobs:
            line = f"{j['id']}  {j['status']:9} {j.get('phase') or '':8} {float(j.get('progress') or 0):.0%}  {j.get('current') or ''}"
            if j["status"] in ("running", "waiting") and j.get("eta_s") is not None:
                line += f"  ETA {_dur(j['eta_s'])}"
            if j.get("pause_reason"):
                line += f"  (paused: {j['pause_reason']})"
            if last.get(j["id"]) != line:
                last[j["id"]] = line
                progress(line)

    return control.wait_jobs(api, ids, timeout=timeout, poll_s=poll_s, on_update=show)


def _wait_code(res: dict) -> int:
    return 0 if res["ok"] else (TIMED_OUT if res["timed_out"] else 1)


def _print_finished(res: dict) -> None:
    for j in res["jobs"]:
        m4b = (j.get("output") or {}).get("m4b")
        print(f"{j['id']}  {j['status']:9} {j.get('book_title') or ''}" + (f"  → {m4b}" if m4b and j["status"] == "done" else ""))
    if res["timed_out"]:
        print("timed out: still running (wait again, or `lectern studio job JOB`)")


STYLE_SOURCES = {"last_render": "the book's newest render {id}", "take": "take {id}", "default": "the default one"}
STYLE_FLAGS = {"voice": "--voice", "expressiveness": "--expr", "direction": "--direction"}


def _style_line(style: dict) -> str:
    direction = f"“{style['direction']}”" if style.get("direction") else "no direction"
    changed = f", changed by {', '.join(STYLE_FLAGS[k] for k in style['changed'])}" if style["changed"] else ""
    return (f"  style: {style['voice'] or 'the default voice'}, expressiveness {style['expressiveness']}, {direction} "
            f"(from {STYLE_SOURCES[style['source']].format(id=style['id'])}{changed})")


def h_render(a, api, poll_s) -> int:
    style = {"voice": a.voice, "expressiveness": a.expr, "direction": a.direction}
    res = control.render(api, a.books, sections=a.sections, todo=a.todo, settings=style, from_take=a.from_take, again=a.again)
    if not a.json:
        for j in res["jobs"]:
            print(f"render job {j['id']} queued: {j.get('book_title') or j['book_id']} ({', '.join(j['sections'])})")
            print(_style_line(j["style"]))
        for s in res["skipped"]:
            print(f"skipped {s['book_id']}: {s['reason']}")
        for f in res["failed"]:
            print(f"render refused for {f['book_id']}: {f['error']}")
    code = 1 if res["failed"] else 0
    if a.wait and res["jobs"]:
        res["wait"] = _wait(api, [j["id"] for j in res["jobs"]], a.timeout, poll_s)
        code = code or _wait_code(res["wait"])
        if not a.json:
            _print_finished(res["wait"])
    if a.json:
        emit(res)
    return code


def h_jobs(a, api, _poll) -> int:
    res = control.list_jobs(api, book=a.book, status=a.status, kind=a.kind, limit=a.limit)
    if a.json:
        emit(res)
    else:
        for j in res["jobs"]:
            print(_job_line(j))
    return 0


def h_job(a, api, _poll) -> int:
    j = control.job_detail(api, a.job, events=a.events)
    if a.json:
        emit(j)
        return 0
    print(_job_line(j) + (f" — {j['current']}" if j.get("current") else ""))
    if j.get("message"):
        print(f"  message: {j['message']}")
    eta = j["eta"]
    if j["status"] in ("running", "waiting") and eta["remaining_s"] is not None:
        print(f"  ETA: {_dur(eta['remaining_s'])} (≈ {_clock(eta['finish_at'])})")
    elif eta["position"] is not None:
        print(f"  ETA: #{eta['position']} in the queue, starts ≈ {_clock(eta['start_at'])}, done ≈ {_clock(eta['finish_at'])}")
    if (j.get("output") or {}).get("m4b"):
        print(f"  output: {j['output']['m4b']}")
    if j["chapters"]:
        print("  chapters:")
        for c in j["chapters"]:
            failed = f"  {c['failed_units']} para. failed" if c.get("failed_units") else ""
            print(f"    {c['section_id']:5} {c.get('status') or '':8} {float(c.get('progress') or 0):>4.0%}  "
                  f"{(c.get('title') or '')[:50]}{failed}")
    if j["events"]:
        print("  events:")
        for e in j["events"]:
            print(f"    {_clock(e.get('at'))}  {e.get('text')}")
    return 0


def h_wait(a, api, poll_s) -> int:
    res = _wait(api, a.jobs, a.timeout, poll_s)
    if a.json:
        emit(res)
    else:
        _print_finished(res)
    return _wait_code(res)


def h_job_action(a, api, _poll) -> int:
    action = a.studio_cmd
    targets = control.job_targets(api, action, a.jobs, a.book, a.all_jobs)
    if action == "cancel" and targets[0] and not a.yes:
        listing = "\n".join(f"  {j['id']}  {j['kind']} · {j.get('book_title') or ''} ({j['status']})" for j in targets[0])
        if not confirm(f"Cancel {len(targets[0])} job(s)? A cancelled render can't be resumed.\n{listing}\n"):
            return fail(a, "Not confirmed: nothing was cancelled (pass --yes to go ahead without asking).")
    res = control.job_action(api, action, targets)
    if a.json:
        emit(res)
    else:
        for j in res["jobs"]:
            print(f"{PAST[action]} {j['id']} ({j['kind']} · {j.get('book_title') or ''}): now {j['status']}"
                  + (f" ({j['message']})" if j.get("message") else ""))
        for f in res["failed"]:
            print(f"  ✗ {f['id']}: {f['error']}")
        if not res["jobs"] and not res["failed"]:
            print(f"no jobs to {action}")
    return 1 if res["failed"] else 0


def h_queue(a, api, _poll) -> int:
    if a.jobs and a.action != "order":
        raise UsageError("Only `queue order` takes job ids.")
    q = control.queue(api, a.action, a.jobs)
    if a.json:
        emit(q)
        return 0
    head = "Queue" + (" (held: nothing new starts; `lectern studio queue release`)" if q["held"] else "")
    print(head + (f" — all done ≈ {_clock(q['est_finish_at'])}" if q.get("est_finish_at") else ""))
    for j in q["jobs"]:
        when = (f"≈ {_dur(j.get('est_remaining_s'))} left, done ≈ {_clock(j.get('est_finish_at'))}"
                if j.get("est_finish_at") else "not scheduled")
        print(f"  {j.get('position') or '-':>2}  {j['id']}  {j['kind']:9} {j['status']:9} "
              f"{float(j.get('progress') or 0):>4.0%}  {j.get('book_title') or '':30} {when}")
    if not q["jobs"]:
        print("  (empty)")
    return 0


# ---- takes, delete, outputs, transcripts ------------------------------------------------------------

def h_takes(a, api, _poll) -> int:
    if a.export:
        res = control.export_takes(api, a.book, a.export, ids=a.ids, favorites=a.favorites)
        if a.json:
            emit(res)
        else:
            for f in res["files"]:
                print(f"{f['take_id']}  → {f['path']}")
            for s in res["skipped"]:
                print(f"skipped {s['take_id']}: {s['reason']}")
        return 0
    if a.ids or a.favorites:
        raise UsageError("--ids and --favorites choose what --export writes.")
    res = control.list_takes(api, a.book)
    if a.json:
        emit(res)
    else:
        for t in res["takes"]:
            star = "★" if t["favorite"] else " "
            name = f" “{t['name']}”" if t.get("name") else ""
            print(f"{t['id']}  {t['status']:9} {star}{name} expr {t.get('expressiveness')}  {t.get('voice')}  "
                  f"{t.get('passage_title') or ''} ({t.get('words') or 0} words, {_dur(t.get('duration_s'))})")
    return 0


def h_delete(a, api, _poll) -> int:
    targets = control.delete_targets(api, a.ids)
    if not a.yes:
        listing = "\n".join(f"  {t['id']}  {t['kind']}: {t['title']}" for t in targets)
        note = "\nA book goes with its takes and jobs (finished audiobooks stay in their folder)." \
            if any(t["kind"] == "book" for t in targets) else ""
        if not confirm(f"Delete {len(targets)} item(s)? This can't be undone.\n{listing}{note}\n"):
            return fail(a, "Not confirmed: nothing was deleted (pass --yes to go ahead without asking).")
    res = control.delete(api, targets)
    if a.json:
        emit(res)
    else:
        for i in res["deleted"]:
            print(f"deleted {i}")
        for f in res["failed"]:
            print(f"  ✗ {f['id']}: {f['error']}")
    return 1 if res["failed"] else 0


def h_outputs(a, api, _poll) -> int:
    res = control.outputs(api, a.book)
    if a.json:
        emit(res)
        return 0
    print(f"{res['title']} — {res['author']} ({res['book_id']})")
    print(f"  folder: {res['folder'] or '(nothing rendered yet)'}")
    if res["m4b"]:
        print(f"  m4b:    {res['m4b']}" + ("" if res["m4b_exists"] else "  (missing)"))
    for c in res["chapters"]:
        print(f"  {c['section_id']:5} {c['file']}  {_dur(c.get('duration_s'))}" + ("" if c["exists"] else "  (missing)"))
    return 0


def h_transcripts(a, api, _poll) -> int:
    res = control.transcripts(api, a.book, a.out, sections=a.sections, overwrite=a.force)
    if a.json:
        emit(res)
    else:
        failed = f", {res['failed_units']} failed the speech check" if res["failed_units"] else ""
        missing = f", {res['missing']} missing" if res["missing"] else ""
        print(f"wrote {res['units']} units ({len(res['sections'])} chapters{failed}{missing}) to {res['out']}")
    return 0


# ---- calibrate, status ------------------------------------------------------------------------------

def h_calibrate(a, api, poll_s) -> int:
    job = control.shape_job(control.call(api, "POST", "/studio/calibrate", {}))
    if not a.json:
        print(f"calibration job {job['id']} queued")
    if not a.wait:
        if a.json:
            emit(job)
        return 0
    res = _wait(api, [job["id"]], None, poll_s)
    if a.json:
        emit({**job, "wait": res})
    else:
        print(f"report: {(res['jobs'][0].get('output') or {}).get('folder')}")
    return _wait_code(res)


def h_status(a, api, _poll) -> int:
    st = control.call(api, "GET", "/studio/status")
    if a.json:
        emit(st)
    else:
        print(f"models: {[m['key'] for m in st['models']['loaded']] or 'none'} · LLM loaded: {st['llm']['loaded']} · "
              f"Zotero active: {st['zotero']['active']} · job: {(st['job'] or {}).get('id', 'none')}")
    return 0


HANDLERS = {"import": h_import, "books": h_books, "reingest": h_reingest, "repackage": h_repackage,
            "sections": h_sections, "include": h_include, "exclude": h_include, "render": h_render, "jobs": h_jobs,
            "job": h_job, "wait": h_wait, "pause": h_job_action, "resume": h_job_action, "cancel": h_job_action,
            "queue": h_queue, "takes": h_takes, "delete": h_delete, "outputs": h_outputs,
            "transcripts": h_transcripts, "calibrate": h_calibrate, "status": h_status}

