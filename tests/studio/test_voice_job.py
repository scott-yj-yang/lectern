"""Making voices as a Studio job, `POST /studio/voices/make` (contract: docs/superpowers/plans/
2026-12-27-voices-page.md, Task 3), with the fake engines and a fake Whisper."""

from __future__ import annotations

import argparse
import json
import stat
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from pathlib import Path

import numpy as np
import pytest
from conftest import LOCAL_URL, TOKEN, FakeEngine, lectern_logs, remote_headers

from lectern import voicelab, voices_cli
from lectern import voicemaking as vm
from lectern.runtime import Preempted

from .test_api_studio import _import, _wait_job
from .test_pipelines import FakeLLM
from .test_voices_api import ENGLISH, MANDARIN, _all, _candidate, _error, _keep, _until

pytestmark = pytest.mark.usefixtures("pitch_once")
WRONG = ENGLISH.replace("brain", "train")
CALM, BRIGHT = "A calm, low voice in its fifties", "A bright, quick voice in its twenties"


class Whisper:
    """Hears the passage of the language it is asked for, except the answers queued in `wrong` (None: right)."""

    def __init__(self):
        self.wrong, self.languages, self.threads, self.unloads, self.here = [], [], set(), 0, True

    def installed(self):
        return self.here

    def transcribe(self, audio, sr, *, language="en"):
        self.threads.add(threading.current_thread().name)
        self.languages.append(language)
        answer = self.wrong.pop(0) if self.wrong else None
        return {"en": ENGLISH, "zh": MANDARIN}[language] if answer is None else answer

    def unload(self):
        self.unloads += 1


@pytest.fixture(autouse=True)
def read_aloud(monkeypatch):
    """A take without a voice lasts as long as a person would read it (the fake engine's own is a fixed time a letter,
    which is too fast for Mandarin)."""
    real = FakeEngine.synthesize

    def synthesize(self, text, voice):
        if voice is not None:
            return real(self, text, voice)
        seconds = 75 / 200 * 60 if text == MANDARIN else len(text.split()) / 150 * 60
        t = np.arange(int(self.sample_rate * seconds)) / self.sample_rate
        return (0.3 * np.sin(2 * np.pi * 180 * t)).astype(np.float32)
    monkeypatch.setattr(FakeEngine, "synthesize", synthesize)


@pytest.fixture
def gate(monkeypatch):
    """Takes wait for `open`, or stop as a real one does; the first `free` don't wait. `started` lists what was begun:
    (model, seed)."""
    class Gate:
        open, started, free = threading.Event(), [], 0

    def waits(name):
        real = getattr(FakeEngine, name)

        def call(self, *args, should_stop=None, **kw):
            Gate.started.append((self.spec.key, args[1] if name == "design" else args[3]))
            held = len(Gate.started) > Gate.free
            while held and not Gate.open.wait(0.005):
                if should_stop is not None and should_stop():
                    raise Preempted("an interactive request is waiting")
            return real(self, *args, **kw)
        monkeypatch.setattr(FakeEngine, name, call)
    waits("design"), waits("clone")
    yield Gate
    Gate.open.set()


@contextmanager
def _service(settings, tmp_path, whisper=None, llm=None):
    from fastapi.testclient import TestClient

    from lectern.app import create_app

    settings.studio.update({"batch_holdoff_s": 0, "enrich_holdoff_s": 0, "asr_check": False,
                            "output_dir": str(tmp_path / "Audiobooks"), "data_dir": str(tmp_path / "studio")})
    app = create_app(settings, studio_overrides={
        "llm": llm or FakeLLM(), "checker": whisper or Whisper(), "aligner": None, "keep_awake": False,
        "results_dir": tmp_path / "results", "palette_path": Path(__file__).parent / "fixtures" / "cues.toml"})
    with TestClient(app, base_url=LOCAL_URL) as c:
        c.headers.update({"Authorization": f"Bearer {TOKEN}"})
        yield c


@pytest.fixture
def studio(settings, tmp_path):
    with _service(settings, tmp_path) as c:
        yield c


