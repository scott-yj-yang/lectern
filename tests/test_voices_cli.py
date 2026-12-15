"""`lectern voices`: making, checking, keeping and listing candidate reference voices (lectern.voices_cli), with a
fake service and a fake Whisper (spec 2026-12-15-voice-design-design.md)."""

from __future__ import annotations

import argparse
import io
import json
import stat

import numpy as np
import pytest
from scipy.io import wavfile

from lectern import voices_cli as vc

PASSAGE = ("In this chapter, we examine how neural circuits transform sensory signals into coordinated movement. "
           "We begin with a simple question: what information does the brain need in order to act?")
WORDS = len(PASSAGE.split())


def wav(f0: float, sr: int, wpm: float = 150) -> bytes:
    t = np.arange(int(sr * WORDS / wpm * 60)) / sr
    audio = (0.3 * np.sin(2 * np.pi * f0 * t) * 32767).astype(np.int16)
    buf = io.BytesIO()
    wavfile.write(buf, sr, audio)
    return buf.getvalue()


class FakeService:
    """Answers design takes as tones (Drama 3: 44.1 kHz, Qwen: 24 kHz) and the Studio's jobs."""

    def __init__(self, jobs=(), fail_on_seed=None, f0=200.0):
        self.calls: list = []
        self.jobs, self.fail_on_seed, self.f0 = list(jobs), fail_on_seed, f0

    def get_json(self, path):
        self.calls.append(("GET", path))
        return {"jobs": self.jobs}

    def post_wav(self, path, body):
        self.calls.append(("POST", path, body))
        if body.get("seed") == self.fail_on_seed:
            raise vc.ServiceError(500, "boom")
        sr = 24000 if body.get("model") == vc.QWEN else 44100
        return wav(self.f0, sr)


class Transcripts:
    """Whisper stand-in: the passage, except the answers queued in `wrong` (consumed in order, None = right)."""

    def __init__(self, *answers):
        self.answers, self.calls = list(answers), 0

    def __call__(self, audio, sr):
        self.calls += 1
        answer = self.answers.pop(0) if self.answers else None
        return PASSAGE if answer is None else answer


WRONG = PASSAGE.replace("brain", "train")


@pytest.fixture
def store(tmp_path):
    return vc.CandidateStore(tmp_path / "candidates")


def test_design_drama_records_measured_candidates(store):
    made = vc.design_drama(FakeService(), store, Transcripts(), PASSAGE, range(3000, 3003))
    assert made == ["d3000", "d3001", "d3002"]
    rec = store.records["d3001"]
    assert (rec["method"], rec["seed"], rec["sample_rate"], rec["status"]) == ("drama", 3001, 44100, "candidate")
    assert rec["usable"] and rec["band"] == "higher" and rec["f0_hz"] == pytest.approx(200, rel=0.02)
    assert stat.S_IMODE(store.folder.stat().st_mode) == 0o700
    for f in (store.wav("d3001"), store.file):
        assert stat.S_IMODE(f.stat().st_mode) == 0o600


def test_unusable_takes_are_kept_as_rejected(store):
    vc.design_drama(FakeService(), store, Transcripts(WRONG), PASSAGE, [3000])
    assert store.records["d3000"]["status"] == "rejected" and not store.records["d3000"]["usable"]


def test_a_second_run_skips_seeds_it_already_has(store):
    vc.design_drama(FakeService(), store, Transcripts(), PASSAGE, range(3000, 3003))
    again = FakeService()
    assert vc.design_drama(again, store, Transcripts(), PASSAGE, range(3000, 3005)) == ["d3003", "d3004"]
    assert len(again.calls) == 2 and len(store.records) == 5


def test_the_candidates_file_is_saved_after_each_take(store):
    with pytest.raises(vc.ServiceError):
        vc.design_drama(FakeService(fail_on_seed=3001), store, Transcripts(), PASSAGE, range(3000, 3003))
    on_disk = vc.CandidateStore(store.folder).records
    assert list(on_disk) == ["d3000"]


