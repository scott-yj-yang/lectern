"""The /studio HTTP API the SwiftUI app uses (contract in the plan header)."""

from __future__ import annotations

import json
from pathlib import Path
import threading
import time

import pytest
from conftest import LOCAL_URL, TOKEN

from .conftest import make_epub, make_epub_folder
from .test_pipelines import FakeChecker, FakeLLM

P1 = ("Few Yosemite visitors ever see snow avalanches and fewer still know the exhilaration of riding on them. "
      "In all my mountaineering I have enjoyed only one avalanche ride!")
P2 = "The wallowing ascent had taken nearly all day, the descent only about a minute. This was a fine experience."


@pytest.fixture
def api(settings, tmp_path):
    from fastapi.testclient import TestClient

    from lectern.app import create_app

    settings.studio.update({"batch_holdoff_s": 0, "enrich_holdoff_s": 0, "asr_check": False,
                            "output_dir": str(tmp_path / "Audiobooks"), "data_dir": str(tmp_path / "studio")})
    app = create_app(settings, studio_overrides={"llm": FakeLLM(), "checker": FakeChecker(), "aligner": None,
                                                 "keep_awake": False,
                                                 "results_dir": tmp_path / "results",
                                                 "palette_path": Path(__file__).parent / "fixtures" / "cues.toml"})
    with TestClient(app, base_url=LOCAL_URL) as c:
        c.headers.update({"Authorization": f"Bearer {TOKEN}"})
        yield c, tmp_path


def _import(c, tmp_path):
    path = make_epub(tmp_path, [("Chapter 1<br/>Snow", [P1, P2]), ("Chapter 2<br/>Rain", [P2, P1])])
    r = c.post("/studio/books", json={"path": str(path)})
    assert r.status_code == 200, r.text
    return r.json()


def _wait_job(c, job_id, timeout=30):
    t0 = time.monotonic()
    while time.monotonic() - t0 < timeout:
        job = c.get(f"/studio/jobs/{job_id}").json()
        if job["status"] in ("done", "failed", "paused", "cancelled"):
            return job
        time.sleep(0.01)
    raise AssertionError("job did not finish")


def test_status_shape(api):
    c, _ = api
    st = c.get("/studio/status").json()
    assert set(st) == {"service", "models", "memory", "llm", "zotero", "policy", "job", "caller", "gpu_percent"}
    assert st["service"]["up"] is True and st["service"]["version"] == "0.2.0"
    assert set(st["memory"]) >= {"total_gb", "available_gb", "pressure", "drama3_gb", "llm_gb"}
    assert set(st["llm"]) == {"model", "identifier", "loaded", "reachable"}
    assert set(st["zotero"]) == {"active", "last_request_s_ago", "queued"} and st["job"] is None
    assert set(st["policy"]) == {"idle_unload_s", "pinned"}


def test_status_says_who_calls_and_how_busy_the_gpu_is(api):
    from conftest import remote_headers
    c, _ = api
    asked = []
    c.app.state.studio.gpu = type("G", (), {"percent": lambda self: asked.append(1) or 42.0})()
    st = c.get("/studio/status").json()
    assert (st["caller"], st["gpu_percent"], asked) == ("local", None, [])     # local callers never sample
    remote = c.get("/studio/status", headers=remote_headers()).json()
    assert (remote["caller"], remote["gpu_percent"], len(asked)) == ("remote", 42.0, 1)
    with c.stream("GET", "/studio/events?limit=1", headers=remote_headers()) as r:
        data = [line for line in r.iter_lines() if line.startswith("data: ")][0]
    assert json.loads(data[6:])["caller"] == "remote"


def test_studio_requires_token(api):
    c, _ = api
    assert c.get("/studio/status", headers={"Authorization": ""}).status_code == 401