def _whisper(c) -> Whisper:
    return c.app.state.studio.checker


def _ask(c, method="drama", count=1, language="english", **body):
    return c.post("/studio/voices/make", json={"language": language, "method": method, "count": count, **body})


def _make(c, *args, **kw) -> dict:
    r = _ask(c, *args, **kw)
    assert r.status_code == 200, r.text
    return r.json()


def _job(c, job) -> dict:
    return c.get(f"/studio/jobs/{job['id']}").json()


def _takes(c) -> dict[str, str]:
    return {t["id"]: t["status"] for t in _all(c)["candidates"]}


def _store(settings) -> vm.CandidateStore:
    return vm.CandidateStore(Path(settings.studio["voice_candidates_dir"]))


def _record(settings, *ids, **fields) -> None:
    store = _store(settings)
    for cid in ids:
        store.put({"id": cid, "method": "drama", "status": "rejected", **fields})


# ---- both methods, both languages -------------------------------------------------------------

@pytest.mark.parametrize("language, code, ids", [("english", "en", ["d3000", "d3001"]),
                                                 ("chinese", "zh", ["zh-d3000", "zh-d3001"])])
def test_drama_makes_voices(studio, settings, language, code, ids):
    job = _make(studio, "drama", 2, language)
    assert (job["kind"], job["phase"], job["phases"]) == ("voices", "voices", {"voices": {"done": 0, "total": 2}})
    assert (job["book_id"], job["settings"], job["take_id"]) == (None, None, None)
    done = _wait_job(studio, job["id"])
    assert (done["status"], done["phases"], done["progress"]) == ("done", {"voices": {"done": 2, "total": 2}}, 1.0)
    assert [(d["model"], d["seed"], d["language"], d["instruct"], d["text"]) for d in FakeEngine.design_calls] == [
        ("drama3-bf16", seed, language, None, vm.passage(language)) for seed in (3000, 3001)]
    whisper = _whisper(studio)
    assert whisper.languages == [code] * 2 and whisper.threads == {"mlx-gpu-worker"}
    _until(lambda: whisper.unloads)                              # 1.6 GB that nothing needs any more
    takes = [_candidate(studio, cid) for cid in ids]
    assert [(t["language"], t["method"], t["seed"], t["status"], t["reason"]) for t in takes] == [
        (language, "drama", seed, "candidate", None) for seed in (3000, 3001)]
    assert studio.get(f"/studio/voices/candidates/{ids[0]}/audio").status_code == 200
    folder = _store(settings).folder
    assert {stat.S_IMODE(f.stat().st_mode) for f in folder.iterdir()} == {0o600}
    assert stat.S_IMODE(folder.stat().st_mode) == 0o700
    assert _keep(studio, ids[0]).json()["made"] == "drama"       # and it reads at once


@pytest.mark.parametrize("language, code, ids", [("english", "en", ["q0001", "q0002", "q0003"]),
                                                 ("chinese", "zh", ["zh-q0001", "zh-q0002", "zh-q0003"])])
def test_qwen_makes_described_voices_that_drama_reads_again(studio, settings, language, code, ids, caplog):
    caplog.set_level("DEBUG")
    done = _wait_job(studio, _make(studio, "qwen", 3, language, descriptions=[f"  {CALM} ", BRIGHT])["id"])
    assert done["status"] == "done" and done["phases"]["voices"] == {"done": 3, "total": 3}
    assert [(d["model"], d["seed"], d["instruct"], d["language"]) for d in FakeEngine.design_calls] == [
        ("qwen3-voicedesign", 1, CALM, language), ("qwen3-voicedesign", 2, BRIGHT, language),
        ("qwen3-voicedesign", 3, CALM, language)]                # three voices in all, the descriptions in turn
    folder = _store(settings).folder
    assert [(d["model"], d["ref_audio"], d["ref_text"]) for d in FakeEngine.clone_calls] == [
        ("drama3-bf16", folder / f"{cid}-src.wav", vm.passage(language)) for cid in ids]
    assert _whisper(studio).languages == [code] * 6
    takes = [_candidate(studio, cid) for cid in ids]
    assert [(t["description"], t["status"], t["method"]) for t in takes] == [
        (CALM, "candidate", "qwen"), (BRIGHT, "candidate", "qwen"), (CALM, "candidate", "qwen")]
    assert _store(settings).records[ids[0]]["sample_rate"] == 44100
    logged = lectern_logs(caplog)
    assert ids[0] in logged and "calm" not in logged.lower() and "circuits" not in logged and "山谷" not in logged
    assert CALM not in json.dumps(done)                          # nor in what every page is sent


