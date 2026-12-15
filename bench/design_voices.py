"""Superseded by `lectern voices design` (src/lectern/voices_cli.py), which adds Qwen VoiceDesign descriptions,
pitch measures, a listening page and `lectern voices add`. Kept for the record of how voices 2008/2009/2005 were made.

Create new synthetic Drama 3 reference voices at the codec's full 44.1 kHz.

Each seed yields a no-reference take in which Drama 3 picks the voice itself. A take is kept
only if Whisper's transcript matches the passage exactly (a reference needs an exact
transcript); pace and loudness are reported to help choose. Candidates are written to
voices/drama3-candidates/ (git-ignored, private) for listening.

  .venv/bin/python bench/design_voices.py --seeds 12
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

import httpx
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
sys.path.insert(0, str(ROOT / "bench"))
from lectern.config import load_settings  # noqa: E402
from analyze import wer  # noqa: E402


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--seeds", type=int, default=12)
    ap.add_argument("--first-seed", type=int, default=2000)
    ap.add_argument("--text-file", type=Path, default=ROOT / "voices/narrator.txt")
    ap.add_argument("--out", type=Path, default=ROOT / "voices/drama3-candidates")
    a = ap.parse_args()
    text = a.text_file.read_text().strip()
    words = len(text.split())
    s = load_settings()
    client = httpx.Client(base_url=f"http://{s.server['host']}:{s.server['port']}",
                          headers={"Authorization": "Bearer " + s.token_file.read_text().strip()}, timeout=900)
    a.out.mkdir(parents=True, exist_ok=True)
    a.out.chmod(0o700)
    from mlx_audio.audio_io import read
    from mlx_audio.stt.utils import load_model

    asr = load_model("mlx-community/whisper-large-v3-turbo-asr-fp16")
    rows = []
    for seed in range(a.first_seed, a.first_seed + a.seeds):
        r = client.post("/admin/design-voice", json={"text": text, "seed": seed})
        r.raise_for_status()
        path = a.out / f"seed{seed}.wav"
        path.write_bytes(r.content)
        path.chmod(0o600)
        audio, sr = read(str(path))
        audio = np.asarray(audio, dtype=np.float32).reshape(-1)
        hyp = asr.generate(str(path), language="en").text.strip()
        frames = len(audio) // int(sr * 0.02)
        db = 20 * np.log10(np.sqrt(np.mean(audio[: frames * int(sr * 0.02)].reshape(frames, -1) ** 2, axis=1)) + 1e-10)
        row = {"seed": seed, "file": path.name, "sample_rate": sr, "seconds": round(len(audio) / sr, 2),
               "wpm": round(words / (len(audio) / sr) * 60), "rms_dbfs": round(float(20 * np.log10(np.sqrt(np.mean(audio**2)) + 1e-10)), 1),
               "peak": round(float(np.max(np.abs(audio))), 3), "silence_pct": round(float(np.mean(db < db.max() - 40)) * 100),
               "wer": round(wer(text, hyp), 3), "asr": hyp}
        row["usable"] = row["wer"] == 0 and 120 <= row["wpm"] <= 185 and row["peak"] < 0.999
        rows.append(row)
        print(json.dumps({k: v for k, v in row.items() if k != "asr"}), flush=True)
        if not row["usable"]:
            path.rename(path.with_name(f"rejected-{path.name}"))
    (a.out / "candidates.json").write_text(json.dumps({"text": text, "candidates": rows}, indent=1))
    print(f"{sum(r['usable'] for r in rows)} usable of {len(rows)} -> {a.out}")


if __name__ == "__main__":
    main()
