"""Audio assembly: lossless unit storage, loudness-normalized AAC chapters, and one
.m4b with chapter markers."""

from __future__ import annotations

import json
import math
import re
import subprocess

import numpy as np
import pytest
from scipy.signal import butter, sosfilt

from lectern.audio import ffmpeg_path
from lectern.studio.assemble import (AAC_BITRATE, Loudness, aac_encoder, audio_encoding, build_m4b, concat,
                                     encode_m4a, gain_for, integrated_loudness, read_flac, silence, write_flac)

SR = 44100


def tone(seconds: float, amp: float = 0.2) -> np.ndarray:
    t = np.arange(int(SR * seconds)) / SR
    return (amp * np.sin(2 * np.pi * 220 * t) * (0.6 + 0.4 * np.sin(2 * np.pi * 2 * t))).astype(np.float32)


def test_flac_roundtrip(tmp_path):
    audio = tone(1.5)
    write_flac(tmp_path / "u.flac", audio, SR)
    back, sr = read_flac(tmp_path / "u.flac")
    assert sr == SR and back.shape == audio.shape
    assert np.max(np.abs(back - audio)) < 1e-4


def test_silence_and_concat():
    out = concat([tone(1.0), silence(0.75, SR), tone(0.5)])
    assert out.dtype == np.float32 and out.size == int(SR * 1.0) + int(SR * 0.75) + int(SR * 0.5)


def _integrated_lufs(path) -> float:
    r = subprocess.run([ffmpeg_path(), "-hide_banner", "-nostats", "-i", str(path), "-af", "ebur128", "-f", "null", "-"],
                       capture_output=True, text=True)
    return float(re.findall(r"I:\s+(-?[\d.]+) LUFS", r.stderr)[-1])


def test_encode_m4a_loudness(tmp_path):
    out = tmp_path / "ch.m4a"
    duration = encode_m4a(concat([tone(6, 0.05), tone(6, 0.4)]), SR, out, title="Chapter 1", album="Book",
                          artist="Author", track=1)
    assert abs(duration - 12.0) < 0.1
    assert abs(_integrated_lufs(out) - (-18.0)) <= 1.0


def test_encode_m4a_is_aac_at_128k(tmp_path):
    """Chapters are AAC at 128 kb/s, with Apple's AudioToolbox encoder when this ffmpeg has it
    (results/AAC_QUALITY.md: 64 kb/s left coding noise 9 dB under the voice at 4-12 kHz; 128k, 22 dB)."""
    listed = subprocess.run([ffmpeg_path(), "-hide_banner", "-encoders"], capture_output=True, text=True).stdout
    assert aac_encoder() == ("aac_at" if re.search(r"^\s*\S+\s+aac_at\b", listed, re.M) else "aac")
    assert AAC_BITRATE == "128k" and audio_encoding() == f"{aac_encoder()}-128k"
    rng = np.random.default_rng(0)
    speechy = concat([tone(4, 0.2) + rng.normal(0, 0.05, int(SR * 4)).astype(np.float32)])
    out = tmp_path / "ch.m4a"
    encode_m4a(speechy, SR, out, title="Chapter 1", album="Book", artist="Author")
    probe = json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=codec_name,sample_rate,channels,bit_rate",
                                       "-of", "json", str(out)], capture_output=True, text=True).stdout)["streams"][0]
    assert probe["codec_name"] == "aac" and int(probe["sample_rate"]) == SR and probe["channels"] == 1
    assert 100_000 <= int(probe["bit_rate"]) <= 140_000


def test_build_m4b_chapters(tmp_path):
    a, b = tmp_path / "01.m4a", tmp_path / "02.m4a"
    d1 = encode_m4a(tone(3), SR, a, title="One", album="Book", artist="Me", track=1)
    encode_m4a(tone(2), SR, b, title="Two", album="Book", artist="Me", track=2)
    out = build_m4b([(a, "Chapter 1. One."), (b, "Chapter 2. Two.")], tmp_path / "book.m4b", title="Book",
                    author="Me", cover=None)
    probe = subprocess.run(["ffprobe", "-v", "error", "-show_chapters", "-show_format", "-of", "json", str(out)],
                           capture_output=True, text=True)
    info = json.loads(probe.stdout)
    titles = [c["tags"]["title"] for c in info["chapters"]]
    assert titles == ["Chapter 1. One.", "Chapter 2. Two."]
    assert abs(float(info["chapters"][1]["start_time"]) - d1) < 0.1
    assert info["format"]["tags"]["title"] == "Book"


