"""The /studio HTTP API the SwiftUI app uses (contract in the plan header)."""

from __future__ import annotations

import json
from pathlib import Path
import time

import pytest
from conftest import TOKEN

from .conftest import make_epub
from .test_pipelines import FakeChecker, FakeLLM

P1 = ("Few Yosemite visitors ever see snow avalanches and fewer still know the exhilaration of riding on them. "
      "In all my mountaineering I have enjoyed only one avalanche ride!")
P2 = "The wallowing ascent had taken nearly all day, the descent only about a minute. This was a fine experience."


@pytest.fixture
def api(settings, tmp_path):
    from fastapi.testclient import TestClient

    from academic_tts.app import create_app

    settings.studio.update({"batch_holdoff_s": 0, "enrich_holdoff_s": 0, "asr_check": False,
                            "output_dir": str(tmp_path / "Audiobooks"), "data_dir": str(tmp_path / "studio")})
    app = create_app(settings, studio_overrides={"llm": FakeLLM(), "checker": FakeChecker(), "keep_awake": False,
                                                 "results_dir": tmp_path / "results",
                                                 "palette_path": Path(__file__).parent / "fixtures" / "cues.toml"})
    with TestClient(app) as c:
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
        time.sleep(0.05)
    raise AssertionError("job did not finish")


def test_status_shape(api):
    c, _ = api
    st = c.get("/studio/status").json()
    assert set(st) == {"service", "models", "memory", "llm", "zotero", "policy", "job"}
    assert st["service"]["up"] is True and st["service"]["version"] == "0.2.0"
    assert set(st["memory"]) >= {"total_gb", "available_gb", "pressure", "drama3_gb", "llm_gb"}
    assert set(st["llm"]) == {"model", "identifier", "loaded", "reachable"}
    assert set(st["zotero"]) == {"active", "last_request_s_ago", "queued"} and st["job"] is None
    assert set(st["policy"]) == {"idle_unload_s", "pinned"}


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


def test_sections_patch_and_text(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    r = c.patch(f"/studio/books/{book['id']}/sections", json={"include": {"s02": False}})
    assert [s["include"] for s in r.json()["sections"]] == [True, False]
    sec = c.get(f"/studio/books/{book['id']}/sections/s01").json()
    assert sec["paragraphs"][0] == {"id": "s01.p001", "kind": "text", "text": P1}
    passages = c.get(f"/studio/books/{book['id']}/passages?mode=suggest").json()["passages"]
    assert passages and set(passages[0]) == {"section_id", "start", "end", "title", "words"}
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
    """I5: the Studio reads local files; it is for this Mac only, not for OpenReader's tailnet token."""
    c, _ = api
    r = c.get("/studio/status", headers={"Tailscale-User-Login": "owner@example.com"})
    assert r.status_code == 403


def test_output_dir_must_be_in_home(api):
    c, _ = api
    assert c.patch("/studio/settings", json={"output_dir": "/etc/audiobooks"}).status_code == 400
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
