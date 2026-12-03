"""Does scientific normalization help? Synthesize symbol-heavy sentences with it off and on,
transcribe with Whisper, and check that the words a careful reader would say are present.
ASR is a proxy: a missing word flags a clip for listening, it does not prove a misreading.

  .venv/bin/python bench/normalization_eval.py --voices qwen-ryan drama3-narrator --out results/normalization.json
"""

from __future__ import annotations

import argparse
import json
import sys
import tempfile
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
sys.path.insert(0, str(ROOT / "bench"))
from academic_tts.config import load_settings  # noqa: E402
from analyze import term_found  # noqa: E402

# Each expected item lists acceptable spoken forms separated by "|".
CASES = [
    ("The membrane time constant τ was 20 ms, and ΔF/F rose by 12 ± 3%.", ["tau", "delta", "plus or minus"]),
    ("We set the learning rate to 3 × 10^-4 and γ = 0.99.", ["to the minus 4|to the negative 4|minus four|negative four", "gamma", "equals|equal to|of 0.99|is 0.99"]),
    ("Neurons were 5 μm apart at 37 °C (p < 0.05).", ["micrometers|micrometres|microns|micrometer", "degrees", "less than"]),
    ("As shown in Fig. 3B and Eq. (4), e.g., for α-synuclein.", ["figure", "equation", "for example", "alpha"]),
    ("The loss is ≤ 0.1 whenever β ≥ 2.", ["less than or equal to", "beta", "greater than or equal to"]),
    ("Recordings lasted 10–20 min with ~40 trials per session.", ["10 to 20", "approximately 40|about 40|around 40|roughly 40"]),
    ("Smith et al. (2020) used MuJoCo to simulate GABAergic circuits.", ["et al", "mujoco|mu jo co|mujo co", "gaba"]),
    ("Accuracy was 1.5e-3 lower, i.e., negligible.", ["to the minus 3|to the negative 3|minus three|negative three", "that is"]),
]


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--voices", nargs="+", default=["qwen-ryan", "drama3-narrator"])
    ap.add_argument("--out", type=Path, default=ROOT / "results/normalization.json")
    a = ap.parse_args()
    s = load_settings()
    client = httpx.Client(base_url=f"http://{s.server['host']}:{s.server['port']}",
                          headers={"Authorization": f"Bearer {s.token_file.read_text().strip()}"}, timeout=600)
    from mlx_audio.stt.utils import load_model

    asr = load_model("mlx-community/whisper-large-v3-turbo-asr-fp16")
    rows = []
    with tempfile.TemporaryDirectory() as tmp:
        for voice in a.voices:
            for i, (text, expected) in enumerate(CASES):
                for mode in ("off", "on"):
                    r = client.post("/v1/audio/speech", json={"model": "academic-tts", "voice": voice, "input": text},
                                    headers={"X-ATTS-Normalize": mode, "X-ATTS-No-Cache": "1"})
                    r.raise_for_status()
                    path = Path(tmp) / f"{voice}-{i}-{mode}.mp3"
                    path.write_bytes(r.content)
                    hyp = asr.generate(str(path), language="en").text.strip()
                    found = [any(term_found(alt, hyp) for alt in t.split('|')) for t in expected]
                    rows.append({"voice": voice, "case": i, "mode": mode, "found": sum(found), "expected": len(expected),
                                 "missing": [t for t, f in zip(expected, found) if not f], "asr": hyp})
                    print(f"{voice} case{i} {mode}: {sum(found)}/{len(expected)}  {hyp}", flush=True)
    summary = {}
    for voice in a.voices:
        for mode in ("off", "on"):
            sel = [r for r in rows if r["voice"] == voice and r["mode"] == mode]
            summary[f"{voice}/{mode}"] = round(sum(r["found"] for r in sel) / sum(r["expected"] for r in sel), 3)
    print(json.dumps(summary, indent=1))
    a.out.write_text(json.dumps({"summary": summary, "rows": rows}, indent=1))


if __name__ == "__main__":
    main()
