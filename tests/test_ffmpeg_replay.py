"""`tests/ffmpeg_replay.py` may only save time: whatever a test gets from it is what ffmpeg itself would have
answered to the same command about the same audio, and everything else still goes to ffmpeg."""

from __future__ import annotations

import json
import os
import subprocess
import time

import ffmpeg_replay
import numpy as np
import pytest

from lectern.studio.assemble import (build_m4b, chapter_chunks, chapter_layout, encode_m4a, package_chapter_file,
                                     probe_duration, probe_tags, read_flac, write_flac)

SR = 24000


def tone(seconds: float, hz: float = 220) -> np.ndarray:
    return (0.2 * np.sin(2 * np.pi * hz * np.arange(int(SR * seconds)) / SR)).astype(np.float32)


@pytest.fixture
def replay(monkeypatch):
    """A replay of its own, empty: these tests count what is really run."""
    fresh = ffmpeg_replay.Replay()
    monkeypatch.setattr(ffmpeg_replay, "current", fresh)
    return fresh


def _book(folder):
    """What packaging a book asks ffmpeg and ffprobe for: the bytes and answers it got."""
    folder.mkdir()
    units = [folder / "a.flac", folder / "b.flac"]
    write_flac(units[0], tone(0.6), SR)
    write_flac(units[1], tone(0.4, 330), SR)
    chapter, m4b = folder / "01.m4a", folder / "book.m4b"
    package_chapter_file(units, [0.2, 0.3], chapter, title="One", album="Book", artist="Me", track=1)
    build_m4b([(chapter, "One")], m4b, title="Book", author="Me")
    chapters = subprocess.run(["ffprobe", "-v", "error", "-show_chapters", "-of", "json", str(m4b)],
                              capture_output=True, text=True).stdout
    return ([p.read_bytes() for p in (*units, chapter, m4b)], read_flac(units[0])[0].tobytes(),
            probe_duration(chapter), probe_tags(m4b), json.loads(chapters))


@pytest.mark.slow
def test_a_replayed_book_is_ffmpegs_own_to_the_last_byte(tmp_path, replay, monkeypatch):
    first = _book(tmp_path / "one")
    ran = replay.runs
    assert ran > 0 and _book(tmp_path / "two") == first and replay.runs == ran       # nothing was run again
    monkeypatch.setattr(ffmpeg_replay, "current", None)                              # every command to ffmpeg
    assert _book(tmp_path / "three") == first and replay.runs == ran


def test_other_audio_or_another_command_is_run(tmp_path, replay):
    out = tmp_path / "t.m4a"
    encode_m4a(tone(0.5), SR, out, title="One", album="Book", artist="Me", gain_db=0.0)
    seen = {out.read_bytes()}
    for audio, more in ((tone(0.5, 440), {}), (tone(0.5), {"gain_db": 3.0}), (tone(0.5), {"title": "Two"}),
                        (tone(0.5), {"track": 2})):
        before = replay.runs
        encode_m4a(audio, SR, out, **{"title": "One", "album": "Book", "artist": "Me", "gain_db": 0.0, **more})
        assert replay.runs == before + 1
        seen.add(out.read_bytes())
    assert len(seen) == 5


def test_a_listing_stands_for_the_audio_it_names(tmp_path, replay):
    """The same two file names, one with other audio of the same length: not the same chapter."""
    units = [tmp_path / "a.flac", tmp_path / "o'brien.flac"]
    for unit in units:
        write_flac(unit, tone(0.3), SR)
    layout = chapter_layout(units, [0.0, 0.0])
    before = np.concatenate(list(chapter_chunks(units, layout)))
    write_flac(units[1], tone(0.3, 440), SR)
    after = np.concatenate(list(chapter_chunks(units, layout)))
    half = layout.counts[0]
    assert np.array_equal(before[:half], after[:half]) and not np.array_equal(before[half:], after[half:])
    ran = replay.runs
    assert np.array_equal(np.concatenate(list(chapter_chunks(units, layout))), after) and replay.runs == ran


def test_a_failure_is_ffmpegs_every_time(tmp_path, replay):
    """The folder of the second file can't be written: ffmpeg says so, though its answer is known."""
    encode_m4a(tone(0.5), SR, tmp_path / "ok.m4a", title="t", album="a", artist="b")
    locked = tmp_path / "locked"
    locked.mkdir()
    locked.chmod(0o500)
    try:
        for _ in range(2):
            before = replay.runs
            with pytest.raises(RuntimeError, match="ffmpeg failed.*Permission denied"):
                encode_m4a(tone(0.5), SR, locked / "no.m4a", title="t", album="a", artist="b")
            assert replay.runs == before + 1
    finally:
        locked.chmod(0o700)


