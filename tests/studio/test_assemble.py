"""Audio assembly: lossless unit storage, loudness-normalized AAC chapters, and one
.m4b with chapter markers."""

from __future__ import annotations

import json
import math
import os
import re
import subprocess
import sys
import time

import numpy as np
import pytest
from scipy.signal import butter, sosfilt

from lectern.audio import ffmpeg_path
from lectern.studio.assemble import (AAC_BITRATE, LOW_PRIORITY, Loudness, aac_encoder, audio_encoding, build_m4b,
                                     chapter_chunks, chapter_layout, concat, encode_m4a, flac_samples, gain_for,
                                     integrated_loudness, package_chapter_file, probe_tags, read_flac, silence,
                                     unit_info, units_fingerprint, write_flac)

SR = 44100
real_ffmpeg = pytest.mark.real_ffmpeg     # how ffmpeg is started, streamed to and stopped, or asked the same twice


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


def _units(folder, seconds=(1.0, 0.5, 0.3), sr=SR):
    folder.mkdir(parents=True, exist_ok=True)
    paths = []
    for i, s in enumerate(seconds):
        write_flac(folder / f"s01.p{i:03d}-0.flac", tone(s, 0.1 + 0.1 * i), sr)
        paths.append(folder / f"s01.p{i:03d}-0.flac")
    return paths

def _expected(paths, gaps):
    pieces = []
    for p, g in zip(paths, gaps):
        audio, sr = read_flac(p)
        pieces += [audio, silence(g, sr)]
    return concat(pieces), sr

@real_ffmpeg
def test_the_chapter_stream_is_the_assembled_chapter(tmp_path):
    paths, gaps = _units(tmp_path / "Application Support" / "o'brien"), [0.25, 1.2, 2.5]
    layout = chapter_layout(paths, gaps)
    stream = np.concatenate(list(chapter_chunks(paths, layout, max_chunk=1000)))
    expected, sr = _expected(paths, gaps)
    assert layout.sr == sr and layout.total == stream.size == expected.size
    assert np.array_equal(stream.astype(np.float32) / 32768, expected)

def test_a_unit_without_a_length_in_its_header_is_counted(tmp_path):
    paths = _units(tmp_path / "u")
    piped = subprocess.run([ffmpeg_path(), "-loglevel", "error", "-i", str(paths[1]), "-c:a", "flac", "-f", "flac",
                            "pipe:1"], capture_output=True, check=True).stdout     # not seekable: no length written
    paths[1].write_bytes(piped)
    assert flac_samples(paths[1]) is None and unit_info(paths[1]) == (int(SR * 0.5), SR)
    layout = chapter_layout(paths, [0.1, 0.1, 0.1])
    expected, _ = _expected(paths, [0.1, 0.1, 0.1])
    assert np.array_equal(np.concatenate(list(chapter_chunks(paths, layout))).astype(np.float32) / 32768, expected)

def test_units_of_two_rates_and_wrong_gaps_are_refused(tmp_path):
    a = _units(tmp_path / "a", (0.5,), 44100) + _units(tmp_path / "b", (0.5,), 24000)
    with pytest.raises(ValueError):
        chapter_layout(a, [0.1, 0.1])
    with pytest.raises(ValueError):
        chapter_layout(a[:1], [0.1, 0.1])

@real_ffmpeg
def test_the_fingerprint_follows_the_audio_not_the_file_times(tmp_path):
    one, two = _units(tmp_path / "one"), _units(tmp_path / "two")
    assert units_fingerprint(one) == units_fingerprint(two)
    assert units_fingerprint(one) != units_fingerprint(list(reversed(one)))
    write_flac(two[1], tone(0.5, 0.33), SR)
    assert units_fingerprint(one) != units_fingerprint(two)