def test_a_take_that_fails_its_checks_says_why(studio, settings):
    _whisper(studio).wrong = [WRONG, None]
    _wait_job(studio, _make(studio, "drama", 2)["id"])
    assert _takes(studio) == {"d3000": "rejected", "d3001": "candidate"}
    assert _candidate(studio, "d3000")["reason"] == _store(settings).records["d3000"]["reason"] == "said a word wrong"
    _whisper(studio).wrong = [None, WRONG, WRONG, WRONG]         # Drama 3 can't read it again in that voice
    assert _wait_job(studio, _make(studio, "qwen", 1, descriptions=[CALM])["id"])["status"] == "done"
    failed = _candidate(studio, "q0001")
    assert (failed["status"], failed["reason"]) == ("revoice_failed", "said a word wrong")


def test_it_says_which_voice_it_is_making(studio, gate):
    gate.free = 2
    job = _make(studio, "drama", 12)
    _until(lambda: len(gate.started) == 3)
    now = studio.get("/studio/status").json()["job"]
    assert (now["id"], now["kind"], now["current"]) == (job["id"], "voices", "Voice 3 of 12")
    assert (now["phase"], now["phases"]) == ("voices", {"voices": {"done": 2, "total": 12}})
    studio.post(f"/studio/jobs/{job['id']}/cancel")


# ---- what is refused ------------------------------------------------------------------------------

@pytest.mark.parametrize("body, code", [
    ({"count": 0}, None), ({"count": 13}, None), ({"language": "klingon"}, None), ({"method": "magic"}, None),
    ({"extra": 1}, None),
    ({"method": "drama", "descriptions": [CALM]}, "description_not_used"),
    ({"method": "qwen"}, "description_missing"),
    ({"method": "qwen", "descriptions": []}, None), ({"method": "qwen", "descriptions": ["  "]}, None),
    ({"method": "qwen", "descriptions": ["x" * 501]}, None),
    ({"method": "qwen", "count": 12, "descriptions": [CALM] * 7}, None),
    ({"method": "qwen", "count": 1, "descriptions": [CALM, BRIGHT]}, "too_few_voices"),
])
def test_what_cant_be_made_is_refused(studio, body, code):
    r = studio.post("/studio/voices/make", json={"language": "english", "method": "drama", "count": 1, **body})
    assert _error(r) == (400, code)
    assert studio.get("/studio/jobs").json()["jobs"] == []


def test_only_this_mac_makes_voices(studio):
    r = studio.post("/studio/voices/make", json={"language": "english", "method": "drama", "count": 1},
                    headers=remote_headers())
    assert _error(r) == (403, "local_only")
    assert studio.get("/studio/jobs").json()["jobs"] == []


@pytest.mark.parametrize("gone, refused", [("qwen3-voicedesign", ["qwen"]), ("drama3-bf16", ["drama", "qwen"])])
def test_a_missing_model_is_reported_not_fetched(settings, tmp_path, gone, refused):
    import shutil

    shutil.rmtree(settings.models[gone].path)
    with _service(settings, tmp_path) as c:
        for method, extra in (("drama", {}), ("qwen", {"descriptions": [CALM]})):
            r = _ask(c, method, **extra)
            assert (_error(r) == (409, "model_missing")) if method in refused else (r.status_code == 200), method
        assert _all(c)["can_design"] == {m: m not in refused for m in ("drama", "qwen")}


