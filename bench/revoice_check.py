"""Is re-voicing a Qwen VoiceDesign take worth it? (spec 2026-12-15-voice-design-design.md, "Checking that re-voicing
is worth it").

For 3 Qwen voices, the same 2 fixed texts are cloned by Drama 3 at 3 fixed seeds from
  (a) the 24 kHz Qwen take (`q<n>-src.wav`) and
  (b) the re-voiced 44.1 kHz take (`q<n>.wav`);
only the reference differs. Measured per take: the 12–16 kHz energy (dB relative to the whole) and the median F0's
drift from the Qwen source, in percent. Rule: re-voicing stays the default if (b)'s mean 12–16 kHz energy is not more
than 3 dB below (a)'s and its mean F0 drift is not more than 3 points above.

  .venv/bin/python bench/revoice_check.py [q0001 q0002 q0003] [--folder DIR]
      # default: the first three usable re-voiced Qwen candidates, in the service's voices/candidates

Takes go to voices/candidates/revoice-check/ (git-ignored) to listen to; the table to results/VOICE_DESIGN.md.
"""

from __future__ import annotations

import argparse
import json
import statistics
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
from lectern import voicemaking as vm  # noqa: E402
from lectern.config import expand_path, load_settings  # noqa: E402
from lectern.voicelab import band_energy_db, median_f0  # noqa: E402
from lectern.voices_cli import HttpService  # noqa: E402

TEXTS = ("The committee met again on Thursday, and by evening the plan had changed twice.",
         "Light from the far shore reached us slowly, bending across the cold water like a question.")
SEEDS = (11, 12, 13)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("ids", nargs="*")
    ap.add_argument("--folder", type=Path, help="the candidates folder the service uses (default: this tree's)")
    a = ap.parse_args()
    settings = load_settings()
    store = vm.CandidateStore(a.folder or expand_path(str(settings.studio.get("voice_candidates_dir")
                                                          or "voices/candidates")))
    qwen = [r for r in store.records.values() if r.get("method") == "qwen" and r.get("status") == "candidate"
            and r.get("language", "english") == "english" and r.get("source") and r.get("file") != r.get("source")]
    ids = a.ids or [r["id"] for r in sorted(qwen, key=lambda r: r["id"])[:3]]
    if len(ids) < 3 and not a.ids:
        raise SystemExit(f"need 3 usable re-voiced Qwen candidates, have {len(ids)}")
    service = HttpService(settings)
    out = store.folder / "revoice-check"
    out.mkdir(mode=0o700, exist_ok=True)
    rows = []
    for cid in ids:
        rec = store.records[cid]
        src_f0, passage = rec["source_measures"]["f0_hz"], vm.passage(rec.get("language", "english"))
        for side, ref in (("a", rec["source"]), ("b", rec["file"])):
            for ti, text in enumerate(TEXTS):
                for seed in SEEDS:
                    data = vm.post_wav(service, "/admin/revoice", {"model": vm.DRAMA, "candidate": ref,
                                                                   "ref_text": passage, "text": text, "seed": seed})
                    vm.write_private(out / f"{cid}-{side}-t{ti + 1}-s{seed}.wav", data)
                    audio, sr = vm.decode_wav(data)
                    f0 = median_f0(audio, sr)
                    rows.append({"id": cid, "side": side, "text": ti + 1, "seed": seed, "sr": sr,
                                 "hf_12_16_db": round(band_energy_db(audio, sr, 12000, 16000), 1),
                                 "f0_hz": round(f0, 1) if f0 else None,
                                 "f0_drift_pct": round(abs(f0 - src_f0) / src_f0 * 100, 1) if f0 and src_f0 else None})
                    print(rows[-1], flush=True)
    side_rows = {s: [r for r in rows if r["side"] == s] for s in "ab"}
    mean = {s: {"hf": statistics.mean(r["hf_12_16_db"] for r in side_rows[s]),
                "drift": statistics.mean(r["f0_drift_pct"] for r in side_rows[s] if r["f0_drift_pct"] is not None)}
            for s in "ab"}
    keep = mean["b"]["hf"] >= mean["a"]["hf"] - 3 and mean["b"]["drift"] <= mean["a"]["drift"] + 3
    md = [f"# Re-voicing check — {time.strftime('%Y-%m-%d %H:%M')}", "",
          f"Qwen voices {', '.join(ids)}; 2 fixed texts × seeds {list(SEEDS)}, cloned by Drama 3 from (a) the 24 kHz "
          "Qwen take and (b) the re-voiced 44.1 kHz take. Only the reference differs.", "",
          "| Reference | takes | mean 12–16 kHz energy | mean F0 drift from the Qwen source |", "|---|---|---|---|"]
    for s, name in (("a", "(a) Qwen take, 24 kHz"), ("b", "(b) re-voiced, 44.1 kHz")):
        md.append(f"| {name} | {len(side_rows[s])} | {mean[s]['hf']:.1f} dB | {mean[s]['drift']:.1f} % |")
    md += ["", "| Voice | source F0 | (a) energy | (b) energy | (a) drift | (b) drift |", "|---|---|---|---|---|---|"]
    for cid in ids:
        per = {s: [r for r in side_rows[s] if r["id"] == cid] for s in "ab"}
        md.append(f"| {cid} | {store.records[cid]['source_measures']['f0_hz']:.0f} Hz | "
                  + " | ".join(f"{statistics.mean(r['hf_12_16_db'] for r in per[s]):.1f} dB" for s in "ab") + " | "
                  + " | ".join(f"{statistics.mean(r['f0_drift_pct'] for r in per[s] if r['f0_drift_pct'] is not None):.1f} %"
                               for s in "ab") + " |")
    md += ["", "Rule (spec): re-voicing stays the default if (b)'s mean energy is not more than 3 dB below (a)'s and its "
           f"mean drift is not more than 3 points above. **{'Re-voicing stays the default.' if keep else '`--no-revoice` should become the default.'}**",
           "", f"One take per text and seed; the takes are in `voices/candidates/revoice-check/` (local only).", ""]
    (ROOT / "results" / "VOICE_DESIGN.md").write_text("\n".join(md) + "\n")
    (ROOT / "results" / "voice-design-revoice-check.json").write_text(json.dumps(rows, indent=1) + "\n")
    print("\n".join(md))


if __name__ == "__main__":
    main()
