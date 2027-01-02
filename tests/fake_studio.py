"""An in-memory fake of the `/studio` API, shaped like `lectern.cli.api` (method, path, body, timeout) ->
(status, body): two books in every state a section can be in, jobs, takes and the queue. For the
`lectern studio …` batch commands and the `lectern mcp` tools; no service, no network."""

from __future__ import annotations

import copy
import time
from urllib.parse import parse_qs, unquote, urlsplit

BOOK_TEXT = "Few Yosemite visitors ever see snow avalanches."   # must never appear in listings


def _section(sid, title, words, *, include=True, reason=None, rendered=None, state=None, kind="chapter", label=""):
    return {"id": sid, "index": int(sid[1:]), "label": label, "title": title, "kind": kind, "include": include,
            "reason": reason, "words": words, "est_audio_s": round(words / 155 * 60, 1),
            "rendered": rendered, "render_state": state}


def _rendered(path, job_id, failed=0):
    return {"file": path, "duration_s": 600.0, "finished_at": 1.0, "job_id": job_id, "failed_units": failed,
            "wer": 0.02, "issues": [], "settings": {"voice": "drama3-narrator"}, "from_take": None}


def _state(state, job_id, position=None, progress=0.0, message=None):
    return {"state": state, "job_id": job_id, "progress": progress, "position": position, "message": message}


def _job(jid, kind, book_id, title, status, *, progress=0.0, eta_s=None, phase="narrate", take_id=None, **kw):
    now = time.time()
    job = {"id": jid, "kind": kind, "book_id": book_id, "book_title": title, "author": "", "status": status,
           "pause_reason": kw.pop("pause_reason", None), "message": None, "phase": phase,
           "phases": {}, "progress": progress, "current": kw.pop("current", ""), "eta_s": eta_s, "eta_at": now,
           "queue_pos": now, "audio_done_s": 0.0, "audio_total_s": 0.0, "created_at": kw.pop("created_at", now),
           "started_at": None, "finished_at": None,
           "settings": {"voice": "drama3-narrator", "expressiveness": 35, "direction": "", "advanced": {}},
           "take_id": take_id, "output": {"folder": None, "m4b": None}, "chapters": kw.pop("chapters", []),
           "events": kw.pop("events", []), "stats": {"narrate_s": 0.0, "narrate_words": 0}}
    job.update(kw)
    return job


def _take(tid, number, status, *, favorite=False, name=None):
    return {"id": tid, "book_id": "b_aaaa1111", "number": number, "name": name, "created_at": 100.0 + number,
            "status": status, "favorite": favorite,
            "settings": {"voice": "drama3-narrator", "expressiveness": 35, "direction": "Calm.", "advanced": {}},
            "passage": {"section_id": "s02", "start": 0, "end": 1, "title": "Ch. 1 · Snow", "words": 120},
            "duration_s": 42.0, "audio_url": f"/studio/takes/{tid}/audio",
            "segments": [{"paragraph_id": "s02.p001", "kind": "text", "text": BOOK_TEXT, "words": []}],
            "checks": {"fidelity_ok": True, "wer": 0.0, "cues": 2}, "job_id": f"j_take_{number}"}