@pytest.mark.parametrize("method, extra", [("drama", {}), ("qwen", {"descriptions": [CALM]})])
def test_without_whisper_nothing_is_made(studio, settings, method, extra):
    """Every new voice is checked by it: without it the first one would be made, and then the job would fail."""
    _whisper(studio).here = False
    r = _ask(studio, method, **extra)
    assert _error(r) == (409, "model_missing") and "Whisper" in r.json()["error"]["message"]
    assert studio.get("/studio/jobs").json()["jobs"] == [] and FakeEngine.design_calls == []
    assert not _store(settings).file.exists()                    # no numbers were given out either
    _whisper(studio).here = True                                 # downloaded: no restart
    assert _ask(studio, method, **extra).status_code == 200


def test_a_model_downloaded_later_is_found_without_a_restart(settings, tmp_path):
    import shutil

    model, aside = settings.models["qwen3-voicedesign"].path, tmp_path / "aside"
    shutil.move(model, aside)
    with _service(settings, tmp_path) as c:
        assert _all(c)["can_design"] == {"drama": True, "qwen": False}
        shutil.move(aside, model)
        assert _all(c)["can_design"] == {"drama": True, "qwen": True}
        assert _wait_job(c, _make(c, "qwen", 1, descriptions=[CALM])["id"])["status"] == "done"


def test_a_candidates_file_that_cant_be_read_is_never_written_over(studio, settings):
    store = _store(settings)
    store.ensure()
    store.file.write_text("{ half")
    assert _error(_ask(studio)) == (409, "candidates_unreadable")
    assert store.file.read_text() == "{ half"


# ---- which seeds ------------------------------------------------------------------------------------

def test_seeds_nobody_has_used_in_that_language(studio, settings, gate):
    from dataclasses import replace

    _record(settings, "d3000", "d3002", "q0001", "zh-d3001", status="discarded")
    narrator = settings.voices["drama3-narrator"]                # a voice whose take was cleared away
    settings.voices = {**settings.voices, "drama3-d3003": replace(narrator, id="drama3-d3003")}
    first = _make(studio, "drama", 2)
    second = _make(studio, "drama", 2)                           # the first one's aren't made yet
    third = _make(studio, "drama", 2, "chinese")
    described = _make(studio, "qwen", 1, descriptions=[CALM])
    gate.open.set()
    assert all(_wait_job(studio, j["id"])["status"] == "done" for j in (first, second, third, described))
    english = [d["seed"] for d in FakeEngine.design_calls if d["language"] == "english" and d["instruct"] is None]
    assert english == [3001, 3004, 3005, 3006]
    assert [d["seed"] for d in FakeEngine.design_calls if d["language"] == "chinese"] == [3000, 3002]
    assert _takes(studio)["q0002"] == "candidate"


def test_jobs_asked_for_at_once_never_share_a_seed(studio, gate):
    with ThreadPoolExecutor(4) as pool:
        jobs = list(pool.map(lambda _: _make(studio, "drama", 3), range(4)))
    takes = [t["id"] for j in jobs for t in studio.app.state.studio.manager.job(j["id"]).payload["takes"]]
    assert len(set(takes)) == 12


def test_what_a_cancelled_job_never_made_is_free_again(studio, gate):
    first, second = _make(studio, "drama", 3), _make(studio, "drama", 3)
    studio.post(f"/studio/jobs/{second['id']}/cancel")
    gate.open.set()
    _wait_job(studio, first["id"])
    assert _wait_job(studio, _make(studio, "drama", 1)["id"])["status"] == "done"
    assert set(_takes(studio)) == {"d3000", "d3001", "d3002", "d3003"}


# ---- beside `lectern voices design` ---------------------------------------------------------------------

