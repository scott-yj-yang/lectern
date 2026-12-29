"""The Studio's voice library, /studio/voices: listing, samples, keeping, renaming, removing, and a default voice per
language, with no restart (contract: docs/superpowers/plans/2026-12-27-voices-page.md, Task 2)."""

from __future__ import annotations

import io
import json
import logging
import shutil
import stat
import threading
import time
import tomllib
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import pytest
from conftest import LOCAL_URL, TOKEN, FakeEngine, lectern_logs, remote_headers
from scipy.io import wavfile
from test_voices_cli import FakeService, Transcripts, wav

from lectern import voicemaking as vm
from lectern.config import PROJECT_ROOT, load_settings
from lectern.studio.llm import LLMError
from lectern.studio.voices import SAMPLES, book_language, default_voice_for

from .test_api_studio import P1, _import, _wait_job, api  # noqa: F401 (fixture)

pytestmark = pytest.mark.usefixtures("pitch_once")
ENGLISH, MANDARIN = vm.passage("english"), vm.passage("chinese")
DESCRIPTION = "A bright, quick voice in its twenties"
HAN = "落日映在水面。山间微风吹过松林，小船慢慢靠岸。"
VOICE = {"id", "name", "language", "band", "f0_hz", "made", "description", "default_for", "removable", "used_by", "samples",
         "short_sample"}
CANDIDATE = {"id", "language", "method", "seed", "description", "band", "f0_hz", "pace", "pace_unit", "seconds",
             "status", "reason", "made_at"}


class Heard(Transcripts):
    """Whisper stand-in that hears the real passages."""

    def __call__(self, audio, sr, *, language):
        answer = self.answers.pop(0) if self.answers else None
        return {"en": ENGLISH, "zh": MANDARIN}[language] if answer is None else answer


@pytest.fixture(scope="session")
def takes_once(tmp_path_factory) -> Path:
    """A candidates folder: three usable takes (one described, one Mandarin), two that failed."""
    store = vm.CandidateStore(tmp_path_factory.mktemp("takes") / "candidates")
    wrong = ENGLISH.replace("brain", "train")
    vm.design_drama(FakeService(f0=120), store, Heard(), ENGLISH, [3000])
    vm.design_drama(FakeService(f0=120), store, Heard(wrong), ENGLISH, [3001])
    vm.design_qwen(FakeService(f0=230), store, Heard(), ENGLISH, [DESCRIPTION], seeds_per=1)
    vm.design_qwen(FakeService(f0=230), store, Heard(None, wrong, wrong, wrong), ENGLISH, [DESCRIPTION], seeds_per=1)
    vm.design_drama(FakeService(f0=170), store, Heard(), MANDARIN, [3000], language="chinese")
    assert [r["status"] for r in store.records.values()] == ["candidate", "rejected", "candidate", "revoice_failed",
                                                             "candidate"]
    return store.folder


@pytest.fixture
def takes(settings, takes_once):
    folder = Path(settings.studio["voice_candidates_dir"])
    shutil.copytree(takes_once, folder)
    return vm.CandidateStore(folder)


@pytest.fixture
def lib(takes, api):  # noqa: F811
    return api[0]


def _all(c, **kw) -> dict:
    r = c.get("/studio/voices", **kw)
    assert r.status_code == 200, r.text
    return r.json()


def _voice(c, vid) -> dict:
    return next(v for v in _all(c)["voices"] if v["id"] == vid)


def _candidate(c, cid) -> dict:
    return next(v for v in _all(c)["candidates"] if v["id"] == cid)


def _keep(c, cid, name="Alder", **kw):
    return c.post(f"/studio/voices/candidates/{cid}/keep", json={"name": name}, **kw)


def _error(r) -> tuple:
    return r.status_code, r.json()["error"]["code"]


def _until(what, timeout=10):
    t0 = time.monotonic()
    while not (got := what()):
        assert time.monotonic() - t0 < timeout, "it never happened"
        time.sleep(0.01)
    return got


def _local_toml(settings) -> Path:
    return settings.config_dir / "voices.local.toml"


# ---- listing ------------------------------------------------------------------------------

def test_the_library_lists_voices_and_candidates(lib):
    assert _keep(lib, "d3000", "Alder").status_code == 200 and _keep(lib, "q0001", "Birch").status_code == 200
    assert lib.post("/studio/voices/candidates/d3001/discard").status_code == 200
    got = _all(lib)
    assert set(got) == {"voices", "candidates", "defaults", "languages", "can_design"}
    assert got["languages"] == ["english", "chinese"] and got["can_design"] == {"drama": True, "qwen": True}
    assert got["defaults"] == {"english": "drama3-narrator", "chinese": "drama3-narrator"}
    voices = {v["id"]: v for v in got["voices"]}
    assert all(set(v) == VOICE for v in voices.values())
    assert {vid: v["made"] for vid, v in voices.items() if vid in ("drama3-2008", "drama3-d3000", "drama3-q0001")} == {
        "drama3-2008": "builtin", "drama3-d3000": "drama", "drama3-q0001": "qwen"}
    narrator, birch = voices["drama3-narrator"], voices["drama3-q0001"]
    assert narrator["default_for"] == ["english", "chinese"] and narrator["used_by"] == ["default"]
    assert (narrator["removable"], birch["removable"], birch["used_by"], birch["default_for"]) == (False, True, [], [])
    assert (birch["name"], birch["description"], birch["language"]) == ("Birch", DESCRIPTION, "english")
    assert (birch["band"], birch["f0_hz"]) == ("higher", pytest.approx(230, abs=1))   # known from the take: no wait
    assert birch["samples"] == {"english": "ready", "chinese": "missing"}

    takes = {t["id"]: t for t in got["candidates"]}
    assert all(set(t) == CANDIDATE for t in takes.values())
    assert {cid: t["status"] for cid, t in takes.items()} == {
        "d3000": "kept", "d3001": "discarded", "q0001": "kept", "q0002": "revoice_failed", "zh-d3000": "candidate"}
    assert (takes["q0002"]["reason"], takes["zh-d3000"]["reason"]) == ("said a word wrong", None)
    mandarin = takes["zh-d3000"]
    assert (mandarin["language"], mandarin["method"], mandarin["seed"], mandarin["band"], mandarin["pace"],
            mandarin["pace_unit"]) == ("chinese", "drama", 3000, "middle", 200, "cpm")
    assert takes["d3000"]["pace_unit"] == "wpm" and takes["q0001"]["description"] == DESCRIPTION
    assert mandarin["seconds"] == pytest.approx(22.5, abs=0.1) and mandarin["made_at"] > 1.7e9


