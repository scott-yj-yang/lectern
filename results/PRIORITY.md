# Zotero priority test — 2026-12-04 01:33

OpenReader's request pattern (25 sentences, 5 ahead, 2 at once, real-time playback, cache bypassed).

| Condition | p50 | p95 | max | stalls | errors |
|---|---|---|---|---|---|
| A baseline | 4.68 s | 6.78 s | 7.66 s | 0 (0 s) | 0 |
| B during render | 4.83 s | 6.82 s | 7.57 s | 0 (0 s) | 0 |

Render while reading: states [['running', None], ['waiting', 'zotero']]; resumed 19.2 s after reading stopped (hold-off 60 s).

LLM resident → one Zotero sentence: first audio after **27.5 s** (LLM loaded before: True, after: False; Drama 3 after: ['drama3-bf16']; memory pressure normal).

Pass criteria (0 errors, p95 within 1.5 s of baseline, max < 55 s, LLM cold start < 45 s, LLM evicted): **PASS**

Raw: `results/priority-20261204/priority.json`