@real_ffmpeg
def test_a_packaged_chapter_sounds_exactly_like_encode_m4a_of_the_assembled_audio(tmp_path):
    paths, gaps = _units(tmp_path / "u"), [0.25, 1.2, 2.5]
    got = package_chapter_file(paths, gaps, tmp_path / "out" / "01 – One.m4a", title="One", album="Book",
                               artist="Me", track=1)
    expected, sr = _expected(paths, gaps)
    encode_m4a(expected, sr, tmp_path / "ref.m4a", title="One", album="Book", artist="Me", track=1,
               gain_db=got.loudness["gain_db"])
    assert np.array_equal(read_flac(tmp_path / "out" / "01 – One.m4a")[0], read_flac(tmp_path / "ref.m4a")[0])
    assert got.duration_s == round(expected.size / sr, 3)
    assert got.loudness["gain_db"] == round(gain_for(integrated_loudness(expected, sr)), 2)
    assert got.loudness["method"] == "bs1770" and got.loudness["basis"] == units_fingerprint(paths)
    tags = probe_tags(tmp_path / "out" / "01 – One.m4a")
    assert (tags["title"], tags["album"], tags["artist"], tags["track"]) == ("One", "Book", "Me", "1")
    assert sorted(p.name for p in (tmp_path / "out").iterdir()) == ["01 – One.m4a"]

def test_a_measured_gain_is_reused_while_the_units_are_the_same(tmp_path, monkeypatch):
    from lectern.studio import assemble
    paths, gaps = _units(tmp_path / "u"), [0.25, 1.2, 2.5]
    first = package_chapter_file(paths, gaps, tmp_path / "a.m4a", title="t", album="a", artist="b")
    monkeypatch.setattr(assemble, "Loudness", _never)
    again = package_chapter_file(paths, [1.0, 1.0, 1.0], tmp_path / "b.m4a", title="t", album="a", artist="b",
                                 previous={"layout": 2, "loudness": first.loudness})
    assert again.loudness == first.loudness
    for stale in ({**first.loudness, "basis": "0" * 64}, {**first.loudness, "method": "loudnorm"}):
        with pytest.raises(AssertionError, match="measured again"):
            package_chapter_file(paths, gaps, tmp_path / "c.m4a", title="t", album="a", artist="b",
                                 previous={"loudness": stale})

@real_ffmpeg
def test_a_failed_encode_leaves_the_old_file_and_no_partial_one(tmp_path, monkeypatch):
    from lectern.studio import assemble
    paths, out = _units(tmp_path / "u"), tmp_path / "out" / "01.m4a"
    out.parent.mkdir()
    out.write_bytes(b"the old chapter")
    monkeypatch.setattr(assemble, "aac_encoder", lambda: "no_such_encoder")
    with pytest.raises(RuntimeError, match="ffmpeg failed"):
        package_chapter_file(paths, [0.1] * 3, out, title="t", album="a", artist="b")
    assert out.read_bytes() == b"the old chapter" and sorted(p.name for p in out.parent.iterdir()) == ["01.m4a"]

@real_ffmpeg
def test_a_decode_failure_while_encoding_leaves_no_partial_file(tmp_path):
    paths, out = _units(tmp_path / "u"), tmp_path / "out" / "01.m4a"
    first = package_chapter_file(paths, [0.1] * 3, out, title="t", album="a", artist="b")
    old = out.read_bytes()
    paths[1].write_bytes(paths[1].read_bytes()[:200])   # header intact (same basis: the gain is reused), audio cut
    with pytest.raises(RuntimeError):
        package_chapter_file(paths, [0.1] * 3, out, title="t", album="a", artist="b",
                             previous={"loudness": first.loudness})
    assert out.read_bytes() == old and sorted(p.name for p in out.parent.iterdir()) == ["01.m4a"]

