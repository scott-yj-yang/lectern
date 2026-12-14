from pathlib import Path

from conftest import remote_headers
from .test_api_studio import _import, _wait_job, api  # noqa: F401


def rendered(c, tmp_path):
    book = _import(c, tmp_path)
    job = c.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s01"]}).json()
    assert _wait_job(c, job["id"], timeout=60)["status"] == "done"
    path = Path(c.get(f"/studio/books/{book['id']}").json()["sections"][0]["rendered"]["file"])
    return f"/studio/books/{book['id']}/chapters/s01/audio", path.read_bytes()


def test_chapter_audio_answers_ranges(api):
    c, tmp_path = api
    url, data = rendered(c, tmp_path)
    r = c.get(url, headers={"Range": "bytes=0-99"})
    assert r.status_code == 206 and len(r.content) == 100 and r.content == data[:100]
    assert r.headers["content-range"] == f"bytes 0-99/{len(data)}" and r.headers["accept-ranges"] == "bytes"
    tail = c.get(url, headers={"Range": f"bytes={len(data) - 10}-"})
    assert tail.status_code == 206 and tail.content == data[-10:]
    assert c.get(url, headers={"Range": f"bytes={len(data) + 5}-"}).status_code == 416


def test_take_audio_answers_ranges(api):
    c, tmp_path = api
    book = _import(c, tmp_path)
    job = c.post(f"/studio/books/{book['id']}/takes", json={"passage": {"section_id": "s01", "start": 0, "end": 1},
                                                            "settings": {"voice": "drama3-narrator"}}).json()
    take_id = _wait_job(c, job["id"])["take_id"]
    r = c.get(f"/studio/takes/{take_id}/audio", headers={"Range": "bytes=0-9"})
    assert r.status_code == 206 and len(r.content) == 10


def test_ranges_reach_a_remote_caller(api):
    c, tmp_path = api
    url, data = rendered(c, tmp_path)
    r = c.get(url, headers={**remote_headers(via="serve"), "Range": "bytes=10-19"})
    assert r.status_code == 206 and r.content == data[10:20]
