# Chapter packaging: before and after fast packaging (2026-12-09)

What a repackage of a whole rendered book costs with master 78b2357's packaging (`before`) and with
fast packaging (`after`: one ffmpeg decode per pass, BS.1770 loudness in-process, `PackagePool`, gain
reuse; [design note](../docs/superpowers/specs/2026-12-09-fast-packaging-design.md)). Numbers and
section ids only.

**Machine:** Mac Studio (Mac16,9), Apple M4 Max, 12 performance + 4 efficiency cores (16 logical),
128 GB RAM, macOS 27.2.1, ffmpeg 8.0.1 (Homebrew); chapters AAC `aac_at` 128 kb/s.

**Data:** a scratch copy of a rendered book's stored units and package records: 17 chapters,
1,014 units (16-bit FLAC, 44.1 kHz), 645.1 min of audio with the pauses.

**Conditions:** during every run a render (GPU narration of another book) was running on the live
service, in its narrate step (`lectern studio jobs`, checked before and after each run):

| Run | Time | Render (narrate) before → after | 1-min load average before → after |
|---|---|---|---|
| after, 1 worker | 16:36–16:39 | 51 % → 52 % | 5.6 → 7.7 |
| after, 6 workers | 16:39–16:40 | 52 % → 52 % | 6.9 → 9.6 |
| after, 6 workers, `--reuse` | 16:40–16:41 | 52 % → 52 % | 8.0 → 8.4 |
| before | 16:43–16:54 | 52 % → 54 % | 3.2 → 3.2 |

The load average counts every runnable process, the bench's own (its ffmpegs) and, in its first
minute, those of the run before it, so it is not a measure of the load from outside the bench.

One run at a time. `before` ran last: two earlier `before` runs were discarded (see the end). The
design note's numbers were taken with nothing else running, so comparisons with them differ in that
factor too.

## How