@pytest.fixture
def pitched(monkeypatch):
    """Qwen's voice is as low or high as its description (110 or 230 Hz), and Drama 3 reads it again at that pitch."""
    design, clone, plain = FakeEngine.design, FakeEngine.clone, FakeEngine.synthesize
    pitch = threading.local()

    def synthesize(self, text, voice):
        audio = plain(self, text, voice)
        hz = getattr(pitch, "hz", None)
        t = np.arange(len(audio)) / self.sample_rate
        return audio if voice is not None or hz is None else (0.3 * np.sin(2 * np.pi * hz * t)).astype(np.float32)

    def at(hz, real, self, *args, **kw):
        pitch.hz = hz
        try:
            return real(self, *args, **kw)
        finally:
            pitch.hz = None
    monkeypatch.setattr(FakeEngine, "synthesize", synthesize)
    monkeypatch.setattr(FakeEngine, "design", lambda self, text, seed, instruct=None, *a, **kw: at(
        {CALM: 110, BRIGHT: 230}[instruct], design, self, text, seed, instruct, *a, **kw))
    monkeypatch.setattr(FakeEngine, "clone", lambda self, text, ref_audio, *a, **kw: at(
        voicelab.median_f0(*vm.decode_wav(ref_audio.read_bytes())), clone, self, text, ref_audio, *a, **kw))


def _command(c, settings, *options, transcribe=None) -> int:
    """`lectern voices design`, with this service."""
    class Service:
        def post_wav(self, path, body):
            r = c.post(path, json=body)
            if r.status_code != 200:
                raise vm.ServiceError(r.status_code, r.text)
            return r.content

        def get_json(self, path):
            return c.get(path).json()
    parser = argparse.ArgumentParser()
    voices_cli.add_parsers(parser.add_subparsers(dest="voices_cmd", required=True))
    return voices_cli.run(parser.parse_args(["design", *options]), settings=settings, service=Service(),
                          transcribe=transcribe or Whisper().transcribe)


def _heard(c) -> dict[str, tuple]:
    """Each candidate's description, and the pitch of the recording it plays."""
    def hz(cid):
        r = c.get(f"/studio/voices/candidates/{cid}/audio")
        return round(voicelab.median_f0(*vm.decode_wav(r.content)), -1)
    return {t["id"]: (t["description"], hz(t["id"])) for t in _all(c)["candidates"]}


@pytest.mark.parametrize("options", [(), ("--no-revoice",)])
def test_a_voice_asked_for_while_the_command_makes_one(studio, settings, pitched, options):
    """The command has Qwen's take, and is checking it, when the app is asked for a voice: both voices are made."""
    asked = []

    def transcribe(audio, sr, *, language):
        if not asked:
            asked.append(_make(studio, "qwen", 1, descriptions=[BRIGHT]))
            assert _wait_job(studio, asked[0]["id"])["status"] == "done"
        return ENGLISH
    assert _command(studio, settings, "--method", "qwen", "--describe", CALM, *options, transcribe=transcribe) == 0
    assert _heard(studio) == {"q0001": (CALM, 110), "q0002": (BRIGHT, 230)}


def test_the_command_leaves_a_paused_jobs_voices_to_it(studio, settings, pitched, gate):
    """Pausing the job is what the command asks for when it refuses."""
    job = _make(studio, "qwen", 2, descriptions=[BRIGHT])
    _until(lambda: gate.started)
    studio.post(f"/studio/jobs/{job['id']}/pause")
    gate.open.set()
    assert _wait_job(studio, job["id"])["status"] == "paused" and _takes(studio) == {}
    assert _command(studio, settings, "--method", "qwen", "--describe", CALM) == 0
    assert _heard(studio) == {"q0003": (CALM, 110)}
    studio.post(f"/studio/jobs/{job['id']}/resume")
    assert _until(lambda: _job(studio, job)["status"] == "done")
    assert _heard(studio) == {"q0001": (BRIGHT, 230), "q0002": (BRIGHT, 230), "q0003": (CALM, 110)}


# ---- stopping and going on ------------------------------------------------------------------------------