def test_only_voices_whose_model_is_installed_are_listed(settings, request):
    for key in ("drama3-int8", "qwen3-voicedesign"):
        shutil.rmtree(settings.models[key].path)
    got = _all(request.getfixturevalue("api")[0])
    assert {v["id"] for v in got["voices"]} == set(settings.voices) - {"drama3-narrator-int8"}
    assert got["can_design"] == {"drama": True, "qwen": False}


def test_a_big_library_answers_before_any_pitch_is_known(settings, api, monkeypatch, tmp_path):  # noqa: F811
    """A page asks for this list: it must not wait for 60 voices to be measured."""
    from dataclasses import replace

    from lectern.studio import voices as vs

    c, _ = api
    narrator = settings.voices["drama3-narrator"]
    many = {}
    for i in range(60):
        ref = tmp_path / f"v{i}.wav"
        ref.write_bytes(wav(100 + 2 * i, 8000, 1 / 60))
        many[f"drama3-v{i}"] = replace(narrator, id=f"drama3-v{i}", label=f"V{i}", ref_audio=ref)
    settings.voices = many
    measured, go, real = [], threading.Event(), vs.median_f0

    def slow(audio, sr):
        if sr == 8000:                                               # these voices, not an earlier test's
            go.wait(20)
            measured.append(1)
        return real(audio, sr)
    monkeypatch.setattr(vs, "median_f0", slow)
    t0 = time.monotonic()
    first, second = _all(c)["voices"], _all(c)["voices"]
    assert time.monotonic() - t0 < 5 and len(first) == 60 and not measured
    assert {(v["f0_hz"], v["band"]) for v in first + second} == {(None, "unknown")}
    go.set()
    _until(lambda: all(v["f0_hz"] for v in _all(c)["voices"]))
    voices = _all(c)["voices"]
    assert (voices[0]["band"], voices[30]["band"], voices[59]["band"]) == ("lower", "middle", "higher")
    assert len(measured) == 60
    again = vs.VoiceLibrary(c.app.state.studio)                      # after a restart: nothing is measured again
    assert all(v["f0_hz"] for v in again.view()["voices"]) and len(measured) == 60


def test_a_broken_candidates_file_still_lists_the_voices(settings, lib):
    (Path(settings.studio["voice_candidates_dir"]) / "candidates.json").write_text("{ half")
    got = _all(lib)
    assert got["candidates"] == [] and "drama3-narrator" in {v["id"] for v in got["voices"]}
    assert _error(_keep(lib, "d3000")) == (409, "candidates_unreadable")


# ---- samples ------------------------------------------------------------------------------

def test_a_voices_own_language_plays_its_reference(lib, settings):
    r = lib.get("/studio/voices/drama3-2008/sample?language=english")
    assert r.status_code == 200 and r.headers["content-type"] == "audio/wav"
    assert r.content == settings.voices["drama3-2008"].ref_audio.read_bytes()
    assert lib.post("/studio/voices/drama3-2008/sample", json={"language": "english"}).status_code == 200
    assert FakeEngine.calls == []                                    # there already: nothing to make


def test_a_sample_is_made_once_and_stays(lib, settings, tmp_path):
    url = "/studio/voices/drama3-2008/sample"
    assert _error(lib.get(f"{url}?language=chinese")) == (404, "sample_missing")
    r = lib.post(url, json={"language": "chinese"})
    assert r.status_code == 200, r.text
    assert (r.json()["id"], r.json()["samples"]) == ("drama3-2008", {"english": "ready", "chinese": "ready"})
    assert FakeEngine.calls == [("drama3-2008", SAMPLES["chinese"])]
    played = lib.get(f"{url}?language=chinese")
    sr, audio = wavfile.read(io.BytesIO(played.content))
    assert played.status_code == 200 and sr == 44100 and len(audio) > sr
    assert lib.post(url, json={"language": "chinese"}).status_code == 200 and len(FakeEngine.calls) == 1
    assert _voice(lib, "drama3-2008")["samples"]["chinese"] == "ready"
    assert _voice(lib, "drama3-2009")["samples"]["chinese"] == "missing"
    folder = tmp_path / "studio/voices/samples"
    (sample,) = folder.glob("*.wav")
    voice = settings.voices["drama3-2008"]
    assert sample.name == f"{voice.fingerprint(settings.model_for(voice))}-chinese-1.wav"
    assert stat.S_IMODE(sample.stat().st_mode) == 0o600
    assert {stat.S_IMODE(d.stat().st_mode) for d in (folder, folder.parent)} == {0o700}
    assert _error(lib.post("/studio/voices/drama3-2008/sample", json={"language": "klingon"}))[0] == 400


def test_a_voice_reads_the_short_sentences_in_its_own_language_too(lib, settings):
    """Its sample there is the whole recording it was made from. Beside a voice of another language it has to say the same
    words as that one."""
    url, reference = "/studio/voices/drama3-2008/sample", settings.voices["drama3-2008"].ref_audio.read_bytes()
    assert _voice(lib, "drama3-2008")["short_sample"] == "missing"
    assert _error(lib.get(f"{url}?language=english&short=true")) == (404, "sample_missing")
    r = lib.post(url, json={"language": "english", "short": True})
    assert r.status_code == 200, r.text
    assert (r.json()["short_sample"], r.json()["samples"]) == ("ready", {"english": "ready", "chinese": "missing"})
    assert FakeEngine.calls == [("drama3-2008", SAMPLES["english"])]
    played = lib.get(f"{url}?language=english&short=true")
    assert played.status_code == 200 and played.content != reference
    assert lib.get(f"{url}?language=english").content == reference   # without `short` nothing changes
    assert lib.post(url, json={"language": "english", "short": True}).status_code == 200 and len(FakeEngine.calls) == 1
    assert _voice(lib, "drama3-2008")["short_sample"] == "ready" and _voice(lib, "drama3-2009")["short_sample"] == "missing"
    # In another language a sample is these sentences anyway: one recording, asked for either way.
    assert lib.post(url, json={"language": "chinese", "short": True}).json()["samples"]["chinese"] == "ready"
    assert lib.get(f"{url}?language=chinese&short=true").content == lib.get(f"{url}?language=chinese").content
    assert len(FakeEngine.calls) == 2


