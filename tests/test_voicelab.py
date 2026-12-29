"""Measures of a candidate voice take: pitch, high-band energy, pace and the usable rule (lectern.voicelab)."""

from __future__ import annotations

from pathlib import Path

import numpy as np
import pytest
from scipy.io import wavfile

from lectern import voicelab
from lectern.studio import voices
from lectern.voicelab import band_energy_db, exact_wer, measure, median_f0, pitch_band

MANDARIN = ("清晨，山谷里起了薄雾。老人推开木门，看见远处湖面闪着微光。风从松林吹来，带着泥土和雨水清香。小船慢慢靠岸，"
            "有人轻声问道：“今天天气怎么样？”老人笑了笑，回答说：“雨停了，我们出发吧！”")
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


def test_the_pitch_the_voices_tests_share_is_the_real_one(pitch_once, monkeypatch):
    """`pitch_once` (conftest.py): each recording's own answer, at its own rate, worked out once."""
    low, high = tone(121.5, 44100), tone(223.5, 44100)
    asked = [(low, 44100), (high, 44100), (low, 24000)]
    real = [median_f0(audio, sr) for audio, sr in asked]             # imported above: always the real one
    assert len(set(real)) == 3 and [voicelab.median_f0(audio, sr) for audio, sr in asked] == real
    monkeypatch.setattr(voicelab, "_frame_f0", None)                 # from here on nothing can be worked out
    assert [voices.median_f0(audio.copy(), sr) for audio, sr in asked] == real
    with pytest.raises(TypeError):
        voices.median_f0(tone(150.5, 44100), 44100)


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


@pytest.mark.parametrize("cpm, usable", [(150, False), (200, True), (310, False)])
def test_a_mandarin_take_is_paced_in_characters(cpm, usable):
    sr = 44100
    m = measure(tone(180, sr, 75 / cpm * 60), sr, MANDARIN, MANDARIN, language="chinese")
    assert m["cpm"] == pytest.approx(cpm, abs=1) and "wpm" not in m
    assert m["wer"] == 0 and m["usable"] is usable


def test_a_mandarin_transcript_may_be_traditional_but_not_wrong():
    """Whisper may answer in traditional characters, with other punctuation or with spaces: the words are the same."""
    sr = 44100
    audio = tone(180, sr, 75 / 200 * 60)
    traditional = ("清晨,山谷裡起了薄霧。老人推開木門,看見遠處湖面閃著微光。風從松林吹來,帶著泥土和雨水清香。 小船慢慢靠岸,"
                   "有人輕聲問道:「今天天氣怎麼樣?」老人笑了笑,回答說:「雨停了,我們出發吧!」")
    hong_kong = traditional.replace("裡", "裏").replace("說", "説")
    for heard in (traditional, hong_kong):
        m = measure(audio, sr, MANDARIN, heard, language="chinese")
        assert m["wer"] == 0 and m["usable"], heard
    for right, wrong in (("霧", "物"), ("湖", "胡"), ("我們", "我")):
        m = measure(audio, sr, MANDARIN, traditional.replace(right, wrong), language="chinese")
        assert m["wer"] == pytest.approx(1 / 75, abs=0.001) and not m["usable"], wrong