def test_design_qwen_revoices_and_retries(store):
    service = FakeService()
    # the Qwen take is right, the first re-voice is wrong, the second is right
    made = vc.design_qwen(service, store, Transcripts(None, WRONG), PASSAGE, ["A warm, low voice"], seeds_per=1)
    assert made == ["q0001"]
    rec = store.records["q0001"]
    assert (rec["method"], rec["description"], rec["status"]) == ("qwen", "A warm, low voice", "candidate")
    assert (rec["source"], rec["source_sample_rate"], rec["sample_rate"]) == ("q0001-src.wav", 24000, 44100)
    revoices = [c[2] for c in service.calls if c[1] == "/admin/revoice"]
    assert [r["candidate"] for r in revoices] == ["q0001-src.wav"] * 2 and rec["revoice_seed"] == revoices[1]["seed"]
    assert revoices[0]["ref_text"] == PASSAGE and revoices[0]["model"] == vc.DRAMA
    # three failed re-voices drop the candidate
    vc.design_qwen(FakeService(), store, Transcripts(None, WRONG, WRONG, WRONG), PASSAGE, ["A bright voice"], seeds_per=1)
    assert store.records["q0002"]["status"] == "revoice_failed" and not store.records["q0002"]["usable"]


def test_a_qwen_take_that_fails_is_not_revoiced(store):
    service = FakeService()
    vc.design_qwen(service, store, Transcripts(WRONG), PASSAGE, ["A husky voice"], seeds_per=1)
    assert store.records["q0001"]["status"] == "rejected"
    assert not [c for c in service.calls if c[1] == "/admin/revoice"]


def test_no_revoice_keeps_the_qwen_take(store):
    service = FakeService()
    vc.design_qwen(service, store, Transcripts(), PASSAGE, ["A calm voice"], seeds_per=2, revoice=False)
    assert [store.records[i]["file"] for i in ("q0001", "q0002")] == ["q0001-src.wav", "q0002-src.wav"]
    assert store.records["q0001"]["sample_rate"] == 24000
    assert not [c for c in service.calls if c[1] == "/admin/revoice"]


def _args(**kw):
    base = {"voices_cmd": "design", "method": "drama", "count": 2, "first_seed": 3000, "describe": None,
            "descriptions": None, "seeds": 1, "no_revoice": False, "json": False}
    return argparse.Namespace(**{**base, **kw})


def test_design_refuses_while_the_studio_works(settings, tmp_path, capsys):
    settings.studio["voice_candidates_dir"] = str(tmp_path / "candidates")
    for job in ({"status": "running"}, {"status": "queued"}, {"status": "waiting"}):
        service = FakeService(jobs=[job])
        assert vc.run(_args(), settings=settings, service=service, transcribe=Transcripts()) == 1
        assert not [c for c in service.calls if c[0] == "POST"]
    assert "pause or wait" in capsys.readouterr().err
    held = FakeService(jobs=[{"status": "queued", "pause_reason": "held"}, {"status": "done"}])
    assert vc.run(_args(), settings=settings, service=held, transcribe=Transcripts()) == 0


def test_an_unreachable_service_says_so(settings, tmp_path, capsys):
    settings.studio["voice_candidates_dir"] = str(tmp_path / "candidates")

    class Down(FakeService):
        def get_json(self, path):
            raise vc.ServiceError(0, "connection refused")
    assert vc.run(_args(), settings=settings, service=Down(), transcribe=Transcripts()) == 1
    assert "service" in capsys.readouterr().err.lower()


def test_import_old_measures_the_first_rounds_takes(store, tmp_path):
    old = tmp_path / "drama3-candidates"
    old.mkdir()
    (old / "seed2000.wav").write_bytes(wav(130, 44100))
    (old / "rejected-seed2006.wav").write_bytes(wav(130, 44100))
    assert vc.import_old(store, Transcripts(), old, PASSAGE) == ["d2000"]
    assert store.records["d2000"]["band"] == "lower" and store.wav("d2000").exists()
    assert vc.import_old(store, Transcripts(), old, PASSAGE) == []          # once only


def test_list_json(settings, tmp_path, capsys):
    settings.studio["voice_candidates_dir"] = str(tmp_path / "candidates")
    vc.design_drama(FakeService(), vc.CandidateStore(tmp_path / "candidates"), Transcripts(), PASSAGE, [3000])
    assert vc.run(_args(voices_cmd="list", json=True), settings=settings, service=FakeService()) == 0
    listed = json.loads(capsys.readouterr().out)
    assert [c["id"] for c in listed["candidates"]] == ["d3000"]
