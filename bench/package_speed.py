"""Chapter packaging before and after fast packaging (results/PACKAGE_SPEED.md).

    uv run python bench/package_speed.py run --units DIR --mode {before,after} [--workers N] [--reuse] --json OUT
    uv run python bench/package_speed.py report OUT.json [OUT.json ...]

DIR holds a copy of a render's units and package records: `units/<sid>/<sid>.title.flac` and
`<sid>.pNNN-M.flac`, `package/<sid>.json` (its `gaps`: the pause after each unit). Unit order: the
title, then by (NNN, M). Chapter files and the .m4b are written only under `DIR/out-<mode>-<workers>/`
(temporary files in its `tmp/`).

before: master 78b2357's path, frozen below: per unit ffprobe + ffmpeg (float32), concatenated with the
pauses, a `loudnorm` measurement pass and an encode pass, one chapter after another, normal priority.
after: `PackagePool(N)` + `package_chapter_file` (one ffmpeg decode per pass, BS.1770 in-process, nice 10);
`--reuse` passes the records an earlier `after` run saved in its out dir as `previous` (the gain is reused).

Measured: wall time (chapters + .m4b); CPU seconds (getrusage of self + children, minus the probe's and the
sampler's own threads); peak extra RAM (RSS of this process + all its children every 20 ms, minus the
baseline before the run); seconds, LUFS and gain per chapter; .m4b seconds; and a responsiveness probe: a
thread that sleeps 5 ms in a loop and records the overshoot, and times a fixed ~2 ms numpy task every 50 ms,
during the run vs 2 s idle before it (a stand-in for the service's request threads, which share the process
with the packaging pool). The probe and the sampler run in both windows, so only the packaging differs.
`after` then measures each chapter's loudness without the pauses (untimed).
Output: section ids and numbers only. Tags: title = the section id, album and artist = "bench".
"""
from __future__ import annotations

import argparse
import contextlib
import ctypes
import ctypes.util
import functools
import json
import os
import platform
import re
import resource
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

import numpy as np
import psutil

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))
from lectern.audio import ffmpeg_path  # noqa: E402
from lectern.studio.assemble import (LOUDNESS_METHOD, Loudness, audio_encoding, build_m4b,  # noqa: E402
                                     chapter_chunks, chapter_layout, package_chapter_file)
from lectern.studio.packaging import PackagePool  # noqa: E402

PLACEHOLDER = "bench"
PART = re.compile(r"\.p(\d+)-(\d+)\.flac$")
TASK_SIZE = 85_000          # np.sort of this many float64: about 2 ms on an idle M-series core


# ---- before: master 78b2357's path (studio/assemble.py + pipelines.assemble_units), frozen -------------

OLD_LOUDNORM = "I=-18:TP=-1.5:LRA=11"
OLD_TARGET_LUFS = -18.0
OLD_PEAK_DB = -1.5
OLD_AAC_BITRATE = "128k"


def _old_run(cmd: list[str], data: bytes | None = None) -> subprocess.CompletedProcess:
    r = subprocess.run(cmd, input=data, capture_output=True)
    if r.returncode != 0:
        raise RuntimeError(f"ffmpeg failed: {r.stderr.decode(errors='replace')[-400:]}")
    return r


def old_read_flac(path: Path) -> tuple[np.ndarray, int]:
    r = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries", "stream=sample_rate",
                        "-of", "json", str(path)], capture_output=True, text=True)
    sr = int(json.loads(r.stdout)["streams"][0]["sample_rate"])
    out = _old_run([ffmpeg_path(), "-hide_banner", "-loglevel", "error", "-i", str(path), "-f", "f32le", "-ac", "1",
                    "-ar", str(sr), "pipe:1"]).stdout
    return np.frombuffer(out, dtype="<f4").copy(), sr


def old_silence(seconds: float, sr: int) -> np.ndarray:
    return np.zeros(int(sr * max(0.0, seconds)), dtype=np.float32)


def old_concat(pieces: list[np.ndarray]) -> np.ndarray:
    pieces = [np.asarray(p, dtype=np.float32).reshape(-1) for p in pieces if p is not None and np.size(p)]
    return np.concatenate(pieces) if pieces else np.zeros(0, dtype=np.float32)