def test_temporary_files_a_stopped_packaging_left_are_removed_after_an_hour(tmp_path):
    """A service stopped mid-packaging leaves the chapter's unique temporary file behind: the next packaging of
    that chapter removes its own ones over an hour old, and nothing else."""
    paths, out = _units(tmp_path / "u"), tmp_path / "out" / "01 – One.m4a"
    out.parent.mkdir()
    old, fresh = out.parent / ".01 – One.0badf00d.tmp.m4a", out.parent / ".01 – One.5ca1ab1e.tmp.m4a"
    others = [out.parent / name for name in (".02 – Two.0badf00d.tmp.m4a", "01 – One.0badf00d.tmp.m4a",
                                             ".01 – One.tmp.m4a", ".01 – One.0badf00d.tmp.m4b", "notes.txt")]
    for f in (old, fresh, *others):
        f.write_bytes(b"partial")
        if f is not fresh:
            os.utime(f, (time.time() - 7200, time.time() - 7200))
    package_chapter_file(paths, [0.1] * 3, out, title="t", album="a", artist="b")
    assert sorted(p.name for p in out.parent.iterdir()) == sorted([out.name, fresh.name, *(o.name for o in others)])

def test_a_chunk_size_below_one_is_refused(tmp_path):
    paths = _units(tmp_path / "u", (0.3,))
    with pytest.raises(ValueError):
        next(chapter_chunks(paths, chapter_layout(paths, [0.1]), max_chunk=0))

@real_ffmpeg
def test_the_listings_ffmpeg_reads_are_utf8_whatever_the_locale(tmp_path):
    """The concat listing and the .m4b's metadata name the book's files and titles (en dash, accents); ffmpeg reads
    them as UTF-8, also when the service runs under a locale that is not."""
    folder = tmp_path / "Auteur – Été"
    _units(folder)
    script = ("import sys; from pathlib import Path\n"
              "from lectern.studio.assemble import build_m4b, package_chapter_file\n"
              "folder = Path(sys.argv[1]); ch = folder / '01 – Été.m4a'\n"
              "package_chapter_file(sorted(folder.glob('*.flac')), [0.1] * 3, ch, title='t', album='a', artist='b')\n"
              "build_m4b([(ch, 'Été – un')], folder / 'Auteur – Été.m4b', title='Été', author='Auteur')\n")
    env = {**os.environ, "PYTHONUTF8": "0", "LC_ALL": "en_US.ISO8859-1"}
    r = subprocess.run([sys.executable, "-c", script, str(folder)], env=env, capture_output=True, timeout=120)
    assert r.returncode == 0, r.stderr.decode(errors="replace")[-600:]
    info = json.loads(subprocess.run(["ffprobe", "-v", "error", "-show_chapters", "-show_format", "-of", "json",
                                      str(folder / "Auteur – Été.m4b")], capture_output=True, text=True).stdout)
    assert [c["tags"]["title"] for c in info["chapters"]] == ["Été – un"]
    assert info["format"]["tags"]["title"] == "Été"

@real_ffmpeg
def test_packaging_runs_ffmpeg_at_low_priority(tmp_path, monkeypatch):
    from lectern.studio import assemble
    paths = _units(tmp_path / "u")          # before the spies: write_flac's ffmpeg is not packaging
    assemble.aac_encoder()                  # nor is the (cached) encoder probe
    seen, popen, run = [], subprocess.Popen, subprocess.run
    monkeypatch.setattr(assemble.subprocess, "Popen", lambda cmd, *a, **k: (seen.append(list(cmd)), popen(cmd, *a, **k))[1])
    monkeypatch.setattr(assemble.subprocess, "run", lambda cmd, *a, **k: (seen.append(list(cmd)), run(cmd, *a, **k))[1])
    package_chapter_file(paths, [0.1] * 3, tmp_path / "1.m4a", title="t", album="a", artist="b")
    build_m4b([(tmp_path / "1.m4a", "One")], tmp_path / "b.m4b", title="B", author="A")
    ffmpegs = [c for c in seen if ffmpeg_path() in c]
    assert ffmpegs and all(tuple(c[:3]) == LOW_PRIORITY for c in ffmpegs)

def test_counting_a_unit_without_a_length_also_runs_at_low_priority(tmp_path, monkeypatch):
    from lectern.studio import assemble
    path = _units(tmp_path / "u", (0.5,))[0]
    path.write_bytes(subprocess.run([ffmpeg_path(), "-loglevel", "error", "-i", str(path), "-c:a", "flac", "-f", "flac",
                                     "pipe:1"], capture_output=True, check=True).stdout)
    seen, run = [], subprocess.run
    monkeypatch.setattr(assemble.subprocess, "run", lambda cmd, *a, **k: (seen.append(list(cmd)), run(cmd, *a, **k))[1])
    assert unit_info(path) == (int(SR * 0.5), SR)
    assert seen and all(tuple(c[:3]) == LOW_PRIORITY for c in seen)

