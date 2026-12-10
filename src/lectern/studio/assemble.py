"""Audio plumbing for the Studio: lossless unit storage (FLAC), loudness-normalized AAC chapters
streamed from their units, and an .m4b with chapter markers and cover art. ffmpeg does the decoding
and encoding through pipes; numpy and scipy measure loudness (BS.1770) in-process."""

from __future__ import annotations

import contextlib
import functools
import hashlib
import json
import math
import re
import secrets
import shutil
import subprocess
import tempfile
import time
from collections.abc import Iterator
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from scipy.signal import sosfilt

from ..audio import ffmpeg_path

# The pre-2026-12-09 measurement (ffmpeg loudnorm); packaging measures in-process now (bench/aac_quality.py still uses it).
LOUDNORM = "I=-18:TP=-1.5:LRA=11"
LOUDNESS_METHOD = "bs1770"
TARGET_LUFS = -18.0
PEAK_DB = -1.5
# Chapters: AAC at 128 kb/s. 64 kb/s left coding noise only 8.8 dB under the voice at 4-12 kHz on a
# narrated paragraph; Apple's encoder at 128 kb/s, 22.1 dB (results/AAC_QUALITY.md).
AAC_BITRATE = "128k"
# Every ffmpeg that chapter packaging and the .m4b start runs at nice 10: free on an idle Mac, and
# narration, OpenReader and the app go first when they want the cores.
LOW_PRIORITY: tuple[str, ...] = ("nice", "-n", "10")
# A chapter's temporary files older than this are left over from a service stopped while packaging it.
STALE_PARTIAL_S = 3600


def _low(cmd: list[str]) -> list[str]:
    return [*LOW_PRIORITY, *cmd] if shutil.which("nice") else list(cmd)


def _partial(out: Path) -> Path:
    """A unique temporary name beside `out`: two packagings of one chapter may run at once. First removes the
    ones of `out` untouched for `STALE_PARTIAL_S` (a running packaging writes to its own all along), and only
    those: a stopped service leaves its temporary file behind, under a name no later run reuses."""
    own = re.compile(re.escape(f".{out.stem}.") + "[0-9a-f]{8}" + re.escape(f".tmp{out.suffix}"))
    try:
        siblings = [p for p in out.parent.iterdir() if own.fullmatch(p.name)]
    except OSError:
        siblings = []
    for p in siblings:
        with contextlib.suppress(OSError):
            if time.time() - p.stat().st_mtime > STALE_PARTIAL_S:
                p.unlink()
    return out.with_name(f".{out.stem}.{secrets.token_hex(4)}.tmp{out.suffix}")


def _hide(text: str, paths) -> str:
    """ffmpeg's words without the files it was given: their folders and names carry the book's author and
    title and the chapter's title, and the message reaches the job and the log (invariant 4). Each path, its
    absolute form, its folder, its name and its folder's name (longer than 3 characters) read <file>,
    longest first."""
    names: set[str] = set()
    for p in paths:
        p = Path(p)
        names |= {str(p), str(p.absolute()), str(p.parent), p.name, p.parent.name}
    for name in sorted((n for n in names if len(n) > 3), key=len, reverse=True):
        text = text.replace(name, "<file>")
    return text


def _run(cmd: list[str], data: bytes | None = None, hide=()) -> subprocess.CompletedProcess:
    """`hide`: more files ffmpeg may name (besides every argument with a "/" in it but the program)."""
    r = subprocess.run(cmd, input=data, capture_output=True)
    if r.returncode != 0:
        files = [*(a for a in cmd if "/" in a and a != ffmpeg_path()), *hide]
        raise RuntimeError(f"ffmpeg failed: {_hide(r.stderr.decode(errors='replace'), files).strip()[-400:]}")
    return r