def test_a_sample_is_at_most_two_short_sentences():
    """It goes before everything, like OpenReader's requests, so it has to be short."""
    assert set(SAMPLES) == {"english", "chinese"}
    for text in SAMPLES.values():
        assert sum(text.count(mark) for mark in ".?!。？！") == 2 and len(text.encode()) < 120


@pytest.fixture
def gate(monkeypatch):
    """Synthesis waits for `open`; `started` counts what is on the GPU."""
    class Gate:
        open, started = threading.Event(), []
    real = FakeEngine.synthesize

    def synthesize(self, text, voice):
        Gate.started.append(voice.id if voice else None)
        assert Gate.open.wait(20)
        return real(self, text, voice)
    Gate.started.clear()
    monkeypatch.setattr(FakeEngine, "synthesize", synthesize)
    yield Gate
    Gate.open.set()


def test_two_requests_for_one_sample_make_it_once(lib, gate):
    def ask():
        return lib.post("/studio/voices/drama3-2008/sample", json={"language": "chinese"}).status_code
    with ThreadPoolExecutor(2) as pool:
        first = pool.submit(ask)
        _until(lambda: gate.started)
        second = pool.submit(ask)
        time.sleep(0.3)
        gate.open.set()
        assert (first.result(20), second.result(20)) == (200, 200)
    assert len(FakeEngine.calls) == 1


def test_openreader_never_waits_for_more_than_one_sample(lib, gate):
    """Three samples asked for at once: a request from OpenReader that comes during the first goes before the others."""
    def sample(vid):
        return lib.post(f"/studio/voices/{vid}/sample", json={"language": "chinese"}).status_code
    with ThreadPoolExecutor(4) as pool:
        asked = [pool.submit(sample, vid) for vid in ("drama3-2008", "drama3-2009", "drama3-2005")]
        _until(lambda: gate.started)
        time.sleep(0.3)                                              # the others have arrived and wait their turn
        reading = pool.submit(lib.post, "/v1/audio/speech", json={"voice": "drama3-narrator", "input": "Read this now.",
                                                                 "response_format": "wav"})
        _until(lambda: lib.app.state.runtime.queue.qsize() == 1)
        gate.open.set()
        assert reading.result(20).status_code == 200 and [f.result(20) for f in asked] == [200, 200, 200]
    assert FakeEngine.calls[1][0] == "drama3-narrator" and len(FakeEngine.calls) == 4


def test_a_sample_nobody_waits_for_any_more_is_dropped(lib, gate):
    """Clicking through a list of voices: what was left before its turn is never made; what had started is kept."""
    library, gone = lib.app.state.studio.voice_library, set()

    def ask(vid):
        async def is_disconnected():
            return vid in gone
        return lib.portal.call(library.make_sample, vid, "chinese", is_disconnected)
    with ThreadPoolExecutor(3) as pool:
        first = pool.submit(ask, "drama3-2008")
        _until(lambda: gate.started)
        second = pool.submit(ask, "drama3-2009")
        _until(lambda: len(library._making) == 2)
        gone.update(("drama3-2008", "drama3-2009"))
        assert first.result(20) is None and second.result(20) is None
        gate.open.set()
        third = pool.submit(ask, "drama3-2005")
        assert third.result(20)["samples"]["chinese"] == "ready"
    assert [vid for vid, _text in FakeEngine.calls] == ["drama3-2008", "drama3-2005"]
    assert _voice(lib, "drama3-2008")["samples"]["chinese"] == "ready"


def test_a_dropped_sample_whose_time_in_the_queue_is_over_leaves_the_worker_alive(lib, settings):
    """A long job on the GPU, a sample behind it, the client gone, and the sample's deadline passed before its turn."""
    library, runtime = lib.app.state.studio.voice_library, lib.app.state.runtime
    started, release, gone = threading.Event(), threading.Event(), threading.Event()
    runtime.submit("long", lambda: (started.set(), release.wait(20)))
    assert started.wait(5)
    settings.server["request_timeout_s"] = 0.2

    async def is_disconnected():
        return gone.is_set()
    with ThreadPoolExecutor(1) as pool:
        asked = pool.submit(lib.portal.call, library.make_sample, "drama3-2008", "chinese", is_disconnected)
        _until(lambda: runtime.queue.qsize() == 1)
        gone.set()
        assert asked.result(20) is None
    time.sleep(0.3)
    settings.server["request_timeout_s"] = 300
    release.set()
    _until(runtime.queue.empty)
    runtime._thread.join(0.5)                                        # a dead worker would end the whole service
    assert lib.get("/health").json()["worker_alive"] is True
    r = lib.post("/studio/voices/drama3-2009/sample", json={"language": "chinese"})
    assert r.status_code == 200
    assert [vid for vid, _text in FakeEngine.calls] == ["drama3-2009"]
    assert runtime.stats["cancelled_before_start"] == 1              # dropped as a skip in OpenReader is


def _speak(c, voice="drama3-narrator"):
    return c.post("/v1/audio/speech", json={"voice": voice, "input": f"Read this now, {time.monotonic_ns()}.",
                                            "response_format": "wav"})


def _ask_sample(c, vid):
    return c.post(f"/studio/voices/{vid}/sample", json={"language": "chinese"})


def test_a_sample_while_a_render_adds_cues_costs_it_a_minute_not_five(lib, settings, tmp_path, monkeypatch):
    """Drama 3 has to load for the sample, so the LLM goes; the render says why it waits, and goes on by itself."""
    runtime, llm, calls = lib.app.state.runtime, lib.app.state.studio.llm, []
    settings.studio.update(batch_holdoff_s=0.5, enrich_holdoff_s=300)
    runtime.batch_holdoff_s = 0.5

    def chat_json(system, user, schema, **kw):
        calls.append(llm.loaded)
        if len(calls) == 1:
            _until(lambda: not llm.loaded)
            raise LLMError("unreachable", "the model was unloaded")
        return {"edits": []}, {}
    monkeypatch.setattr(llm, "chat_json", chat_json)
    book = _import(lib, tmp_path)
    job = lib.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s01"], "settings": {"expressiveness": 100}}).json()
    _until(lambda: calls)
    assert _ask_sample(lib, "drama3-2008").status_code == 200 and not llm.loaded
    assert lib.get("/studio/status").json()["zotero"]["active"] is False
    waiting = _until(lambda: (j := lib.get(f"/studio/jobs/{job['id']}").json())["status"] == "waiting" and j)
    assert waiting["pause_reason"] == "zotero" and "sample" in waiting["message"]
    done = _wait_job(lib, job["id"])
    assert done["status"] == "done" and len(calls) > 1 and all(calls)
    texts = [e["text"] for e in done["events"]]
    assert any("sample" in t for t in texts) and not any("Zotero" in t for t in texts)


