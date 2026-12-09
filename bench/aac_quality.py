"""Coding noise of chapter encodings against Drama 3's lossless output (results/AAC_QUALITY.md).

    uv run python bench/aac_quality.py UNIT.flac [OUT_DIR]

UNIT.flac: one narrated unit from a render (jobs/<render>/units/<section>/*.flac). Each encoding gets
the chapters' loudness chain (one gain to -18 LUFS, limiter at -1.5 dBFS) and is compared with the same
chain written losslessly: SNR over the whole band and over 4-12 kHz (where breath and sibilance sit),
the energy above 13 kHz, and the size. SNR compares waveforms; AAC hides noise where hearing masks it,
so these numbers rank encodings, they do not measure audibility (listen to the clips).
Prints numbers only (no text from the book)."""
from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))
from lectern.studio import assemble as A  # noqa: E402

ENCODINGS = {"aac-64k": ["-c:a", "aac", "-b:a", "64k"], "aac_at-64k": ["-c:a", "aac_at", "-b:a", "64k"],
             "aac-128k": ["-c:a", "aac", "-b:a", "128k"], "aac_at-128k": ["-c:a", "aac_at", "-b:a", "128k"]}


def decode(path: Path, sr: int) -> np.ndarray:
    out = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-f", "f32le", "-ac", "1", "-ar", str(sr), "pipe:1"],
                         capture_output=True, check=True).stdout
    return np.frombuffer(out, "<f4")


def band_energy(x: np.ndarray, sr: int, lo: float, hi: float) -> float:
    spec = np.abs(np.fft.rfft(x)) ** 2
    f = np.fft.rfftfreq(len(x), 1 / sr)
    return float(spec[(f >= lo) & (f < hi)].sum())


def main() -> None:
    unit, out = Path(sys.argv[1]), Path(sys.argv[2] if len(sys.argv) > 2 else "aac_quality_out")
    out.mkdir(parents=True, exist_ok=True)
    audio, sr = A.read_flac(unit)
    raw = audio.astype("<f4").tobytes()
    head = ["ffmpeg", "-v", "error", "-f", "f32le", "-ar", str(sr), "-ac", "1", "-i", "pipe:0"]
    meas = subprocess.run(head[:2] + ["info"] + head[3:] + ["-af", f"loudnorm={A.LOUDNORM}:print_format=json", "-f", "null", "-"],
                          input=raw, capture_output=True)
    stats = json.loads(re.findall(r"\{[^{}]*\"input_i\"[^{}]*\}", meas.stderr.decode())[-1])
    gain = A.TARGET_LUFS - float(stats["input_i"])
    chain = f"volume={gain:.2f}dB,alimiter=limit={10 ** (A.PEAK_DB / 20):.4f}:attack=5:release=50:level=disabled"
    ref_path = out / "lossless.flac"
    subprocess.run(head + ["-af", chain, "-c:a", "flac", "-y", str(ref_path)], input=raw, check=True)
    ref = decode(ref_path, sr)
    print(f"unit: {len(audio) / sr:.1f} s at {sr} Hz; gain {gain:+.1f} dB")
    print(f"{'encoding':12s} {'kB':>6s} {'SNR dB':>7s} {'4-12k':>6s} {'>13k dB':>8s}")
    for name, args in ENCODINGS.items():
        path = out / f"{name}.m4a"
        if subprocess.run(head + ["-af", chain, *args, "-y", str(path)], input=raw).returncode != 0:
            print(f"{name:12s} (encoder not available)")
            continue
        x = decode(path, sr)
        n = min(len(x), len(ref))
        r, y = ref[:n], x[:n]
        e = r - (np.dot(r, y) / np.dot(y, y)) * y
        snr = 10 * np.log10(np.sum(r ** 2) / np.sum(e ** 2))
        snr_band = 10 * np.log10(band_energy(r, sr, 4000, 12000) / band_energy(e, sr, 4000, 12000))
        high = 10 * np.log10(band_energy(y, sr, 13000, sr / 2) / band_energy(y, sr, 0, sr / 2) + 1e-20)
        print(f"{name:12s} {path.stat().st_size // 1024:6d} {snr:7.1f} {snr_band:6.1f} {high:8.1f}")


if __name__ == "__main__":
    main()
