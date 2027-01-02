"""Batch control of the Audiobook Studio: the operations behind `lectern studio …` and the tools of
`lectern mcp` (guide: docs/AGENTS.md; design: docs/superpowers/specs/2026-12-08-agent-cli-design.md).

Every operation takes `api(method, path, body=None, timeout=…) -> (status, body)` — `lectern.cli.api`,
which adds the bearer token — and returns plain dicts with the stable fields the design lists. They
carry ids, titles, counts, states and paths, never the book's text; only `transcripts` handles text,
and it writes it to the file the user names (0600) and nowhere else.
"""

from __future__ import annotations

import json
import os
import tempfile
import time
from pathlib import Path
from urllib.parse import quote

TERMINAL = ("done", "failed", "cancelled")
STATUSES = ("queued", "running", "waiting", "paused", "done", "failed", "cancelled")
KINDS = ("render", "take", "align", "voices", "calibrate", "repackage")
IN_PROGRESS = ("rendering", "queued", "paused")       # a section's render_state that locks it
ATTENTION = ("failed", "missing", "issues")
BOOK_SUFFIXES = (".epub", ".pdf")
DEFAULT_STYLE = {"voice": None, "expressiveness": 35, "direction": ""}
UNREACHABLE = "The Lectern service isn't reachable: is it running? (`lectern status`, `lectern start`)"

# Which jobs `--book` / `--all` pick for each action (ids named one by one are passed through as they are).
PICK = {"pause": lambda j: j["status"] in ("queued", "running", "waiting"),
        "resume": lambda j: j["status"] == "paused",
        "cancel": lambda j: j["status"] not in TERMINAL}


class ControlError(Exception):
    """The service refused, or the request can't be made; the message says why (and what to do)."""


class UsageError(ControlError):
    """The arguments don't make a request (the CLI exits 2)."""


# ---- talking to the service -------------------------------------------------------------------

def _q(value: str) -> str:
    return quote(str(value), safe="")


def error_message(body) -> str:
    if isinstance(body, dict):
        err = body.get("error")
        if isinstance(err, dict):
            return str(err.get("message") or err)
        return str(err or body)
    if isinstance(body, bytes):
        body = body.decode(errors="replace")
    return str(body)[:200]


def call(api, method: str, path: str, body: dict | None = None, timeout: float = 30.0):
    code, data = api(method, path, body, timeout=timeout)
    if code == 0:
        raise ControlError(UNREACHABLE)
    if code != 200:
        raise ControlError(error_message(data))
    return data


def _split(value) -> list[str]:
    """None, "a,b" or ["a", "b,c"] -> ["a", "b", "c"]."""
    if not value:
        return []
    items = [value] if isinstance(value, str) else list(value)
    return [x.strip() for item in items for x in str(item).split(",") if x.strip()]


# ---- shapes (stable fields; new ones may be added, none removed) -------------------------------

JOB_KEYS = ("id", "kind", "status", "pause_reason", "message", "book_id", "book_title", "phase", "progress",
            "current", "eta_s", "created_at", "started_at", "finished_at", "take_id")


def shape_job(j: dict) -> dict:
    out = {k: j.get(k) for k in JOB_KEYS}
    out["output"] = j.get("output") or {"folder": None, "m4b": None}
    return out


def shape_section(s: dict) -> dict:
    """A section's state with the app's precedence (`ChapterState`): an unfinished or failed render, then
    excluded, a missing file, not rendered, rendered with failed paragraphs, rendered."""
    rs, rendered = s.get("render_state") or {}, s.get("rendered")
    state = rs.get("state")
    if state not in ("rendering", "queued", "paused", "failed"):
        if not s.get("include"):
            state = "excluded"
        elif state == "missing" and rendered is None:
            state = "missing"
        elif rendered is None:
            state = "not_rendered"
        else:
            state = "issues" if rendered.get("failed_units") else "rendered"
    r = rendered or {}
    return {"id": s["id"], "label": s.get("label") or "", "title": s.get("title") or "", "kind": s.get("kind"),
            "words": s.get("words", 0), "est_audio_s": s.get("est_audio_s"), "include": bool(s.get("include")),
            "reason": s.get("reason"), "state": state,
            "todo": bool(s.get("include")) and rendered is None and rs.get("state") not in IN_PROGRESS,
            "attention": state in ATTENTION, "file": r.get("file"), "duration_s": r.get("duration_s"),
            "failed_units": r.get("failed_units"), "job_id": rs.get("job_id") or r.get("job_id"),
            "progress": rs.get("progress"), "position": rs.get("position")}


