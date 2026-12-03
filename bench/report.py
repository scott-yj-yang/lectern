"""Render measured tables (Markdown) from raw.json (+ analysis.json, normalization.json).

  .venv/bin/python bench/report.py results/bench-YYYYMMDD > results/bench-YYYYMMDD/tables.md
"""

from __future__ import annotations

import json
import sys
from pathlib import Path


def f(v, nd=2, unit=""):
    if v is None:
        return "unmeasured"
    if isinstance(v, float):
        return f"{v:.{nd}f}{unit}"
    return f"{v}{unit}"


def main(out: Path) -> None:
    raw = json.loads((out / "raw.json").read_text())
    ana = json.loads((out / "analysis.json").read_text())["summary"] if (out / "analysis.json").exists() else {}
    voices = raw["voices"]
    p = print

    p("### Latency and speed (warm, sequential, cache bypassed)\n")
    p("| Voice | Model | n | errors | sentence p50 / p95 (s) | all items p50 / p95 (s) | RTF p50 / p95 | throughput RTF |")
    p("|---|---|---|---|---|---|---|---|")
    for v, d in voices.items():
        w = d.get("warm", {})
        p(f"| `{v}` | {d['model']} | {w.get('n')} | {w.get('errors')} | {f(w.get('sentence_latency_p50_s'))} / {f(w.get('sentence_latency_p95_s'))} "
          f"| {f(w.get('latency_p50_s'))} / {f(w.get('latency_p95_s'))} | {f(w.get('rtf_p50'), 3)} / {f(w.get('rtf_p95'), 3)} | {f(w.get('throughput_rtf'), 3)} |")

    p("\n### Load, memory, cache, burst\n")
    p("| Voice | reload from page cache (s) | resident (GB) | reload + first synthesis (s) | peak MLX during warm run (GB) | cache hit p50 / p95 (ms) | 3-request burst: max latency (s) |")
    p("|---|---|---|---|---|---|---|")
    for v, d in voices.items():
        c, k, b = d.get("cold", {}), d.get("cache", {}), d.get("burst", {})
        p(f"| `{v}` | {f(c.get('load_s'), 1)} | {f(c.get('resident_gb'), 1)} | {f(c.get('load_plus_first_synthesis_s'), 1)} | {f(d.get('peak_mlx_gb_during_warm'), 1)} "
          f"| {f(k.get('p50_ms'), 1)} / {f(k.get('p95_ms'), 1)} | {f(b.get('max_latency_s'), 1)} |")

    p("\n### Continuous reading simulation (25 sentences; prefetch 5 ahead, 2 at once; 200 ms pauses)\n")
    p("| Voice | speed | start-up (s) | stalls | total stall (s) | longest stall (s) | wall / ideal listening (s) | errors |")
    p("|---|---|---|---|---|---|---|---|")
    for v, d in voices.items():
        for s in d.get("sequence", []):
            p(f"| `{v}` | {s['speed']}× | {s['startup_s']} | {s['stalls']} | {s['stall_total_s']} | {f(s['max_stall_s'], 2)} | {s['wall_s']} / {s['ideal_listening_s']} | {s['errors']} |")

    if ana:
        p("\n### Text fidelity and voice stability (ASR / speaker-encoder proxies)\n")
        p("| Voice | clips | WER prose mean / median | term recall | clips WER>20% | speaker sim to centroid mean / min | sim to narrator ref | loudness dBFS (sd) | words/min (sd) |")
        p("|---|---|---|---|---|---|---|---|---|")
        for v, a in ana.items():
            p(f"| `{v}` | {a['clips']} | {a['wer_prose_mean']:.3f} / {a['wer_prose_median']:.3f} | {a['term_recall']:.3f} | {a['clips_wer_over_20pct']} "
              f"| {a['speaker_sim_to_centroid_mean']:.3f} / {a['speaker_sim_to_centroid_min']:.3f} | {a['speaker_sim_to_reference_mean']:.3f} "
              f"| {a['rms_dbfs_mean']:.1f} ({a['rms_dbfs_sd']:.1f}) | {f(a['words_per_minute_mean'], 0)} ({f(a['words_per_minute_sd'], 0)}) |")
        p("\nTerms the ASR did not find at least once: ")
        for v, a in ana.items():
            p(f"- `{v}`: {', '.join(a['frequently_missed_terms']) or 'none'}")

    mon = raw.get("monitor", {})
    if mon:
        p(f"\n### System memory during the whole run\n\n{mon['samples']} samples every 2 s: max MLX active {mon['max_mlx_active_gb']} GB, "
          f"min macOS-available {mon['min_available_gb']} GB, max swap used {mon['max_swap_gb']} GB, pressure levels seen: {', '.join(mon['pressure_levels'])}.")
        series = mon.get("series", [])
        both = [x for x in series if "drama3-bf16" in x["loaded"] and "qwen-customvoice" in x["loaded"]]
        if both:
            p(f"While Drama 3 BF16 and Qwen were both resident ({len(both)} samples): min available {min(x['available_gb'] for x in both)} GB, "
              f"max swap {max(x['swap_gb'] for x in both)} GB, pressure {sorted({x['pressure'] for x in both})}.")

    norm = out.parent / "normalization.json"
    if norm.exists():
        p("\n### Normalization A/B (expected spoken words found by ASR)\n")
        p("| Voice | normalization off | normalization on |\n|---|---|---|")
        s = json.loads(norm.read_text())["summary"]
        for v in sorted({k.split("/")[0] for k in s}):
            p(f"| `{v}` | {s.get(v + '/off')} | {s.get(v + '/on')} |")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
