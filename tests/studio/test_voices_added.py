"""Voices added outside the app (`lectern voices add`, or by hand): offered without a restart, and where they came from.
Also: which books need a voice, and what a recording says it is."""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import pytest

from lectern import voicemaking as vm
from lectern import voices_cli as vc
from lectern.config import load_settings

from .test_api_studio import _import, _wait_job, api  # noqa: F401 (fixture)
from .test_voices_api import _all, _error, _local_toml, _voice, lib, takes, takes_once  # noqa: F401 (fixtures)

pytestmark = pytest.mark.usefixtures("pitch_once")


def _add(settings, *argv, service=None) -> int:
    parser = argparse.ArgumentParser()
    vc.add_parsers(parser.add_subparsers(dest="voices_cmd", required=True))
    return vc.run(parser.parse_args(["add", *argv]), settings=settings, service=service)


class _This:
    """The command's view of this service."""

    def __init__(self, c):
        self.c = c

    def get_json(self, path):
        return self.c.get(path).json()


def test_a_voice_added_by_the_command_reads_without_a_restart(lib, settings, capsys):  # noqa: F811
    elsewhere = load_settings(settings.config_dir)                   # the command is another process
    assert _add(elsewhere, "d3000", "--group", "female", service=_This(lib)) == 0
    assert capsys.readouterr().out == "added drama3-d3000: it can read now\n"
    assert "drama3-d3000" in {v["id"] for v in lib.get("/v1/audio/voices").json()["voices"]}
    assert settings.voices["drama3-d3000"] == load_settings(settings.config_dir).voices["drama3-d3000"]
    speech = {"voice": "drama3-d3000", "input": "Read this now.", "response_format": "wav"}
    assert lib.post("/v1/audio/speech", json=speech).status_code == 200
    assert (_voice(lib, "drama3-d3000")["made"], _voice(lib, "drama3-d3000")["removable"]) == ("drama", True)


def test_when_the_service_doesnt_answer_the_command_says_restart(settings, takes, capsys):  # noqa: F811
    class Down:
        def get_json(self, path):
            raise vc.ServiceError(0, "refused")

    class Old:
        def get_json(self, path):
            return {"voices": []}
    for cid, service in (("d3000", Down()), ("q0001", Old()), ("zh-d3000", None)):     # None: the one of this Mac,
        assert _add(settings, cid, "--group", "female", service=service) == 0           # which tests never reach
        assert capsys.readouterr().out == f"added drama3-{cid}: `lectern restart` to use it\n"


def test_openreaders_list_has_it_too(lib, settings, takes):  # noqa: F811
    vm.add_voice(takes, "d3000", "female", None, designed_dir=Path(settings.studio["designed_voices_dir"]),
                 local_toml=_local_toml(settings))
    assert "drama3-d3000" in {v["id"] for v in lib.get("/v1/audio/voices").json()["voices"]}


def test_a_list_with_a_voice_that_cant_be_read_offers_the_others(lib, settings):  # noqa: F811
    good = '[voices.drama3-mine]\nmodel = "drama3-bf16"\nlabel = "Mine"\nref_audio = "voices/narrator.wav"\nref_text = "Hi."\n'
    bad = ('[voices.a]\nmodel = "nope"\nlabel = "A"\n[voices.b]\nmodel = "drama3-bf16"\nlabel = "B"\nref_text_file = "gone.txt"\n'
           '[voices.c]\nmodel = "drama3-bf16"\nlabel = "C"\nodd = 1\n')
    _local_toml(settings).write_text(bad + good)
    assert {"a", "b", "c", "drama3-mine"} & {v["id"] for v in _all(lib)["voices"]} == {"drama3-mine"}
    _local_toml(settings).write_text(good + bad.replace('model = "nope"', 'model = "drama3-bf16"'))
    assert "a" in {v["id"] for v in _all(lib)["voices"]}              # corrected: no restart either
    _local_toml(settings).write_text("[voices.half")
    assert "drama3-mine" in {v["id"] for v in _all(lib)["voices"]}