def test_a_sample_never_unloads_the_model_someone_reads_with(lib):
    runtime = lib.app.state.runtime
    assert _speak(lib).status_code == 200 and list(runtime.engines) == ["drama3-bf16"]
    before = runtime.last_interactive
    r = _ask_sample(lib, "drama3-narrator-int8")
    assert _error(r) == (409, "model_in_use") and "nload" in r.json()["error"]["message"]
    assert list(runtime.engines) == ["drama3-bf16"] and runtime.last_unload is None
    assert runtime.last_interactive == before                        # nothing was queued: a render reads on
    assert _speak(lib).status_code == 200 and runtime.stats["loads:drama3-bf16"] == 1
    assert _voice(lib, "drama3-narrator-int8")["samples"] == {"english": "ready", "chinese": "missing"}
    assert _ask_sample(lib, "drama3-2008").status_code == 200        # a voice of the model that is loaded
    assert lib.post("/admin/unload", json={}).status_code == 200     # what the message says to do
    assert _ask_sample(lib, "drama3-narrator-int8").status_code == 200


def test_a_sample_that_waited_while_another_model_was_loaded_leaves_it_there(lib):
    """Nothing is loaded when the sample is asked for; the request before it in the queue loads the other model."""
    runtime = lib.app.state.runtime
    started, release = threading.Event(), threading.Event()
    runtime.submit("long", lambda: (started.set(), release.wait(20)))
    assert started.wait(5)
    with ThreadPoolExecutor(2) as pool:
        reading = pool.submit(_speak, lib)
        _until(lambda: runtime.queue.qsize() == 1)
        sample = pool.submit(_ask_sample, lib, "drama3-narrator-int8")
        _until(lambda: runtime.queue.qsize() == 2)
        release.set()
        assert reading.result(20).status_code == 200 and _error(sample.result(20)) == (409, "model_in_use")
    assert list(runtime.engines) == ["drama3-bf16"] and runtime.last_unload is None


def test_a_model_only_samples_used_makes_way_for_the_next_sample(lib):
    """Else hearing the 8-bit voice first would lock every other voice's sample until that model is unloaded."""
    runtime = lib.app.state.runtime
    for vid, model in (("drama3-narrator-int8", "drama3-int8"), ("drama3-2008", "drama3-bf16")):
        assert _ask_sample(lib, vid).status_code == 200 and list(runtime.engines) == [model]
    assert _speak(lib).status_code == 200                             # now somebody reads with it
    lib.app.state.studio.voice_library._sample_path(runtime.settings.voices["drama3-narrator-int8"], "chinese").unlink()
    assert _error(_ask_sample(lib, "drama3-narrator-int8")) == (409, "model_in_use")


def test_a_sample_that_comes_out_wrong_is_not_kept(lib, monkeypatch):
    from lectern.studio import voices as vs

    monkeypatch.setitem(vs.SAMPLES, "chinese", "SILENT。")
    r = lib.post("/studio/voices/drama3-2008/sample", json={"language": "chinese"})
    assert _error(r) == (503, "sample_failed") and len(FakeEngine.calls) == 2      # tried twice
    assert _voice(lib, "drama3-2008")["samples"]["chinese"] == "missing"


def test_a_candidate_can_be_heard(lib, takes):
    for cid in ("zh-d3000", "d3001"):                                # a rejected take too: to hear why
        r = lib.get(f"/studio/voices/candidates/{cid}/audio")
        assert r.status_code == 200 and r.content == takes.wav(cid).read_bytes()
        assert r.headers["content-type"] == "audio/wav"


def test_odd_ids_are_not_found_and_never_become_a_path(lib, takes, tmp_path):
    (tmp_path / "voices/secret.wav").write_bytes(b"private")
    for odd in ("nope", "..%2Fsecret", "%2e%2e", "d3000.wav", "D3000"):
        assert lib.get(f"/studio/voices/candidates/{odd}/audio").status_code == 404
        assert _keep(lib, odd).status_code == 404 and lib.delete(f"/studio/voices/{odd}").status_code in (404, 405)
        assert lib.get(f"/studio/voices/{odd}/sample?language=english").status_code == 404
    takes.put({**takes.records["d3001"], "file": "../secret.wav"})   # a candidates file edited by hand
    assert _error(lib.get("/studio/voices/candidates/d3001/audio")) == (404, "candidate_audio_missing")
    assert _error(lib.get("/studio/voices/candidates/d9/audio")) == (404, "candidate_not_found")
    assert _error(lib.patch("/studio/voices/drama3-nope", json={"name": "X"})) == (404, "voice_not_found")


# ---- keeping --------------------------------------------------------------------------------

def test_a_kept_voice_reads_at_once(lib, settings, tmp_path):
    r = _keep(lib, "zh-d3000", "  Alder,\n by the lake ")
    assert r.status_code == 200, r.text
    kept = r.json()
    assert set(kept) == VOICE
    assert (kept["id"], kept["name"], kept["language"], kept["made"], kept["band"]) == (
        "drama3-zh-d3000", "Alder, by the lake", "chinese", "drama", "middle")
    offered = {v["id"]: v for v in lib.get("/v1/audio/voices").json()["voices"]}
    assert offered["drama3-zh-d3000"] == {"id": "drama3-zh-d3000", "name": "Alder, by the lake", "model": "drama3-bf16"}
    speech = {"voice": "drama3-zh-d3000", "input": "你好，世界。", "response_format": "wav"}
    assert lib.post("/v1/audio/speech", json=speech).status_code == 200                       # OpenReader
    assert FakeEngine.calls[-1][0] == "drama3-zh-d3000"
    book = _import(lib, tmp_path)
    live = lib.post(f"/studio/books/{book['id']}/sections/s01/live", json={"paragraph_id": "s01.p001",
                                                                          "voice": "drama3-zh-d3000"})
    assert live.status_code == 200 and FakeEngine.piece_calls[-1]["voice"] == "drama3-zh-d3000"
    now, after = settings.voices["drama3-zh-d3000"], load_settings(settings.config_dir).voices["drama3-zh-d3000"]
    assert now == after and after.ref_text == MANDARIN                # the same voice after a restart
    assert after.ref_audio == tmp_path / "voices/designed/zh-d3000.wav"
    assert stat.S_IMODE(_local_toml(settings).stat().st_mode) == 0o600