def test_a_missing_file_is_reported_by_ffprobe(tmp_path, replay):
    for _ in range(2):
        r = subprocess.run(["ffprobe", "-v", "error", str(tmp_path / "gone.flac")], capture_output=True, text=True)
        assert r.returncode != 0 and "No such file" in r.stderr
    assert replay.runs == 2


def test_what_ffmpeg_says_is_repeated_unless_it_names_a_file(tmp_path, replay):
    pcm = np.ascontiguousarray(tone(1.0), dtype="<f4").tobytes()
    levels = ["-af", "volumedetect", "-f", "null", "-"]
    said = [subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-f", "f32le", "-ar", str(SR), "-ac", "1", "-i",
                            "pipe:0", *levels], input=pcm, capture_output=True).stderr for _ in range(2)]
    assert b"max_volume: -14.0 dB" in said[0] and said[1] == said[0] and replay.runs == 1
    for name in ("one.flac", "two.flac"):
        write_flac(tmp_path / name, tone(0.2), SR)
        r = subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-i", str(tmp_path / name), *levels],
                           capture_output=True, text=True)
        assert str(tmp_path / name) in r.stderr
    assert replay.runs == 4                          # the FLAC once, the two files that are named each time


def test_a_later_run_has_the_answers_of_an_earlier_one(tmp_path, monkeypatch):
    kept = tmp_path / "kept"
    kept.mkdir()

    def run(folder) -> tuple[bytes, float, int]:
        replay = ffmpeg_replay.Replay(kept)
        monkeypatch.setattr(ffmpeg_replay, "current", replay)
        folder.mkdir()
        write_flac(folder / "u.flac", tone(0.3), SR)
        return (folder / "u.flac").read_bytes(), probe_duration(folder / "u.flac"), replay.runs

    first = run(tmp_path / "1")
    assert first[2] == 2 and run(tmp_path / "2") == (*first[:2], 0)
    files = sorted(kept.iterdir())
    assert len(files) == 2
    files[0].write_bytes(files[0].read_bytes()[:-9])                         # damaged: asked again, and kept again
    assert run(tmp_path / "3") == (*first[:2], 1) and run(tmp_path / "4") == (*first[:2], 0)
    os.utime(files[1], (time.time() - ffmpeg_replay.Replay.KEEP_S - 60,) * 2)               # over a week old
    assert run(tmp_path / "5") == (*first[:2], 1)


def test_another_ffmpeg_is_asked_itself(tmp_path, replay):
    program = tmp_path / "ffprobe"
    for said in ("one", "two and more"):
        program.write_text(f"#!/bin/sh\necho {said}\n")
        program.chmod(0o755)
        for _ in range(2):
            r = subprocess.run([str(program), "-version"], capture_output=True, text=True)
            assert r.stdout == f"{said}\n"
    assert replay.runs == 2


def test_an_answer_about_a_file_replaced_meanwhile_is_not_kept(tmp_path, replay):
    """The .m4b is rebuilt in the background while a chapter's file may be replaced: which one ffmpeg read is unknown."""
    program, book = tmp_path / "ffprobe", tmp_path / "book.m4b"
    program.write_text('#!/bin/sh\necho new > "$1"\ncat "$1"\n')
    program.chmod(0o755)
    for _ in range(2):
        book.write_text("old\n")
        assert subprocess.run([str(program), str(book)], capture_output=True).stdout == b"new\n"
    assert replay.runs == 2


def test_ffprobe_with_the_file_before_its_options_reads_the_file(tmp_path, replay):
    path, lengths = tmp_path / "u.flac", []
    for seconds in (0.5, 1.0):
        write_flac(path, tone(seconds), SR)
        r = subprocess.run(["ffprobe", "-v", "error", str(path), "-show_streams"], capture_output=True, text=True)
        lengths += [float(line.split("=")[1]) for line in r.stdout.splitlines() if line.startswith("duration=")]
    assert lengths == [0.5, 1.0]