`bench/package_speed.py run` packages every chapter into `DIR/out-<mode>-<workers>/`, then the
`.m4b`, and measures: wall time (chapters + `.m4b`); CPU seconds (`getrusage` of the process + its
children, minus the bench's own probe and sampler threads, measured with `thread_time`); peak extra
RAM (RSS of the process + all its children every 20 ms, minus the baseline before the run); seconds,
LUFS and gain per chapter; `.m4b` seconds. `before` is a frozen copy of 78b2357's path inside the bench
(per unit ffprobe + ffmpeg to float32, concatenated with the pauses, a `loudnorm` measurement pass, an
encode pass; one chapter after another, normal priority). `after` hands every chapter to
`PackagePool(N)` running `package_chapter_file`; `--reuse` passes the records the 6-worker run saved as
`previous`. The responsiveness probe is a thread in the same process (a stand-in for the service's
request threads, which share it with the packaging pool): it sleeps 5 ms in a loop and records the
overshoot, and every 50 ms times a fixed numpy task (sorting 85,000 floats, about 2 ms); its p50/p99
during the run are compared with a 2 s idle window just before it (probe and sampler run in both).
`after` then measures each chapter's loudness without the pauses (untimed) for the pause effect.
`bench/priority_test.py` was not run: it needs the live service, and `jobs.py` / `runtime.py` are
unchanged.

```bash
UNITS=…                  # the scratch copy: units/<sid>/*.flac, package/<sid>.json
uv run --offline python bench/package_speed.py run --units $UNITS --mode after --workers 1 --json runs/after-w1.json
uv run --offline python bench/package_speed.py run --units $UNITS --mode after --workers 6 --json runs/after-w6.json
uv run --offline python bench/package_speed.py run --units $UNITS --mode after --workers 6 --reuse --json runs/after-w6-reuse.json
uv run --offline python bench/package_speed.py run --units $UNITS --mode before --json runs/before.json
uv run --offline python bench/package_speed.py report runs/before.json runs/after-w1.json runs/after-w6.json runs/after-w6-reuse.json
```

## Results (`report` output)

| Run | Workers | Wall s | CPU s | Cores busy (CPU / wall) | Peak extra RAM MB | `.m4b` s | Probe p99 sleep overshoot ms, idle → during |
|---|---|---|---|---|---|---|---|
| before | 1 | 679.8 | 789.4 | 1.16 | 2530 | 4.67 | 2.72 → 2.67 |
| after | 1 | 127.4 | 218.4 | 1.71 | 316 | 4.72 | 2.52 → 2.54 |
| after | 6 | 36.9 | 262.1 | 7.10 | 613 | 4.46 | 2.54 → 2.69 |
| after --reuse | 6 | 32.7 | 213.0 | 6.51 | 404 | 4.87 | 2.73 → 2.58 |

Responsiveness probe (ms; idle = 2 s before the run, during = the run):

| Run | Workers | Sleep 5 ms overshoot p50 idle → during | p99 idle → during | 2 ms numpy task p50 idle → during | p99 idle → during |
|---|---|---|---|---|---|
| before | 1 | 2.51 → 2.51 | 2.72 → 2.67 | 3.31 → 2.20 | 3.61 → 2.61 |
| after | 1 | 2.51 → 2.51 | 2.52 → 2.54 | 2.18 → 2.36 | 2.45 → 2.60 |
| after | 6 | 2.51 → 2.51 | 2.54 → 2.69 | 5.12 → 2.45 | 7.16 → 2.79 |
| after --reuse | 6 | 2.52 → 2.51 | 2.73 → 2.58 | 5.47 → 2.47 | 7.17 → 3.04 |

| Chapter | Audio min | Units | before s | after s (1 worker) | Gain before dB | Gain after dB | Δ LU |
|---|---|---|---|---|---|---|---|
| s02 | 4.5 | 11 | 5.1 | 1.0 | +0.61 | +0.57 | -0.04 |
| s07 | 1.7 | 3 | 1.9 | 0.4 | +0.17 | +0.12 | -0.05 |
| s09 | 3.6 | 11 | 4.4 | 0.8 | +0.12 | +0.07 | -0.05 |
| s10 | 35.4 | 51 | 36.2 | 6.8 | +0.35 | +0.31 | -0.04 |
| s11 | 50.9 | 63 | 51.3 | 9.6 | -0.03 | -0.07 | -0.04 |
| s12 | 41.5 | 59 | 42.9 | 7.8 | +0.00 | -0.03 | -0.03 |
| s14 | 59.0 | 77 | 59.8 | 12.0 | -0.15 | -0.18 | -0.03 |
| s15 | 53.8 | 71 | 54.8 | 9.9 | +0.12 | +0.09 | -0.03 |
| s16 | 59.0 | 67 | 58.8 | 11.1 | +0.21 | +0.18 | -0.03 |
| s18 | 84.4 | 126 | 87.3 | 15.7 | -0.07 | -0.10 | -0.03 |
| s19 | 43.5 | 67 | 45.4 | 8.2 | +0.25 | +0.21 | -0.04 |
| s20 | 66.8 | 81 | 67.6 | 12.9 | +0.18 | +0.15 | -0.03 |
| s21 | 26.5 | 46 | 28.3 | 5.0 | +0.15 | +0.12 | -0.03 |
| s22 | 25.5 | 36 | 26.4 | 4.8 | +0.21 | +0.18 | -0.03 |
| s23 | 1.9 | 5 | 2.4 | 0.5 | +0.16 | +0.11 | -0.05 |
| s24 | 2.1 | 16 | 3.7 | 0.5 | -0.54 | -0.58 | -0.04 |
| s25 | 85.0 | 224 | 98.7 | 15.6 | -0.50 | -0.54 | -0.04 |
| total | 645.1 | 1014 | 675.2 | 122.6 | | | |

Largest |Δ gain| (every after run vs before): 0.05 LU (s07, after, 1 worker); 34 of 34 measured chapter results within 0.2 LU (17 reused gains not counted).
Largest pause effect (LUFS with pauses − without): +0.040 LU (s24).

`before`'s time per pass, all chapters: decode 114.5 s, `loudnorm` 455.6 s, encode 105.1 s (s10: 5.5 /
24.9 / 5.8 s; s25: 25.0 / 60.0 / 13.8 s; the design note's probe: 5.8 / 25.1 / 5.8 and 25.1 / 60.3 /
13.6 s). With 6 workers the chapters took 0.6–17.9 s each (sum 142.9 s, s18 the longest); with
`--reuse` 0.5–15.5 s (sum 121.3 s), and all 17 reused the 6-worker run's gain.

