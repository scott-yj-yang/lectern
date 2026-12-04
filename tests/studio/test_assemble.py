"""Audio assembly: lossless unit storage, loudness-normalized AAC chapters, and one
.m4b with chapter markers."""

from __future__ import annotations

import json
import re
import subprocess

import numpy as np

from academic_tts.audio import ffmpeg_path
from academic_tts.studio.assemble import build_m4b, concat, encode_m4a, read_flac, silence, write_flac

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