@real_ffmpeg
def test_an_ffmpeg_failure_names_no_book_folder_or_chapter_file(tmp_path):
    """Invariant 4: ffmpeg's message reaches the job and the log, and the book's folder and files are named after
    its author, title and chapter titles: they read <file>."""
    paths = _units(tmp_path / "u")
    folder = tmp_path / "Audiobooks" / "Secret Author – Secret Title"
    first = folder / "01 – Secret Opening.m4a"
    package_chapter_file(paths, [0.1] * 3, first, title="Secret Opening", album="Secret Title", artist="Secret Author")
    folder.chmod(0o500)
    try:
        tries = [lambda: package_chapter_file(paths, [0.1] * 3, folder / "03 – Secret Chapter.m4a",
                                              title="Secret Chapter", album="Secret Title", artist="Secret Author",
                                              track=3),
                 lambda: build_m4b([(first, "Secret Opening")], folder / "Secret Author – Secret Title.m4b",
                                   title="Secret Title", author="Secret Author"),
                 lambda: encode_m4a(tone(1.0), SR, folder / "take.m4a", title="Secret Chapter", album="Secret Title",
                                    artist="Secret Author")]
        for attempt in tries:
            with pytest.raises(RuntimeError) as failed:
                attempt()
            said = str(failed.value)
            assert said.startswith("ffmpeg failed") and "Permission denied" in said, said
            assert "Secret" not in said and str(tmp_path) not in said, said
    finally:
        folder.chmod(0o700)


def test_every_ffmpeg_of_packaging_and_takes_reports_errors_only(tmp_path, monkeypatch):
    """At ffmpeg's default level its message lists the input and output tags (album = the book's title, artist =
    its author) before the error."""
    from lectern.studio import assemble
    paths = _units(tmp_path / "u")
    assemble.aac_encoder()
    seen, popen, run = [], subprocess.Popen, subprocess.run
    monkeypatch.setattr(assemble.subprocess, "Popen", lambda cmd, *a, **k: (seen.append(list(cmd)), popen(cmd, *a, **k))[1])
    monkeypatch.setattr(assemble.subprocess, "run", lambda cmd, *a, **k: (seen.append(list(cmd)), run(cmd, *a, **k))[1])
    package_chapter_file(paths, [0.1] * 3, tmp_path / "1.m4a", title="t", album="a", artist="b")
    encode_m4a(tone(1.0), SR, tmp_path / "take.m4a", title="t", album="a", artist="b")
    build_m4b([(tmp_path / "1.m4a", "One")], tmp_path / "b.m4b", title="B", author="A")
    ffmpegs = [c for c in seen if ffmpeg_path() in c]
    assert len(ffmpegs) >= 4
    for cmd in ffmpegs:
        assert "-loglevel" in cmd and cmd[cmd.index("-loglevel") + 1] == "error", cmd


@real_ffmpeg
def test_extra_samples_fail_and_a_consumer_that_stops_early_leaves_no_decoder(tmp_path, monkeypatch):
    from dataclasses import replace
    from lectern.studio import assemble
    paths = _units(tmp_path / "u")
    layout = chapter_layout(paths, [0.1] * 3)
    with pytest.raises(RuntimeError, match="ffmpeg failed"):
        list(chapter_chunks(paths, replace(layout, counts=[layout.counts[0] - 10, *layout.counts[1:]])))
    procs, popen = [], subprocess.Popen
    monkeypatch.setattr(assemble.subprocess, "Popen", lambda *a, **k: (procs.append(popen(*a, **k)), procs[-1])[1])
    chunks = chapter_chunks(paths, layout, max_chunk=100)
    next(chunks)
    chunks.close()
    assert len(procs) == 1 and procs[0].returncode is not None and procs[0].stdout.closed