def test_an_open_file_as_stdin_is_read(tmp_path, replay):
    path, sizes = tmp_path / "u.flac", []
    for seconds in (0.5, 1.0):
        write_flac(path, tone(seconds), SR)
        with path.open("rb") as audio:
            r = subprocess.run(["ffmpeg", "-v", "error", "-i", "pipe:0", "-f", "s16le", "-"], stdin=audio,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        sizes.append(len(r.stdout))
    assert sizes == [SR, 2 * SR]


def _program(path, script: str) -> str:
    """A stand-in for ffmpeg or ffprobe (by its name) that costs next to nothing to run."""
    path.write_text(f"#!/bin/sh\n{script}\n")
    path.chmod(0o755)
    return str(path)


UNIT, LISTING, OTHER = "{0}/u.flac", "{0}/list.txt", "{0}/other.txt"
CONCAT = ["-f", "concat", "-safe", "0"]


@pytest.mark.parametrize("written", [
    f"# units\nfile '{UNIT}'\n", f"ffconcat version 1.0\nfile '{UNIT}'\n", f"\nfile '{UNIT}'\n", f" file '{UNIT}'\n",
    f"file {UNIT}\n", f"file '{UNIT}'\noutpoint 0.2\n", f"file '{UNIT}'\r\n", "file 'u.flac'\n", "file '{0}/'u.flac\n",
    f"file 'file:{UNIT}'\n", f"file '{UNIT}'\nfile '{OTHER}'\n"])
def test_a_listing_written_another_way_is_read_by_ffmpeg(tmp_path, replay, written):
    """The same listing twice, but the unit has other audio."""
    (tmp_path / "other.txt").write_text("ffconcat version 1.0\nfile 'u.flac'\n")
    (tmp_path / "list.txt").write_text(written.format(tmp_path), newline="")
    program = _program(tmp_path / "ffmpeg", f"cat '{tmp_path}/u.flac'")
    for audio in ("one", "two"):
        (tmp_path / "u.flac").write_text(audio)
        r = subprocess.run([program, *CONCAT, "-i", str(tmp_path / "list.txt"), "pipe:1"], capture_output=True, text=True)
        assert r.stdout == audio


@pytest.mark.parametrize("command", [
    ["ffmpeg", *CONCAT, "-i", "pipe:0", "pipe:1"], ["ffprobe", *CONCAT, "-"],
    ["ffprobe", "-i", LISTING, "-f", "concat", "-show_packets"], ["ffmpeg", "-f", "CONCAT", "-i", LISTING, "pipe:1"],
    ["ffmpeg", "-i", OTHER, "pipe:1"]])
def test_a_listing_is_one_however_ffmpeg_gets_it(tmp_path, replay, command):
    listing = f"file '{tmp_path}/u.flac'\n"
    (tmp_path / "list.txt").write_text(listing)
    (tmp_path / "other.txt").write_text("ffconcat version 1.0\nfile 'u.flac'\n")
    name, *args = [part.format(tmp_path) for part in command]
    program = _program(tmp_path / name, f"cat '{tmp_path}/u.flac'")
    for audio in ("one", "two"):
        (tmp_path / "u.flac").write_text(audio)
        assert subprocess.run([program, *args], input=listing.encode(), capture_output=True).stdout == audio.encode()


def test_text_read_as_audio_is_no_listing(tmp_path, replay):
    """Its own bytes count, not the files it names."""
    text = tmp_path / "t.txt"
    program = _program(tmp_path / "ffmpeg", f"cat '{text}'")
    for name in ("a", "b"):
        (tmp_path / name).write_text("the same")
        text.write_text(f"file '{tmp_path / name}'\n")
        r = subprocess.run([program, "-f", "u8", "-i", str(text), "pipe:1"], capture_output=True, text=True)
        assert r.stdout == text.read_text()


def test_a_file_written_over_one_that_is_read_is_left_to_ffmpeg(tmp_path, replay):
    units, listing = [tmp_path / f"{name}.flac" for name in "abc"], tmp_path / "list.txt"
    write_flac(units[0], tone(0.5), SR)
    for unit in units[1:]:
        unit.write_bytes(units[0].read_bytes())
    link = tmp_path / "link.flac"
    link.symlink_to(units[1])
    listing.write_text(f"file '{units[2]}'\n")

    def convert(*source, to) -> subprocess.CompletedProcess:
        return subprocess.run(["ffmpeg", "-v", "error", "-y", *source, "-ar", "8000", str(to)], capture_output=True, text=True)

    for source in (["-i", str(units[0])], [*CONCAT, "-i", str(listing)]):       # the answers it could give
        assert convert(*source, to=tmp_path / "o.flac").returncode == 0
    before = replay.runs
    r = convert("-i", str(units[0]), to=units[0])
    assert r.returncode != 0 and "same as Input" in r.stderr and probe_duration(units[0]) == 0.5
    convert("-i", str(units[1]), to=link)
    convert(*CONCAT, "-i", str(listing), to=units[2])
    assert replay.runs == before + 4                  # each of them, and the length


def test_an_answer_that_names_its_file_is_not_given_for_another(tmp_path, replay, monkeypatch):
    """With its folder or without; in JSON, quotes and backslashes are escaped."""
    monkeypatch.chdir(tmp_path)
    write_flac(tmp_path / "u.flac", tone(0.2), SR)
    for name in ("a.flac", "b.flac", 'say "a".flac', 'say "b".flac', "a\\1.flac", "b\\1.flac"):
        (tmp_path / name).write_bytes((tmp_path / "u.flac").read_bytes())
        for path in (name, str(tmp_path / name)):
            r = subprocess.run(["ffprobe", "-v", "error", "-show_format", "-of", "json", path], capture_output=True)
            assert json.loads(r.stdout)["format"]["filename"] == path
    bare = _program(tmp_path / "ffprobe", 'echo "${1##*/}"')                      # given with its folder, named without
    for name in ("a.flac", "b.flac"):
        assert subprocess.run([bare, str(tmp_path / name)], capture_output=True, text=True).stdout == f"{name}\n"


def test_an_answer_that_names_the_output_is_not_given_for_another(tmp_path, replay, monkeypatch):
    monkeypatch.chdir(tmp_path)
    for name in ("one.wav", "two.wav"):
        r = subprocess.run(["ffmpeg", "-hide_banner", "-f", "s16le", "-ar", str(SR), "-ac", "1", "-i", "pipe:0", name],
                           input=b"\0\0" * SR, capture_output=True)
        assert f"to '{name}'".encode() in r.stderr


def test_a_pattern_or_a_protocol_is_no_files_name(tmp_path, replay, monkeypatch):
    monkeypatch.chdir(tmp_path)
    write_flac(tmp_path / "a.flac", tone(0.4), SR)
    (tmp_path / "p%03d.wav").write_bytes(b"not ffmpeg's")
    split = ["-f", "segment", "-segment_time", "0.2"]
    for options, target, written in ((split, "s%03d.wav", "s001.wav"), (split, "p%03d.wav", "p001.wav"),
                                     ([], "o.wav", "o.wav"), ([], "file:o.wav", "o.wav")):
        for _ in range(2):
            r = subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", "a.flac", *options, target], capture_output=True)
            assert r.returncode == 0 and (tmp_path / written).stat().st_size > 1000
            (tmp_path / written).unlink()
    assert (tmp_path / "p%03d.wav").read_bytes() == b"not ffmpeg's"


@pytest.mark.parametrize("name", ["b.flac", "b"])
def test_a_file_read_by_a_filter_is_read_every_time(tmp_path, replay, monkeypatch, name):
    monkeypatch.chdir(tmp_path)
    write_flac(tmp_path / "a.flac", tone(0.4), SR)
    heard = set()
    for hz in (330, 440):
        write_flac(tmp_path / "other.flac", tone(0.4, hz), SR)
        (tmp_path / "other.flac").rename(tmp_path / name)
        heard.add(subprocess.run(["ffmpeg", "-v", "error", "-i", "a.flac", "-filter_complex", f"amovie={name}[b];[0][b]amix",
                                  "-f", "s16le", "pipe:1"], capture_output=True, check=True).stdout)
    assert len(heard) == 2


@pytest.mark.parametrize("log", ["log.txt", "log"])
def test_a_file_written_by_a_filter_is_written_every_time(tmp_path, replay, monkeypatch, log):
    monkeypatch.chdir(tmp_path)
    write_flac(tmp_path / "a.flac", tone(0.4), SR)
    for _ in range(2):
        subprocess.run(["ffmpeg", "-v", "error", "-i", "a.flac", "-af", f"astats=metadata=1,ametadata=print:file={log}",
                        "-f", "s16le", "pipe:1"], capture_output=True, check=True)
        assert (tmp_path / log).stat().st_size > 100
        (tmp_path / log).unlink()


@pytest.mark.parametrize("last", [["-nostdin"], ["-loglevel", "error"]])
@pytest.mark.parametrize("named", ["with its folder", "alone"])
def test_a_file_written_before_the_last_argument_is_written_every_time(tmp_path, replay, monkeypatch, named, last):
    monkeypatch.chdir(tmp_path)
    write_flac(tmp_path / "a.flac", tone(0.5), SR)
    out = tmp_path / "o.wav"
    for _ in range(2):
        r = subprocess.run(["ffmpeg", "-v", "error", "-i", str(tmp_path / "a.flac"),
                            str(out) if named == "with its folder" else out.name, *last], capture_output=True)
        assert r.returncode == 0 and out.stat().st_size > SR
        out.unlink()


def test_an_encoder_stopped_before_its_audio_ended_writes_nothing(tmp_path, replay):
    out = tmp_path / "t.flac"
    proc = subprocess.Popen(["ffmpeg", "-loglevel", "error", "-f", "s16le", "-ar", str(SR), "-ac", "1", "-i", "pipe:0",
                             str(out)], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    proc.stdin.write(b"\0\0" * SR)
    assert proc.poll() is None
    proc.kill()
    assert proc.wait() != 0
    proc.stdin.close()
    assert not out.exists() and replay.runs == 0


@pytest.mark.real_ffmpeg
def test_a_marked_test_always_runs_ffmpeg():
    assert ffmpeg_replay.current is None


def test_every_other_test_shares_the_sessions_answers():
    assert ffmpeg_replay.current is not None


def test_other_programs_are_not_touched(replay):
    r = subprocess.run(["/bin/echo", "hello"], capture_output=True, text=True)
    assert r.stdout == "hello\n" and replay.runs == 0
