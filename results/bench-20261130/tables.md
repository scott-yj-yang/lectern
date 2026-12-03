### Latency and speed (warm, sequential, cache bypassed)

| Voice | Model | n | errors | sentence p50 / p95 (s) | all items p50 / p95 (s) | RTF p50 / p95 | throughput RTF |
|---|---|---|---|---|---|---|---|
| `qwen-ryan` | qwen-customvoice | 82 | 0 | 1.47 / 2.23 | 1.55 / 9.45 | 0.275 / 0.287 | 0.272 |
| `qwen-aiden` | qwen-customvoice | 82 | 0 | 1.30 / 2.20 | 1.35 / 6.12 | 0.276 / 0.306 | 0.274 |

### Load, memory, cache, burst

| Voice | reload from page cache (s) | resident (GB) | reload + first synthesis (s) | peak MLX during warm run (GB) | cache hit p50 / p95 (ms) | 3-request burst: max latency (s) |
|---|---|---|---|---|---|---|
| `qwen-ryan` | 0.3 | 4.6 | 0.7 | 10.6 | 1.5 / 2.4 | 6.6 |
| `qwen-aiden` | 0.3 | 4.6 | 0.7 | 10.0 | 1.8 / 2.6 | 6.1 |

### Continuous reading simulation (25 sentences; prefetch 5 ahead, 2 at once; 200 ms pauses)

| Voice | speed | start-up (s) | stalls | total stall (s) | longest stall (s) | wall / ideal listening (s) | errors |
|---|---|---|---|---|---|---|---|
| `qwen-ryan` | 1.0× | 1.7 | 0 | 0 | 0 | 188.7 / 186.8 | 0 |
| `qwen-ryan` | 1.5× | 1.73 | 0 | 0 | 0 | 126.1 / 124.2 | 0 |
| `qwen-ryan` | 2.0× | 1.79 | 0 | 0 | 0 | 93.9 / 92.0 | 0 |
| `qwen-aiden` | 1.0× | 1.63 | 0 | 0 | 0 | 168.8 / 167.0 | 0 |
| `qwen-aiden` | 1.5× | 1.61 | 0 | 0 | 0 | 111.1 / 109.3 | 0 |
| `qwen-aiden` | 2.0× | 6.2 | 9 | 77.48 | 40.26 | 167.8 / 84.0 | 0 |

### Normalization A/B (expected spoken words found by ASR)

| Voice | normalization off | normalization on |
|---|---|---|
| `drama3-narrator` | 0.522 | 0.957 |
