"""What word timings would cost a render: the forced aligner's seconds per unit against the
seconds Drama 3 took to narrate the same unit (`gen_s` in the unit's meta), measured on a
render's stored units. Read-only on the Studio store: nothing there is written.

    .venv/bin/python bench/align_cost.py --dry-run                  # what would be measured; loads no model
    .venv/bin/python bench/align_cost.py                            # newest render, up to 60 units
    .venv/bin/python bench/align_cost.py --job j_20261208_114225_937d --sections s03 s05 --limit 0

Run it while the GPU is otherwise idle: no render or take running (`atts studio jobs`) and no
Zotero reading. It refuses to measure while a Studio job is running (--force overrides).

The aligner sees exactly what a render would give it (the unit's stored, trimmed audio and its
plain text, as `narrate_unit(..., align=True)` does). Its first call also loads the model; that
load is reported on its own (a render loads it once). Writes
results/align-cost-YYYYMMDD-HHMM/{summary.json, units.csv}: unit keys and numbers, never text.

Decision rule (docs/superpowers/specs/2026-12-08-reader-design.md, Service item 3): renders align
as they go (`studio.align_renders = true`) only if it adds <= 5 % to render time.
"""

from __future__ import annotations

import os

os.environ.setdefault("HF_HUB_OFFLINE", "1")          # pinned weights only (invariant 5)
os.environ.setdefault("HF_HUB_DISABLE_TELEMETRY", "1")

import argparse
import csv
import json
import statistics
import sys
import time
from pathlib import Path

from academic_tts.config import PROJECT_ROOT, load_settings
from academic_tts.studio.assemble import read_flac
from academic_tts.studio.cues import Cue
from academic_tts.studio.pipelines import NARRATE_OVERHEAD, render_units
from academic_tts.studio.textmodel import Book

STORE = Path.home() / "Library/Application Support/academic-tts/studio"
THRESHOLD = 0.05


def read_json(path: Path):
    return json.loads(path.read_text())


def running_jobs(store: Path) -> list[str]:
    out = []
    for state in sorted((store / "jobs").glob("*/state.json")):
        s = read_json(state)
        if s.get("status") in ("running", "waiting"):
            out.append(f"{s['id']} ({s['kind']}, {s['status']})")
    return out


def newest_render(store: Path) -> dict:
    states = [read_json(p) for p in (store / "jobs").glob("*/state.json")]
    renders = [s for s in states if s.get("kind") == "render"
               and any(c.get("status") == "done" for c in s.get("chapters", []))]
    if not renders:
        sys.exit("No render with a finished chapter in the store.")
    return max(renders, key=lambda s: s["created_at"])


