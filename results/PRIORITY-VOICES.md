# Zotero priority while making voices — 2026-12-15 11:44

OpenReader's request pattern (25 sentences, 5 ahead, 2 at once, real-time playback, cache bypassed), the second time started while a voice-design take (`/admin/design-voice`, Drama 3, the narrator passage) ran on the batch lane, with two more queued behind it.

| Condition | p50 | p95 | max | stalls | errors |
|---|---|---|---|---|---|
| A baseline | 5.17 s | 6.64 s | 7.58 s | 0 (0 s) | 0 |
| D during design | 5.31 s | 8.77 s | 15.20 s | 0 (0 s) | 0 |

D started 2.0 s into a running take. Design takes: HTTP [200, 200, 200]; the last finished 43.9 s after the reading (hold-off 60 s).

A take already running is not interrupted: D's slowest request includes the rest of that take.

Pass criteria (0 errors, p95 within 1.5 s of baseline, max < 55 s, the takes complete): **FAIL**

Raw: `results/priority-voices-20261215/priority.json`
