"""Audio plumbing for the Studio (ffmpeg pipes, no extra Python audio libraries):
lossless unit storage (FLAC), loudness-normalized AAC chapters, and an .m4b with
chapter markers and cover art."""

from __future__ import annotations

import functools
import json
import re
import subprocess
import tempfile
from pathlib import Path

import numpy as np

from ..audio import ffmpeg_path

LOUDNORM = "I=-18:TP=-1.5:LRA=11"   # measurement pass only
TARGET_LUFS = -18.0
PEAK_DB = -1.5
# Chapters: AAC at 128 kb/s. 64 kb/s left coding noise only 8.8 dB under the voice at 4-12 kHz on a
# narrated paragraph; Apple's encoder at 128 kb/s, 22.1 dB (results/AAC_QUALITY.md).
AAC_BITRATE = "128k"


def _run(cmd: list[str], data: bytes | None = None) -> subprocess.CompletedProcess:
    r = subprocess.run(cmd, input=data, capture_output=True)
    if r.returncode != 0:
        raise RuntimeError(f"ffmpeg failed: {r.stderr.decode(errors='replace')[-400:]}")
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


def read_flac(path: Path) -> tuple[np.ndarray, int]:
    r = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries", "stream=sample_rate",
                        "-of", "json", str(path)], capture_output=True, text=True)
    sr = int(json.loads(r.stdout)["streams"][0]["sample_rate"])
    out = _run([ffmpeg_path(), "-hide_banner", "-loglevel", "error", "-i", str(path), "-f", "f32le", "-ac", "1",
                "-ar", str(sr), "pipe:1"]).stdout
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


def encode_m4a(audio: np.ndarray, sr: int, out: Path, *, title: str, album: str, artist: str,
               track: int | None = None) -> float:
    """Loudness normalization to -18 LUFS: measure (EBU R128), apply one linear gain, then a
    peak limiter at -1.5 dBFS (loudnorm's dynamic mode drifted 1.2 dB on wide-range input).
    AAC 128 kb/s mono (`aac_encoder`)."""
    raw = np.ascontiguousarray(audio, dtype="<f4").tobytes()
    head = [ffmpeg_path(), "-hide_banner", "-nostats", "-f", "f32le", "-ar", str(sr), "-ac", "1", "-i", "pipe:0"]
    first = subprocess.run(head + ["-af", f"loudnorm={LOUDNORM}:print_format=json", "-f", "null", "-"],
                           input=raw, capture_output=True)
    stats = json.loads(re.findall(r"\{[^{}]*\"input_i\"[^{}]*\}", first.stderr.decode(errors="replace"))[-1])
    integrated = float(stats["input_i"])
    gain_db = 0.0 if integrated < -70 else max(-30.0, min(30.0, TARGET_LUFS - integrated))
    chain = f"volume={gain_db:.2f}dB,alimiter=limit={10 ** (PEAK_DB / 20):.4f}:attack=5:release=50:level=disabled"
    out = Path(out)
    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = out.with_name(out.stem + ".tmp" + out.suffix)
    meta = ["-metadata", f"title={title}", "-metadata", f"album={album}", "-metadata", f"artist={artist}",
            "-metadata", "genre=Audiobook"]
    if track is not None:
        meta += ["-metadata", f"track={track}"]
    _run(head + ["-af", chain, "-ar", str(sr), "-c:a", aac_encoder(), "-b:a", AAC_BITRATE, "-ac", "1",
                 *meta, "-movflags", "+faststart", "-f", "mp4", "-y", str(tmp)], raw)
    tmp.replace(out)
    return round(len(audio) / sr, 3)


def _ffmeta_escape(text: str) -> str:
    return re.sub(r"([=;#\\\n])", r"\\\1", text)


def build_m4b(chapters: list[tuple[Path, str]], out: Path, *, title: str, author: str,
              cover: bytes | None = None, comment: str | None = None) -> Path:
    out = Path(out)
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = Path(tmpdir)
        listing = tmp / "list.txt"
        listing.write_text("".join(f"file '{str(p).replace(chr(39), chr(39) + chr(92) + chr(39) + chr(39))}'\n"
                                   for p, _ in chapters))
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
        meta.write_text("\n".join(lines) + "\n")
        cmd = [ffmpeg_path(), "-hide_banner", "-loglevel", "error", "-y", "-f", "concat", "-safe", "0",
               "-i", str(listing), "-i", str(meta)]
        maps = ["-map", "0:a", "-map_metadata", "1", "-map_chapters", "1"]
        if cover:
            cover_path = tmp / "cover.img"
            cover_path.write_bytes(cover)
            cmd += ["-i", str(cover_path)]
            maps += ["-map", "2:v", "-c:v", "copy", "-disposition:v:0", "attached_pic"]
        partial = out.with_name(out.stem + ".tmp.m4b")
        _run(cmd + maps + ["-c:a", "copy", "-movflags", "+faststart", "-f", "mp4", str(partial)])
        partial.replace(out)
    return out