def test_openreader_stops_a_take_which_is_made_again(studio, settings, gate):
    job = _make(studio, "drama", 1)
    _until(lambda: gate.started)
    with ThreadPoolExecutor(1) as pool:
        reading = pool.submit(studio.post, "/v1/audio/speech", json={"voice": "drama3-narrator", "input": "Read this now.",
                                                                     "response_format": "wav"})
        try:
            assert reading.result(10).status_code == 200         # answered while the take was being made
        finally:
            if not reading.done():
                gate.open.set()
    _until(lambda: len(gate.started) == 2)
    assert _takes(studio) == {} and not _store(settings).wav("d3000").exists()
    gate.open.set()
    assert _wait_job(studio, job["id"])["status"] == "done"
    assert _takes(studio) == {"d3000": "candidate"} and gate.started == [("drama3-bf16", 3000)] * 2


def test_cancel_keeps_the_finished_voices(studio, settings, gate):
    gate.free = 1
    job = _make(studio, "drama", 3)
    _until(lambda: len(gate.started) == 2)
    studio.post(f"/studio/jobs/{job['id']}/cancel")
    assert _wait_job(studio, job["id"])["status"] == "cancelled"     # at once: the one under way isn't read to its end
    assert _takes(studio) == {"d3000": "candidate"} and gate.started == [("drama3-bf16", 3000), ("drama3-bf16", 3001)]
    assert studio.get("/studio/voices/candidates/d3000/audio").status_code == 200


def test_a_pause_doesnt_wait_for_all_of_a_described_voice(studio, gate):
    """Qwen's take and Drama 3's are two long pieces of work: a pause comes between them. Half a voice is never offered,
    and Resume makes it from the start."""
    job = _make(studio, "qwen", 2, descriptions=[CALM])
    _until(lambda: gate.started)
    studio.post(f"/studio/jobs/{job['id']}/pause")
    gate.open.set()
    paused = _wait_job(studio, job["id"])
    assert (paused["status"], paused["pause_reason"]) == ("paused", "user")
    assert gate.started == [("qwen3-voicedesign", 1)] and _takes(studio) == {}
    studio.post(f"/studio/jobs/{job['id']}/resume")
    assert _until(lambda: _job(studio, job)["status"] == "done")
    assert gate.started == [("qwen3-voicedesign", 1), ("qwen3-voicedesign", 1), ("drama3-bf16", 100),
                            ("qwen3-voicedesign", 2), ("drama3-bf16", 200)]
    assert _takes(studio) == {"q0001": "candidate", "q0002": "candidate"}


def test_cancel_works_while_the_job_waits_for_openreader(studio, gate):
    """Between Qwen's take and Drama 3's somebody starts reading: the next piece waits for a quiet minute, Cancel doesn't."""
    runtime = studio.app.state.runtime
    job = _make(studio, "qwen", 1, descriptions=[CALM])
    _until(lambda: gate.started)
    runtime.batch_holdoff_s = 3600
    runtime.last_interactive = time.monotonic()
    gate.open.set()
    _until(lambda: runtime.status()["batch_depth"])
    studio.post(f"/studio/jobs/{job['id']}/cancel")
    try:
        assert _wait_job(studio, job["id"], timeout=5)["status"] == "cancelled"
        assert _takes(studio) == {} and gate.started == [("qwen3-voicedesign", 1)]
    finally:
        runtime.batch_holdoff_s = 0


def test_a_restart_goes_on_where_it_stopped(settings, tmp_path, gate):
    """The service stops while the third of three is made. The second was recorded, but not yet in the job: a kill can
    fall between the two."""
    gate.free = 2
    with _service(settings, tmp_path) as c:
        job = _make(c, "drama", 3)
        _until(lambda: len(gate.started) == 3)
        c.app.state.studio.manager._stop.set()                   # what stopping the service does, without its 10 s of
        c.app.state.runtime._preempt.set()                       # patience: the take under way is dropped
    state = tmp_path / "studio/jobs" / job["id"] / "state.json"
    left = json.loads(state.read_text())
    assert left["status"] == "queued" and left["done"] == ["voice:d3000", "voice:d3001"]
    state.write_text(json.dumps({**left, "status": "running", "done": ["voice:d3000"]}))
    assert set(_store(settings).records) == {"d3000", "d3001"}
    gate.started.clear()
    gate.open.set()
    with _service(settings, tmp_path) as c:
        done = _wait_job(c, job["id"])                           # by itself
        assert (done["status"], done["phases"]["voices"]) == ("done", {"done": 3, "total": 3})
        assert gate.started == [("drama3-bf16", 3002)]
        assert set(_takes(c)) == {"d3000", "d3001", "d3002"}