def write_flac(path: Path, audio: np.ndarray, sr: int) -> None:
    path = Path(path)
    tmp = path.with_suffix(".tmp.flac")
    _run([ffmpeg_path(), "-hide_banner", "-loglevel", "error", "-y", "-f", "f32le", "-ar", str(sr), "-ac", "1",
          "-i", "pipe:0", "-c:a", "flac", "-sample_fmt", "s16", str(tmp)],
         np.ascontiguousarray(audio, dtype="<f4").tobytes())
    tmp.replace(path)


def probe_duration(path: Path) -> float:
    r = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "json", str(path)],
                       capture_output=True, text=True)
    return float(json.loads(r.stdout)["format"]["duration"])


def probe_tags(path: Path) -> dict[str, str]:
    """A file's container tags (title, album, artist, track…; keys lower-case); {} when it has none."""
    r = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format_tags", "-of", "json", str(path)],
                       capture_output=True, text=True)
    try:
        tags = (json.loads(r.stdout or "{}").get("format") or {}).get("tags") or {}
    except ValueError:
        return {}
    return {str(k).lower(): str(v) for k, v in tags.items()}


def read_flac(path: Path, *, low: bool = False) -> tuple[np.ndarray, int]:
    """`low`: run ffprobe and ffmpeg at low priority (packaging)."""
    prio = _low if low else list
    r = subprocess.run(prio(["ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries", "stream=sample_rate",
                             "-of", "json", str(path)]), capture_output=True, text=True)
    sr = int(json.loads(r.stdout)["streams"][0]["sample_rate"])
    out = _run(prio([ffmpeg_path(), "-hide_banner", "-loglevel", "error", "-i", str(path), "-f", "f32le", "-ac", "1",
                     "-ar", str(sr), "pipe:1"])).stdout
    return np.frombuffer(out, dtype="<f4").copy(), sr


def flac_samples(path: Path) -> tuple[int, int] | None:
    """(samples, sample rate) from a FLAC file's STREAMINFO block without decoding it, or None
    when the header doesn't say (ffmpeg fills in the total once it finishes a seekable file)."""
    with open(path, "rb") as fh:
        head = fh.read(42)
    if len(head) < 42 or head[:4] != b"fLaC" or head[4] & 0x7F != 0:
        return None
    info = head[8:42]
    sr = (info[10] << 12) | (info[11] << 4) | (info[12] >> 4)
    total = ((info[13] & 0x0F) << 32) | int.from_bytes(info[14:18], "big")
    return (total, sr) if total and sr else None


def silence(seconds: float, sr: int) -> np.ndarray:
    return np.zeros(int(sr * max(0.0, seconds)), dtype=np.float32)


def concat(pieces: list[np.ndarray]) -> np.ndarray:
    pieces = [np.asarray(p, dtype=np.float32).reshape(-1) for p in pieces if p is not None and np.size(p)]
    return np.concatenate(pieces) if pieces else np.zeros(0, dtype=np.float32)


@functools.cache
def aac_encoder() -> str:
    """Apple's AudioToolbox AAC encoder when this ffmpeg has it (macOS builds do), else ffmpeg's own."""
    listed = subprocess.run([ffmpeg_path(), "-hide_banner", "-encoders"], capture_output=True, text=True).stdout
    return "aac_at" if re.search(r"^\s*\S+\s+aac_at\b", listed, re.M) else "aac"


def audio_encoding() -> str:
    """What chapter files are encoded with now, as package records name it ("aac_at-128k")."""
    return f"{aac_encoder()}-{AAC_BITRATE}"


def kweighting_sos(sr: int) -> np.ndarray:
    """BS.1770 K-weighting (high shelf + high pass) for any rate, as libebur128 derives it; scipy `sos` layout."""
    f0, gain, q = 1681.974450955533, 3.999843853973347, 0.7071752369554196
    k = math.tan(math.pi * f0 / sr)
    vh = 10 ** (gain / 20)
    vb = vh ** 0.4996667741545416
    a0 = 1 + k / q + k * k
    shelf = [(vh + vb * k / q + k * k) / a0, 2 * (k * k - vh) / a0, (vh - vb * k / q + k * k) / a0,
             1.0, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0]
    f0, q = 38.13547087602444, 0.5003270373238773
    k = math.tan(math.pi * f0 / sr)
    a0 = 1 + k / q + k * k
    highpass = [1.0, -2.0, 1.0, 1.0, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0]
    return np.array([shelf, highpass], dtype=np.float64)