def test_keeping_twice_or_an_unusable_take_is_refused(lib, settings):
    assert _keep(lib, "d3000").status_code == 200
    before = _local_toml(settings).read_bytes()
    assert _error(_keep(lib, "d3000")) == (409, "already_kept")
    assert _error(_keep(lib, "d3001")) == (409, "candidate_not_usable")
    assert lib.post("/studio/voices/candidates/zh-d3000/discard").json()["status"] == "discarded"
    assert _error(_keep(lib, "zh-d3000")) == (409, "candidate_not_usable")
    assert _error(lib.post("/studio/voices/candidates/d3000/discard")) == (409, "already_kept")
    assert _local_toml(settings).read_bytes() == before


def test_a_name_is_1_to_60_characters(lib, settings):
    for name in ("", "   ", "\n\t", "x" * 61, "\x00\x7f", "\u200b", "\u2060 \u200d"):
        assert _error(_keep(lib, "d3000", name)) == (400, "invalid_name"), name
        assert _error(lib.patch("/studio/voices/drama3-2008", json={"name": name})) == (400, "invalid_name"), name
    assert not _local_toml(settings).exists()


@pytest.mark.parametrize("name", ["x" * 60, '../../etc "quoted" \\ [voices.x]', "晨雾", "Ada 👩‍🔬", "a\ud800b"])
def test_any_other_name_is_only_a_name(lib, settings, name):
    shown = name.replace("\ud800", "")
    r = lib.post("/studio/voices/candidates/d3000/keep", content=json.dumps({"name": name}),
                 headers={"Content-Type": "application/json"})
    assert r.status_code == 200 and (r.json()["id"], r.json()["name"]) == ("drama3-d3000", shown)
    assert set(tomllib.loads(_local_toml(settings).read_text())["voices"]) == {"drama3-d3000"}
    assert load_settings(settings.config_dir).voices["drama3-d3000"].label == shown


BY_HAND = """# my own voices
[voices.drama3-mine]
model = "drama3-bf16"
label = "Mine"   # keep this
ref_audio = "voices/narrator.wav"
ref_text_file = "voices/narrator.txt"
# the end"""


def test_a_voice_list_edited_by_hand_keeps_everything_in_it(lib, settings):
    local = _local_toml(settings)
    local.write_text(BY_HAND)                                        # and no newline at its end
    assert _keep(lib, "d3000", "Alder").status_code == 200 and _keep(lib, "q0001", "Birch").status_code == 200
    assert local.read_text().startswith(BY_HAND + "\n")
    with local.open("a") as fh:
        fh.write('# about the next one\n[voices.drama3-other]\nmodel = "drama3-bf16"\nlabel = "Other"\n')
    for vid in ("drama3-q0001", "drama3-d3000"):
        assert lib.delete(f"/studio/voices/{vid}").status_code == 200
    assert local.read_text() == BY_HAND + '\n# about the next one\n[voices.drama3-other]\nmodel = "drama3-bf16"\nlabel = "Other"\n'


def test_a_voice_list_that_cant_be_read_is_left_as_it_was(lib, settings, tmp_path):
    assert _keep(lib, "d3000").status_code == 200
    local = _local_toml(settings)
    broken = local.read_text() + "\n[voices.drama3-mine\nlabel = "
    local.write_text(broken)
    for r in (_keep(lib, "q0001"), lib.delete("/studio/voices/drama3-d3000")):
        assert _error(r) == (409, "voice_list_unreadable") and "voices.local.toml" in r.json()["error"]["message"]
    assert local.read_text() == broken and (tmp_path / "voices/designed/d3000.wav").exists()
    ids = {v["id"]: v for v in _all(lib)["voices"]}
    assert "drama3-d3000" in ids and "drama3-q0001" not in ids       # what was loaded still reads


def test_a_voice_the_command_kept_is_not_kept_again(lib, settings, takes):
    """`lectern voices add` while the service runs: listed as kept, though it reads only after a restart."""
    vm.add_voice(takes, "d3000", "female", None, designed_dir=Path(settings.studio["designed_voices_dir"]),
                 local_toml=_local_toml(settings))
    before = _local_toml(settings).read_bytes()
    assert _candidate(lib, "d3000")["status"] == "kept"
    assert _error(_keep(lib, "d3000")) == (409, "already_kept") and _local_toml(settings).read_bytes() == before


def test_two_changes_at_once_both_stay(lib, settings):
    with ThreadPoolExecutor(3) as pool:
        assert [r.status_code for r in pool.map(lambda cid: _keep(lib, cid, cid), ("d3000", "q0001", "zh-d3000"))] == [200] * 3
    kept = {"drama3-d3000", "drama3-q0001", "drama3-zh-d3000"}
    assert set(tomllib.loads(_local_toml(settings).read_text())["voices"]) == kept <= set(settings.voices)


def test_discarding_survives_a_command_that_is_making_takes(lib, takes):
    """`lectern voices design` holds the list it read at its start: writing its next take must not undo a discard."""
    assert lib.post("/studio/voices/candidates/zh-d3000/discard").status_code == 200
    vm.design_drama(FakeService(), takes, Heard(), ENGLISH, [3002])
    assert _candidate(lib, "zh-d3000")["status"] == "discarded" and _candidate(lib, "d3002")["status"] == "candidate"


def test_a_running_render_keeps_its_voice(lib, settings, tmp_path, gate):
    book = _import(lib, tmp_path)
    narrator = settings.voices["drama3-narrator"]
    job = lib.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s01"], "settings": {
        "voice": "drama3-narrator", "expressiveness": 0}}).json()
    _until(lambda: gate.started)
    voices = settings.voices
    assert _keep(lib, "d3000").status_code == 200
    assert lib.patch("/studio/voices/drama3-narrator", json={"name": "Rowan"}).status_code == 200
    assert settings.voices is not voices and settings.voices["drama3-narrator"] is narrator
    gate.open.set()
    assert _wait_job(lib, job["id"], timeout=60)["status"] == "done"
    assert {vid for vid, _text in FakeEngine.calls} == {"drama3-narrator"}


# ---- names ----------------------------------------------------------------------------------