def shape_book(b: dict) -> dict:
    sections = [shape_section(s) for s in b.get("sections", [])]
    return {"id": b["id"], "title": b.get("title"), "author": b.get("author"), "status": b.get("status"),
            "sections": len(sections), "included": sum(s["include"] for s in sections),
            "rendered": sum(s["file"] is not None for s in sections), "todo": sum(s["todo"] for s in sections),
            "attention": sum(s["attention"] for s in sections), "words_included": b.get("words_included"),
            "est_audio_s": b.get("est_audio_s"), "output": b.get("output") or {"folder": None, "m4b": None}}


def shape_take(t: dict) -> dict:
    p, st, ch = t.get("passage") or {}, t.get("settings") or {}, t.get("checks") or {}
    return {"id": t["id"], "book_id": t.get("book_id"), "number": t.get("number"), "name": t.get("name"),
            "status": t.get("status"), "favorite": bool(t.get("favorite")), "created_at": t.get("created_at"),
            "duration_s": t.get("duration_s"), "section_id": p.get("section_id"), "passage_title": p.get("title"),
            "words": p.get("words"), "voice": st.get("voice"), "expressiveness": st.get("expressiveness"),
            "direction": st.get("direction"), "fidelity_ok": ch.get("fidelity_ok"), "wer": ch.get("wer"),
            "job_id": t.get("job_id")}


def shape_queue(q: dict) -> dict:
    extra = ("position", "words", "est_remaining_s", "est_start_at", "est_finish_at")
    return {"held": bool(q.get("held")), "est_finish_at": q.get("est_finish_at"),
            "jobs": [{**shape_job(j), **{k: j.get(k) for k in extra}} for j in q.get("jobs", [])]}


# ---- status, books, sections ------------------------------------------------------------------

def status(api) -> dict:
    st = call(api, "GET", "/studio/status")
    mem = st.get("memory") or {}
    return {"service_up": True, "version": (st.get("service") or {}).get("version"),
            "models_loaded": [m.get("key") for m in (st.get("models") or {}).get("loaded", [])],
            "llm_loaded": (st.get("llm") or {}).get("loaded"), "zotero_active": (st.get("zotero") or {}).get("active"),
            "memory": {k: mem.get(k) for k in ("available_gb", "total_gb", "pressure")},
            "job": shape_job(st["job"]) if st.get("job") else None}


def list_books(api) -> dict:
    return {"books": [shape_book(b) for b in call(api, "GET", "/studio/books")["books"]]}


def get_book(api, book: str) -> dict:
    if not book:
        raise UsageError("Name a book (its id, e.g. b_1a2b3c4d: `lectern studio books`).")
    return call(api, "GET", f"/studio/books/{_q(book)}")


def list_sections(api, book: str) -> dict:
    b = get_book(api, book)
    return {"book_id": b["id"], "title": b.get("title"), "author": b.get("author"),
            "sections": [shape_section(s) for s in b["sections"]]}


def resolve_sections(specs, order: list[str]) -> list[str]:
    """Section ids from "s03", "s03-s07" (inclusive, in book order) and comma lists, in the order given,
    each once. ControlError for an unknown id, a backwards range or nothing at all."""
    ids = [x.lower() for x in order]
    out: list[str] = []
    for part in (x.lower() for x in _split(specs)):
        if part in ids:
            out.append(part)
            continue
        a, sep, b = part.partition("-")
        for end in ((a, b) if sep else (part,)):
            if end not in ids:
                raise ControlError(f"No section '{end}' in this book (it has {_span(ids)}).")
        i, j = ids.index(a), ids.index(b)
        if i > j:
            raise ControlError(f"The range '{part}' runs backwards: write {b}-{a}.")
        out += ids[i:j + 1]
    if not out:
        raise UsageError("Name the sections: s03, s03-s07 or s03,s05.")
    return list(dict.fromkeys(out))


def _span(ids: list[str]) -> str:
    return f"{ids[0]}–{ids[-1]}" if ids else "no sections"


def set_included(api, book: str, specs, include: bool) -> dict:
    b = get_book(api, book)
    ids = resolve_sections(specs, [s["id"] for s in b["sections"]])
    before = {s["id"]: bool(s["include"]) for s in b["sections"]}
    after = call(api, "PATCH", f"/studio/books/{_q(b['id'])}/sections", {"include": {i: include for i in ids}})
    return {"book_id": after["id"], "changed": [i for i in ids if before[i] != include],
            "included": sum(bool(s["include"]) for s in after["sections"]),
            "words_included": after.get("words_included")}