def _lufs(energy: float) -> float:
    return -0.691 + 10 * math.log10(energy)


class Loudness:
    """Streaming BS.1770 integrated loudness (400 ms blocks every 100 ms, absolute gate -70, relative gate -10).
    Feed any number of pieces; the result equals feeding the whole signal at once."""

    def __init__(self, sr: int):
        self.sr = sr
        self._hop = (sr + 5) // 10
        self._sos = kweighting_sos(sr)
        self._zi = np.zeros((self._sos.shape[0], 2))
        self._carry = np.zeros(0)       # squared, filtered samples of the unfinished hop
        self._hops: list[float] = []    # sum of squares of each complete 100 ms hop

    def feed(self, samples: np.ndarray) -> None:
        x = np.asarray(samples).reshape(-1)
        if x.size == 0:
            return
        x = x.astype(np.float64) / 32768.0 if x.dtype == np.int16 else x.astype(np.float64)
        y, self._zi = sosfilt(self._sos, x, zi=self._zi)
        y = np.concatenate([self._carry, y * y])
        n = y.size // self._hop
        if n:
            self._hops.extend(y[:n * self._hop].reshape(n, self._hop).sum(axis=1).tolist())
        self._carry = y[n * self._hop:]

    def integrated(self) -> float:
        h = np.asarray(self._hops)
        if h.size < 4:
            return -math.inf
        energy = (h[:-3] + h[1:-2] + h[2:-1] + h[3:]) / (4 * self._hop)
        with np.errstate(divide="ignore"):
            loud = -0.691 + 10 * np.log10(energy)
        energy = energy[loud > -70.0]
        if energy.size == 0:
            return -math.inf
        relative = _lufs(float(energy.mean())) - 10.0
        with np.errstate(divide="ignore"):
            kept = energy[-0.691 + 10 * np.log10(energy) > relative]
        return _lufs(float(kept.mean())) if kept.size else -math.inf


def integrated_loudness(audio: np.ndarray, sr: int) -> float:
    meter = Loudness(sr)
    meter.feed(audio)
    return meter.integrated()


def gain_for(lufs: float) -> float:
    return 0.0 if lufs < -70 else min(30.0, max(-30.0, TARGET_LUFS - lufs))


def _aac_output(sr: int, gain_db: float, tmp: Path, *, title: str, album: str, artist: str,
                track: int | None) -> list[str]:
    """The encoder's arguments after its input: gain, limiter, AAC, tags, the (temporary) output file."""
    chain = f"volume={gain_db:.2f}dB,alimiter=limit={10 ** (PEAK_DB / 20):.4f}:attack=5:release=50:level=disabled"
    meta = ["-metadata", f"title={title}", "-metadata", f"album={album}", "-metadata", f"artist={artist}",
            "-metadata", "genre=Audiobook"]
    if track is not None:
        meta += ["-metadata", f"track={track}"]
    return ["-af", chain, "-ar", str(sr), "-c:a", aac_encoder(), "-b:a", AAC_BITRATE, "-ac", "1",
            *meta, "-movflags", "+faststart", "-f", "mp4", "-y", str(tmp)]