def test_any_voice_can_be_renamed(lib, settings, tmp_path):
    from fastapi.testclient import TestClient

    from lectern.app import create_app

    r = lib.patch("/studio/voices/drama3-2008", json={"name": " Willow "})
    assert r.status_code == 200 and (r.json()["id"], r.json()["name"]) == ("drama3-2008", "Willow")

    def offered(c):
        return {v["id"]: v["name"] for v in c.get("/v1/audio/voices").json()["voices"]}
    assert offered(lib)["drama3-2008"] == "Willow" and _voice(lib, "drama3-2008")["name"] == "Willow"
    assert offered(lib)["drama3-2009"] == "Drama 3 · Voice 2009 (male)"
    assert stat.S_IMODE((tmp_path / "studio/voices/names.json").stat().st_mode) == 0o600
    with TestClient(create_app(load_settings(settings.config_dir)), base_url=LOCAL_URL) as again:   # after a restart
        again.headers.update({"Authorization": f"Bearer {TOKEN}"})
        assert offered(again)["drama3-2008"] == "Willow"


# ---- removing ---------------------------------------------------------------------------------

def test_removing_a_voice_sets_its_files_aside(lib, settings, tmp_path):
    _keep(lib, "d3000", "Alder")
    lib.patch("/studio/voices/drama3-d3000", json={"name": "Old name"})
    speech = {"voice": "drama3-d3000", "input": "One more time.", "response_format": "wav"}
    assert lib.post("/v1/audio/speech", json=speech).status_code == 200
    r = lib.delete("/studio/voices/drama3-d3000")
    assert r.status_code == 200 and r.json() == {"deleted": "drama3-d3000"}
    assert "drama3-d3000" not in {v["id"] for v in _all(lib)["voices"]} | set(load_settings(settings.config_dir).voices)
    assert lib.post("/v1/audio/speech", json=speech).status_code == 400
    designed = tmp_path / "voices/designed"
    assert [p.name for p in designed.iterdir()] == ["_removed"]
    assert sorted(p.name for p in (designed / "_removed").iterdir()) == ["d3000.txt", "d3000.wav"]
    assert stat.S_IMODE((designed / "_removed").stat().st_mode) == 0o700
    assert _candidate(lib, "d3000")["status"] == "discarded"         # it doesn't come back as something to keep
    assert "drama3-d3000" not in json.loads((tmp_path / "studio/voices/names.json").read_text())


def test_nothing_remembered_of_a_removed_voice_is_used_for_a_new_one(lib, settings, takes, tmp_path, monkeypatch):
    """The same id with another recording: its cached audio must be found under a new fingerprint, by OpenReader's
    route and by live reading, and the engine must read the new recording."""
    forgotten = []
    monkeypatch.setattr(FakeEngine, "forget", lambda self, path: forgotten.append(path), raising=False)
    book = _import(lib, tmp_path)
    url, body = f"/studio/books/{book['id']}/sections/s01/live", {"paragraph_id": "s01.p001", "voice": "drama3-d3000"}
    speech = {"voice": "drama3-d3000", "input": "One more time.", "response_format": "wav"}

    def hear():
        return (lib.post("/v1/audio/speech", json=speech).headers["x-atts-cache"], lib.post(url, json=body).json()["key"])
    _keep(lib, "d3000")
    first = hear()
    assert hear() == ("hit", first[1])
    assert lib.delete("/studio/voices/drama3-d3000").status_code == 200
    takes.put({**takes.records["d3000"], "status": "candidate"})
    takes.wav("d3000").write_bytes(wav(140, 44100, 0.1))
    assert _keep(lib, "d3000").status_code == 200
    second = hear()
    assert second[0] == "miss" and second[1] != first[1]
    path = tmp_path / "voices/designed/d3000.wav"
    _until(lambda: forgotten.count(path) >= 2)                       # once when it left, once when the new one came


def test_only_voices_made_here_can_be_removed(lib, settings):
    r = lib.delete("/studio/voices/drama3-2008")
    assert _error(r) == (409, "voice_not_removable") and "drama3-2008" in settings.voices
    assert _voice(lib, "drama3-2008")["removable"] is False
    assert _error(lib.delete("/studio/voices/drama3-nope")) == (404, "voice_not_found")


def test_files_another_voice_uses_or_that_were_brought_in_by_hand_stay(lib, settings, tmp_path):
    _keep(lib, "d3000")
    mine = tmp_path / "me.wav"
    shutil.copy(PROJECT_ROOT / "voices/narrator.wav", mine)
    designed = tmp_path / "voices/designed"
    with _local_toml(settings).open("a") as fh:
        fh.write(f'\n[voices.drama3-twin]\nmodel = "drama3-bf16"\nlabel = "Twin"\nref_audio = "{designed}/d3000.wav"\n'
                 f'ref_text_file = "voices/narrator.txt"\n\n[voices.drama3-me]\nmodel = "drama3-bf16"\nlabel = "Me"\n'
                 f'ref_audio = "{mine}"\nref_text_file = "voices/narrator.txt"\n')
    settings.voices = load_settings(settings.config_dir).voices      # as after a restart
    assert _voice(lib, "drama3-me")["made"] == "builtin" and _voice(lib, "drama3-me")["removable"] is True
    for vid in ("drama3-d3000", "drama3-me"):
        assert lib.delete(f"/studio/voices/{vid}").status_code == 200
    assert mine.exists() and (designed / "d3000.wav").exists() and (PROJECT_ROOT / "voices/narrator.txt").exists()
    assert sorted(p.name for p in (designed / "_removed").iterdir()) == ["d3000.txt"]


@pytest.mark.parametrize("state", ["running", "paused", "queued"])
def test_a_voice_a_render_uses_cant_be_removed(lib, tmp_path, gate, state):
    _keep(lib, "d3000")
    book = _import(lib, tmp_path)
    if state == "queued":
        lib.post("/studio/queue/hold")
    job = lib.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s01"], "settings": {
        "voice": "drama3-d3000", "expressiveness": 0}}).json()
    if state != "queued":
        _until(lambda: gate.started)
    if state == "paused":
        lib.post(f"/studio/jobs/{job['id']}/pause")
        gate.open.set()
        assert _wait_job(lib, job["id"])["status"] == "paused"
    assert _voice(lib, "drama3-d3000")["used_by"] == ["render"]
    r = lib.delete("/studio/voices/drama3-d3000")
    assert _error(r) == (409, "voice_in_use") and r.json()["error"]["used_by"] == ["render"]
    assert "render" in r.json()["error"]["message"] and _voice(lib, "drama3-d3000")
    gate.open.set()
    lib.post("/studio/queue/release")
    lib.post(f"/studio/jobs/{job['id']}/resume")
    assert _wait_job(lib, job["id"], timeout=60)["status"] == "done"
    assert _voice(lib, "drama3-d3000")["used_by"] == [] and lib.delete("/studio/voices/drama3-d3000").status_code == 200