def test_import_and_list_books(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    assert set(book) >= {"id", "title", "author", "language", "source", "added_at", "has_cover", "status",
                         "words_included", "est_audio_s", "sections", "output"}
    assert book["status"] == "new" and book["sections"][0]["label"] == "Chapter 1"
    assert "paragraphs" not in book["sections"][0]
    assert [b["id"] for b in c.get("/studio/books").json()["books"]] == [book["id"]]
    assert c.post("/studio/books", json={"path": "relative.epub"}).status_code == 400
    bad = tmp_path / "x.epub"
    bad.write_text("not a zip")
    r = c.post("/studio/books", json={"path": str(bad)})
    assert r.status_code == 422 and "EPUB" in r.json()["error"]["message"]


def test_import_a_book_from_the_apple_books_library(api):
    """Books keeps its EPUBs as folders; dropping one used to fail with a bare 500."""
    c, tmp_path = api
    folder = make_epub_folder(tmp_path, [("Chapter 1<br/>Snow", [P1, P2])])
    r = c.post("/studio/books", json={"path": str(folder)})
    assert r.status_code == 200, r.text
    assert (r.json()["sections"][0]["label"], r.json()["sections"][0]["title"]) == ("Chapter 1", "Snow")


def test_unreadable_imports_are_explained_not_500(api):
    c, tmp_path = api
    folder_pdf = tmp_path / "Scan.pdf"
    folder_pdf.mkdir()
    r = c.post("/studio/books", json={"path": str(folder_pdf)})
    assert r.status_code == 400 and "folder" in r.json()["error"]["message"]
    locked = make_epub(tmp_path, [("Chapter 1", ["Words."])], name="locked.epub")
    locked.chmod(0)
    try:
        r = c.post("/studio/books", json={"path": str(locked)})
    finally:
        locked.chmod(0o600)
    assert r.status_code == 422 and "read" in r.json()["error"]["message"]


def test_sections_patch_and_text(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    r = c.patch(f"/studio/books/{book['id']}/sections", json={"include": {"s02": False}})
    assert [s["include"] for s in r.json()["sections"]] == [True, False]
    sec = c.get(f"/studio/books/{book['id']}/sections/s01").json()
    first = P1.index(" In all")
    assert sec["paragraphs"][0] == {"id": "s01.p001", "kind": "text", "text": P1,
                                    "sentences": [[0, first], [first + 1, len(P1)]]}
    passages = c.get(f"/studio/books/{book['id']}/passages?mode=suggest").json()["passages"]
    assert passages and set(passages[0]) == {"section_id", "start", "end", "start_sentence", "end_sentence", "title",
                                             "words"}
    assert (passages[0]["start_sentence"], passages[0]["end_sentence"]) == (0, None)
    assert c.get(f"/studio/books/{book['id']}/passages?mode=random").json()["passages"]


def test_take_roundtrip(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    r = c.post(f"/studio/books/{book['id']}/takes", json={
        "passage": {"section_id": "s01", "start": 0, "end": 2},
        "settings": {"voice": "drama3-narrator", "expressiveness": 85, "direction": "Calm."}})
    assert r.status_code == 200, r.text
    job = _wait_job(c, r.json()["id"])
    assert job["status"] == "done" and job["take_id"]
    take = c.get(f"/studio/takes/{job['take_id']}").json()
    assert take["status"] == "done" and take["segments"]
    assert c.patch(f"/studio/takes/{take['id']}", json={"favorite": True}).json()["favorite"] is True
    audio = c.get(take["audio_url"])
    assert audio.status_code == 200 and audio.headers["content-type"] == "audio/mp4" and len(audio.content) > 1000
    assert [t["id"] for t in c.get(f"/studio/books/{book['id']}/takes").json()["takes"]] == [take["id"]]
    assert c.get(f"/studio/books/{book['id']}").json()["status"] == "tuning"


def test_section_text_marks_the_sentences_passages_count(api):
    """Each paragraph's sentences as [start, end) offsets: the units a passage's sentence bounds
    index (a heading is one)."""
    c, tmp_path = api
    path = make_epub(tmp_path, [("Chapter 1<br/>Snow", [P1, "<b>A Ride. On An Avalanche</b>", P2])], name="s.epub")
    book = c.post("/studio/books", json={"path": str(path)}).json()
    for p in c.get(f"/studio/books/{book['id']}/sections/s01").json()["paragraphs"]:
        pieces = [p["text"][a:b] for a, b in p["sentences"]]
        assert " ".join(pieces) == p["text"]
        assert len(pieces) == (1 if p["kind"] != "text" else 2)


def test_a_take_of_sentences_echoes_its_bounds_and_reads_only_them(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    r = c.post(f"/studio/books/{book['id']}/takes", json={
        "passage": {"section_id": "s01", "start": 0, "end": 2, "start_sentence": 1, "end_sentence": 1},
        "settings": {"voice": "drama3-narrator", "expressiveness": 0, "direction": ""}})
    assert r.status_code == 200, r.text
    job = _wait_job(c, r.json()["id"])
    take = c.get(f"/studio/takes/{job['take_id']}").json()
    assert take["passage"] == {"section_id": "s01", "start": 0, "end": 2, "start_sentence": 1, "end_sentence": 1,
                               "title": "Ch. 1 · Snow", "words": 11 + 14}
    assert [s["text"] for s in take["segments"]] == [
        "In all my mountaineering I have enjoyed only one avalanche ride!",
        "The wallowing ascent had taken nearly all day, the descent only about a minute."]
    assert [s["paragraph_id"] for s in take["segments"]] == ["s01.p001", "s01.p002"]
    # A request without sentence bounds is whole paragraphs, as before; the echo says so.
    r = c.post(f"/studio/books/{book['id']}/takes", json={
        "passage": {"section_id": "s01", "start": 1, "end": 2}, "settings": {"expressiveness": 0}})
    take = c.get(f"/studio/takes/{_wait_job(c, r.json()['id'])['take_id']}").json()
    assert (take["passage"]["start_sentence"], take["passage"]["end_sentence"]) == (0, None)
    assert [s["text"] for s in take["segments"]] == [P2]


@pytest.mark.parametrize("bounds", [{"start_sentence": 2}, {"end_sentence": 3}, {"start_sentence": 1, "end_sentence": 1},
                                    {"start_sentence": -1}, {"end_sentence": 0}])
def test_sentence_bounds_outside_the_passage_are_a_400(api, bounds):
    c, tmp_path = api
    book = _import(c, tmp_path)
    r = c.post(f"/studio/books/{book['id']}/takes", json={
        "passage": {"section_id": "s01", "start": 0, "end": 1, **bounds}, "settings": {"expressiveness": 0}})
    assert r.status_code in (400, 422), r.text
    assert c.get(f"/studio/books/{book['id']}/takes").json()["takes"] == []


def test_render_job_and_chapter_audio(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    r = c.post(f"/studio/books/{book['id']}/renders", json={
        "settings": {"voice": "drama3-narrator", "expressiveness": 35, "direction": ""}, "sections": None, "from_take": None})
    job = _wait_job(c, r.json()["id"], timeout=60)
    assert job["status"] == "done" and job["output"]["m4b"].endswith(".m4b")
    audio = c.get(f"/studio/books/{book['id']}/chapters/s01/audio")
    assert audio.status_code == 200 and audio.headers["content-type"] == "audio/mp4"
    assert c.get(f"/studio/books/{book['id']}").json()["output"]["m4b"] == job["output"]["m4b"]
    assert [j["id"] for j in c.get("/studio/jobs").json()["jobs"]] == [job["id"]]


def test_events_stream_emits_status(api):
    c, _ = api
    with c.stream("GET", "/studio/events?limit=1") as r:
        assert r.headers["content-type"].startswith("text/event-stream")
        lines = [line for line in r.iter_lines() if line]
    assert lines[0] == "event: status"
    assert json.loads(lines[1][len("data: "):])["service"]["up"] is True


def test_policy_persists(api, settings):
    c, _ = api
    r = c.post("/studio/policy", json={"idle_unload_s": 3600})
    assert r.status_code == 200
    local = (settings.config_dir / "local.toml").read_text()
    assert "idle_unload_s = 3600" in local
    assert c.get("/studio/status").json()["policy"]["idle_unload_s"] == 3600


def test_settings_roundtrip(api):
    c, _ = api
    s = c.get("/studio/settings").json()
    assert s["batch_holdoff_s"] == 0 and s["llm_model"] == "qwen3.8-27b-mlx"
    s2 = c.patch("/studio/settings", json={"batch_holdoff_s": 90}).json()
    assert s2["batch_holdoff_s"] == 90
    assert c.get("/studio/palette").json()["version"] >= 1


def test_studio_refuses_tailnet_requests(api):
    """I5: OpenReader's tailnet token never opens the Studio to another Mac; that takes the remote key."""
    c, _ = api
    r = c.get("/studio/status", headers={"Tailscale-User-Login": "owner@example.com"})
    assert (r.status_code, r.json()["error"]["code"]) == (403, "remote_key_required")


def test_output_dir_must_be_in_home(api):
    c, _ = api
    r = c.patch("/studio/settings", json={"output_dir": "/etc/audiobooks"})
    assert (r.status_code, r.json()["error"]["message"]) == (400, "The audiobooks folder must be inside your home folder.")
    assert c.patch("/studio/settings", json={"output_dir": "~/Audiobooks"}).status_code == 200


def test_delete_book_removes_its_takes_and_jobs(api):
    """I6: deleting a book frees its takes, jobs and narrated units."""
    c, tmp_path = api
    book = _import(c, tmp_path)
    r = c.post(f"/studio/books/{book['id']}/takes", json={
        "passage": {"section_id": "s01", "start": 0, "end": 1}, "settings": {"expressiveness": 0}})
    job = _wait_job(c, r.json()["id"])
    take_dir = tmp_path / "studio" / "takes" / job["take_id"]
    assert take_dir.exists()
    assert c.delete(f"/studio/books/{book['id']}").status_code == 200
    assert not take_dir.exists() and not (tmp_path / "studio" / "jobs" / job["id"]).exists()
    assert all(j["book_id"] != book["id"] for j in c.get("/studio/jobs").json()["jobs"])


def test_deleting_a_book_right_after_its_job_finishes_leaves_nothing(api, monkeypatch):
    """A job reads "done" before the worker writes its last record; a delete in that gap used to remove the
    job's folder and then see the worker write it again (CI flake in test_delete_book_removes_its_takes_and_jobs)."""
    c, tmp_path = api
    manager = c.app.state.studio.manager
    release, cancel, deleting = manager._release_llm, manager.cancel, threading.Event()

    def slow_release():   # widen the gap between "done" and the worker's final save: until 0.3 s into the delete
        assert deleting.wait(20)
        time.sleep(0.3)
        release()

    monkeypatch.setattr(manager, "_release_llm", slow_release)
    monkeypatch.setattr(manager, "cancel", lambda job_id: (deleting.set(), cancel(job_id))[1])   # a delete's first step
    book = _import(c, tmp_path)
    r = c.post(f"/studio/books/{book['id']}/takes", json={
        "passage": {"section_id": "s01", "start": 0, "end": 1}, "settings": {"expressiveness": 0}})
    job = _wait_job(c, r.json()["id"])
    assert c.delete(f"/studio/books/{book['id']}").status_code == 200
    deadline = time.monotonic() + 20
    while manager._active is not None:                 # the worker is done: a late write would have landed
        assert time.monotonic() < deadline
        time.sleep(0.01)
    assert not (tmp_path / "studio" / "jobs" / job["id"]).exists()
    assert all(j["book_id"] != book["id"] for j in c.get("/studio/jobs").json()["jobs"])


def test_a_take_keeps_its_record_when_its_job_starts_first(api, monkeypatch):
    """A take's job can start before the request has written the take's record. The worker's first update
    then started from an empty record and, landing last, dropped the take's id and book: the take answered
    without an id and outlived its book (CI flakes in test_take_roundtrip, test_takes_can_be_named_and_unnamed
    and test_delete_book_removes_its_takes_and_jobs)."""
    c, tmp_path = api
    store = c.app.state.studio.store
    read, write = store.read_json, store.write_json

    def slow_new_record(rel, obj):        # the request is slow to write the new take's record...
        if str(rel).endswith("take.json") and obj.get("status") == "queued":
            time.sleep(0.3)
        write(rel, obj)

    def slow_missing_read(rel, *a, **kw):  # ...and a worker that found no record is slow to write its update
        out = read(rel, *a, **kw)
        if str(rel).endswith("take.json") and out is None:
            time.sleep(0.6)
        return out

    monkeypatch.setattr(store, "write_json", slow_new_record)
    monkeypatch.setattr(store, "read_json", slow_missing_read)
    book = _import(c, tmp_path)
    r = c.post(f"/studio/books/{book['id']}/takes", json={
        "passage": {"section_id": "s01", "start": 0, "end": 1}, "settings": {"expressiveness": 0}})
    assert r.status_code == 200, r.text
    job = _wait_job(c, r.json()["id"])
    take = c.get(f"/studio/takes/{job['take_id']}").json()
    assert take["id"] == job["take_id"] and take["book_id"] == book["id"] and take["job_id"] == job["id"]
    assert take["status"] == "done" and take["segments"]
    assert c.delete(f"/studio/books/{book['id']}").status_code == 200
    assert not (tmp_path / "studio" / "takes" / job["take_id"]).exists()


# ---- takes library, rendered chapters, word timings backfill ---------------------------------

def _make_take(c, tmp_path, settings=None):
    book = _import(c, tmp_path)
    r = c.post(f"/studio/books/{book['id']}/takes", json={
        "passage": {"section_id": "s01", "start": 0, "end": 2},
        "settings": settings or {"voice": "drama3-narrator", "expressiveness": 0, "direction": ""}})
    job = _wait_job(c, r.json()["id"])
    assert job["status"] == "done"
    return book, c.get(f"/studio/takes/{job['take_id']}").json()


def test_takes_can_be_named_and_unnamed(api):
    c, tmp_path = api
    _book, take = _make_take(c, tmp_path)
    assert take["name"] is None
    r = c.patch(f"/studio/takes/{take['id']}", json={"name": "  Calm, slow  "})
    assert r.status_code == 200 and r.json()["name"] == "Calm, slow" and r.json()["favorite"] is False
    assert c.patch(f"/studio/takes/{take['id']}", json={"favorite": True}).json()["name"] == "Calm, slow"
    assert c.patch(f"/studio/takes/{take['id']}", json={"name": None}).json()["name"] is None
    assert c.patch(f"/studio/takes/{take['id']}", json={"name": "x" * 121}).status_code == 400
    assert c.patch("/studio/takes/t_nope_001", json={"name": "a"}).status_code == 404


def test_takes_can_be_deleted(api):
    c, tmp_path = api
    book, take = _make_take(c, tmp_path)
    r = c.delete(f"/studio/takes/{take['id']}")
    assert r.status_code == 200 and r.json() == {"deleted": take["id"]}
    assert c.get(f"/studio/takes/{take['id']}").status_code == 404
    assert c.get(f"/studio/books/{book['id']}/takes").json()["takes"] == []
    assert c.delete(f"/studio/takes/{take['id']}").status_code == 404


def test_new_takes_record_their_sentence_pause(api):
    c, tmp_path = api
    _book, take = _make_take(c, tmp_path)
    assert take["settings"]["advanced"]["sentence_pause_s"] == 0.6
    assert {"words", "sentences"} <= set(take["segments"][0])


def test_sections_report_rendered_chapters(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    assert all(s["rendered"] is None for s in book["sections"])
    r = c.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s02"]})
    assert _wait_job(c, r.json()["id"], timeout=60)["status"] == "done"
    sections = {s["id"]: s for s in c.get(f"/studio/books/{book['id']}").json()["sections"]}
    assert sections["s01"]["rendered"] is None
    rendered = sections["s02"]["rendered"]
    assert rendered["file"].endswith(".m4a") and rendered["duration_s"] > 0 and rendered["finished_at"] > 0


def test_a_rendered_chapter_whose_file_is_gone_needs_attention(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    r = c.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s01", "s02"]})
    assert _wait_job(c, r.json()["id"], timeout=60)["status"] == "done"
    sections = {s["id"]: s for s in c.get(f"/studio/books/{book['id']}").json()["sections"]}
    gone = Path(sections["s02"]["rendered"]["file"])
    gone.unlink()
    sections = {s["id"]: s for s in c.get(f"/studio/books/{book['id']}").json()["sections"]}
    assert sections["s01"]["render_state"] is None and sections["s01"]["rendered"] is not None
    assert sections["s02"]["rendered"] is None
    st = sections["s02"]["render_state"]
    assert st["state"] == "missing" and st["position"] is None and gone.name in st["message"]
    # Rendering it again clears it.
    r = c.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s02"]})
    assert _wait_job(c, r.json()["id"], timeout=60)["status"] == "done"
    s02 = next(s for s in c.get(f"/studio/books/{book['id']}").json()["sections"] if s["id"] == "s02")
    assert s02["render_state"] is None and s02["rendered"] is not None


def test_align_endpoint_backfills_word_timings(api, monkeypatch):
    from .test_pipelines import FakeAligner

    c, tmp_path = api
    _book, take = _make_take(c, tmp_path)
    services = c.app.state.studio
    services.aligner = None
    assert take["segments"][0]["words"] == []
    listed = f"/studio/books/{take['book_id']}/takes?untimed=true"
    assert [t["id"] for t in c.get(listed).json()["takes"]] == [take["id"]]
    services.aligner = FakeAligner()
    r = c.post(f"/studio/takes/{take['id']}/align")
    assert r.status_code == 200, r.text
    seg = r.json()["segments"][0]
    assert [seg["text"][w["start"]:w["end"]] for w in seg["words"]] == seg["text"].split()
    assert len(services.aligner.calls) == 2
    assert r.json()["untimed"] == 0 and c.get(listed).json()["takes"] == []
    c.post(f"/studio/takes/{take['id']}/align")          # already aligned: nothing to do
    assert len(services.aligner.calls) == 2


def test_align_endpoint_answers_when_the_aligner_cannot_load(api):
    from .test_pipelines import BrokenAligner

    c, tmp_path = api
    services = c.app.state.studio
    services.aligner = None
    _book, take = _make_take(c, tmp_path)
    services.aligner = BrokenAligner(ImportError("no mlx_audio"))
    r = c.post(f"/studio/takes/{take['id']}/align")
    assert r.status_code == 200, r.text
    assert services.aligner.calls and all(seg["words"] == [] for seg in r.json()["segments"])


def test_chapter_audio_serves_the_rendered_file_the_book_reports(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    r = c.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s01"]})
    assert _wait_job(c, r.json()["id"], timeout=60)["status"] == "done"
    rendered = {s["id"]: s["rendered"] for s in c.get(f"/studio/books/{book['id']}").json()["sections"]}
    audio = c.get(f"/studio/books/{book['id']}/chapters/s01/audio")
    assert audio.status_code == 200 and len(audio.content) == Path(rendered["s01"]["file"]).stat().st_size
    Path(rendered["s01"]["file"]).unlink()           # file gone (moved to _archive, deleted): both agree
    assert c.get(f"/studio/books/{book['id']}").json()["sections"][0]["rendered"] is None
    assert c.get(f"/studio/books/{book['id']}/chapters/s01/audio").status_code == 404


# ---- render queue and chapter states ---------------------------------------------------------

def _import_named(c, tmp_path, name):
    path = make_epub(tmp_path, [("Chapter 1<br/>Snow", [P1, P2]), ("Chapter 2<br/>Rain", [P2, P1])],
                     title=name.title(), name=f"{name}.epub")
    r = c.post("/studio/books", json={"path": str(path)})
    assert r.status_code == 200, r.text
    return r.json()


def test_queue_runs_books_in_the_order_you_set(api):
    c, tmp_path = api
    a, b = _import_named(c, tmp_path, "alpha"), _import_named(c, tmp_path, "beta")
    assert a["id"] != b["id"]
    held = c.post("/studio/queue/hold").json()
    assert held["held"] is True and held["jobs"] == [] and held["est_finish_at"] is None
    ja = c.post(f"/studio/books/{a['id']}/renders", json={"sections": ["s01"]}).json()
    jb = c.post(f"/studio/books/{b['id']}/renders", json={"sections": ["s01", "s02"]}).json()
    q = c.get("/studio/queue").json()
    assert [j["id"] for j in q["jobs"]] == [ja["id"], jb["id"]] and [j["position"] for j in q["jobs"]] == [1, 2]
    first, second = q["jobs"]
    assert second["words"] > first["words"] > 0 and q["seconds_per_word"] > 0
    assert first["est_start_at"] <= first["est_finish_at"] == second["est_start_at"] < second["est_finish_at"]
    assert q["est_finish_at"] == second["est_finish_at"]
    assert all(j["pause_reason"] in (None, "held") for j in q["jobs"])
    q = c.post("/studio/queue/order", json={"job_ids": [jb["id"]]}).json()
    assert [j["id"] for j in q["jobs"]] == [jb["id"], ja["id"]]
    assert c.post("/studio/queue/order", json={"job_ids": ["j_nope"]}).status_code == 400
    assert c.post("/studio/queue/release").json()["held"] is False
    done_b, done_a = _wait_job(c, jb["id"], timeout=60), _wait_job(c, ja["id"], timeout=60)
    assert done_b["status"] == done_a["status"] == "done" and done_b["started_at"] < done_a["started_at"]
    assert c.get("/studio/queue").json()["jobs"] == []


def _reports(c, job_id):
    """What every route, the live event and the status say of one job's `from_take`."""
    manager = c.app.state.studio.manager
    live = manager.subscribe()
    try:
        manager._save(manager.job(job_id))
        event = live.get(timeout=5)
    finally:
        manager.unsubscribe(live)
    return {"queue": next(j for j in c.get("/studio/queue").json()["jobs"] if j["id"] == job_id)["from_take"],
            "jobs": next(j for j in c.get("/studio/jobs").json()["jobs"] if j["id"] == job_id)["from_take"],
            "job": c.get(f"/studio/jobs/{job_id}").json()["from_take"],
            "status": c.get("/studio/status").json()["job"]["from_take"],
            "live": event["from_take"]}


def test_a_render_says_which_take_it_was_started_from(api):
    """The name is the take's as it is called now: "Take 1" without one, null once the take is gone."""
    c, tmp_path = api
    book, take = _make_take(c, tmp_path)
    c.post("/studio/queue/hold")
    started = c.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s01"], "from_take": take["id"]})
    assert started.status_code == 200, started.text
    job = started.json()

    def says(name):
        said = _reports(c, job["id"])
        assert said == dict.fromkeys(said, {"id": take["id"], "name": name})

    assert job["from_take"] == {"id": take["id"], "name": "Take 1"}
    says("Take 1")
    c.patch(f"/studio/takes/{take['id']}", json={"name": "Warm, slower"})
    says("Warm, slower")
    assert c.post(f"/studio/jobs/{job['id']}/pause").json()["from_take"]["name"] == "Warm, slower"
    c.patch(f"/studio/takes/{take['id']}", json={"name": None})
    says("Take 1")
    assert c.delete(f"/studio/takes/{take['id']}").status_code == 200
    says(None)


def test_a_renamed_or_deleted_take_is_told_to_the_renders_from_it(api):
    """A waiting render sends no events of its own: the app would go on showing the take's old name."""
    c, tmp_path = api
    book, take = _make_take(c, tmp_path)
    c.post("/studio/queue/hold")
    render = c.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s01"], "from_take": take["id"]}).json()
    c.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s02"]})   # from no take: says nothing
    manager = c.app.state.studio.manager
    live = manager.subscribe()

    def told():
        events = []
        while not live.empty():
            events.append(live.get_nowait())
        return [(e["id"], e["from_take"]) for e in events]

    try:
        c.patch(f"/studio/takes/{take['id']}", json={"name": "Warm, slower"})
        assert told() == [(render["id"], {"id": take["id"], "name": "Warm, slower"})]
        c.patch(f"/studio/takes/{take['id']}", json={"favorite": True})
        assert told() == []                                                      # the name is the same
        c.patch(f"/studio/takes/{take['id']}", json={"name": None})
        assert told() == [(render["id"], {"id": take["id"], "name": "Take 1"})]
        assert c.delete(f"/studio/takes/{take['id']}").status_code == 200
        assert told() == [(render["id"], {"id": take["id"], "name": None})]
    finally:
        manager.unsubscribe(live)


def test_only_a_render_from_a_take_says_so(api):
    c, tmp_path = api
    book, take = _make_take(c, tmp_path)
    assert [j["from_take"] for j in c.get("/studio/jobs").json()["jobs"]] == [None]   # the take's own job
    c.post("/studio/queue/hold")
    render = c.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s01"]}).json()
    calibration = c.post("/studio/calibrate").json()
    assert render["from_take"] is None and calibration["from_take"] is None
    for job in (render, calibration):
        assert next(j for j in c.get("/studio/queue").json()["jobs"] if j["id"] == job["id"])["from_take"] is None
    said = _reports(c, render["id"])
    assert said == dict.fromkeys(said)
    for odd in (f"../takes/{take['id']}", "t_gone_009"):          # not a take's id, and one of no take
        r = c.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s02"], "from_take": odd})
        assert r.status_code == 400, r.text


def test_sections_say_what_is_queued_rendered_and_needs_attention(api, monkeypatch):
    c, tmp_path = api
    book = _import(c, tmp_path)
    c.post("/studio/queue/hold")
    job = c.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s01"]}).json()
    sections = {s["id"]: s for s in c.get(f"/studio/books/{book['id']}").json()["sections"]}
    st = sections["s01"]["render_state"]
    assert st["state"] == "queued" and st["job_id"] == job["id"] and st["position"] == 1 and st["message"] == "Queue paused"
    assert sections["s02"]["render_state"] is None
    c.post("/studio/queue/release")
    assert _wait_job(c, job["id"], timeout=60)["status"] == "done"
    s01 = {s["id"]: s for s in c.get(f"/studio/books/{book['id']}").json()["sections"]}["s01"]
    assert s01["render_state"] is None
    r = s01["rendered"]
    assert r["job_id"] == job["id"] and r["failed_units"] == 0 and r["issues"] == [] and r["settings"]["voice"]
    assert r["from_take"] is None

    from lectern.studio import pipelines

    def broken(*a, **k):
        raise RuntimeError("disk full")
    monkeypatch.setattr(pipelines, "package_chapter_file", broken)
    job2 = c.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s02"]}).json()
    failed = _wait_job(c, job2["id"], timeout=60)
    assert failed["status"] == "failed" and failed["message"].startswith("PackagingFailed")
    assert "disk full" in failed["message"]
    s02 = {s["id"]: s for s in c.get(f"/studio/books/{book['id']}").json()["sections"]}["s02"]
    assert s02["render_state"]["state"] == "failed" and "disk full" in s02["render_state"]["message"]


def test_books_report_when_they_last_changed(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    before = book["updated_at"]
    assert before >= book["added_at"]
    r = c.post(f"/studio/books/{book['id']}/takes", json={
        "passage": {"section_id": "s01", "start": 0, "end": 1},
        "settings": {"voice": "drama3-narrator", "expressiveness": 0, "direction": ""}})
    _wait_job(c, r.json()["id"])
    assert c.get(f"/studio/books/{book['id']}").json()["updated_at"] > before


def test_chapters_rendered_before_checks_were_recorded_get_them_from_their_units(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    job = c.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s01"]}).json()
    assert _wait_job(c, job["id"], timeout=60)["status"] == "done"
    services = c.app.state.studio
    record = services.manager.job(job["id"])
    for key in ("units", "failed_units", "wer", "issues"):          # as recorded before 2026-12-08
        record.chapters[0].pop(key, None)
    meta_path = next((tmp_path / "studio" / "jobs" / job["id"] / "units" / "s01").glob("s01.p001*.json"))
    meta = json.loads(meta_path.read_text())
    meta.update({"ok": False, "wer": 0.4})
    meta_path.write_text(json.dumps(meta))
    s01 = {s["id"]: s for s in c.get(f"/studio/books/{book['id']}").json()["sections"]}["s01"]["rendered"]
    assert s01["failed_units"] == 1 and s01["issues"][0]["unit"] == "s01.p001#0" and s01["issues"][0]["wer"] == 0.4


# ---- the reader: reading, chapter word timings, original pages ---------------------------------

def test_reading_a_chapter(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    base = f"/studio/books/{book['id']}"
    assert c.get(f"{base}/sections/s01/reading").json() == {"section_id": "s01", "rendered": False, "audio": None,
                                                            "timing": "paragraphs", "aligning": False, "segments": []}
    job = c.post(f"{base}/renders", json={"sections": ["s01"]}).json()
    assert _wait_job(c, job["id"], timeout=60)["status"] == "done"
    r = c.get(f"{base}/sections/s01/reading")
    assert r.status_code == 200, r.text
    reading = r.json()
    assert set(reading) == {"section_id", "rendered", "audio", "timing", "aligning", "segments"}
    assert reading["rendered"] is True and reading["timing"] == "paragraphs" and reading["aligning"] is False
    audio = reading["audio"]
    assert set(audio) == {"file", "url", "duration_s", "job_id"} and audio["job_id"] == job["id"]
    assert audio["file"] == c.get(base).json()["sections"][0]["rendered"]["file"]
    assert c.get(audio["url"]).status_code == 200
    title, first = reading["segments"][:2]
    assert (title["paragraph_id"], title["kind"], title["text"]) == ("s01.title", "heading", "Chapter 1. Snow.")
    assert set(first) == {"paragraph_id", "kind", "start_s", "end_s", "text", "cues", "words", "sentences"}
    assert first["paragraph_id"] == "s01.p001" and first["text"] == P1
    assert set(first["sentences"][0]) == {"start", "end", "t0", "t1"}
    # the file ends with the chapter-end pause
    assert reading["segments"][-1]["end_s"] == pytest.approx(audio["duration_s"] - 2.5, abs=0.001)
    assert c.get(f"{base}/sections/s99/reading").status_code == 404
    assert c.get("/studio/books/b_nope/sections/s01/reading").status_code == 404
    units = tmp_path / "studio" / "jobs" / job["id"] / "units" / "s01"
    next(units.glob("s01.p002*.flac")).unlink()
    r = c.get(f"{base}/sections/s01/reading")
    assert r.status_code == 409 and "render it again" in r.json()["error"]["message"]


def test_repackaging_a_rendered_book(api):
    """POST repackage: the rendered chapters and the .m4b laid out again with the current pauses, from the
    stored units (2026-12-09-chapter-pauses-design.md); reading follows the new files."""
    from lectern.studio.assemble import probe_duration

    from .test_reader import _old_layout

    c, tmp_path = api
    book = _import(c, tmp_path)
    base = f"/studio/books/{book['id']}"
    r = c.post(f"{base}/repackage")
    assert r.status_code == 409 and "rendered" in r.json()["error"]["message"]
    assert c.post("/studio/books/b_nope/repackage").status_code == 404
    render = c.post(f"{base}/renders", json={"sections": ["s01"]}).json()
    assert _wait_job(c, render["id"], timeout=60)["status"] == "done"
    services = c.app.state.studio
    _old_layout(services, services.manager.job(render["id"]), "s01")
    before = c.get(f"{base}/sections/s01/reading").json()
    assert before["segments"][-1]["end_s"] == before["audio"]["duration_s"]          # no pause at its end
    r = c.post(f"{base}/repackage")
    assert r.status_code == 200, r.text
    job = r.json()
    assert job["kind"] == "repackage" and job["book_id"] == book["id"] and job["status"] in ("queued", "running")
    done = _wait_job(c, job["id"], timeout=60)
    assert done["status"] == "done" and done["output"]["m4b"] == c.get(base).json()["output"]["m4b"]
    after = c.get(f"{base}/sections/s01/reading").json()
    assert after["audio"]["file"] == before["audio"]["file"] and after["audio"]["job_id"] == render["id"]
    assert after["audio"]["duration_s"] == pytest.approx(probe_duration(after["audio"]["file"]), abs=0.05)
    assert after["segments"][-1]["end_s"] == pytest.approx(after["audio"]["duration_s"] - 2.5, abs=0.001)
    assert [s["text"] for s in after["segments"]] == [s["text"] for s in before["segments"]]
    assert job["id"] not in [j["id"] for j in c.get("/studio/queue").json()["jobs"]]


def test_aligning_a_rendered_chapter(api):
    from .test_pipelines import FakeAligner

    c, tmp_path = api
    book = _import(c, tmp_path)
    base = f"/studio/books/{book['id']}"
    r = c.post(f"{base}/sections/s01/align")
    assert r.status_code == 404 and "not been rendered" in r.json()["error"]["message"]
    assert c.post(f"{base}/sections/s99/align").status_code == 404
    job = c.post(f"{base}/renders", json={"sections": ["s01"]}).json()
    assert _wait_job(c, job["id"], timeout=60)["status"] == "done"
    r = c.post(f"{base}/sections/s01/align")                         # the api fixture has no aligner
    assert r.status_code == 409 and "turned off" in r.json()["error"]["message"]
    c.app.state.studio.aligner = FakeAligner()
    r = c.post(f"{base}/sections/s01/align")
    assert r.status_code == 200, r.text
    align = r.json()
    assert align["kind"] == "align" and align["book_id"] == book["id"]
    assert _wait_job(c, align["id"])["status"] == "done"
    reading = c.get(f"{base}/sections/s01/reading").json()
    assert reading["timing"] == "words" and reading["aligning"] is False
    seg = reading["segments"][1]
    assert [seg["text"][w["start"]:w["end"]] for w in seg["words"]] == seg["text"].split()
    assert align["id"] in [j["id"] for j in c.get("/studio/jobs").json()["jobs"]]
    assert align["id"] not in [j["id"] for j in c.get("/studio/queue").json()["jobs"]]


def test_a_render_from_the_command_line_goes_on_in_the_books_style(api):
    """`lectern studio render BOOK` against the service itself: what its jobs and takes answer is what it takes."""
    from lectern import control

    c, tmp_path = api

    def call(method, path, body=None, timeout=30):
        r = c.request(method, path, json=body)
        return r.status_code, r.json()
    book = _import(c, tmp_path)["id"]
    sample = {"passage": {"section_id": "s01", "start": 0, "end": 1}, "settings": {"expressiveness": 0, "direction": "Slow."}}
    take = c.post(f"/studio/books/{book}/takes", json=sample).json()
    assert _wait_job(c, take["id"])["status"] == "done"
    c.patch(f"/studio/takes/{take['take_id']}", json={"favorite": True})
    first, = control.render(call, [book], sections=["s01"])["jobs"]
    assert (first["style"]["source"], first["style"]["direction"]) == ("take", "Slow.")
    done = _wait_job(c, first["id"], timeout=60)
    assert done["status"] == "done" and done["from_take"]["id"] == take["take_id"]
    second, = control.render(call, [book], settings={"direction": "Calm."})["jobs"]
    assert second["sections"] == ["s02"] and second["style"]["source"] == "last_render"
    now = _wait_job(c, second["id"], timeout=60)
    assert now["status"] == "done" and now["settings"] == {**done["settings"], "direction": "Calm."}
    assert control.render(call, [book])["jobs"] == []


def test_an_id_that_is_no_takes_reads_and_changes_no_file(api):
    """`..` names the folder above the takes."""
    c, tmp_path = api
    above = tmp_path / "studio"
    (above / "take.m4a").write_bytes(b"not a take")
    (above / "take.json").write_text('{"id": "..", "favorite": false}')
    for take_id in ("%2E%2E", "t_ab%00"):
        for r in (c.get(f"/studio/takes/{take_id}/audio"), c.patch(f"/studio/takes/{take_id}", json={"favorite": True})):
            assert r.status_code == 404 and "No take" in r.json()["error"]["message"], r.text
    assert json.loads((above / "take.json").read_text())["favorite"] is False


def test_a_chapters_timing_paused_by_hand_is_no_current_job_and_goes_on_when_asked_for(api):
    from .test_reader import GatedAligner

    c, tmp_path = api
    base = f"/studio/books/{_import(c, tmp_path)['id']}"
    render = c.post(f"{base}/renders", json={"sections": ["s01"]}).json()
    assert _wait_job(c, render["id"], timeout=60)["status"] == "done"
    aligner = c.app.state.studio.aligner = GatedAligner()
    align = c.post(f"{base}/sections/s01/align").json()
    c.post(f"/studio/jobs/{align['id']}/pause")
    aligner.gate.set()
    assert _wait_job(c, align["id"])["status"] == "paused"
    assert c.get("/studio/status").json()["job"] is None
    assert c.get(f"{base}/sections/s01/reading").json()["aligning"] is False
    again = c.post(f"{base}/sections/s01/align").json()
    assert again["id"] == align["id"] and again["status"] != "paused"
    assert _wait_job(c, align["id"])["status"] == "done"


def test_original_pages_and_their_resources(api):
    from lxml import html

    from .test_pages import rich_epub

    c, tmp_path = api
    r = c.post("/studio/books", json={"path": str(rich_epub(tmp_path))})
    assert r.status_code == 200, r.text
    book = r.json()
    base = f"/studio/books/{book['id']}"
    r = c.get(f"{base}/pages/s01")
    assert r.status_code == 200 and r.headers["content-type"].startswith("text/html")
    assert r.headers["x-epub-path"] == "OEBPS/text/ch1.xhtml"
    assert r.headers["content-location"] == f"{base}/epub/OEBPS/text/ch1.xhtml"
    doc = html.fromstring(r.content)
    pids = [el.get("data-pid") for el in doc.iter() if isinstance(el.tag, str) and el.get("data-pid")]
    paragraphs = c.get(f"{base}/sections/s01").json()["paragraphs"]
    assert pids == ["s01.title"] + [p["id"] for p in paragraphs]
    assert doc.findall(".//script") == [] and "onclick" not in r.text
    assert c.get(f"{base}/pages/s99").status_code == 404
    css = c.get(f"{base}/epub/OEBPS/css/style.css")
    assert css.status_code == 200 and css.headers["content-type"].startswith("text/css")
    assert css.content == b"p { text-indent: 1em; }"
    img = c.get(f"{base}/epub/OEBPS/images/pic.jpg")
    assert img.status_code == 200 and img.headers["content-type"] == "image/jpeg"
    for bad in ("OEBPS/secret.txt", "META-INF/container.xml", "OEBPS/%2E%2E/META-INF/container.xml",
                "%2E%2E/%2E%2E/etc/passwd"):
        assert c.get(f"{base}/epub/{bad}").status_code == 404, bad


def test_pdf_books_have_no_original_pages(api):
    from .test_ingest_pdf import make_pdf

    c, tmp_path = api
    path = tmp_path / "book.pdf"
    make_pdf(path)
    book = c.post("/studio/books", json={"path": str(path)}).json()
    sid = book["sections"][0]["id"]
    r = c.get(f"/studio/books/{book['id']}/pages/{sid}")
    assert r.status_code == 404 and "EPUB" in r.json()["error"]["message"]
    assert c.get(f"/studio/books/{book['id']}/epub/anything.css").status_code == 404


def test_reingest_a_book(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    r = c.post(f"/studio/books/{book['id']}/reingest")
    assert r.status_code == 200, r.text
    assert r.json()["id"] == book["id"] and r.json()["sections"] == book["sections"]
    assert c.post("/studio/books/b_nope/reingest").status_code == 404


def test_reingest_refuses_a_book_with_rendered_chapters(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    r = c.post(f"/studio/books/{book['id']}/renders", json={
        "settings": {"voice": "drama3-narrator", "expressiveness": 35, "direction": ""}, "sections": ["s01"], "from_take": None})
    assert _wait_job(c, r.json()["id"], timeout=60)["status"] == "done"
    r = c.post(f"/studio/books/{book['id']}/reingest")
    assert r.status_code == 409 and "rendered" in r.json()["error"]["message"]


def test_reingest_waits_for_the_books_jobs(api):
    from lectern.studio.jobs import JobRecord
    c, tmp_path = api
    book = _import(c, tmp_path)
    services = c.app.state.studio
    paused = JobRecord(id="j_test", kind="take", book_id=book["id"], payload={}, status="paused")
    real = services.manager.jobs
    services.manager.jobs = lambda: [*real(), paused]
    try:
        r = c.post(f"/studio/books/{book['id']}/reingest")
    finally:
        services.manager.jobs = real
    assert r.status_code == 409 and "job" in r.json()["error"]["message"]


def test_transcripts_of_the_rendered_chapters(api):
    """Per narrated unit of each chapter's newest rendered file: the book's words, what Drama 3 was
    given and what Whisper heard (for `lectern studio transcripts`)."""
    c, tmp_path = api
    book = _import(c, tmp_path)
    base = f"/studio/books/{book['id']}"
    assert c.get(f"{base}/transcripts").json() == {"book_id": book["id"], "units": [], "missing": 0}
    assert c.patch("/studio/settings", json={"asr_check": True}).status_code == 200   # FakeChecker hears ""
    job = c.post(f"{base}/renders", json={"sections": ["s01"]}).json()
    assert _wait_job(c, job["id"], timeout=60)["status"] == "done"
    r = c.get(f"{base}/transcripts")
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["book_id"] == book["id"] and body["missing"] == 0
    rows = body["units"]
    assert [x["paragraph_id"] for x in rows] == ["s01.title", "s01.p001", "s01.p002"]
    assert set(rows[1]) == {"book_id", "section_id", "job_id", "unit", "paragraph_id", "kind", "voice", "text",
                            "tts_text", "heard", "wer", "errors", "ok", "problem", "attempts", "duration_s", "audio"}
    first = rows[1]
    assert (first["section_id"], first["job_id"], first["kind"], first["voice"]) == ("s01", job["id"], "text",
                                                                                     "drama3-narrator")
    assert first["text"] == P1 and first["tts_text"] and first["heard"] == ""
    assert first["ok"] is False and first["errors"] > 0 and first["attempts"] == 2
    assert first["audio"].endswith(".flac") and Path(first["audio"]).exists()
    assert c.get(f"{base}/transcripts", params={"sections": "s02"}).json()["units"] == []
    assert len(c.get(f"{base}/transcripts", params={"sections": "s01,s02"}).json()["units"]) == 3
    assert c.get(f"{base}/transcripts", params={"sections": "s99"}).status_code == 400
    assert c.get("/studio/books/b_nope/transcripts").status_code == 404
    next((tmp_path / "studio" / "jobs" / job["id"] / "units" / "s01").glob("s01.p002*.json")).unlink()
    body = c.get(f"{base}/transcripts").json()
    assert body["missing"] == 1 and len(body["units"]) == 2


def test_discovery_settings_round_trip_and_stay_under_home(api):
    c, tmp_path = api
    r = c.patch("/studio/settings", json={"discover_apple_books": False, "discover_interval_s": 600})
    assert r.status_code == 200 and r.json()["discover_apple_books"] is False and r.json()["discover_interval_s"] == 600
    assert c.patch("/studio/settings", json={"apple_books_dir": "/etc"}).status_code == 400
    assert c.patch("/studio/settings", json={"discover_interval_s": 5}).status_code == 400


def test_tests_never_scan_the_real_apple_books_folder(api):
    c, tmp_path = api
    assert "Mobile Documents" not in c.get("/studio/settings").json()["apple_books_dir"]


def test_only_a_changed_discovery_setting_wakes_the_scanner(api, monkeypatch):
    c, tmp_path = api
    woken = []
    monkeypatch.setattr(c.app.state.studio.discovery, "wake", lambda: woken.append(1))
    same = c.get("/studio/settings").json()
    assert c.patch("/studio/settings", json={k: same[k] for k in ("discover_apple_books", "discover_interval_s")}).status_code == 200
    assert woken == []                       # the app sends every setting back on each change
    c.patch("/studio/settings", json={"discover_interval_s": 900})
    assert woken == [1]


def test_source_returns_the_stored_copy(api):
    from conftest import remote_headers
    c, tmp_path = api
    path = make_epub(tmp_path, [("Chapter 1", [P1])], name="src.epub")
    book = c.post("/studio/books", json={"path": str(path)}).json()
    r = c.get(f"/studio/books/{book['id']}/source", headers=remote_headers())
    assert r.status_code == 200 and r.content == path.read_bytes() and r.headers["content-type"] == "application/epub+zip"
    assert c.get(f"/studio/books/{book['id']}/source", headers={"Range": "bytes=0-3"}).content == b"PK\x03\x04"
    (tmp_path / "studio" / "books" / book["id"] / "source.epub").unlink()
    r = c.get(f"/studio/books/{book['id']}/source")
    assert r.status_code == 404 and r.json()["error"]["message"] == "This book's stored copy is missing."
    assert c.get("/studio/books/b_nope/source").status_code == 404