def encode_m4a(audio: np.ndarray, sr: int, out: Path, *, title: str, album: str, artist: str,
               track: int | None = None, gain_db: float | None = None) -> float:
    """Loudness normalization to -18 LUFS: measure in-process (BS.1770, `integrated_loudness`) unless
    `gain_db` is given, apply one linear gain, then a peak limiter at -1.5 dBFS (loudnorm's dynamic
    mode drifted 1.2 dB on wide-range input). AAC 128 kb/s mono (`aac_encoder`)."""
    raw = np.ascontiguousarray(audio, dtype="<f4").tobytes()
    head = [ffmpeg_path(), "-hide_banner", "-nostats", "-loglevel", "error", "-f", "f32le", "-ar", str(sr), "-ac", "1",
            "-i", "pipe:0"]
    if gain_db is None:
        gain_db = gain_for(integrated_loudness(audio, sr))
    out = Path(out)
    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = _partial(out)
    try:
        _run(head + _aac_output(sr, gain_db, tmp, title=title, album=album, artist=artist, track=track), raw)
        tmp.replace(out)
    finally:
        tmp.unlink(missing_ok=True)
    return round(len(audio) / sr, 3)


def unit_info(path: Path) -> tuple[int, int]:
    """(samples, sample rate) of a unit: from its FLAC header, or by decoding it alone when the header
    has no length (a FLAC written to a pipe)."""
    info = flac_samples(path)
    if info is None:
        audio, sr = read_flac(path, low=True)
        info = (int(audio.size), sr)
    return info


@dataclass(frozen=True)
class ChapterLayout:
    """A chapter's samples: unit i (`counts[i]` samples), then its pause (`gap_samples[i]` zeros), …"""
    sr: int
    counts: list[int]
    gap_samples: list[int]

    @property
    def total(self) -> int:
        return sum(self.counts) + sum(self.gap_samples)


def chapter_layout(paths: list[Path], gaps: list[float]) -> ChapterLayout:
    """The layout of units `paths`, each followed by its pause `gaps[i]` (seconds): `int(sr * gap)` zeros,
    exactly `silence()`, so read-along timings stay exact."""
    if len(gaps) != len(paths):
        raise ValueError(f"{len(gaps)} pauses for {len(paths)} units")
    if not paths:
        raise ValueError("a chapter needs at least one unit")
    infos = [unit_info(Path(p)) for p in paths]
    rates = {sr for _, sr in infos}
    if len(rates) != 1:
        raise ValueError(f"units of different sample rates: {sorted(rates)}")
    sr = rates.pop()
    return ChapterLayout(sr=sr, counts=[n for n, _ in infos],
                         gap_samples=[int(sr * max(0.0, g)) for g in gaps])


def _concat_listing(paths: list[Path]) -> str:
    """An ffmpeg concat-demuxer listing (absolute paths, quotes escaped)."""
    return "".join(f"file '{str(Path(p).absolute()).replace(chr(39), chr(39) + chr(92) + chr(39) + chr(39))}'\n"
                   for p in paths)


def _stderr_tail(err, paths) -> str:
    """The end of ffmpeg's message, `paths` hidden (`_hide`) before it is cut: a cut can start inside a path."""
    err.seek(0)
    return _hide(err.read().decode(errors="replace"), paths).strip()[-400:]