def _failed_render(c, tmp_path, monkeypatch) -> dict:
    """A render in a kept voice that a passing fault stopped at its second paragraph."""
    _keep(c, "d3000")
    book, real, units = _import(c, tmp_path), FakeEngine.synthesize_unit, []

    def faulty(self, *a, **kw):
        units.append(1)
        if len(units) == 2:
            raise RuntimeError("a passing fault")
        return real(self, *a, **kw)
    monkeypatch.setattr(FakeEngine, "synthesize_unit", faulty)
    job = _render(c, book["id"], "drama3-d3000")
    assert job["status"] == "failed" and "a passing fault" in job["message"]
    return job


def _render(c, book_id, voice) -> dict:
    job = c.post(f"/studio/books/{book_id}/renders", json={"sections": ["s01"], "settings": {
        "voice": voice, "expressiveness": 0}}).json()
    return _wait_job(c, job["id"], timeout=60)


def test_the_voice_of_a_failed_render_stays_while_it_can_be_resumed(lib, tmp_path, monkeypatch):
    job = _failed_render(lib, tmp_path, monkeypatch)
    assert _voice(lib, "drama3-d3000")["used_by"] == ["render"]
    r = lib.delete("/studio/voices/drama3-d3000")
    assert _error(r) == (409, "voice_in_use") and r.json()["error"]["used_by"] == ["render"]
    assert "resume" in r.json()["error"]["message"]
    lib.post(f"/studio/jobs/{job['id']}/resume")
    assert _wait_job(lib, job["id"], timeout=60)["status"] == "done"
    assert _voice(lib, "drama3-d3000")["used_by"] == [] and lib.delete("/studio/voices/drama3-d3000").status_code == 200


def test_a_failed_render_whose_chapters_were_rendered_again_needs_no_voice(lib, tmp_path, monkeypatch):
    job = _failed_render(lib, tmp_path, monkeypatch)
    assert _render(lib, job["book_id"], "drama3-2008")["status"] == "done"
    assert _voice(lib, "drama3-d3000")["used_by"] == [] and lib.delete("/studio/voices/drama3-d3000").status_code == 200


def test_a_failed_render_with_everything_read_needs_no_voice(lib, tmp_path, monkeypatch):
    """Only its files were left to make: Resume finishes them without the voice."""
    from lectern.studio import pipelines

    def full(*a, **kw):
        raise RuntimeError("disk full")
    _keep(lib, "d3000")
    with monkeypatch.context() as broken:
        broken.setattr(pipelines, "package_chapter_file", full)
        job = _render(lib, _import(lib, tmp_path)["id"], "drama3-d3000")
    assert job["status"] == "failed" and _voice(lib, "drama3-d3000")["used_by"] == []
    assert lib.delete("/studio/voices/drama3-d3000").status_code == 200
    lib.post(f"/studio/jobs/{job['id']}/resume")
    assert _wait_job(lib, job["id"], timeout=60)["status"] == "done"


@pytest.mark.parametrize("key, language", [("default_voice", "english"), ("default_voice_chinese", "chinese")])
def test_a_default_voice_cant_be_removed(lib, key, language):
    _keep(lib, "d3000")
    assert lib.patch("/studio/settings", json={key: "drama3-d3000"}).status_code == 200
    assert language in _voice(lib, "drama3-d3000")["default_for"]
    r = lib.delete("/studio/voices/drama3-d3000")
    assert _error(r) == (409, "voice_in_use") and r.json()["error"]["used_by"] == ["default"]
    assert "default" in r.json()["error"]["message"]
    assert lib.patch("/studio/settings", json={key: "drama3-2008"}).status_code == 200
    assert lib.delete("/studio/voices/drama3-d3000").status_code == 200


def test_the_voice_openreader_falls_back_to_cant_be_removed(lib, settings):
    _keep(lib, "d3000")
    settings.server["default_voice"] = "drama3-d3000"
    assert _error(lib.delete("/studio/voices/drama3-d3000")) == (409, "voice_in_use")


# ---- from another Mac --------------------------------------------------------------------------

def test_another_mac_can_listen_but_not_change_the_library(lib, settings):
    _keep(lib, "d3000")
    remote = {"headers": remote_headers()}
    _until(lambda: all(v["f0_hz"] for v in _all(lib)["voices"]))      # measured in the background: from here on the same
    assert _all(lib, **remote) == _all(lib)
    assert lib.get("/studio/voices/drama3-2008/sample?language=english", **remote).status_code == 200
    assert lib.post("/studio/voices/drama3-2008/sample", json={"language": "chinese"}, **remote).status_code == 200
    assert lib.get("/studio/voices/candidates/q0001/audio", **remote).status_code == 200
    before = _all(lib), _local_toml(settings).read_bytes()
    for method, path in (("POST", "candidates/q0001/keep"), ("POST", "candidates/nope/keep"),
                         ("POST", "candidates/q0001/discard"), ("PATCH", "drama3-2008"), ("DELETE", "drama3-d3000")):
        for body in ({"json": {"name": "X"}}, {"json": {"name": 7}}, {}):   # refused before anything is looked at
            assert _error(lib.request(method, f"/studio/voices/{path}", **body, **remote)) == (403, "local_only")
    assert (_all(lib), _local_toml(settings).read_bytes()) == before
    assert _error(lib.get("/studio/voices", headers={"Authorization": ""}))[0] == 401
    assert lib.patch("/studio/settings", json={"default_voice_chinese": "drama3-2009"}, **remote).status_code == 200