def _loudnorm_i(audio, sr) -> float:
    """The measurement packaging used before 2026-12-09: ffmpeg loudnorm's input_i. loudnorm leaves the last
    seconds of its input out of input_i (on a 30 s bursty signal, 5 s of silence appended moves it 0.3 LU,
    to within 0.04 LU of BS.1770); silence is gated out of BS.1770, so pad it to compare like with like."""
    audio = np.concatenate([audio, np.zeros(sr * 5, np.float32)])
    raw = np.ascontiguousarray(audio, dtype="<f4").tobytes()
    r = subprocess.run([ffmpeg_path(), "-hide_banner", "-nostats", "-f", "f32le", "-ar", str(sr), "-ac", "1",
                        "-i", "pipe:0", "-af", "loudnorm=I=-18:TP=-1.5:LRA=11:print_format=json", "-f", "null", "-"],
                       input=raw, capture_output=True)
    return float(json.loads(re.findall(r"\{[^{}]*\"input_i\"[^{}]*\}", r.stderr.decode())[-1])["input_i"])

def _speechlike(sr, seed=0, seconds=30):
    """Voiced bursts of 1.5-3 s (harmonics of 120-220 Hz, 4 Hz envelope) between 0.3-1.2 s of silence."""
    rng, out, total = np.random.default_rng(seed), [], 0
    while total < seconds * sr:
        on, off = int(sr * rng.uniform(1.5, 3.0)), int(sr * rng.uniform(0.3, 1.2))
        t, f0 = np.arange(on) / sr, rng.uniform(120, 220)
        voice = sum(np.sin(2 * np.pi * f0 * k * t) / k for k in range(1, 8))
        env = rng.uniform(0.03, 0.12) * (0.55 + 0.45 * np.sin(2 * np.pi * 4 * t + rng.uniform(0, 6)))
        out += [voice * env, np.zeros(off)]
        total += on + off
    return np.concatenate(out).astype(np.float32)

def _signal(kind, sr):
    t = np.arange(int(sr * 20)) / sr
    if kind == "speech":      return _speechlike(sr)
    if kind == "sine":        return (0.1 * np.sin(2 * np.pi * 1000 * t)).astype(np.float32)
    if kind == "noise":       # band-limited: loudnorm measures at 192 kHz, so energy near Nyquist reads differently
        return sosfilt(butter(8, 0.6, output="sos"), np.random.default_rng(1).normal(0, 0.05, t.size)).astype(np.float32)
    if kind == "quiet_loud":  # relative gate: the quiet half is gated out
        return (np.where(t < 10, 0.003, 0.3) * np.sin(2 * np.pi * 440 * t)).astype(np.float32)
    if kind == "mix":         return (0.1 * np.sin(2 * np.pi * 250 * t) + 0.05 * np.sin(2 * np.pi * 4000 * t)).astype(np.float32)

# Measured with a reference implementation of this meter (2026-12-09): +0.031, +0.078, +0.079, +0.124, +0.067, ~+0.06 LU.
@pytest.mark.parametrize("kind,sr", [("speech", 44100), ("speech", 24000), ("sine", 44100), ("noise", 24000),
                                     ("quiet_loud", 44100), ("mix", 44100)])
def test_loudness_matches_loudnorm_on_test_signals(kind, sr):
    audio = _signal(kind, sr)
    assert abs(integrated_loudness(audio, sr) - _loudnorm_i(audio, sr)) <= 0.2

def _never(*a, **k):
    raise AssertionError("measured again")   # not pytest.fail: a BaseException would kill a worker or job thread


def test_a_full_scale_997_hz_sine_measures_minus_3_01_lufs():
    for sr in (44100, 48000):
        t = np.arange(sr * 10) / sr
        assert integrated_loudness(np.sin(2 * np.pi * 997 * t), sr) == pytest.approx(-3.01, abs=0.05)

def test_loudness_fed_in_pieces_equals_the_whole():
    rng = np.random.default_rng(2)
    pcm = (rng.normal(0, 3000, 44100 * 7)).clip(-32768, 32767).astype(np.int16)
    whole = Loudness(44100); whole.feed(pcm)
    pieces, i = Loudness(44100), 0
    for size in [1, 4409, 4410, 4411, 100_000, 3, 77_777] * 100:
        pieces.feed(pcm[i:i + size]); i += size
        if i >= pcm.size: break
    pieces.feed(pcm[i:])
    assert pieces.integrated() == whole.integrated()
    assert integrated_loudness(pcm.astype(np.float32) / 32768, 44100) == whole.integrated()

def test_silence_and_short_audio_get_no_gain():
    assert integrated_loudness(np.zeros(44100 * 3, np.float32), 44100) == -math.inf
    assert integrated_loudness(np.full(1000, 0.5, np.float32), 44100) == -math.inf   # under one 400 ms block
    assert [gain_for(x) for x in (-math.inf, -75.0, -20.0, -60.0, 20.0)] == [0.0, 0.0, 2.0, 30.0, -30.0]

def test_encode_m4a_uses_a_given_gain_without_measuring(tmp_path, monkeypatch):
    from lectern.studio import assemble
    quiet = tone(6, 0.01)
    monkeypatch.setattr(assemble, "integrated_loudness", _never)
    encode_m4a(quiet, SR, tmp_path / "q.m4a", title="t", album="a", artist="b", gain_db=0.0)
    assert _integrated_lufs(tmp_path / "q.m4a") < -30          # left as quiet as it was