def chapter_chunks(paths: list[Path], layout: ChapterLayout, *, max_chunk: int = 1 << 20) -> Iterator[np.ndarray]:
    """The whole chapter as int16 chunks of at most `max_chunk` samples: unit 1, its pause, unit 2, …
    One ffmpeg decodes every unit (concat demuxer, 16-bit PCM: the units' own samples); the stream is
    cut back into units by `layout.counts`, and each pause is inserted as zeros."""
    if max_chunk < 1:
        raise ValueError(f"max_chunk must be at least 1, not {max_chunk}")
    with tempfile.TemporaryDirectory() as tmpdir, tempfile.TemporaryFile() as err:
        listing = Path(tmpdir) / "units.txt"
        listing.write_text(_concat_listing(paths), encoding="utf-8")
        proc = subprocess.Popen(_low([ffmpeg_path(), "-hide_banner", "-loglevel", "error", "-f", "concat", "-safe",
                                      "0", "-i", str(listing), "-f", "s16le", "-ac", "1", "pipe:1"]),
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=err)

        def failed(why: str, *, ended: bool = False) -> RuntimeError:
            if ended:       # its output ended: it is exiting, let it finish its error message
                with contextlib.suppress(subprocess.TimeoutExpired):
                    proc.wait(timeout=10)
            if proc.poll() is None:
                proc.kill()
            proc.wait()
            return RuntimeError(f"ffmpeg failed: {_stderr_tail(err, [*paths, listing]) or why}")

        try:
            for count, gap in zip(layout.counts, layout.gap_samples):
                while count:
                    n = min(count, max_chunk)
                    buf = bytearray(n * 2)
                    view, got = memoryview(buf), 0
                    while got < len(buf):
                        k = proc.stdout.readinto(view[got:])
                        if not k:
                            raise failed("the units decoded to fewer samples than their headers say", ended=True)
                        got += k
                    yield np.frombuffer(buf, dtype="<i2")
                    count -= n
                while gap:
                    n = min(gap, max_chunk)
                    yield np.zeros(n, dtype=np.int16)
                    gap -= n
            if proc.stdout.read(1):
                raise failed("the units decoded to more samples than their headers say")
            if proc.wait() != 0:
                raise failed(f"exit status {proc.returncode}")
        finally:
            if proc.poll() is None:
                proc.kill()
            proc.wait()
            proc.stdout.close()


def _md5_or_stat(path: Path) -> str:
    """The MD5 of the audio that FLAC keeps in STREAMINFO (file bytes 26-42), or size:mtime when it is
    unset (a FLAC written to a pipe) or the file isn't FLAC."""
    with open(path, "rb") as fh:
        head = fh.read(42)
    md5 = head[26:42]
    if len(head) == 42 and head[:4] == b"fLaC" and head[4] & 0x7F == 0 and any(md5):
        return md5.hex()
    st = path.stat()
    return f"{st.st_size}:{st.st_mtime_ns}"


def _fingerprint(paths: list[Path], infos: list[tuple[int, int]]) -> str:
    h = hashlib.sha256()
    for p, (samples, sr) in zip(paths, infos):
        p = Path(p)
        h.update(f"{p.name}:{samples}:{sr}:{_md5_or_stat(p)}\n".encode())
    return h.hexdigest()


def units_fingerprint(paths: list[Path]) -> str:
    """SHA-256 over the units in order (name, samples, rate, audio MD5): the `basis` of a measured gain.
    The pauses are not part of it, though they move the loudness a little: blocks of pause alone are gated
    out, blocks mixing speech and pause are not (measured: at most 0.005 LU on every chapter but one, +0.040
    LU; results/PACKAGE_SPEED.md)."""
    return _fingerprint(paths, [unit_info(Path(p)) for p in paths])


@dataclass(frozen=True)
class Packaged:
    duration_s: float
    loudness: dict


def _encode_stream(chunks: Iterator[np.ndarray], sr: int, out: Path, *, gain_db: float, title: str, album: str,
                   artist: str, track: int | None) -> None:
    """Pass 2: stream int16 chunks into one encoder (nice 10) writing a unique temporary file beside `out`,
    then rename it. Any failure (the decoder's included) closes `chunks`, kills the encoder and removes
    the temporary file, leaving `out` as it was."""
    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = _partial(out)
    cmd = _low([ffmpeg_path(), "-hide_banner", "-loglevel", "error", "-f", "s16le", "-ar", str(sr), "-ac", "1",
                "-i", "pipe:0", *_aac_output(sr, gain_db, tmp, title=title, album=album, artist=artist,
                                             track=track)])
    with tempfile.TemporaryFile() as err:
        proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=err)
        try:
            broken = False
            try:
                for chunk in chunks:
                    proc.stdin.write(chunk.tobytes())
            except BrokenPipeError:
                broken = True
            try:
                proc.stdin.close()
            except BrokenPipeError:
                broken = True
            if proc.wait() != 0 or broken:
                raise RuntimeError(f"ffmpeg failed: {_stderr_tail(err, [out, tmp]) or 'the encoder stopped reading'}")
            tmp.replace(out)
        finally:
            chunks.close()
            if proc.poll() is None:
                proc.kill()
            proc.wait()
            with contextlib.suppress(OSError):
                proc.stdin.close()
            tmp.unlink(missing_ok=True)