def test_a_failed_job_goes_on_when_resumed(studio, settings, monkeypatch):
    real, broken = FakeEngine.design, [True]

    def design(self, text, seed, *a, **kw):
        if seed == 3001 and broken:
            raise OSError("No space left on device")
        return real(self, text, seed, *a, **kw)
    monkeypatch.setattr(FakeEngine, "design", design)
    job = _make(studio, "drama", 3)
    assert _wait_job(studio, job["id"])["status"] == "failed" and set(_takes(studio)) == {"d3000"}
    later = _make(studio, "drama", 1)                            # doesn't take what Resume will make
    assert _wait_job(studio, later["id"])["status"] == "done" and set(_takes(studio)) == {"d3000", "d3003"}
    broken.clear()
    studio.post(f"/studio/jobs/{job['id']}/resume")
    assert _until(lambda: _job(studio, job)["status"] == "done")
    assert set(_takes(studio)) == {"d3000", "d3001", "d3002", "d3003"}


# ---- the time it takes ---------------------------------------------------------------------------------

@pytest.fixture
def ten_seconds_each(monkeypatch):
    """Every voice takes ten seconds by the job's clock."""
    from itertools import count

    from lectern.studio import voice_job

    ticks = count(0, 10)
    monkeypatch.setattr(voice_job, "_clock", lambda: next(ticks))


def test_the_time_left_comes_from_this_jobs_voices(studio, gate, ten_seconds_each):
    job = _make(studio, "drama", 3)
    _until(lambda: gate.started)
    assert _job(studio, job)["eta_s"] is None                    # nothing to go by yet
    gate.open.set()
    assert _wait_job(studio, job["id"])["eta_s"] == 0
    times = studio.app.state.studio.manager.job(job["id"]).stats["voice_s"]
    assert times == pytest.approx([10, 10, 10], abs=1)


def test_the_time_left_while_the_rest_is_made(studio, gate, ten_seconds_each):
    gate.free = 2
    job = _make(studio, "drama", 5)
    _until(lambda: len(gate.started) == 3)
    now = _job(studio, job)
    assert (now["eta_s"], now["current"]) == (pytest.approx(30, abs=2), "Voice 3 of 5") and now["eta_at"] is not None
    studio.post(f"/studio/jobs/{job['id']}/cancel")


def test_renders_start_after_the_voices_that_go_first(studio, tmp_path, gate, ten_seconds_each):
    book = _import(studio, tmp_path)
    studio.post("/studio/queue/hold")
    studio.post(f"/studio/books/{book['id']}/renders", json={"settings": {"expressiveness": 0}})

    def starts_in() -> float:
        return studio.get("/studio/queue").json()["jobs"][0]["est_start_at"] - time.time()
    assert starts_in() == pytest.approx(0, abs=2)
    gate.free = 2
    running = _make(studio, "drama", 5)
    _until(lambda: len(gate.started) == 3)
    assert starts_in() == pytest.approx(30, abs=3)               # three left, ten seconds each
    waiting = _make(studio, "drama", 2)
    assert starts_in() == pytest.approx(30 + 20, abs=3)          # as the others took
    described = _make(studio, "qwen", 1, descriptions=[CALM])
    assert starts_in() == pytest.approx(30 + 20 + 24, abs=3)     # none of these was made yet: the usual time
    studio.post(f"/studio/jobs/{described['id']}/pause")         # doesn't go first any more
    assert starts_in() == pytest.approx(30 + 20, abs=3)
    for job in (waiting, described, running):
        studio.post(f"/studio/jobs/{job['id']}/cancel")
    _wait_job(studio, running["id"])
    assert starts_in() == pytest.approx(0, abs=2)