# ---- render -----------------------------------------------------------------------------------

STYLE_KEYS = ("voice", "expressiveness", "direction")


def own_style(api, book_id: str, jobs: list[dict]) -> tuple[str, str | None, dict]:
    """(source, its id, settings) of the style a book renders in when none is named, by the app's rule
    (`BookStyle.initial`): its newest render's, whatever became of that, else its newest finished favourite take's,
    else the default one."""
    renders = [j for j in jobs if j.get("kind") == "render" and j.get("book_id") == book_id and j.get("settings")]
    if renders:
        newest = max(renders, key=lambda j: (j.get("created_at") or 0, j["id"]))
        return "last_render", newest["id"], newest["settings"]
    takes = [t for t in call(api, "GET", f"/studio/books/{_q(book_id)}/takes")["takes"]
             if t.get("favorite") and t.get("status") == "done" and t.get("settings")]
    if takes:
        newest = max(takes, key=lambda t: (t.get("created_at") or 0, t.get("number") or 0))
        return "take", newest["id"], newest["settings"]
    return "default", None, dict(DEFAULT_STYLE)


def _nothing_to_do(again: bool, named: bool, waiting: int) -> str:
    text = "nothing still to do" + (f" ({waiting} in an unfinished render)" if waiting else "")
    if again:
        return text
    return text + (": without --todo (MCP: todo), the sections you name are rendered again" if named
                   else ": --again (MCP: again: true) renders finished sections again")


def render(api, books, sections=None, todo: bool = False, settings: dict | None = None,
           from_take: str | None = None, again: bool = False) -> dict:
    """Queue a render per book. Without `sections` (ids, ranges) it covers what is still to do (included, never
    rendered, in no unfinished render — the app's rule); `again`: the included sections that are rendered, too.
    `sections` are rendered as they are named, finished or not; with `todo`, those of them still to do.
    The style is `from_take`'s, else the book's own (`own_style`), with what `settings` names changed in it.
    Every book is checked before anything is queued; a book with nothing left is `skipped`."""
    refs = list(dict.fromkeys(_split(books)))
    if not refs:
        raise UsageError("Name at least one book.")
    if again and todo:
        raise UsageError("Use --again or --todo (MCP: again or todo), not both.")
    plans, skipped = [], []
    for ref in refs:
        b = get_book(api, ref)
        states = {s["id"]: s for s in map(shape_section, b["sections"])}
        named = bool(_split(sections))
        chosen = resolve_sections(sections, list(states)) if named else list(states)
        waiting = sum(states[i]["include"] and states[i]["state"] in IN_PROGRESS for i in chosen)
        if again and not named:
            chosen = [i for i in chosen if states[i]["include"] and states[i]["state"] not in IN_PROGRESS]
        elif todo or not named:
            chosen = [i for i in chosen if states[i]["todo"]]
        if not chosen:
            skipped.append({"book_id": b["id"], "reason": _nothing_to_do(again, named, waiting)})
            continue
        plans.append((b["id"], chosen))
    changes = {k: v for k, v in (settings or {}).items() if v is not None}
    take = call(api, "GET", f"/studio/takes/{_q(from_take)}") if from_take and plans else None
    known = call(api, "GET", "/studio/jobs")["jobs"] if plans and take is None else []
    styles = {book_id: ("take", take["id"], take["settings"]) if take else own_style(api, book_id, known)
              for book_id, _chosen in plans}
    jobs, failed = [], []
    for book_id, chosen in plans:
        source, origin, style = styles[book_id]
        whole_take = source == "take" and not changes      # the service then notes which take it is
        body = {"settings": None if whole_take else {**style, **changes}, "sections": chosen,
                "from_take": origin if whole_take else None}
        code, job = api("POST", f"/studio/books/{_q(book_id)}/renders", body, timeout=30)
        if code == 0:
            raise ControlError(UNREACHABLE)
        if code == 200:
            used = job.get("settings") or {**style, **changes}      # the service's answer names the default voice
            jobs.append({**shape_job(job), "sections": chosen,
                         "style": {**{k: used.get(k) for k in STYLE_KEYS}, "source": source, "id": origin,
                                   "changed": [k for k in STYLE_KEYS if k in changes]}})
        else:
            failed.append({"book_id": book_id, "error": error_message(job)})
    return {"jobs": jobs, "skipped": skipped, "failed": failed}