def package_chapter_file(paths: list[Path], gaps: list[float], out: Path, *, title: str, album: str, artist: str,
                         track: int | None = None, previous: dict | None = None) -> Packaged:
    """A chapter's .m4a from its unit FLACs, each followed by its pause, in two streaming passes (one decoder
    each, `chapter_chunks`): pass 1 measures the loudness (skipped when `previous`, the chapter's earlier
    package record, measured the same units with this method), pass 2 encodes at that gain with
    `encode_m4a`'s chain. Nothing holds the whole chapter in memory."""
    paths = [Path(p) for p in paths]
    out = Path(out)
    layout = chapter_layout(paths, gaps)
    basis = _fingerprint(paths, [(n, layout.sr) for n in layout.counts])
    before = (previous or {}).get("loudness")
    before = before if isinstance(before, dict) else {}
    if before.get("method") == LOUDNESS_METHOD and before.get("basis") == basis and before.get("gain_db") is not None:
        lufs, gain_db = before.get("lufs"), float(before["gain_db"])
    else:
        meter = Loudness(layout.sr)
        with contextlib.closing(chapter_chunks(paths, layout)) as chunks:
            for chunk in chunks:
                meter.feed(chunk)
        measured = meter.integrated()
        lufs = None if measured == -math.inf else round(measured, 3)
        gain_db = round(gain_for(measured), 2)
    _encode_stream(chapter_chunks(paths, layout), layout.sr, out, gain_db=gain_db, title=title, album=album,
                   artist=artist, track=track)
    return Packaged(duration_s=round(layout.total / layout.sr, 3),
                    loudness={"lufs": lufs, "gain_db": gain_db, "basis": basis, "method": LOUDNESS_METHOD})


def _ffmeta_escape(text: str) -> str:
    return re.sub(r"([=;#\\\n])", r"\\\1", text)


def build_m4b(chapters: list[tuple[Path, str]], out: Path, *, title: str, author: str,
              cover: bytes | None = None, comment: str | None = None) -> Path:
    out = Path(out)
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = Path(tmpdir)
        listing = tmp / "list.txt"
        listing.write_text(_concat_listing([p for p, _ in chapters]), encoding="utf-8")
        lines = [";FFMETADATA1", f"title={_ffmeta_escape(title)}", f"artist={_ffmeta_escape(author)}",
                 f"album={_ffmeta_escape(title)}", "genre=Audiobook"]
        if comment:
            lines.append(f"comment={_ffmeta_escape(comment)}")
        start = 0
        for path, name in chapters:
            end = start + int(round(probe_duration(path) * 1000))
            lines += ["[CHAPTER]", "TIMEBASE=1/1000", f"START={start}", f"END={end}", f"title={_ffmeta_escape(name)}"]
            start = end
        meta = tmp / "meta.txt"
        meta.write_text("\n".join(lines) + "\n", encoding="utf-8")
        cmd = [ffmpeg_path(), "-hide_banner", "-loglevel", "error", "-y", "-f", "concat", "-safe", "0",
               "-i", str(listing), "-i", str(meta)]
        maps = ["-map", "0:a", "-map_metadata", "1", "-map_chapters", "1"]
        if cover:
            cover_path = tmp / "cover.img"
            cover_path.write_bytes(cover)
            cmd += ["-i", str(cover_path)]
            maps += ["-map", "2:v", "-c:v", "copy", "-disposition:v:0", "attached_pic"]
        partial = out.with_name(out.stem + ".tmp.m4b")
        _run(_low(cmd + maps + ["-c:a", "copy", "-movflags", "+faststart", "-f", "mp4", str(partial)]),
             hide=[p for p, _ in chapters])
        partial.replace(out)
    return out
