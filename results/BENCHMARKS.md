# Benchmarks — Mac Studio M4 Max (128 GB), 2026-11-30

Software: macOS 27.2.1, MLX 0.32.5, mlx-audio 0.6.9, all weights at the revisions in
`config/models.toml`. Every number below was measured on this machine; anything not measured
is marked **unmeasured**. RTF = generation time ÷ audio duration (lower is faster; to keep up
with listening at speed *s* you need roughly RTF < 1/*s*).

Raw data: `results/bench-20261130/raw.json` (+ `tables.md`), `results/normalization.json`,
the service log. Method: `bench/run_benchmark.py` (HTTP, as OpenReader sees the server; cache
bypassed with `X-ATTS-No-Cache`), corpus `bench/passages/academic.json` (original text:
short/long sentences, neuroscience & ML terms, maths, numbers, abbreviations, paragraphs, and a
25-sentence reading sequence).

## Decision
**Drama 3 BF16 (`drama3-narrator`) is the default and only provider**, kept resident. You
preferred it clearly by ear (naturalness and listening comfort carry 45% of the evaluation
weight, and only a listener can judge them). Measured speed supports it up to about 1.7×
playback. Qwen3-TTS measured faster (keeps up at 2×) but was removed at your request.

## Drama 3 (deployed)
The planned Drama 3 benchmark phases were skipped at your request (you tested it by listening).
Numbers below come from the smoke test, the OpenReader contract test and your own listening
session in the service log.

| | Drama 3 BF16 | Drama 3 8-bit experts |
|---|---|---|
| Disk | 72.4 GB | 42 GB (local conversion of official `78e5ab7`) |
| Load (weights in OS page cache) | 11.3–15.5 s (n=4) | 6.6–6.7 s (n=2) |
| Load after a reboot (cold SSD) | **unmeasured** | **unmeasured** |
| Resident / peak MLX memory | 72.7 GB / 76.9 GB | 42.5 GB / **unmeasured** |
| First request after load (reference encode + prefill + warm-up) | 17.7–24.8 s incl. load | ~12 s incl. load |
| Warm RTF, smoke test (n=5, fixed seed-free) | 0.551–0.577 | — |
| Warm RTF, your session (n=11) p50 / p95 | **0.583** / 0.692 | **0.521** / 0.534 |
| Warm RTF, paragraphs of 23–41 s audio (n=3) | 0.57–0.60 | — |
| Keeps up with playback (RTF + OpenReader's 200 ms pauses) | ≈ 1.7× | ≈ 1.9–2.0× (marginal) |
| Continuous-reading simulation (stalls at 1×/1.5×/2×) | **unmeasured** (skipped) | **unmeasured** (skipped) |
| p95 with enough samples | n=11 is too few for a reliable p95 | same |
| Streaming time-to-first-audio | not applicable: OpenReader waits for the whole clip, the API returns complete files (model card: 270–300 ms on an M3 Max) | same |

Short sentences (< 3 s of audio) run at a higher RTF (0.60–0.69) because the fixed per-request
cost weighs more; long sentences settle at 0.57 (BF16) and 0.52 (8-bit).

The 8-bit build is 10–12% faster and 30 GB smaller. Its quality relative to BF16 was not
measured objectively; listen to both if you read above 1.5×.

## Qwen3-TTS 1.7B CustomVoice BF16 (measured, then removed)
Warm, sequential, cache bypassed; 82 requests per voice (41 passages × 2):

| Voice | errors | sentence latency p50 / p95 (s) | all items p50 / p95 (s) | RTF p50 / p95 | peak MLX (GB) |
|---|---|---|---|---|---|
| Ryan | 0 | 1.47 / 2.23 | 1.55 / 9.45 | 0.275 / 0.287 | 10.6 |
| Aiden | 0 | 1.30 / 2.20 | 1.35 / 6.12 | 0.276 / 0.306 | 10.0 |

Load: 0.3 s from page cache (7.5 s the very first time), 4.6 GB resident. Cache-hit latency
1.5 ms p50 / 2.4 ms p95. A 3-request prefetch burst: last answer after 6.1–6.6 s (serialized on
one GPU; throughput RTF 0.275–0.283).

Continuous reading (real-time simulation of OpenReader: 25 sentences, prefetch 5 ahead, 2 at
once, 200 ms pauses ÷ speed):

| Voice | speed | start-up (s) | stalls | wall / ideal (s) |
|---|---|---|---|---|
| Ryan | 1× | 1.70 | 0 | 188.7 / 186.8 |
| Ryan | 1.5× | 1.73 | 0 | 126.1 / 124.2 |
| Ryan | 2× | 1.79 | 0 | 93.9 / 92.0 |
| Aiden | 1× | 1.63 | 0 | 168.8 / 167.0 |
| Aiden | 1.5× | 1.61 | 0 | 111.1 / 109.3 |
| Aiden | 2× | 6.20 | 9 (77 s) | **invalid**: your Drama 3 requests shared the GPU queue during this run; generation RTF stayed 0.276 |

Finding: in one pass, a ~4,000-character input made Qwen3-TTS degenerate into babble after
~10 sentences (ASR-verified). The engine now generates long inputs in ~300-byte sentence
chunks (14.1 chars/s, natural pace, afterwards).

## Text normalization A/B (Drama 3 BF16)
8 symbol-heavy sentences, each synthesized with normalization off and on; Whisper large-v3-turbo
transcripts checked for the words a careful reader would say (alternatives accepted):

| | off | on |
|---|---|---|
| expected spoken words found | **52.2%** | **95.7%** |

Without it Drama 3 said e.g. "Edeus anypoint 1" for `≤ 0.1`, "beta egress 2" for `β ≥ 2`,
"Christ 40 trials" for `~40 trials`, "1.5 e-minio 3" for `1.5e-3`, "Fig3B and Equison4" for
`Fig. 3B and Eq. (4)`. Normalization is therefore **enabled by default** (per-device override
`X-ATTS-Normalize: off`). Caveats: ASR is a proxy (an ASR error is not a TTS error); n=8; two
short parentheticals ("(p < 0.05)", "(2020)") were missing from transcripts — a direct test
showed Drama 3 does speak parenthetical content, so these are flagged for listening, not fixed.

## Memory and system behaviour
* Drama 3 BF16 resident alone (current state): MLX 73.2 GB active, 76.9 GB peak; macOS
  reports 41 GB available; memory pressure **normal**.
* BF16 + Qwen co-resident (earlier): MLX peak 81.5 GB, available dropped to ~29 GB, swap grew
  to ~1.9 GB while pressure stayed **normal**. With Qwen removed this no longer arises.
* BF16 and 8-bit never co-reside (budget 96 GB): selecting the other variant swaps them
  (6–15 s). After 30 idle minutes on 8-bit, BF16 is reloaded automatically.
* No wired-memory or other system settings were changed.

## Reliability checks
* OpenReader's own provider code (`atts contract-test`): 10/10 checks pass on the Drama-only
  server (connection probe, discovery, manual list, URL normalization, `Hi` probe, MP3 decoding,
  concurrent prefetch, >4,096-character segment split/join, auth error, voice-list error).
* Client disconnects propagate through Tailscale Serve: an abandoned queued job is dropped.
* Implausible output (run-away or silent generation) is regenerated once and never cached.
* Errors/timeouts: 0 in 164 warm Qwen requests and 6 playback runs; 4 Drama 3 requests were
  refused once when the benchmark unloaded the model under your session (memory-check timing
  bug, fixed: the loader now waits for macOS to release memory).

## Not measured
Drama 3 continuous-reading stalls, Drama 3 ASR fidelity over the full corpus, speaker-identity
consistency metrics, cold-boot load time, 8-bit vs BF16 perceptual quality, access from the
MacBook (manual check pending). These can be run with `atts benchmark --voices drama3-narrator`.
