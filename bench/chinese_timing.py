"""How well the forced aligner times Chinese: how much of the text gets a time, and whether the
times agree with the audio. Read-only on the Studio store; prints and saves numbers, never text.

    .venv/bin/python bench/chinese_timing.py --job JOB_ID [--units 20] [--dry-run]

The check against the audio needs no second model. Narration is quiet between sentences, so at each
sentence end inside a unit the middle of the gap the aligner reports (last character's end to the
next one's start) should fall in, or within TOLERANCE_S of, a real silence of at least SILENCE_S.
`shifted` repeats it with every time moved by 1.5 s: what agreement by chance looks like.

Run it with the queue held (`lectern studio queue`), and not while Zotero is reading.
"""

from __future__ import annotations

import os

os.environ.setdefault("HF_HUB_OFFLINE", "1")          # pinned weights only (invariant 5)
os.environ.setdefault("HF_HUB_DISABLE_TELEMETRY", "1")

import argparse
import json
import statistics
import sys
import time
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
from align_cost import STORE, pick, read_json, running_jobs  # noqa: E402

from lectern.config import load_settings  # noqa: E402
from lectern.studio.align import Aligner, word_spans  # noqa: E402
from lectern.studio.assemble import read_flac  # noqa: E402
from lectern.studio.cues import Cue  # noqa: E402
from lectern.studio.pipelines import render_units  # noqa: E402
from lectern.studio.textmodel import Book  # noqa: E402

ENDS = "。！？!?."
SILENCE_S, TOLERANCE_S, FRAME_S = 0.12, 0.10, 0.01


def silences(audio: np.ndarray, sr: int) -> list[tuple[float, float]]:
    """Stretches of at least SILENCE_S more than 35 dB under the unit's loud parts (95th percentile)."""
    n = max(1, int(sr * FRAME_S))
    frames = audio[: len(audio) // n * n].reshape(-1, n)
    level = 20 * np.log10(np.sqrt((frames ** 2).mean(axis=1)) + 1e-9)
    quiet = level < np.percentile(level, 95) - 35
    out, start = [], None
    for i, q in enumerate([*quiet, False]):
        if q and start is None:
            start = i
        elif not q and start is not None:
            if (i - start) * FRAME_S >= SILENCE_S:
                out.append((start * FRAME_S, i * FRAME_S))
            start = None
    return out


def boundaries(text: str, words: list[dict]) -> list[tuple[float, float]]:
    """(end of the last word, start of the next) at each sentence end inside the text."""
    return [(a["t1"], b["t0"]) for a, b in zip(words, words[1:])
            if any(c in ENDS for c in text[a["end"] - 1:b["start"]])]


def agree(gaps: list[tuple[float, float]], quiet: list[tuple[float, float]], shift: float = 0.0) -> int:
    return sum(any(lo - TOLERANCE_S <= (a + b) / 2 + shift <= hi + TOLERANCE_S for lo, hi in quiet) for a, b in gaps)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--store", type=Path, default=STORE)
    ap.add_argument("--job", required=True)
    ap.add_argument("--units", type=int, default=20)
    ap.add_argument("--min-chars", type=int, default=60, help="skip shorter units (headings, one-liners)")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--force", action="store_true")
    ap.add_argument("--out", type=Path)
    args = ap.parse_args()

    job_dir = args.store / "jobs" / args.job
    state = read_json(job_dir / "state.json")
    book = Book.from_json(read_json(args.store / "books" / state["book_id"] / "book.json"))
    saved = read_json(job_dir / "cues.json") if (job_dir / "cues.json").exists() else {}
    cues = {pid: [Cue.from_json(x) for x in v] for pid, v in (saved.get("cues") or {}).items()}
    units = []
    for folder in sorted((job_dir / "units").iterdir()):
        try:
            section = book.section(folder.name)
        except KeyError:
            continue
        units += [(u, folder) for u in render_units(section, cues, state["payload"].get("settings"))
                  if len(u.plain_text) >= args.min_chars and (folder / f"{u.file_stem}.flac").exists()]
    chosen = pick(units, args.units)
    print(f"{args.job}: {len(units)} units of at least {args.min_chars} characters; measuring {len(chosen)}")
    busy = running_jobs(args.store)
    if args.dry_run:
        return
    if busy and not args.force:
        sys.exit("Not measuring while a Studio job runs (--force to override).")

    studio = load_settings().studio
    aligner = Aligner(studio["aligner_repo"], studio["aligner_revision"])
    expected = timed = zero = gaps_n = hits = chance = 0
    lengths, seconds, audio_s = [], 0.0, 0.0
    for u, folder in chosen:
        audio, sr = read_flac(folder / f"{u.file_stem}.flac")
        audio = np.asarray(audio, dtype=np.float32)
        t = time.perf_counter()
        words = aligner.align(audio, sr, u.plain_text, book.language)
        seconds += time.perf_counter() - t
        audio_s += len(audio) / sr
        expected += len(word_spans(u.plain_text))
        timed += len(words)
        lengths += [w["t1"] - w["t0"] for w in words]
        zero += sum(w["t1"] <= w["t0"] for w in words)
        quiet, gaps = silences(audio, sr), boundaries(u.plain_text, words)
        gaps_n += len(gaps)
        hits += agree(gaps, quiet)
        chance += agree(gaps, quiet, 1.5)
    aligner.unload()
    result = {
        "job_id": args.job, "language_tag": book.language, "units": len(chosen), "audio_s": round(audio_s, 1),
        "words_or_characters": expected, "timed": timed, "timed_share": round(timed / max(1, expected), 4),
        "length_s_median": round(statistics.median(lengths), 3) if lengths else None,
        "length_s_p95": round(float(np.percentile(lengths, 95)), 3) if lengths else None,
        "zero_length_share": round(zero / max(1, timed), 4),
        "sentence_ends": gaps_n, "in_a_silence": round(hits / max(1, gaps_n), 3),
        "in_a_silence_shifted_1.5s": round(chance / max(1, gaps_n), 3),
        "align_s_per_audio_minute": round(60 * seconds / max(1e-9, audio_s), 2),
    }
    print(json.dumps(result, indent=2))
    if args.out:
        args.out.write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
