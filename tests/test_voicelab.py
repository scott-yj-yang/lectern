"""Measures of a candidate voice take: pitch, high-band energy, pace and the usable rule (lectern.voicelab)."""

from __future__ import annotations

from pathlib import Path

import numpy as np
import pytest
from scipy.io import wavfile

from lectern.voicelab import band_energy_db, exact_wer, measure, median_f0, pitch_band

ROOT = Path(__file__).resolve().parents[1]
PASSAGE = ("In this chapter, we examine how neural circuits transform sensory signals into coordinated movement. "
           "We begin with a simple question: what information does the brain need in order to act?")


def tone(f0: float, sr: int, seconds: float = 1.0, harmonics: int = 1) -> np.ndarray:
    t = np.arange(int(sr * seconds)) / sr
    return sum(0.3 / k * np.sin(2 * np.pi * f0 * k * t) for k in range(1, harmonics + 1)).astype(np.float32)


def read(path: Path) -> tuple[np.ndarray, int]:
    sr, a = wavfile.read(path)
    a = a.astype(np.float32) / (32768.0 if a.dtype == np.int16 else 1.0)
    return (a if a.ndim == 1 else a.mean(1)), sr


@pytest.mark.parametrize("sr", [44100, 24000])
def test_f0_of_pure_and_harmonic_tones(sr):
    assert median_f0(tone(120, sr), sr) == pytest.approx(120, rel=0.02)
    assert median_f0(tone(220, sr), sr) == pytest.approx(220, rel=0.02)
    assert median_f0(tone(140, sr, harmonics=6), sr) == pytest.approx(140, rel=0.02)
    assert median_f0(np.zeros(sr, dtype=np.float32), sr) is None


@pytest.mark.parametrize("name, hz", [("drama3-2008.wav", 215), ("drama3-2009.wav", 127)])
def test_f0_of_the_tracked_voices(name, hz):
    audio, sr = read(ROOT / "voices" / name)
    assert median_f0(audio, sr) == pytest.approx(hz, rel=0.05)


def test_band_energy():
    assert band_energy_db(tone(13000, 44100), 44100, 12000, 16000) > -1
    assert band_energy_db(tone(5000, 24000), 24000, 12000, 16000) == -200
    assert band_energy_db(np.zeros(100, dtype=np.float32), 44100, 12000, 16000) == -200


def test_pitch_bands():
    assert [pitch_band(f) for f in (149, 150, 185, 186, None)] == ["lower", "middle", "middle", "higher", "unknown"]
    assert pitch_band(140, low=130, high=160) == "middle"


def test_measure_usable_rule():
    sr, words = 44100, len(PASSAGE.split())
    seconds = words / 150 * 60                       # 150 words a minute
    audio = tone(180, sr, seconds)
    m = measure(audio, sr, PASSAGE, PASSAGE)
    assert m["usable"] and m["wer"] == 0 and m["wpm"] == pytest.approx(150, abs=1)
    assert set(m) >= {"seconds", "wpm", "rms_dbfs", "peak", "silence_pct", "wer", "f0_hz", "hf_12_16_db", "usable"}
    assert not measure(audio, sr, PASSAGE, PASSAGE.replace("brain", "train"))["usable"]
    assert not measure(tone(180, sr, words / 100 * 60), sr, PASSAGE, PASSAGE)["usable"]   # 100 wpm: too slow
    clipped = audio.copy(); clipped[100] = 1.0
    assert not measure(clipped, sr, PASSAGE, PASSAGE)["usable"]


def test_exact_wer_forgives_case_and_punctuation_only():
    assert exact_wer("We begin with a simple question: what?", "we begin with a simple question. What") == 0
    assert exact_wer("the brain", "the train") == 0.5
    assert exact_wer("a b c d", "a b c") == 0.25
