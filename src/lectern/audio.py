"""Post-processing and encoding of synthesized audio."""

from __future__ import annotations

import io
import shutil
import subprocess

import numpy as np

from .text_units import HAN

FORMATS = {
    # OpenAI's response_format values -> content type
    "mp3": "audio/mpeg",
    "opus": "audio/ogg",
    "aac": "audio/aac",
    "flac": "audio/flac",
    "wav": "audio/wav",
    "pcm": "audio/pcm",  # raw 24 kHz signed 16-bit little-endian mono, as OpenAI documents
}
SPEED_MIN, SPEED_MAX = 0.25, 4.0


def ffmpeg_path() -> str:
    path = shutil.which("ffmpeg") or "/opt/homebrew/bin/ffmpeg"
    return path


def trim_bounds(audio: np.ndarray, sr: int, lead_pad_ms: float, tail_pad_ms: float) -> tuple[int, int]:
    """The [start, end) sample range `trim_silence` keeps."""
    frame = max(1, int(sr * 0.01))
    n = len(audio) // frame
    if n < 3:
        return 0, len(audio)
    energy = np.sqrt(np.mean(audio[: n * frame].reshape(n, frame) ** 2, axis=1))
    db = 20 * np.log10(energy + 1e-10)
    threshold = max(float(db.max()) - 45.0, -60.0)
    voiced = np.nonzero(db > threshold)[0]
    if voiced.size == 0:
        return 0, len(audio)
    start = max(0, voiced[0] * frame - int(sr * lead_pad_ms / 1000))
    end = min(len(audio), (voiced[-1] + 1) * frame + int(sr * tail_pad_ms / 1000))
    return int(start), int(end)


def trim_silence(audio: np.ndarray, sr: int, lead_pad_ms: float, tail_pad_ms: float) -> np.ndarray:
    """Cut leading/trailing silence down to small pads. OpenReader inserts its
    own (user-set) pauses between sentences, so model silence would stack."""
    start, end = trim_bounds(audio, sr, lead_pad_ms, tail_pad_ms)
    return audio[start:end]


def apply_gain(audio: np.ndarray, gain_db: float, peak_limit: float) -> np.ndarray:
    if gain_db:
        audio = audio * (10 ** (gain_db / 20))
    peak = float(np.max(np.abs(audio))) if audio.size else 0.0
    if peak > peak_limit:
        audio = audio * (peak_limit / peak)
    return audio.astype(np.float32, copy=False)


def plausibility(audio: np.ndarray, sr: int, text: str) -> str | None:
    """None if the audio length and level are plausible for the text, else why not.
    Catches run-away autoregressive generation (long silence or babble up to the
    token cap) and truncated output."""
    if audio.size == 0 or not np.all(np.isfinite(audio)):
        return "empty or non-finite audio"
    seconds = audio.size / sr
    chars = len(text.strip())
    # Allow up to half a second per Mandarin syllable, including pauses.
    han = len(HAN.findall(text))
    if seconds > 3.0 + 0.2 * (chars - han) + 0.5 * han:
        return f"{seconds:.1f}s of audio for {chars} characters (too long)"
    if seconds < 0.02 * chars:  # faster than ~50 characters per second
        return f"{seconds:.1f}s of audio for {chars} characters (too short)"
    rms_db = 20 * np.log10(np.sqrt(np.mean(audio**2)) + 1e-10)
    if rms_db < -55:
        return f"near-silent audio ({rms_db:.0f} dBFS)"
    return None


def _atempo_chain(speed: float) -> str:
    factors = []
    while speed > 2.0:
        factors.append(2.0)
        speed /= 2.0
    while speed < 0.5:
        factors.append(0.5)
        speed /= 0.5
    factors.append(speed)
    return ",".join(f"atempo={f:.6f}" for f in factors)


def encode(audio: np.ndarray, sr: int, fmt: str, *, speed: float = 1.0, mp3_bitrate: str = "128k") -> bytes:
    """Encode mono float32 audio. Speed (pitch-preserving, ffmpeg atempo) is only
    applied when a client asks for it; OpenReader never does, it time-stretches
    on playback itself."""
    if fmt not in FORMATS:
        raise ValueError(f"unsupported response_format {fmt!r}")
    if fmt == "wav" and speed == 1.0:
        from mlx_audio.audio_io import write

        buf = io.BytesIO()
        write(buf, audio, sr, format="wav")
        return buf.getvalue()

    cmd = [ffmpeg_path(), "-hide_banner", "-loglevel", "error", "-f", "f32le", "-ar", str(sr), "-ac", "1", "-i", "pipe:0"]
    if speed != 1.0:
        cmd += ["-af", _atempo_chain(speed)]
    cmd += ["-map_metadata", "-1"]
    if fmt == "mp3":
        cmd += ["-c:a", "libmp3lame", "-b:a", mp3_bitrate, "-id3v2_version", "0", "-f", "mp3"]
    elif fmt == "opus":
        cmd += ["-c:a", "libopus", "-b:a", "64k", "-f", "ogg"]
    elif fmt == "aac":
        cmd += ["-c:a", "aac", "-b:a", "128k", "-f", "adts"]
    elif fmt == "flac":
        cmd += ["-c:a", "flac", "-f", "flac"]
    elif fmt == "wav":
        cmd += ["-c:a", "pcm_s16le", "-f", "wav"]
    elif fmt == "pcm":
        cmd += ["-ar", "24000", "-c:a", "pcm_s16le", "-f", "s16le"]
    cmd.append("pipe:1")
    result = subprocess.run(cmd, input=np.ascontiguousarray(audio, dtype="<f4").tobytes(), capture_output=True)
    if result.returncode != 0 or not result.stdout:
        raise RuntimeError(f"ffmpeg failed ({fmt}): {result.stderr.decode(errors='replace')[:300]}")
    return result.stdout
