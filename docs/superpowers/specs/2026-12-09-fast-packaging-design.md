# Fast packaging — design (2026-12-09)

Packaging is what turns a chapter's narrated units (FLAC, one per paragraph or part) into its `.m4a`
(the pauses between units, −18 LUFS, AAC 128 kb/s) and the book's `.m4b`. The owner approved the
design; this note records it with the measurements behind each choice.

## Why

Measured on 2026-12-09: Ace's render took 7 h 13 min, 6 h 22 min of it narration on the GPU. Each
chapter's `package:{sid}` step (about 30 s, plus a rebuild of the whole `.m4b`) ran between its last
narrate step and the next chapter's first, so the GPU sat idle during it. A repackage of Ace (17
chapters, 10.5 h of audio, 1,014 units) took about 10 min on one core.

Where a chapter's packaging time went (design-phase probe on a scratch copy of Ace's units, Mac
Studio, 12 performance + 4 efficiency cores, nothing else running):

| Chapter | Audio | Units | Decode (ffprobe + ffmpeg per unit) | `loudnorm` measurement | AAC encode |
|---|---|---|---|---|---|
| s10 | 35 min | 51 | 5.8 s | 25.1 s | 5.8 s |
| s25 | 85 min | 224 | 25.1 s | 60.3 s | 13.6 s |

`loudnorm` resamples to 192 kHz for its true peak, which packaging never uses (the limiter at
−1.5 dBFS handles peaks).

## What changes

### 1. No redundant work