@functools.cache
def old_aac_encoder() -> str:
    listed = subprocess.run([ffmpeg_path(), "-hide_banner", "-encoders"], capture_output=True, text=True).stdout
    return "aac_at" if re.search(r"^\s*\S+\s+aac_at\b", listed, re.M) else "aac"


def old_encode_m4a(audio: np.ndarray, sr: int, out: Path, *, title: str, album: str, artist: str,
                   track: int | None = None) -> dict:
    """78b2357's `encode_m4a`, timed per pass; returns the loudness it measured and the gain it applied."""
    t0 = time.perf_counter()
    raw = np.ascontiguousarray(audio, dtype="<f4").tobytes()
    head = [ffmpeg_path(), "-hide_banner", "-nostats", "-f", "f32le", "-ar", str(sr), "-ac", "1", "-i", "pipe:0"]
    first = subprocess.run(head + ["-af", f"loudnorm={OLD_LOUDNORM}:print_format=json", "-f", "null", "-"],
                           input=raw, capture_output=True)
    stats = json.loads(re.findall(r"\{[^{}]*\"input_i\"[^{}]*\}", first.stderr.decode(errors="replace"))[-1])
    integrated = float(stats["input_i"])
    gain_db = 0.0 if integrated < -70 else max(-30.0, min(30.0, OLD_TARGET_LUFS - integrated))
    t1 = time.perf_counter()
    chain = f"volume={gain_db:.2f}dB,alimiter=limit={10 ** (OLD_PEAK_DB / 20):.4f}:attack=5:release=50:level=disabled"
    out = Path(out)
    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = out.with_name(out.stem + ".tmp" + out.suffix)
    meta = ["-metadata", f"title={title}", "-metadata", f"album={album}", "-metadata", f"artist={artist}",
            "-metadata", "genre=Audiobook"]
    if track is not None:
        meta += ["-metadata", f"track={track}"]
    _old_run(head + ["-af", chain, "-ar", str(sr), "-c:a", old_aac_encoder(), "-b:a", OLD_AAC_BITRATE, "-ac", "1",
                     *meta, "-movflags", "+faststart", "-f", "mp4", "-y", str(tmp)], raw)
    tmp.replace(out)
    return {"lufs": integrated, "gain_db": round(gain_db, 2), "measure_s": round(t1 - t0, 3),
            "encode_s": round(time.perf_counter() - t1, 3)}


def old_build_m4b(chapters: list[tuple[Path, str]], out: Path, *, title: str, author: str) -> Path:
    """78b2357's `build_m4b` without the cover, the comment and the escaping (the bench's names need none)."""
    def duration(path: Path) -> float:
        r = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "json", str(path)],
                           capture_output=True, text=True)
        return float(json.loads(r.stdout)["format"]["duration"])

    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = Path(tmpdir)
        listing = tmp / "list.txt"
        listing.write_text("".join(f"file '{str(p).replace(chr(39), chr(39) + chr(92) + chr(39) + chr(39))}'\n"
                                   for p, _ in chapters))
        lines = [";FFMETADATA1", f"title={title}", f"artist={author}", f"album={title}", "genre=Audiobook"]
        start = 0
        for path, name in chapters:
            end = start + int(round(duration(path) * 1000))
            lines += ["[CHAPTER]", "TIMEBASE=1/1000", f"START={start}", f"END={end}", f"title={name}"]
            start = end
        meta = tmp / "meta.txt"
        meta.write_text("\n".join(lines) + "\n")
        partial = out.with_name(out.stem + ".tmp.m4b")
        _old_run([ffmpeg_path(), "-hide_banner", "-loglevel", "error", "-y", "-f", "concat", "-safe", "0",
                  "-i", str(listing), "-i", str(meta), "-map", "0:a", "-map_metadata", "1", "-map_chapters", "1",
                  "-c:a", "copy", "-movflags", "+faststart", "-f", "mp4", str(partial)])
        partial.replace(out)
    return out


def old_assemble_units(paths: list[Path], gaps: list[float]) -> tuple[np.ndarray, int]:
    """78b2357's `pipelines.assemble_units` (without the spans): the pieces are freed when it returns."""
    pieces, sr = [], 44100
    for path, gap_s in zip(paths, gaps):
        audio, sr = old_read_flac(path)
        pieces.append(audio)
        gap = old_silence(gap_s, sr)
        if len(gap):
            pieces.append(gap)
    return old_concat(pieces), sr