# ---- import -----------------------------------------------------------------------------------

def _scan(folder: Path, recursive: bool) -> list[Path]:
    found = []
    for entry in sorted(folder.iterdir()):
        if entry.name.startswith("."):
            continue
        if entry.suffix.lower() in BOOK_SUFFIXES:
            found.append(entry)                   # a file, or an .epub folder (Apple Books)
        elif recursive and entry.is_dir():
            found += _scan(entry, recursive)
    return found


def import_candidates(paths, recursive: bool = False) -> tuple[list[Path], list[dict]]:
    """The books to import from files, `.epub` folders and folders of books (`recursive`: their
    subfolders too); paths that can't be imported go to the second list with the reason."""
    found, failed = [], []
    for raw in _split_paths(paths):
        p = Path(raw).expanduser().resolve()
        if not p.exists():
            failed.append({"path": str(p), "error": "No such file or folder."})
        elif p.suffix.lower() in BOOK_SUFFIXES or not p.is_dir():
            found.append(p)                       # the service explains anything it can't read
        else:
            books = _scan(p, recursive)
            if books:
                found += books
            else:
                failed.append({"path": str(p), "error": "No EPUB or PDF files in this folder"
                               + ("." if recursive else " (-r searches its subfolders).")})
    return list(dict.fromkeys(found)), failed


def _split_paths(paths) -> list[str]:
    return [paths] if isinstance(paths, str) else [str(p) for p in paths or []]


def import_books(api, paths, recursive: bool = False) -> dict:
    found, failed = import_candidates(paths, recursive)
    if not found and not failed:
        raise UsageError("Name the files or folders to import.")
    imported = []
    for p in found:
        code, body = api("POST", "/studio/books", {"path": str(p)}, timeout=120)
        if code == 0:
            raise ControlError(UNREACHABLE)
        if code == 200:
            imported.append(shape_book(body))
        else:
            failed.append({"path": str(p), "error": error_message(body)})
    return {"imported": imported, "failed": failed}


# ---- jobs -------------------------------------------------------------------------------------

def list_jobs(api, book: str | None = None, status=None, kind=None, limit: int | None = None) -> dict:
    statuses, kinds = _split(status), _split(kind)
    unknown = [s for s in statuses if s not in (*STATUSES, "unfinished")] + [k for k in kinds if k not in KINDS]
    if unknown:
        raise UsageError(f"Unknown status or kind: {', '.join(unknown)} (statuses: {', '.join(STATUSES)}, "
                         f"unfinished; kinds: {', '.join(KINDS)}).")
    out = []
    for j in call(api, "GET", "/studio/jobs")["jobs"]:
        if book and j.get("book_id") != book:
            continue
        if statuses and not (j["status"] in statuses or ("unfinished" in statuses and j["status"] not in TERMINAL)):
            continue
        if kinds and j.get("kind") not in kinds:
            continue
        out.append(shape_job(j))
    return {"jobs": out[:limit] if limit else out}


def job_detail(api, job_id: str, events: int = 10) -> dict:
    j = call(api, "GET", f"/studio/jobs/{_q(job_id)}")
    now = time.time()
    eta = {"remaining_s": None, "finish_at": None, "position": None, "start_at": None}
    if j["status"] not in TERMINAL:
        if j.get("kind") in ("render", "calibrate"):
            entry = next((x for x in call(api, "GET", "/studio/queue").get("jobs", []) if x["id"] == j["id"]), None)
            if entry:
                eta.update(remaining_s=entry.get("est_remaining_s"), finish_at=entry.get("est_finish_at"),
                           position=entry.get("position"), start_at=entry.get("est_start_at"))
        if j.get("eta_s") is not None and j["status"] in ("running", "waiting"):
            left = max(0.0, float(j["eta_s"]) - (now - float(j.get("eta_at") or now)))
            eta.update(remaining_s=round(left), finish_at=now + left)
    settings = j.get("settings") or {}
    chapter_keys = ("section_id", "title", "status", "progress", "duration_s", "file", "failed_units", "wer")
    return {**shape_job(j), "settings": {k: settings.get(k) for k in ("voice", "expressiveness", "direction")},
            "chapters": [{k: c.get(k) for k in chapter_keys} for c in j.get("chapters") or []],
            "events": (j.get("events") or [])[-events:] if events > 0 else [], "eta": eta}


