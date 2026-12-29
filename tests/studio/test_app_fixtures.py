"""What the app's tests take for the service's answers (`apps/Lectern/Tests/LecternKitTests/Fixtures`) are the service's
answers: these tests ask for them again and fail when one has lost a key that the app's copy has.

After a change to an answer, write the app's copies anew and run the app's tests on them:
    LECTERN_WRITE_FIXTURES=1 uv run pytest -q tests/studio/test_app_fixtures.py"""

from __future__ import annotations

import json
import os
import shutil

import pytest
from test_voices_cli import FakeService

from lectern import voicemaking as vm
from lectern.config import PROJECT_ROOT

from .test_api_studio import _import, api  # noqa: F401 (fixture)
from .test_voice_job import _make, gate, read_aloud, studio  # noqa: F401 (fixtures)
from .test_voices_api import ENGLISH, MANDARIN, Heard, _all, _keep, _until, takes, takes_once  # noqa: F401 (fixtures)

FIXTURES = PROJECT_ROOT / "apps" / "Lectern" / "Tests" / "LecternKitTests" / "Fixtures"


def _keys(value, at: str = "") -> set[str]:
    """Every key in it, by its path; the items of a list count as one."""
    if isinstance(value, list):
        return set().union(*(_keys(item, f"{at}[]") for item in value))
    if not isinstance(value, dict):
        return set()
    return set().union(*({f"{at}.{key}"} | _keys(item, f"{at}.{key}") for key, item in value.items()))


def _is_what_the_app_has(answer: dict, name: str) -> None:
    path = FIXTURES / name
    if os.environ.get("LECTERN_WRITE_FIXTURES"):
        path.write_text(_written(answer) + "\n")
    assert _keys(json.loads(path.read_text())) - _keys(answer) == set()


def _written(answer: dict) -> str:
    """JSON with one voice, or one field, to a line."""
    def line(value) -> str:
        return json.dumps(value, ensure_ascii=False)
    fields = [f"  {line(key)}: " + ("[\n    " + ",\n    ".join(map(line, value)) + "\n  ]"
                                    if isinstance(value, list) and value and isinstance(value[0], dict) else line(value))
              for key, value in answer.items()]
    return "{\n" + ",\n".join(fields) + "\n}"


def test_a_lost_key_is_noticed():
    app = {"voices": [{"id": "a", "samples": {"english": "ready"}}, {"id": "b", "f0_hz": None}]}
    assert _keys(app) == {".voices", ".voices[].id", ".voices[].samples", ".voices[].samples.english", ".voices[].f0_hz"}
    assert _keys(app) - _keys({"voices": [{"id": "a", "samples": {}, "f0_hz": 1.0}]}) == {".voices[].samples.english"}


@pytest.fixture
def voices_studio(settings, takes, request, tmp_path):  # noqa: F811
    """A Studio without Qwen's model, with a take of every status, a Mandarin voice that is a default and that a render in
    the queue uses, and a described one. The pitch of the voices that come with Lectern isn't measured yet."""
    shutil.rmtree(settings.models[vm.QWEN].path)
    c = request.getfixturevalue("api")[0]
    vm.design_drama(FakeService(f0=215), takes, Heard(), MANDARIN, [3001], language="chinese")
    vm.design_drama(FakeService(f0=160), takes, Heard(), ENGLISH, [3002])
    for minute, cid in enumerate(("d3002", "d3001", "q0002", "q0001", "d3000", "zh-d3000", "zh-d3001")):
        takes.put({**takes.records[cid], "made_at": 1798416000 + 60 * minute})
    assert _keep(c, "zh-d3000", "Linden").status_code == 200 and _keep(c, "q0001", "Harbour").status_code == 200
    assert c.post("/studio/voices/candidates/d3002/discard").status_code == 200
    assert c.patch("/studio/settings", json={"default_voice_chinese": "drama3-zh-d3000"}).status_code == 200
    assert c.post("/studio/voices/drama3-zh-d3000/sample", json={"language": "chinese", "short": True}).status_code == 200
    c.post("/studio/queue/hold")
    render = c.post(f"/studio/books/{_import(c, tmp_path)['id']}/renders", json={"sections": ["s01"], "settings": {
        "voice": "drama3-zh-d3000", "expressiveness": 0}})
    assert render.status_code == 200, render.text
    return c


def test_the_voice_library(voices_studio):
    answer = _all(voices_studio)
    assert {t["status"] for t in answer["candidates"]} == {"candidate", "rejected", "revoice_failed", "kept", "discarded"}
    assert {v["made"] for v in answer["voices"]} == {"builtin", "drama", "qwen"}
    _is_what_the_app_has(answer, "voices.json")


def test_the_voices_of_the_menus(api):  # noqa: F811
    _is_what_the_app_has(api[0].get("/v1/audio/voices").json(), "offered_voices.json")


def test_a_job_that_makes_voices(studio, gate):  # noqa: F811
    gate.free = 2
    job = _make(studio, "drama", 12, "chinese")
    _until(lambda: len(gate.started) == 3)
    answer = studio.get(f"/studio/jobs/{job['id']}").json()
    studio.post(f"/studio/jobs/{job['id']}/cancel")
    assert (answer["status"], answer["current"], answer["phases"]) == (
        "running", "Voice 3 of 12", {"voices": {"done": 2, "total": 12}})
    _is_what_the_app_has(answer, "job-voices.json")


def test_a_book_says_what_its_text_is_in(api, tmp_path):  # noqa: F811
    """`Book.textLanguage`: the voice menus go by it."""
    book = _import(api[0], tmp_path)
    app = json.loads((FIXTURES / "book.json").read_text())
    assert app["text_language"] == book["text_language"] == "english"
    assert set(app) - set(book) == set()