def before_chapter(paths: list[Path], gaps: list[float], out: Path, *, sid: str, track: int) -> dict:
    """78b2357's repackage of a chapter: `assemble_units` + `encode_m4a`, the whole chapter in memory as float32."""
    t0 = time.perf_counter()
    audio, sr = old_assemble_units(paths, gaps)
    decode_s = time.perf_counter() - t0
    made = old_encode_m4a(audio, sr, out, title=sid, album=PLACEHOLDER, artist=PLACEHOLDER, track=track)
    return {"seconds": round(time.perf_counter() - t0, 3), "audio_s": round(len(audio) / sr, 3),
            "lufs": made["lufs"], "gain_db": made["gain_db"],
            "phases": {"decode_s": round(decode_s, 3), "measure_s": made["measure_s"], "encode_s": made["encode_s"]}}


# ---- after: today's path -------------------------------------------------------------------------------

def after_chapter(paths: list[Path], gaps: list[float], out: Path, *, sid: str, track: int,
                  previous: dict | None) -> dict:
    t0 = time.perf_counter()
    made = package_chapter_file(paths, gaps, out, title=sid, album=PLACEHOLDER, artist=PLACEHOLDER, track=track,
                                previous=previous)
    seconds = time.perf_counter() - t0
    before = (previous or {}).get("loudness")
    before = before if isinstance(before, dict) else {}
    reused = (before.get("method") == LOUDNESS_METHOD and before.get("basis") == made.loudness["basis"]
              and before.get("gain_db") is not None)      # package_chapter_file's condition for reusing the gain
    record = {"gaps": gaps, "duration_s": made.duration_s, "encoding": audio_encoding(), "loudness": made.loudness}
    (out.parent / "package").mkdir(exist_ok=True)
    (out.parent / "package" / f"{sid}.json").write_text(json.dumps(record))
    return {"seconds": round(seconds, 3), "audio_s": made.duration_s, "lufs": made.loudness["lufs"],
            "gain_db": made.loudness["gain_db"], "reused": reused}


def loudness_without_pauses(paths: list[Path]) -> float:
    layout = chapter_layout(paths, [0.0] * len(paths))
    meter = Loudness(layout.sr)
    with contextlib.closing(chapter_chunks(paths, layout)) as chunks:
        for chunk in chunks:
            meter.feed(chunk)
    return round(meter.integrated(), 3)


# ---- measuring -----------------------------------------------------------------------------------------

def _natural(name: str) -> list:
    return [int(x) if x.isdigit() else x for x in re.split(r"(\d+)", name)]


def load_chapters(units: Path) -> list[tuple[str, list[Path], list[float]]]:
    """(sid, unit paths in order, the pause after each) for every package record in `units`."""
    chapters = []
    for record in sorted((units / "package").glob("*.json"), key=lambda p: _natural(p.stem)):
        sid = record.stem
        files = list((units / "units" / sid).glob("*.flac"))
        title = [f for f in files if f.name == f"{sid}.title.flac"]
        parts = sorted((f for f in files if PART.search(f.name)),
                       key=lambda f: tuple(int(x) for x in PART.search(f.name).groups()))
        if len(title) + len(parts) != len(files):
            raise SystemExit(f"{sid}: {len(files) - len(title) - len(parts)} unit file(s) of an unknown name")
        paths = title + parts
        gaps = [float(g) for g in json.loads(record.read_text()).get("gaps") or []]
        if not paths or len(gaps) != len(paths):
            raise SystemExit(f"{sid}: {len(gaps)} gaps for {len(paths)} units")
        chapters.append((sid, paths, gaps))
    if not chapters:
        raise SystemExit("no package records under package/")
    return chapters


def _cpu_s() -> float:
    own, children = resource.getrusage(resource.RUSAGE_SELF), resource.getrusage(resource.RUSAGE_CHILDREN)
    return own.ru_utime + own.ru_stime + children.ru_utime + children.ru_stime


_libproc = ctypes.CDLL(ctypes.util.find_library("proc"))