## Findings (measured)

A repackage of the 17 chapters and the `.m4b` took 679.8 s (11.3 min) before, 127.4 s with one worker
(5.3× less) and 36.9 s with 6 workers (18.4× less); with the gain reused, 32.7 s. Per chapter at one
worker: 675.2 s → 122.6 s in all, s25 (85 min, 224 units) 98.7 → 15.6 s, s10 (35 min) 36.2 → 6.8 s.
CPU: 789 s → 218 s (1 worker), 262 s (6 workers), 213 s (6 workers, reuse). Peak extra RAM:
2,530 MB → 316 MB (1 worker), 613 MB (6 workers), 404 MB (reuse). The `.m4b` took 4.5–4.9 s in every
run. Every chapter's gain agrees: after − before is −0.03 to −0.05 LU (BS.1770 reads 0.031–0.052 LU
louder than `loudnorm`'s `input_i`), all 17 within 0.05 LU, and the 6-worker and reuse runs give
exactly the 1-worker gains. The pauses change a chapter's loudness by at most 0.005 LU except s24
(2.1 min, 16 units: +0.040 LU). The probe's p50 sleep overshoot stayed 2.51 ms and its p99 moved by at
most 0.15 ms between idle and during in every run (2.72 → 2.67 ms before, 2.54 → 2.69 ms with 6
workers); the numpy task's p50 during the run was 2.2–2.5 ms in every run. The probe's idle p50
sleep overshoot is already about 2.5 ms (2.51–2.52 ms in every run), a floor that limits what it can
detect.

## Hypotheses (not measured)

- **The render running alongside.** It used the GPU and some CPU during every run; how much it slowed
  any run is not measured. `before`'s per-pass times are within 6 % of the design note's idle-Mac probe
  (s10, s25), which suggests little effect on `before`; runs with nothing else running would test it.
- **Why 6 workers use more CPU than 1** (262 vs 218 s): contention for shared caches and memory
  bandwidth, efficiency cores, or the render. Not isolated.
- **The gain offset.** The design note found `loudnorm` leaves the last seconds of its input out of
  `input_i`; that would explain BS.1770 reading 0.03–0.05 LU louder. Not tested here.
- **Peak extra RAM.** `after` counts each running ffmpeg's RSS, shared library pages included, so it
  overstates the unique memory (up to 12 ffmpegs at 6 workers). `before`'s 2.5 GB fits s25 held twice
  as float32 (900 MB each: the pieces and their concatenation, then the concatenation and the bytes for
  the pipe) plus the ffmpeg processes; not itemized.
- **The idle numpy-task times** (2.2–5.5 ms p50 over 38 samples) vary more than those during the runs;
  the cores' power state in a mostly idle window is one candidate. Not tested.
- **Zotero first during a repackage.** Packaging is CPU work at nice 10; hypothesis: so a repackage
  with 6 workers does not delay OpenReader's audio. Not measured: the probe is a thread in the bench's
  own process, not a request to the service. Test: `bench/priority_test.py` against the live service
  while a 6-worker repackage runs.

## Discarded runs

Both discarded sets ran with the same render narrating on the live service (narrate 48–51 % at their
checks).

- **A first set of all four (16:06–16:23)** sampled RSS with psutil's `children()`, which scans every
  process on the Mac (940 processes), and the GIL is held meanwhile. Its probe p99 during the run was
  10–12 ms in every mode, `before` included; with libproc's child list it is 2.5–2.7 ms. What one call
  costs (psutil about 10 ms, a third of a core with the sampler's 20 ms pause between calls; libproc
  0.09 ms a sample) are one-off observations, not recorded in any run's data. Hypothesis: that probe
  measured the sampler, so the set was discarded (its wall times were within 7 % of these: 704.4 /
  127.9 / 39.3 / 33.6 s).
- **A `before` run (16:25–16:36)** whose frozen copy kept the units' pieces alive through the encode
  (78b2357 frees them when `assemble_units` returns): peak extra RAM 3,424 MB, wall 681.6 s, the same
  gains. Re-run with the faithful copy (above).