def pick(items: list, limit: int) -> list:
    """`limit` items spread evenly over the list (all of them when limit is 0)."""
    if not limit or limit >= len(items):
        return items
    step = len(items) / limit
    return [items[int(i * step)] for i in range(limit)]


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--store", type=Path, default=STORE, help="Studio data folder (read only)")
    ap.add_argument("--job", help="render job id (default: the newest render with a finished chapter)")
    ap.add_argument("--sections", nargs="*", help="chapters to measure (default: the job's finished chapters)")
    ap.add_argument("--limit", type=int, default=60, help="units to measure, spread over the chapters (0 = all)")
    ap.add_argument("--warmup", type=int, default=1, help="extra units aligned first and not counted")
    ap.add_argument("--out", type=Path, default=PROJECT_ROOT / "results", help="results folder")
    ap.add_argument("--dry-run", action="store_true", help="list what would be measured; load no model")
    ap.add_argument("--force", action="store_true", help="measure even while a Studio job is running")
    args = ap.parse_args()

    store = args.store
    state = read_json(store / "jobs" / args.job / "state.json") if args.job else newest_render(store)
    done = [c["section_id"] for c in state.get("chapters", []) if c.get("status") == "done"]
    sections = args.sections or done
    if not set(sections) <= set(done):
        sys.exit(f"Not finished in {state['id']}: {', '.join(sorted(set(sections) - set(done)))}")
    book = Book.from_json(read_json(store / "books" / state["book_id"] / "book.json"))
    saved = read_json(store / "jobs" / state["id"] / "cues.json") if (store / "jobs" / state["id"] / "cues.json").exists() else {}
    cues = {pid: [Cue.from_json(x) for x in v] for pid, v in (saved.get("cues") or {}).items()}

    units = []          # (unit, its folder, its meta)
    for sid in sections:
        units_dir = store / "jobs" / state["id"] / "units" / sid
        for u in render_units(book.section(sid), cues, state["payload"].get("settings")):
            meta_path = units_dir / f"{u.file_stem}.json"
            if u.plain_text.strip() and meta_path.exists() and (units_dir / f"{u.file_stem}.flac").exists():
                units.append((u, units_dir, read_json(meta_path)))
    measured = pick(units, args.limit)
    warm = [x for x in units if x not in measured][: args.warmup] or measured[: args.warmup]
    gen_s = sum(m.get("gen_s", 0.0) for _, _, m in measured)
    audio_s = sum(m.get("duration_s", 0.0) for _, _, m in measured)
    print(f"job {state['id']} ({book.title}), chapters {', '.join(sections)}: {len(units)} units; "
          f"measuring {len(measured)} ({audio_s / 60:.1f} min of audio, narrated in {gen_s / 60:.1f} min), "
          f"warm-up {len(warm)}")
    busy = running_jobs(store)
    if busy:
        print("Studio jobs running now: " + "; ".join(busy))
    if args.dry_run:
        return
    if busy and not args.force:
        sys.exit("Not measuring while a Studio job runs: it would slow it and skew the numbers (--force to override).")

    from academic_tts.studio.align import Aligner

    studio = load_settings().studio
    aligner = Aligner(studio["aligner_repo"], studio["aligner_revision"])
    t0 = time.perf_counter()
    for u, units_dir, _meta in warm:
        audio, sr = read_flac(units_dir / f"{u.file_stem}.flac")
        aligner.align(audio, sr, u.plain_text, book.language)
    load_and_warmup_s = time.perf_counter() - t0

    rows = []
    for i, (u, units_dir, meta) in enumerate(measured, 1):
        audio, sr = read_flac(units_dir / f"{u.file_stem}.flac")
        t = time.perf_counter()
        words = aligner.align(audio, sr, u.plain_text, book.language)
        align_s = time.perf_counter() - t
        rows.append({"unit": u.key, "kind": u.kind, "words": len(u.plain_text.split()), "timed_words": len(words),
                     "audio_s": round(len(audio) / sr, 3), "gen_s": meta.get("gen_s"), "align_s": round(align_s, 3),
                     "align_over_gen": round(align_s / meta["gen_s"], 4) if meta.get("gen_s") else None})
        print(f"  {i:3d}/{len(measured)} {u.key:16s} audio {rows[-1]['audio_s']:6.1f} s  narrate {meta.get('gen_s') or 0:6.1f} s"
              f"  align {align_s:5.2f} s")
    peak_gb = None
    try:
        import mlx.core as mx

        peak_gb = round(mx.get_peak_memory() / 1e9, 2)
    except Exception:  # noqa: BLE001 - informational only
        pass
    aligner.unload()

    timed = [r for r in rows if r["gen_s"]]
    total_align = sum(r["align_s"] for r in timed)
    total_gen = sum(r["gen_s"] for r in timed)
    share_gen = total_align / total_gen if total_gen else float("nan")
    share_render = total_align / (total_gen * NARRATE_OVERHEAD) if total_gen else float("nan")
    summary = {
        "job_id": state["id"], "sections": sections, "units": len(rows), "warmup_units": len(warm),
        "aligner": f"{studio['aligner_repo']}@{studio['aligner_revision']}",
        "load_and_warmup_s": round(load_and_warmup_s, 2), "peak_mlx_gb": peak_gb,
        "audio_s": round(sum(r["audio_s"] for r in rows), 1), "gen_s": round(total_gen, 1),
        "align_s": round(total_align, 2),
        "align_s_per_unit_median": round(statistics.median(r["align_s"] for r in rows), 3) if rows else None,
        "align_rtf": round(total_align / max(1e-9, sum(r["audio_s"] for r in rows)), 4),
        "align_over_gen": round(share_gen, 4),
        "align_over_render_wall": round(share_render, 4),
        "narrate_overhead": NARRATE_OVERHEAD, "threshold": THRESHOLD,
        "verdict": "align_renders = true" if share_render <= THRESHOLD else "align_renders = false (align on demand)",
        "measured_at": time.strftime("%Y-%m-%d %H:%M"),
    }
    out = args.out / f"align-cost-{time.strftime('%Y%m%d-%H%M')}"
    out.mkdir(parents=True, exist_ok=True)
    (out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    with open(out / "units.csv", "w", newline="") as fh:
        writer = csv.DictWriter(fh, fieldnames=list(rows[0]) if rows else ["unit"])
        writer.writeheader()
        writer.writerows(rows)
    print(f"\naligner: {summary['align_s']} s over {len(rows)} units (median {summary['align_s_per_unit_median']} s/unit, "
          f"RTF {summary['align_rtf']}); narration of the same units: {summary['gen_s']} s")
    print(f"adds {share_gen:.1%} to synthesis time, ~{share_render:.1%} to render wall time "
          f"(x{NARRATE_OVERHEAD} overhead); model load + warm-up {summary['load_and_warmup_s']} s once per render")
    print(f"-> {summary['verdict']}   (threshold {THRESHOLD:.0%}; written to {out})")


if __name__ == "__main__":
    main()