def test_a_voice_put_in_the_shared_list_by_hand_doesnt_come_with_lectern(settings, takes, request):  # noqa: F811
    shared = settings.config_dir / "voices.toml"
    shared.write_text(shared.read_text() + "".join(
        f'\n[voices.{vid}]\nmodel = "drama3-bf16"\nlabel = "X"\nref_audio = "voices/narrator.wav"\nref_text_file = "voices/narrator.txt"\n'
        for vid in ("drama3-mine", "drama3-d3000")))
    settings.voices = load_settings(settings.config_dir).voices
    c = request.getfixturevalue("api")[0]
    made = {v["id"]: v["made"] for v in _all(c)["voices"]}
    assert made == {"drama3-narrator": "builtin", "drama3-narrator-int8": "builtin", "drama3-2005": "builtin",
                    "drama3-2008": "builtin", "drama3-2009": "builtin", "drama3-mine": "hand", "drama3-d3000": "drama"}
    for vid in ("drama3-mine", "drama3-d3000"):
        r = c.delete(f"/studio/voices/{vid}")
        assert _error(r) == (409, "voice_not_removable") and "config/voices.toml" in r.json()["error"]["message"]
    assert "comes with Lectern" in c.delete("/studio/voices/drama3-2008").json()["error"]["message"]


def test_the_command_asks_for_whisper_before_it_makes_anything(settings, monkeypatch, capsys):
    class Quiet:
        def get_json(self, path):
            return {"jobs": []}

        def post_wav(self, path, body):
            raise AssertionError("nothing may be made")
    monkeypatch.setattr("lectern.studio.checks.local_snapshot", lambda repo, revision: None)
    parser = argparse.ArgumentParser()
    vc.add_parsers(parser.add_subparsers(dest="voices_cmd", required=True))
    args = parser.parse_args(["design", "--method", "drama", "--count", "1"])
    assert vc.run(args, settings=settings, service=Quiet()) == 1
    assert "Whisper" in capsys.readouterr().err


# ---- which books need a voice -------------------------------------------------------------------

def test_a_voice_in_use_names_the_books(lib, settings, tmp_path, monkeypatch):  # noqa: F811
    from conftest import FakeEngine
    book = _import(lib, tmp_path)
    assert _voice(lib, "drama3-2008")["used_by_books"] == []
    real = FakeEngine.synthesize_unit
    monkeypatch.setattr(FakeEngine, "synthesize_unit", lambda *a, **kw: (_ for _ in ()).throw(OSError("No space left")))
    render = {"settings": {"voice": "drama3-2008", "expressiveness": 0}}
    for _ in range(2):                                               # two failed renders of one book: named once
        job = lib.post(f"/studio/books/{book['id']}/renders", json=render).json()
        assert _wait_job(lib, job["id"])["status"] == "failed"
    voice = _voice(lib, "drama3-2008")
    assert (voice["used_by"], voice["used_by_books"]) == (["render"], [book["title"]])
    assert _voice(lib, "drama3-narrator")["used_by_books"] == []     # a default is no book
    monkeypatch.setattr(FakeEngine, "synthesize_unit", real)
    job = lib.post(f"/studio/books/{book['id']}/renders", json=render).json()
    assert _wait_job(lib, job["id"])["status"] == "done"             # its chapters are made: nothing needs the voice
    assert _voice(lib, "drama3-2008")["used_by_books"] == []


# ---- recordings ----------------------------------------------------------------------------------

@pytest.mark.parametrize("name, kind", [("a.wav", "audio/wav"), ("a.WAV", "audio/wav"), ("a.mp3", "audio/mpeg"),
                                        ("a.flac", "audio/flac"), ("a.m4a", "audio/mp4"), ("a.odd", "application/octet-stream")])
def test_a_recording_says_what_it_is(lib, settings, takes, tmp_path, name, kind):  # noqa: F811
    from dataclasses import replace
    recording = tmp_path / name
    recording.write_bytes(b"sound")
    settings.voices = {**settings.voices, "drama3-2008": replace(settings.voices["drama3-2008"], ref_audio=recording)}
    r = lib.get("/studio/voices/drama3-2008/sample?language=english")
    assert (r.status_code, r.headers["content-type"], r.content) == (200, kind, b"sound")
    takes.put({**takes.records["d3000"], "file": name})
    (takes.folder / name).write_bytes(b"sound")
    assert lib.get("/studio/voices/candidates/d3000/audio").headers["content-type"] == kind