def _child_pids(pid: int) -> list[int]:
    """`pid`'s children from libproc. (psutil's `children()` scans every process on the Mac: about 10 ms
    a call here in a one-off observation, not recorded in any run's data; at 20 ms a third of a core with the
    GIL held meanwhile, which would show in the probe.)"""
    buf = (ctypes.c_int * 4096)()
    n = _libproc.proc_listchildpids(pid, buf, ctypes.sizeof(buf))
    return [p for p in buf[:max(0, min(n, len(buf)))] if p > 0]


def _rss_tree(pid: int) -> int:
    total, todo = 0, [pid]
    while todo:
        p = todo.pop()
        with contextlib.suppress(psutil.Error):     # it exited between the listing and the read
            total += psutil.Process(p).memory_info().rss
        todo += _child_pids(p)
    return total


class RssSampler(threading.Thread):
    """Peak RSS of this process + all its children, sampled every 20 ms; `cpu_s`: its own CPU."""

    def __init__(self) -> None:
        super().__init__(daemon=True)
        self.baseline = self.peak = _rss_tree(os.getpid())
        self.stop = threading.Event()
        self.cpu_s = 0.0

    def run(self) -> None:
        while not self.stop.wait(0.02):
            self.peak = max(self.peak, _rss_tree(os.getpid()))
        self.cpu_s = time.thread_time()


class Probe(threading.Thread):
    """Sleeps 5 ms in a loop and records the overshoot; every 50 ms times `np.sort` of TASK_SIZE floats.
    Samples go to the current phase ("idle", then "during"); `cpu_s`: its own CPU."""

    def __init__(self) -> None:
        super().__init__(daemon=True)
        self.phase = "idle"
        self.samples = {p: {"sleep_overshoot_ms": [], "task_ms": []} for p in ("idle", "during")}
        self.stop = threading.Event()
        self.cpu_s = 0.0

    def run(self) -> None:
        data = np.random.default_rng(0).random(TASK_SIZE)
        next_task = time.perf_counter()
        while not self.stop.is_set():
            phase = self.phase
            t = time.perf_counter()
            time.sleep(0.005)
            now = time.perf_counter()
            self.samples[phase]["sleep_overshoot_ms"].append((now - t - 0.005) * 1000)
            if now >= next_task:
                t = time.perf_counter()
                np.sort(data)
                self.samples[phase]["task_ms"].append((time.perf_counter() - t) * 1000)
                next_task = now + 0.05
        self.cpu_s = time.thread_time()

    def summary(self) -> dict:
        def pct(xs: list[float]) -> dict:
            return {"p50": round(float(np.percentile(xs, 50)), 3) if xs else None,
                    "p99": round(float(np.percentile(xs, 99)), 3) if xs else None, "n": len(xs)}
        return {"task_size": TASK_SIZE,
                **{phase: {k: pct(v) for k, v in s.items()} for phase, s in self.samples.items()}}


def machine() -> dict:
    def sysctl(name: str) -> int:
        return int(subprocess.run(["sysctl", "-n", name], capture_output=True, text=True).stdout.strip() or 0)
    ffmpeg = subprocess.run([ffmpeg_path(), "-version"], capture_output=True, text=True).stdout.split()
    return {"performance_cores": sysctl("hw.perflevel0.physicalcpu"),
            "efficiency_cores": sysctl("hw.perflevel1.physicalcpu"), "logical_cpus": sysctl("hw.ncpu"),
            "ram_gb": round(sysctl("hw.memsize") / 2 ** 30), "ffmpeg": ffmpeg[2] if len(ffmpeg) > 2 else "?",
            "macos": platform.mac_ver()[0]}