def job_targets(api, action: str, ids=(), book: str | None = None, all_jobs: bool = False) -> tuple[list, list]:
    """(jobs to act on, [{id, error}] for ids that name no job)."""
    if action not in PICK:
        raise UsageError(f"Unknown action {action!r}.")
    ids = list(dict.fromkeys(_split(ids)))
    if ids and (book or all_jobs):
        raise UsageError("Name jobs, or use --book / --all, not both.")
    if not ids and not (book or all_jobs):
        raise UsageError(f"Name the jobs to {action}, or use --book BOOK or --all.")
    jobs = call(api, "GET", "/studio/jobs")["jobs"]
    if ids:
        by_id = {j["id"]: j for j in jobs}
        return ([shape_job(by_id[i]) for i in ids if i in by_id],
                [{"id": i, "error": f"No job '{i}'."} for i in ids if i not in by_id])
    return [shape_job(j) for j in jobs if (not book or j.get("book_id") == book) and PICK[action](j)], []


def job_action(api, action: str, targets: tuple[list, list]) -> dict:
    jobs, failed = targets
    done, failed = [], list(failed)
    for j in jobs:
        code, body = api("POST", f"/studio/jobs/{_q(j['id'])}/{action}", {}, timeout=30)
        if code == 0:
            raise ControlError(UNREACHABLE)
        if code == 200:
            done.append(shape_job(body))
        else:
            failed.append({"id": j["id"], "error": error_message(body)})
    return {"action": action, "jobs": done, "failed": failed}


def wait_jobs(api, ids, timeout: float | None = None, poll_s: float = 2.0, on_update=None,
              sleep=time.sleep, clock=time.monotonic) -> dict:
    """Until every job is done, failed or cancelled (pauses are waited through), or `timeout` seconds."""
    ids = list(dict.fromkeys(_split(ids)))
    if not ids:
        raise UsageError("Name the jobs to wait for.")
    deadline = None if timeout is None else clock() + max(0.0, float(timeout))
    while True:
        jobs = [shape_job(call(api, "GET", f"/studio/jobs/{_q(i)}", timeout=15)) for i in ids]
        if on_update is not None:
            on_update(jobs)
        finished = all(j["status"] in TERMINAL for j in jobs)
        if finished or (deadline is not None and clock() >= deadline):
            return {"ok": finished and all(j["status"] == "done" for j in jobs), "finished": finished,
                    "timed_out": not finished, "jobs": jobs}
        sleep(poll_s if deadline is None else max(0.0, min(poll_s, deadline - clock())))


# ---- the queue --------------------------------------------------------------------------------

def queue(api, action: str = "show", ids=()) -> dict:
    if action == "show":
        return shape_queue(call(api, "GET", "/studio/queue"))
    if action == "order":
        ids = list(dict.fromkeys(_split(ids)))
        if not ids:
            raise UsageError("Name the jobs to run first, in order: queue order JOB…")
        return shape_queue(call(api, "POST", "/studio/queue/order", {"job_ids": ids}))
    if action in ("hold", "release"):
        return shape_queue(call(api, "POST", f"/studio/queue/{action}", {}))
    raise UsageError(f"Unknown queue action {action!r}: show, order, hold or release.")


# ---- takes, delete ----------------------------------------------------------------------------

def list_takes(api, book: str) -> dict:
    b = get_book(api, book)
    return {"book_id": b["id"], "takes": [shape_take(t) for t in call(api, "GET", f"/studio/books/{_q(b['id'])}/takes")["takes"]]}


def export_takes(api, book: str, out_dir, ids=None, favorites: bool = False) -> dict:
    """Finished takes' audio as `<take_id>.m4a` (0600) in `out_dir`."""
    takes = list_takes(api, book)["takes"]
    wanted = list(dict.fromkeys(_split(ids)))
    unknown = [i for i in wanted if i not in {t["id"] for t in takes}]
    if unknown:
        raise ControlError(f"No take {', '.join(unknown)} in this book (`lectern studio takes {book}`).")
    out = Path(out_dir).expanduser().resolve()
    out.mkdir(parents=True, exist_ok=True)
    files, skipped = [], []
    for t in takes:
        if (wanted and t["id"] not in wanted) or (favorites and not t["favorite"]):
            continue
        if t["status"] != "done":
            skipped.append({"take_id": t["id"], "reason": f"not finished ({t['status']})"})
            continue
        code, data = api("GET", f"/studio/takes/{_q(t['id'])}/audio", None, timeout=120)
        if code == 0:
            raise ControlError(UNREACHABLE)
        if code != 200 or not isinstance(data, bytes):
            skipped.append({"take_id": t["id"], "reason": error_message(data)})
            continue
        path = out / f"{t['id']}.m4a"
        write_private(path, data)
        files.append({"take_id": t["id"], "path": str(path), "bytes": len(data)})
    return {"out": str(out), "files": files, "skipped": skipped}