def test_the_log_carries_no_names_descriptions_or_text(lib, tmp_path, caplog):
    with caplog.at_level(logging.DEBUG, logger="lectern"):
        _keep(lib, "q0001", "Alder by the lake")
        _keep(lib, "d3000", "Alder" * 20)
        lib.patch("/studio/voices/drama3-q0001", json={"name": "Willow"})
        lib.post("/studio/voices/drama3-q0001/sample", json={"language": "chinese"})
        lib.post("/studio/voices/candidates/zh-d3000/discard")
        lib.delete("/studio/voices/drama3-q0001")
    logged = lectern_logs(caplog)
    assert "drama3-q0001" in logged and "zh-d3000" in logged
    for private in ("Alder", "Willow", "bright", "twenties", SAMPLES["chinese"][:4], str(tmp_path)):
        assert private not in logged, private


# ---- a default voice per language ----------------------------------------------------------------

def _chinese_book(c, tmp_path) -> dict:
    """Its file says `en`, as Chinese EPUBs often do."""
    from .conftest import make_epub

    path = make_epub(tmp_path, [("第一章", [HAN, HAN]), ("第二章", [HAN])], name="zh.epub")
    book = c.post("/studio/books", json={"path": str(path)}).json()
    assert book["language"] == "en"
    return book


def test_a_chinese_book_tagged_english_gets_the_mandarin_default(lib, tmp_path):
    english, chinese = _import(lib, tmp_path), _chinese_book(lib, tmp_path)
    assert (english["text_language"], chinese["text_language"]) == ("english", "chinese")

    def live(book):
        return lib.post(f"/studio/books/{book['id']}/sections/s01/live", json={"paragraph_id": "s01.p001"}).json()["voice"]
    assert live(chinese) == "drama3-narrator"                         # none chosen for Mandarin: the default voice
    assert lib.get("/studio/settings").json()["default_voice_chinese"] == ""
    r = lib.patch("/studio/settings", json={"default_voice_chinese": "drama3-2009"})
    assert r.status_code == 200 and r.json()["default_voice_chinese"] == "drama3-2009"
    assert _all(lib)["defaults"] == {"english": "drama3-narrator", "chinese": "drama3-2009"}
    assert (live(chinese), live(english)) == ("drama3-2009", "drama3-narrator")
    take = {"passage": {"section_id": "s01", "start": 0, "end": 1}, "settings": {"expressiveness": 0}}
    for book, voice in ((chinese, "drama3-2009"), (english, "drama3-narrator")):
        job = lib.post(f"/studio/books/{book['id']}/takes", json=take).json()
        assert job["settings"]["voice"] == voice
        job = lib.post(f"/studio/books/{book['id']}/renders", json={"sections": ["s01"]}).json()
        assert job["settings"]["voice"] == voice
    assert lib.patch("/studio/settings", json={"default_voice_chinese": ""}).status_code == 200    # as the other again
    assert _all(lib)["defaults"]["chinese"] == "drama3-narrator"


def test_a_default_must_be_a_voice(lib, settings):
    settings.studio["default_voice_chinese"] = "drama3-gone"        # removed by hand since it was chosen
    form = {k: v for k, v in lib.get("/studio/settings").json().items() if k in ("default_voice", "default_voice_chinese", "asr_check")}
    assert lib.patch("/studio/settings", json=form).status_code == 200   # the app sends its whole form: that is no change
    settings.studio["default_voice_chinese"] = ""
    r = lib.patch("/studio/settings", json={"default_voice_chinese": "nobody"})
    assert r.status_code == 400 and r.json()["error"]["param"] == "default_voice_chinese"
    assert lib.get("/studio/settings").json()["default_voice_chinese"] == ""


def test_a_stored_default_that_is_gone_falls_back(settings):
    settings.studio.update(default_voice="drama3-2008", default_voice_chinese="drama3-gone")
    assert default_voice_for(settings, "chinese") == "drama3-2008"
    settings.studio["default_voice"] = "drama3-gone"
    assert default_voice_for(settings, "chinese") == default_voice_for(settings, "english") == "drama3-narrator"


def test_a_books_language_is_what_most_of_its_text_is_in(epub_factory):
    from lectern.studio.ingest import ingest

    assert book_language(ingest(epub_factory([("Chapter 1", [P1])]))) == "english"
    assert book_language(ingest(epub_factory([("Chapter 1", [P1 + HAN])]))) == "english"
    book = ingest(epub_factory([("第一章", [HAN * 5]), ("Notes", [P1 * 5])]))
    book.sections[1].include = True
    assert book_language(book) == "english"
    book.sections[1].include = False                                  # not read, so it doesn't count
    assert book_language(book) == "chinese"


def test_a_removed_voices_samples_go_with_it(lib, settings):
    assert _keep(lib, "d3000").status_code == 200
    assert lib.post("/studio/voices/drama3-d3000/sample", json={"language": "chinese"}).status_code == 200
    samples = lib.app.state.studio.store.path("voices/samples")
    assert len(list(samples.glob("*.wav"))) == 1
    assert lib.delete("/studio/voices/drama3-d3000").status_code == 200
    assert list(samples.glob("*.wav")) == []


def test_a_sample_that_breaks_off_says_so(lib, monkeypatch):
    """As when its voice is removed while it is made: an answer the app can show, not a bare 500."""
    def broken(self, text, voice):
        raise FileNotFoundError("the recording is gone")
    monkeypatch.setattr(FakeEngine, "synthesize", broken)
    assert _error(_ask_sample(lib, "drama3-2008")) == (503, "sample_failed")


def test_a_voice_that_is_gone_is_said_in_words(lib, tmp_path):
    """Rendering with a take whose voice was removed, or reading live with one."""
    book = _import(lib, tmp_path)
    r = lib.post(f"/studio/books/{book['id']}/renders", json={"settings": {"voice": "drama3-gone", "expressiveness": 0}})
    assert r.status_code == 400 and r.json()["error"]["message"] == "The voice 'drama3-gone' isn't there any more. Choose another one."


def test_the_shelf_reads_each_books_text_for_its_language_once(lib, tmp_path, monkeypatch):
    """OpenReader is answered by the same process: listing the books may not scan them all each time."""
    from lectern.studio import voices
    scans, real = [], voices.mostly_chinese
    monkeypatch.setattr(voices, "mostly_chinese", lambda text: scans.append(1) or real(text))
    book = _import(lib, tmp_path)
    scans.clear()
    voices._LANGUAGES.clear()
    for _ in range(3):
        assert lib.get("/studio/books").json()["books"][0]["text_language"] == "english"
    assert len(scans) == 1
    lib.patch(f"/studio/books/{book['id']}/sections", json={"include": {"s02": False}})   # another text to read
    lib.get("/studio/books")
    assert len(scans) == 2