def run(args: argparse.Namespace) -> None:
    units = Path(args.units)
    chapters = load_chapters(units)
    workers = 1 if args.mode == "before" else args.workers
    out_dir = units / f"out-{args.mode}-{workers}"
    previous: dict[str, dict] = {}
    if args.reuse:
        if args.mode != "after":
            raise SystemExit("--reuse is for --mode after")
        for sid, _, _ in chapters:
            record = out_dir / "package" / f"{sid}.json"
            if not record.exists():
                raise SystemExit(f"{sid}: no record from an earlier after run with {workers} workers")
            previous[sid] = json.loads(record.read_text())
    out_dir.mkdir(parents=True, exist_ok=True)
    tmp = out_dir / "tmp"           # the run's temporary files (concat listings, .m4b metadata) stay in its out dir
    tmp.mkdir(exist_ok=True)
    tempfile.tempdir = str(tmp)

    probe, sampler = Probe(), RssSampler()
    cpu0 = _cpu_s()
    probe.start()
    sampler.start()
    time.sleep(2.0)                                     # the idle window
    probe.phase = "during"
    t0 = time.perf_counter()
    results: dict[str, dict] = {}
    if args.mode == "before":
        for i, (sid, paths, gaps) in enumerate(chapters):
            results[sid] = before_chapter(paths, gaps, out_dir / f"{sid}.m4a", sid=sid, track=i + 1)
    else:
        pool = PackagePool(workers)
        futures = {sid: pool.submit("bench", sid, functools.partial(
            after_chapter, paths, gaps, out_dir / f"{sid}.m4a", sid=sid, track=i + 1, previous=previous.get(sid)))
            for i, (sid, paths, gaps) in enumerate(chapters)}
        pool.wait("bench")
        results = {sid: fut.result() for sid, fut in futures.items()}
    t1 = time.perf_counter()
    files = [(out_dir / f"{sid}.m4a", sid) for sid, _, _ in chapters]
    m4b = out_dir / f"{PLACEHOLDER}.m4b"
    if args.mode == "before":
        old_build_m4b(files, m4b, title=PLACEHOLDER, author=PLACEHOLDER)
    else:
        build_m4b(files, m4b, title=PLACEHOLDER, author=PLACEHOLDER)
    t2 = time.perf_counter()
    cpu1 = _cpu_s()
    sampler.stop.set()
    probe.stop.set()
    sampler.join()
    probe.join()

    if args.mode == "after":                            # untimed: the pause effect
        for sid, paths, _ in chapters:
            results[sid]["lufs_no_pauses"] = loudness_without_pauses(paths)

    bench_cpu = sampler.cpu_s + probe.cpu_s
    report = {
        "mode": args.mode, "workers": workers, "reuse": bool(args.reuse), "date": time.strftime("%Y-%m-%d %H:%M"),
        "machine": machine(), "chapters_s": round(t1 - t0, 3), "m4b_s": round(t2 - t1, 3), "wall_s": round(t2 - t0, 3),
        "cpu_s": round(cpu1 - cpu0 - bench_cpu, 2), "cpu_total_s": round(cpu1 - cpu0, 2),
        "bench_threads_cpu_s": round(bench_cpu, 2),
        "peak_extra_rss_mb": round((sampler.peak - sampler.baseline) / 2 ** 20, 1),
        "probe": probe.summary(),
        "chapters": [{"sid": sid, "units": len(paths), **results[sid]} for sid, paths, _ in chapters],
    }
    Path(args.json).parent.mkdir(parents=True, exist_ok=True)
    Path(args.json).write_text(json.dumps(report, indent=1))
    print(f"{args.mode} workers={workers} reuse={bool(args.reuse)}: {len(chapters)} chapters, wall {t2 - t0:.1f} s, "
          f".m4b {t2 - t1:.1f} s, CPU {report['cpu_s']:.1f} s, peak extra RAM {report['peak_extra_rss_mb']:.0f} MB")


# ---- report --------------------------------------------------------------------------------------------

def _f(x, fmt: str = ".1f") -> str:
    return "–" if x is None else format(x, fmt)


def _name(r: dict) -> str:
    return r["mode"] + (" --reuse" if r.get("reuse") else "")


def _workers(n: int) -> str:
    return f"{n} worker" + ("s" if n != 1 else "")


