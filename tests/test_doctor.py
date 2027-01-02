"""`lectern doctor`, the part about model weights: what is missing, and whether that is a problem."""

from __future__ import annotations

import shutil

import pytest

from lectern import doctor
from lectern.cli import FAIL, OK, WARN


@pytest.fixture
def said(monkeypatch):
    lines = []
    monkeypatch.setattr(doctor, "report", lambda level, message: lines.append((level, message)))
    return lines


def _level(said, start) -> str:
    return next(level for level, message in said if message.startswith(start))


def test_everything_there(settings, said, monkeypatch, tmp_path):
    monkeypatch.setattr(doctor, "local_snapshot", lambda repo, revision: tmp_path)
    doctor.check_models(settings)
    assert {level for level, _ in said} == {OK}
    assert any("word timings" in message for _, message in said) and any("Whisper" in message for _, message in said)


@pytest.mark.parametrize("gone, level", [("drama3-bf16", FAIL), ("drama3-int8", WARN), ("qwen3-voicedesign", WARN)])
def test_only_a_model_that_reads_is_a_problem(settings, said, monkeypatch, tmp_path, gone, level):
    monkeypatch.setattr(doctor, "local_snapshot", lambda repo, revision: tmp_path)
    shutil.rmtree(settings.models[gone].path)
    doctor.check_models(settings)
    assert _level(said, f"{gone}: missing") == level
    assert [lv for lv, _ in said if lv == FAIL] == ([FAIL] if level == FAIL else [])


def test_the_default_voices_model_is_the_one_that_reads(settings, said, monkeypatch, tmp_path):
    monkeypatch.setattr(doctor, "local_snapshot", lambda repo, revision: tmp_path)
    settings.studio["default_voice_chinese"] = "drama3-narrator-int8"
    shutil.rmtree(settings.models["drama3-int8"].path)
    doctor.check_models(settings)
    assert _level(said, "drama3-int8: missing") == FAIL


@pytest.mark.parametrize("asr_check, level", [(True, FAIL), (False, WARN)])
def test_the_small_models_that_are_missing_are_said(settings, said, monkeypatch, asr_check, level):
    """While renders are checked they fail without Whisper; without the timing model only the highlight is missing."""
    monkeypatch.setattr(doctor, "local_snapshot", lambda repo, revision: None)
    settings.studio["asr_check"] = asr_check
    doctor.check_models(settings)
    timing = next(m for lv, m in said if lv == WARN and "word timings" in m)
    whisper = next(m for lv, m in said if lv == level and "Whisper" in m)
    assert settings.studio["aligner_repo"] in timing and "highlight" in timing
    assert settings.studio["asr_repo"] in whisper and "new voices" in whisper
    assert [lv for lv, _ in said].count(FAIL) == (level == FAIL)


def test_word_timing_that_is_off_needs_no_model(settings, said, monkeypatch):
    monkeypatch.setattr(doctor, "local_snapshot", lambda repo, revision: None)
    settings.studio["align_words"] = False
    doctor.check_models(settings)
    assert not any("word timings" in m for _, m in said)
