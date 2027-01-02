# Zotero priority test — 2027-01-01 22:36

OpenReader's request pattern (25 sentences, 5 ahead, 2 at once, real-time playback, cache bypassed).

| Condition | p50 | p95 | max | stalls | errors |
|---|---|---|---|---|---|
| A baseline | 5.09 s | 7.71 s | 7.90 s | 0 (0 s) | 0 |
| B during render | 5.76 s | 7.80 s | 8.65 s | 0 (0 s) | 0 |

Render while reading: states [('running', None), ('waiting', 'zotero')]; resumed 18.1 s after reading stopped (hold-off 60 s).

LLM resident → one Zotero sentence: first audio after **26.4 s** (LLM loaded before: True, after: False; Drama 3 after: ['drama3-bf16']; memory pressure normal).

Pass criteria (0 errors, p95 within 1.5 s of baseline, max < 55 s, LLM cold start < 45 s, LLM evicted): **PASS**

Raw: `results/priority-20270101/priority.json`