def delete_targets(api, ids) -> list[dict]:
    """What `delete` would remove: [{id, kind, title}]; ControlError before anything is deleted when an
    id is not a book or take id, or names nothing."""
    ids = list(dict.fromkeys(_split(ids)))
    if not ids:
        raise UsageError("Name the books (b_…) or takes (t_…) to delete.")
    out = []
    for i in ids:
        if i.startswith("b_"):
            b = get_book(api, i)
            out.append({"id": i, "kind": "book", "title": f"{b.get('title')} — {b.get('author')}"})
        elif i.startswith("t_"):
            t = call(api, "GET", f"/studio/takes/{_q(i)}")
            out.append({"id": i, "kind": "take",
                        "title": f"take {t.get('number')} · {(t.get('passage') or {}).get('title', '')}"})
        else:
            raise ControlError(f"'{i}' is not a book (b_…) or take (t_…) id.")
    return out


def delete(api, targets: list[dict]) -> dict:
    deleted, failed = [], []
    for item in targets:
        path = f"/studio/{'books' if item['kind'] == 'book' else 'takes'}/{_q(item['id'])}"
        code, body = api("DELETE", path, None, timeout=120)
        if code == 0:
            raise ControlError(UNREACHABLE)
        if code == 200:
            deleted.append(item["id"])
        else:
            failed.append({"id": item["id"], "error": error_message(body)})
    return {"deleted": deleted, "failed": failed}


# ---- outputs, transcripts ---------------------------------------------------------------------

def outputs(api, book: str) -> dict:
    b = get_book(api, book)
    chapters = [{"section_id": s["id"], "title": s.get("title"), "file": s["rendered"]["file"],
                 "exists": Path(s["rendered"]["file"]).exists(), "duration_s": s["rendered"].get("duration_s")}
                for s in b["sections"] if (s.get("rendered") or {}).get("file")]
    out = b.get("output") or {}
    folder = out.get("folder") or (str(Path(chapters[0]["file"]).parent) if chapters else None)
    m4b = out.get("m4b")
    return {"book_id": b["id"], "title": b.get("title"), "author": b.get("author"), "folder": folder,
            "m4b": m4b, "m4b_exists": bool(m4b) and Path(m4b).exists(), "chapters": chapters}


def transcripts(api, book: str, out, sections=None, overwrite: bool = False) -> dict:
    """The speech-check transcripts of the rendered chapters as JSONL (a row per narrated unit; fields in
    docs/AGENTS.md), written only to `out` (0600). The result has counts and the path, never text."""
    path = Path(out).expanduser().resolve()
    if path.is_dir():
        raise ControlError(f"{path} is a folder: name the .jsonl file to write.")
    if path.exists() and not overwrite:
        raise ControlError(f"{path} already exists: pass --force (MCP: overwrite: true) to replace it.")
    b = get_book(api, book)
    ids = resolve_sections(sections, [s["id"] for s in b["sections"]]) if _split(sections) else None
    query = f"?sections={_q(','.join(ids))}" if ids else ""
    body = call(api, "GET", f"/studio/books/{_q(b['id'])}/transcripts{query}", timeout=300)
    rows = body.get("units") or []
    if not rows:
        raise ControlError("Nothing to export: no rendered chapters" + (" in that selection." if ids else "."))
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    write_private(path, "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows).encode())
    return {"book_id": b["id"], "out": str(path), "units": len(rows),
            "sections": list(dict.fromkeys(r["section_id"] for r in rows)),
            "failed_units": sum(1 for r in rows if r.get("ok") is False), "missing": int(body.get("missing") or 0)}


def write_private(path: Path, data: bytes) -> None:
    """Atomically, readable by this user only (0600), whatever was there before."""
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(data)
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except BaseException:
        Path(tmp).unlink(missing_ok=True)
        raise