**Loudness in-process (numpy + scipy).** ITU-R BS.1770 / EBU R128 integrated loudness: K-weighting
(the two biquads of libebur128, which ffmpeg's `loudnorm` and `ebur128` use, designed for the
units' sample rate), 400 ms blocks every 100 ms, absolute gate −70 LUFS, relative gate −10 LU; no true
peak. Fed in chunks (filter state carried over), so it never holds a filtered copy of the chapter.
The gain rule is today's: `TARGET_LUFS − I`, clamped to ±30 dB, 0 for silence (I < −70).

| | s02 (4.5 min) | s10 (35 min) | s25 (85 min) |
|---|---|---|---|
| `loudnorm` I (today) | −18.61 | −18.35 | −17.50 |
| numpy I | −18.572 | −18.309 | −17.465 |
| `ebur128` filter I (0.1 LU steps) | −18.60 | −18.30 | −17.50 |
| time: `loudnorm` / `ebur128` / numpy | 3.3 / 0.22 / 0.05 s | 25.1 / 1.34 / 0.37 s | 60.3 / 3.09 / 0.90 s |

numpy agrees with today's gain within 0.05 LU, is 3× faster than the `ebur128` filter and reports
finer than its 0.1 LU steps, so it is the one. scipy (already installed by mlx-audio) becomes a direct
dependency; `uv lock --offline` adds only its two lines. The bench repeats the comparison on all 17
chapters, and a test compares it with `loudnorm` on test signals (limit ±0.2 LU). `loudnorm` leaves the last
seconds of its input out of `input_i`: on 30 s speech-like test signals it read 0.24–0.34 LU low, and
with 5 s of silence appended (which BS.1770 gates out) it came within 0.04 LU of the meter. On a
chapter (35–85 min, ending in 2.5 s of silence) the effect is negligible; the test pads its input.

**Decode a chapter in one pass.** One ffmpeg per chapter reads every unit through the concat demuxer
as 16-bit PCM (the units are 16-bit FLAC, so nothing is lost). Each unit's length and rate come from
its FLAC header, so the stream is cut back into units exactly and each unit's pause is inserted as
zeros — the same samples, in the same order, as today's per-unit `read_flac` + `concat`. Probe: all
1,014 units of Ace decoded in 6.6 s (s25 in 0.64 s) and bit-identical to per-unit decoding; every
chapter's total equals the sum of its headers. A unit whose header has no length is decoded alone to
count it; units of different sample rates are refused (today they would play at the wrong speed).

**Two streaming passes, nothing held.** Pass 1 streams the chapter (units + pauses) into the loudness
meter; pass 2 streams it again into the encoder as `s16le` (`volume` + `alimiter` + AAC, as today).
Decoding twice costs under a second for the longest chapter and keeps each chapter's memory to a few
megabytes instead of the whole chapter (s25 would be 900 MB as float32). The encoder's input is the
same as today's (int16 / 32768 exactly), so at the same gain the audio is the same; a test checks
the decoded output against `encode_m4a` of today's float array.

**Reuse the gain.** The package record gains a `loudness` entry: `{"lufs", "gain_db", "basis",
"method": "bs1770"}`. `basis` is a SHA-256 over each unit's file name, sample count, rate and the MD5
of its audio that FLAC keeps in its header (file size and mtime when that MD5 is unset), in order.
A later packaging of the same chapter with the same basis and method reuses `gain_db` and skips
pass 1. The pauses are not part of the basis, though they do move the measurement a little: blocks of
pause alone fall below the absolute gate, but blocks that mix speech and pause are measured. Probe:
measuring with and without the pauses differs by 0.002 LU on s10 and s25; the bench: at most 0.005 LU
on every chapter but s24 (2.1 min, 16 units: +0.040 LU).

### 2. Repackaging in parallel

A bounded pool of daemon worker threads, `[studio] package_workers = 6` (1–16), packages chapters at
once. Every ffmpeg packaging starts (decode, encode, `.m4b`) runs under `nice -n 10`: on an idle Mac
it costs nothing (s25 encode 13.55 s → 13.57 s), while `taskpolicy -b` (efficiency cores only) took
34.8 s and `taskpolicy -c utility` 18.1 s. The Python side is a few percent of the time.

The step keys stay `repackage:{sid}` … `repackage:m4b`. The first chapter step that runs in a job run
hands every chapter whose step is not done yet to the pool, once the book's other jobs have no
chapter left in it (a paused render's chapter still packaged in the background would be a second
writer of the same file, and the last rename would win); each chapter step then waits for its own
chapter. The per-chapter skip (layout and encoding current) keeps a resumed or repeated job
idempotent. A chapter task that has not started when the job is paused, cancelled or stopped does
nothing; the next run hands it out again. `jobs.py` and `runtime.py` do not change.

### 3. Renders package in the background

`package:{sid}` now hands the chapter to the same pool and returns, so narration of the next chapter
starts at once. The chapter stays `running` at 100 % until its file and package record are in place;
then the task marks it `done` (duration, file, checks), saves the job and asks for an `.m4b` rebuild.
(A separate `packaging` status was considered: with packaging down to seconds it would show for
moments, and the app would need a new state; not worth it.)

- **Resume.** A step key marks the hand-off, not the result. When a render runs again (after a pause,
  a failure or a restart), every chapter whose `package:{sid}` is done but which is not `done` is
  handed to the pool before the next step; `package:m4b` hands out any chapter whose file or record
  is missing or outdated (layout, encoding or gaps), waits for all of them, then builds the `.m4b`.
  A task that finds the record current and the file in place only marks the chapter done.
- **Errors** in a background task are logged, emitted on the job at once ("Packaging chapter 3 (s10)
  failed: …"), and raised by the render's next step, so the job fails as it does today; Resume
  continues it and the chapter is packaged again.
- Deleting a book waits for its jobs' background packaging before removing their folders.

### 4. The `.m4b` while rendering

Still rebuilt after every chapter (listen while rendering), now in the background and coalesced per
file: never two rebuilds of one `.m4b` at once; requests during a rebuild lead to exactly one more
after it; written to a temporary file and renamed, as before. The final rebuild is synchronous: it
waits for any background rebuild of that file (and its follow-up), then runs in the job's thread, so
no "Rendering: k of n" rebuild can land after it. Repackaging builds the `.m4b` once at the end, under
the same per-file exclusion.

## Measured

`bench/package_speed.py` on a scratch copy of the same 17 chapters (645 min, 1,014 units), with a render
narrating another book on the GPU during every run (the design-phase probe above had nothing else
running) ([results/PACKAGE_SPEED.md](../../../results/PACKAGE_SPEED.md)):

| | before (78b2357) | after, 1 worker | after, 6 workers | after, 6 workers, gain reused |
|---|---|---|---|---|
| repackage wall time (chapters + `.m4b`) | 679.8 s | 127.4 s | 36.9 s | 32.7 s |
| CPU | 789 s | 218 s | 262 s | 213 s |
| peak extra RAM | 2,530 MB | 316 MB | 613 MB | 404 MB |

Per chapter at one worker, s25 (85 min) 98.7 → 15.6 s and s10 (35 min) 36.2 → 6.8 s. Every chapter's
gain is within 0.05 LU of `loudnorm`'s (largest |Δ| 0.05 LU, s07); the pauses moved a chapter's loudness
by at most 0.005 LU except s24 (+0.040 LU). A probe thread in the same process saw its p99 sleep
overshoot move by at most 0.15 ms between idle and packaging, with 1 or 6 workers; its idle p50 is
already about 2.5 ms, a floor that limits what it can detect. The `.m4b` took 4.5–4.9 s.

## Invariants

Zotero first: nothing new on the GPU, and packaging is CPU work at nice 10. Hypothesis: so it does not
delay OpenReader's audio, even with 6 workers. Not measured (the bench's probe is a thread in its own
process): `bench/priority_test.py` against the live service during a 6-worker repackage would test it.
Resumable jobs: stable keys, idempotent steps, failures never terminal. The words never change.
Read-along timings stay exact: the chapter's samples are laid out exactly as before (units, then
`int(sr × gap)` zeros), and the package record keeps `layout`, `gaps` and `duration_s` with the same
meaning.

## Not changed

`jobs.py`, `runtime.py`, the app and the `/studio` contract (no new fields or states). Takes still use
`encode_m4a` (now with the in-process loudness, at normal priority). `NARRATE_OVERHEAD` (wall time /
synthesis time, measured 1.06–1.07 with packaging inline) is left as measured until new renders
measure it.