# ---- the memory ----------------------------------------------------------------------------------------

@pytest.mark.parametrize("ask, status", [("pause", "paused"), ("cancel", "cancelled")])
def test_whisper_goes_when_the_job_is_paused_or_cancelled(studio, gate, ask, status):
    gate.free = 1
    job = _make(studio, "drama", 3)
    _until(lambda: len(gate.started) == 2)
    assert _whisper(studio).unloads == 0                         # it has checked one voice, and will be needed again
    studio.post(f"/studio/jobs/{job['id']}/{ask}")
    assert _wait_job(studio, job["id"])["status"] == status
    _until(lambda: _whisper(studio).unloads)


def test_whisper_goes_when_the_job_fails(studio, monkeypatch):
    def broken(self, *a, **kw):
        raise OSError("No space left on device")
    monkeypatch.setattr(FakeEngine, "design", broken)
    assert _wait_job(studio, _make(studio, "drama", 1)["id"])["status"] == "failed"
    _until(lambda: _whisper(studio).unloads)


def test_cancel_doesnt_wait_for_a_check(studio, monkeypatch):
    """Whisper loads and listens for some seconds and can't be stopped; nobody needs its answer any more."""
    whisper, hearing, go_on = _whisper(studio), threading.Event(), threading.Event()
    monkeypatch.setattr(whisper, "transcribe", lambda *a, **kw: (hearing.set(), go_on.wait(20), ENGLISH)[-1])
    job = _make(studio, "drama", 1)
    assert hearing.wait(10)
    studio.post(f"/studio/jobs/{job['id']}/cancel")
    try:
        assert _wait_job(studio, job["id"], timeout=5)["status"] == "cancelled" and _takes(studio) == {}
    finally:
        go_on.set()
    _until(lambda: whisper.unloads)


# ---- beside the other work ---------------------------------------------------------------------------------

def test_the_llm_is_gone_before_a_voice_is_made(settings, tmp_path, monkeypatch):
    """Invariant 2: LM Studio's 30 GB and Drama 3's 77 GB are never loaded together."""
    llm, real, seen = FakeLLM(), FakeEngine.load, []
    monkeypatch.setattr(FakeEngine, "load", lambda self: seen.append(llm.loaded) or real(self))
    with _service(settings, tmp_path, llm=llm) as c:
        llm.loaded = True
        assert _wait_job(c, _make(c, "drama", 1)["id"])["status"] == "done"
    assert seen == [False] and llm.loaded is False


def test_a_render_waits_for_the_voices_and_says_so(studio, tmp_path, gate, monkeypatch):
    reading, go_on, unit = threading.Event(), threading.Event(), FakeEngine.synthesize_unit

    def paragraph(self, *a, **kw):
        reading.set()
        go_on.wait(20)
        return unit(self, *a, **kw)
    monkeypatch.setattr(FakeEngine, "synthesize_unit", paragraph)
    book = _import(studio, tmp_path)
    render = studio.post(f"/studio/books/{book['id']}/renders", json={"settings": {"expressiveness": 0}}).json()
    assert reading.wait(20)
    voices = _make(studio, "drama", 1)
    go_on.set()                                                  # its paragraph is finished first
    _until(lambda: gate.started)
    waiting = _job(studio, render)
    assert (waiting["status"], waiting["pause_reason"]) == ("paused", "take")
    assert waiting["message"] == "Paused while new voices are made; goes on by itself"   # the app would call it a sample take
    assert waiting["events"][-1]["text"] == "Paused while new voices are made; goes on by itself"
    assert studio.get("/studio/status").json()["job"]["id"] == voices["id"]
    states = [s["render_state"] for s in studio.get(f"/studio/books/{book['id']}").json()["sections"]]
    assert "Paused while new voices are made; goes on by itself" in {s["message"] for s in states if s}
    gate.open.set()
    assert _wait_job(studio, voices["id"])["status"] == "done"
    assert _until(lambda: _job(studio, render)["status"] == "done", timeout=30)
    assert _job(studio, render)["message"] is None