def report(paths: list[str]) -> None:
    runs = [json.loads(Path(p).read_text()) for p in paths]
    print("| Run | Workers | Wall s | CPU s | Cores busy (CPU / wall) | Peak extra RAM MB | `.m4b` s "
          "| Probe p99 sleep overshoot ms, idle → during |")
    print("|---|---|---|---|---|---|---|---|")
    for r in runs:
        p99 = [_f(r["probe"][phase]["sleep_overshoot_ms"]["p99"], ".2f") for phase in ("idle", "during")]
        print(f"| {_name(r)} | {r['workers']} | {r['wall_s']:.1f} | {r['cpu_s']:.1f} | {r['cpu_s'] / r['wall_s']:.2f} "
              f"| {r['peak_extra_rss_mb']:.0f} | {r['m4b_s']:.2f} | {p99[0]} → {p99[1]} |")

    print("\nResponsiveness probe (ms; idle = 2 s before the run, during = the run):\n")
    print("| Run | Workers | Sleep 5 ms overshoot p50 idle → during | p99 idle → during "
          "| 2 ms numpy task p50 idle → during | p99 idle → during |")
    print("|---|---|---|---|---|---|")
    for r in runs:
        p = r["probe"]
        cells = [f"{_f(p['idle'][k][q], '.2f')} → {_f(p['during'][k][q], '.2f')}"
                 for k in ("sleep_overshoot_ms", "task_ms") for q in ("p50", "p99")]
        print(f"| {_name(r)} | {r['workers']} | " + " | ".join(cells) + " |")

    before = next((r for r in runs if r["mode"] == "before"), None)
    afters = [r for r in runs if r["mode"] == "after" and not r.get("reuse")]
    after = next((r for r in afters if r["workers"] == 1), afters[0] if afters else None)
    base = before or after
    if base is None:
        return
    b = {c["sid"]: c for c in before["chapters"]} if before else {}
    a = {c["sid"]: c for c in after["chapters"]} if after else {}
    label = f"after s ({_workers(after['workers'])})" if after else "after s"
    print(f"\n| Chapter | Audio min | Units | before s | {label} | Gain before dB | Gain after dB | Δ LU |")
    print("|---|---|---|---|---|---|---|---|")
    total = {"audio": 0.0, "units": 0, "before": 0.0, "after": 0.0}
    for c in base["chapters"]:
        sid, cb, ca = c["sid"], b.get(c["sid"]), a.get(c["sid"])
        delta = ca["gain_db"] - cb["gain_db"] if cb and ca else None
        total["audio"] += c["audio_s"] / 60
        total["units"] += c["units"]
        total["before"] += cb["seconds"] if cb else 0.0
        total["after"] += ca["seconds"] if ca else 0.0
        print(f"| {sid} | {c['audio_s'] / 60:.1f} | {c['units']} | {_f(cb and cb['seconds'])} "
              f"| {_f(ca and ca['seconds'])} | {_f(cb and cb['gain_db'], '+.2f')} | {_f(ca and ca['gain_db'], '+.2f')} "
              f"| {_f(delta, '+.2f')} |")
    print(f"| total | {total['audio']:.1f} | {total['units']} | {_f(total['before'] if b else None)} "
          f"| {_f(total['after'] if a else None)} | | | |")

    print()
    # A reused gain is a copy of an earlier run's measurement, not another one: left out of the count.
    deltas = [(abs(c["gain_db"] - b[c["sid"]]["gain_db"]), c["sid"], r)
              for r in runs if r["mode"] == "after" for c in r["chapters"] if c["sid"] in b and not c.get("reused")]
    copied = sum(1 for r in runs if r["mode"] == "after" for c in r["chapters"] if c["sid"] in b and c.get("reused"))
    if deltas:
        d, sid, r = max(deltas, key=lambda x: x[0])
        print(f"Largest |Δ gain| (every after run vs before): {d:.2f} LU ({sid}, {_name(r)}, "
              f"{_workers(r['workers'])}); {sum(x[0] <= 0.2 for x in deltas)} of {len(deltas)} measured chapter "
              f"results within 0.2 LU ({copied} reused gains not counted).")
    effects = [(c["lufs"] - c["lufs_no_pauses"], c["sid"]) for c in (after or {}).get("chapters", [])
               if c.get("lufs") is not None and c.get("lufs_no_pauses") is not None]
    if effects:
        e, sid = max(effects, key=lambda x: abs(x[0]))
        print(f"Largest pause effect (LUFS with pauses − without): {e:+.3f} LU ({sid}).")


def _at_least_one(text: str) -> int:
    n = int(text)
    if n < 1:
        raise argparse.ArgumentTypeError(f"must be at least 1, not {n}")
    return n


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("run")
    r.add_argument("--units", required=True)
    r.add_argument("--mode", choices=["before", "after"], required=True)
    r.add_argument("--workers", type=_at_least_one, default=1)
    r.add_argument("--reuse", action="store_true")
    r.add_argument("--json", required=True)
    p = sub.add_parser("report")
    p.add_argument("json", nargs="+")
    args = ap.parse_args()
    run(args) if args.cmd == "run" else report(args.json)


if __name__ == "__main__":
    main()