class FakeStudio:
    def __init__(self, tmp_path=None):
        self.calls: list[tuple[str, str, dict | None]] = []
        self.down = False
        self.held = False
        self.importable: dict[str, dict] = {}      # path -> book the "import" returns
        self.script: dict[str, list[str]] = {}     # job id -> statuses its next GETs report
        out = str(tmp_path / "Audiobooks" / "A. Chen – Ace of Spades") if tmp_path else "/nonexistent"
        self.books = {
            "b_aaaa1111": {
                "id": "b_aaaa1111", "title": "Ace of Spades", "author": "A. Chen", "language": "en", "source": "epub",
                "status": "rendering", "words_included": 15000, "est_audio_s": 5806.5,
                "output": {"folder": out, "m4b": out + "/Ace of Spades.m4b"},
                "sections": [
                    _section("s01", "Preface", 800, include=False, reason="front matter", kind="front"),
                    _section("s02", "Snow", 3000, label="Chapter 1", rendered=_rendered(out + "/01 – Snow.m4a", "j_5")),
                    _section("s03", "Rain", 2500, label="Chapter 2", rendered=_rendered(out + "/02 – Rain.m4a", "j_5", 2)),
                    _section("s04", "Hail", 2000, label="Chapter 3", state=_state("queued", "j_2", position=2)),
                    _section("s05", "Fog", 2500, label="Chapter 4"),
                    _section("s06", "Wind", 2500, label="Chapter 5",
                             state=_state("failed", "j_6", message="LM Studio is not reachable")),
                    _section("s07", "Frost", 2500, label="Chapter 6",
                             state=_state("missing", "j_5", progress=1.0, message="The chapter file is gone: 06.m4a")),
                ]},
            "b_bbbb2222": {
                "id": "b_bbbb2222", "title": "Book of Rain", "author": "B. Diaz", "language": "en", "source": "pdf",
                "status": "new", "words_included": 4000, "est_audio_s": 1548.4, "output": {"folder": None, "m4b": None},
                "sections": [_section("s01", "One", 2000), _section("s02", "Two", 2000)]},
        }
        t0 = time.time() - 1000
        self.jobs = {j["id"]: j for j in [
            _job("j_1", "render", "b_aaaa1111", "Ace of Spades", "running", progress=0.4, eta_s=3600,
                 current="Ch. 3 · Hail", created_at=t0 + 5,
                 chapters=[{"section_id": "s05", "title": "Chapter 4. Fog", "status": "done", "progress": 1.0,
                            "duration_s": 600.0, "file": out + "/04 – Fog.m4a", "failed_units": 0, "wer": 0.01,
                            "units": 12, "issues": []},
                           {"section_id": "s04", "title": "Chapter 3. Hail", "status": "running", "progress": 0.3,
                            "duration_s": None}],
                 events=[{"at": t0 + i, "text": f"event {i}"} for i in range(15)]),
            _job("j_2", "render", "b_aaaa1111", "Ace of Spades", "queued", created_at=t0 + 4),
            _job("j_3", "take", "b_aaaa1111", "Ace of Spades", "done", progress=1.0, take_id="t_aaaa1111_001",
                 created_at=t0 + 3),
            _job("j_4", "render", "b_bbbb2222", "Book of Rain", "paused", pause_reason="user", created_at=t0 + 2),
            _job("j_5", "render", "b_aaaa1111", "Ace of Spades", "done", progress=1.0, created_at=t0 + 1),
        ]}
        self.takes = {t["id"]: t for t in [
            _take("t_aaaa1111_001", 1, "done", favorite=True, name="calm"),
            _take("t_aaaa1111_002", 2, "done"),
            _take("t_aaaa1111_003", 3, "running"),
        ]}
        self.transcripts = [
            {"book_id": "b_aaaa1111", "section_id": sid, "job_id": "j_5", "unit": f"{sid}.p001#0",
             "paragraph_id": f"{sid}.p001", "kind": "text", "voice": "drama3-narrator", "text": BOOK_TEXT,
             "tts_text": BOOK_TEXT, "heard": "few yosemite visitors ever see snow avalanches", "wer": 0.0,
             "errors": 0, "ok": ok, "problem": None, "attempts": 1, "duration_s": 3.1,
             "audio": f"/tmp/units/{sid}.flac"} for sid, ok in (("s02", True), ("s03", False))]

    # ---- the fake API ------------------------------------------------------------------

    def __call__(self, method, path, body=None, timeout=30):
        self.calls.append((method, path, copy.deepcopy(body)))
        if self.down:
            return 0, {"error": "<urlopen error [Errno 61] Connection refused>"}
        url = urlsplit(path)
        parts = [unquote(p) for p in url.path.split("/") if p]
        query = {k: v[0] for k, v in parse_qs(url.query).items()}
        if parts[:1] != ["studio"]:
            return 404, {"error": {"message": "not found"}}
        handler = getattr(self, f"_{method.lower()}", None)
        return handler(parts[1:], body or {}, query) if handler else (405, {"error": {"message": "method"}})

    def posts(self, prefix=""):
        return [(p, b) for m, p, b in self.calls if m == "POST" and p.startswith(prefix)]

    def _missing(self, what):
        return 404, {"error": {"message": f"No {what}."}}

    def _get(self, parts, body, query):
        match parts:
            case ["status"]:
                running = self.jobs["j_1"]
                return 200, {"service": {"up": True, "uptime_s": 100, "version": "0.2.0"},
                             "models": {"loaded": [{"key": "drama3-bf16"}], "busy": True},
                             "memory": {"total_gb": 128, "available_gb": 40, "pressure": "normal", "drama3_gb": 77,
                                        "llm_gb": 0}, "llm": {"loaded": False, "reachable": True},
                             "zotero": {"active": False, "last_request_s_ago": None, "queued": 0},
                             "policy": {}, "job": copy.deepcopy(running)}
            case ["books"]:
                return 200, {"books": copy.deepcopy(list(self.books.values()))}
            case ["books", bid]:
                return (200, copy.deepcopy(self.books[bid])) if bid in self.books else self._missing(f"book '{bid}'")
            case ["books", bid, "takes"]:
                if bid not in self.books:
                    return self._missing(f"book '{bid}'")
                takes = [t for t in self.takes.values() if t["book_id"] == bid]
                if query.get("untimed") == "true":
                    takes = [t for t in takes if t["status"] == "done" and not all(s["words"] for s in t["segments"])]
                return 200, {"takes": copy.deepcopy(takes)}
            case ["books", bid, "transcripts"]:
                if bid not in self.books:
                    return self._missing(f"book '{bid}'")
                wanted = query.get("sections", "").split(",") if query.get("sections") else None
                rows = [r for r in self.transcripts if r["book_id"] == bid and (not wanted or r["section_id"] in wanted)]
                return 200, {"book_id": bid, "units": copy.deepcopy(rows), "missing": 0}
            case ["takes", tid]:
                return (200, copy.deepcopy(self.takes[tid])) if tid in self.takes else self._missing(f"take '{tid}'")
            case ["takes", tid, "audio"]:
                return (200, b"ftypM4A " + tid.encode()) if tid in self.takes else self._missing("audio")
            case ["jobs"]:
                return 200, {"jobs": [copy.deepcopy(j) for j in sorted(self.jobs.values(), key=lambda j: -j["created_at"])]}
            case ["jobs", jid]:
                if jid not in self.jobs:
                    return self._missing(f"job '{jid}'")
                if self.script.get(jid):
                    self.jobs[jid]["status"] = self.script[jid].pop(0)
                return 200, copy.deepcopy(self.jobs[jid])
            case ["queue"]:
                return 200, self._queue()
        return 404, {"error": {"message": "not found"}}

    def _queue(self):
        order = [j for j in self.jobs.values() if j["kind"] in ("render", "calibrate")
                 and j["status"] not in ("done", "failed", "cancelled")]
        order.sort(key=lambda j: (j["status"] != "running", j["queue_pos"]))
        now = time.time()
        jobs = [{**copy.deepcopy(j), "position": i + 1, "words": 2000, "est_remaining_s": 1800,
                 "est_start_at": now + 1800 * i, "est_finish_at": now + 1800 * (i + 1)} for i, j in enumerate(order)]
        return {"held": self.held, "seconds_per_word": 0.9, "est_finish_at": now + 1800 * len(jobs), "jobs": jobs}

    def _post(self, parts, body, query):
        match parts:
            case ["books"]:
                book = self.importable.get(body.get("path"))
                if book is None:
                    return 400, {"error": {"message": f"No such file: {body.get('path')}"}}
                self.books[book["id"]] = copy.deepcopy(book)
                return 200, copy.deepcopy(book)
            case ["books", bid, "renders"]:
                if bid not in self.books:
                    return self._missing(f"book '{bid}'")
                jid = f"j_new_{len(self.jobs) + 1}"
                style = self.takes[body["from_take"]]["settings"] if body.get("from_take") else body.get("settings")
                self.jobs[jid] = _job(jid, "render", bid, self.books[bid]["title"], "queued", progress=0.0,
                                      settings={**style, "voice": style["voice"] or "drama3-narrator"})
                return 200, copy.deepcopy(self.jobs[jid])
            case ["books", bid, "reingest"]:
                return (200, copy.deepcopy(self.books[bid])) if bid in self.books else self._missing(f"book '{bid}'")
            case ["books", bid, "repackage"]:
                if bid not in self.books:
                    return self._missing(f"book '{bid}'")
                if not any(sec.get("rendered") for sec in self.books[bid]["sections"]):
                    return 409, {"error": {"message": "Nothing of this book has been rendered yet."}}
                jid = f"j_new_{len(self.jobs) + 1}"
                self.jobs[jid] = _job(jid, "repackage", bid, self.books[bid]["title"], "queued", phase="package")
                return 200, copy.deepcopy(self.jobs[jid])
            case ["jobs", jid, action]:
                job = self.jobs.get(jid)
                if job is None:
                    return self._missing(f"job '{jid}'")
                if action == "pause" and job["status"] not in ("done", "failed", "cancelled"):
                    job["status"], job["pause_reason"] = "paused", "user"
                elif action == "resume" and job["status"] in ("paused", "failed"):
                    job["status"], job["pause_reason"] = "queued", None
                elif action == "cancel" and job["status"] not in ("done", "failed", "cancelled"):
                    job["status"] = "cancelled"
                return 200, copy.deepcopy(job)
            case ["queue", "order"]:
                ids = body.get("job_ids") or []
                for i, jid in enumerate(ids):
                    if jid not in self.jobs:
                        return 400, {"error": {"message": f"{jid} is not waiting in the queue"}}
                    self.jobs[jid]["queue_pos"] = float(i - len(ids))
                return 200, self._queue()
            case ["queue", "hold"]:
                self.held = True
                return 200, self._queue()
            case ["queue", "release"]:
                self.held = False
                return 200, self._queue()
            case ["takes", tid, "align"]:
                take = self.takes.get(tid)
                if take is None:
                    return self._missing(f"take '{tid}'")
                for seg in take["segments"]:
                    seg["words"] = [{"start": 0, "end": 3, "t0": 0.0, "t1": 0.2}]
                return 200, {**copy.deepcopy(take), "untimed": 0}
            case ["calibrate"]:
                self.jobs["j_cal"] = _job("j_cal", "calibrate", None, "", "queued")
                return 200, copy.deepcopy(self.jobs["j_cal"])
        return 404, {"error": {"message": "not found"}}

    def _patch(self, parts, body, query):
        match parts:
            case ["books", bid, "sections"]:
                book = self.books.get(bid)
                if book is None:
                    return self._missing(f"book '{bid}'")
                ids = {s["id"] for s in book["sections"]}
                unknown = sorted(set(body["include"]) - ids)
                if unknown:
                    return 400, {"error": {"message": f"Unknown sections: {', '.join(unknown)}"}}
                for s in book["sections"]:
                    if s["id"] in body["include"]:
                        s["include"] = bool(body["include"][s["id"]])
                book["words_included"] = sum(s["words"] for s in book["sections"] if s["include"])
                return 200, copy.deepcopy(book)
        return 404, {"error": {"message": "not found"}}

    def _delete(self, parts, body, query):
        match parts:
            case ["books", bid]:
                if self.books.pop(bid, None) is None:
                    return self._missing(f"book '{bid}'")
                return 200, {"deleted": bid}
            case ["takes", tid]:
                take = self.takes.get(tid)
                if take is None:
                    return self._missing(f"take '{tid}'")
                if take["status"] != "done":
                    return 409, {"error": {"message": "This take is still being made: cancel it first."}}
                del self.takes[tid]
                return 200, {"deleted": tid}
        return 404, {"error": {"message": "not found"}}
