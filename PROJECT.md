# PROJECT.md — a map of Lectern for code agents

What lives where, how data flows, and how to make the common kinds of change. Rules for working
here are in [CLAUDE.md](CLAUDE.md); the user-facing story is in [README.md](README.md).

## Two programs, one contract

| | Service | App |
|---|---|---|
| What | TTS gateway + Audiobook Studio backend | Menu bar panel + Audiobook Studio window |
| Code | `src/academic_tts/` (Python 3.12, FastAPI, MLX) | `apps/AcademicTTS/` (SwiftPM, Swift 6.2, SwiftUI, macOS 26) |
| Runs as | launchd agent `local.academic-tts.gateway` → `python -m academic_tts.server` on `127.0.0.1:8000`, from **this working tree** | launchd agent `local.academic-tts.menubar` → `~/Applications/Academic TTS.app` (`--login`: menu bar only) |
| Talks | `/v1/*` (OpenReader), `/admin/*` (menu/CLI), `/studio/*` (app) | `APIClient` (HTTP + bearer token) and `EventStream` (SSE `/studio/events`) |
| Tests | `tests/` (pytest; fakes, no GPU) | `apps/AcademicTTS/Tests/AcademicTTSKitTests` (Swift Testing; JSON fixtures) |

The contract between them is JSON in snake_case (the app decodes camelCase, leniently). Each round
of changes is written down in `docs/superpowers/specs/YYYY-MM-DD-*-design.md`.

## Service: `src/academic_tts/`

| Module | Role |
|---|---|
| `server.py` | entry point launchd runs; sets offline/telemetry env, starts uvicorn |
| `app.py` | FastAPI app: `/health`, `/v1/models`, `/v1/audio/voices`, `/v1/audio/speech`, `/admin/*`; mounts the Studio router; auth (token + Tailscale identity) |
| `runtime.py` | **the GPU runtime**: one worker thread owns every model; interactive lane (FIFO) before batch lane (priority heap); hold-off, per-frame preemption, memory-yield hooks, idle unload |
| `engines.py` | MLX engines (Drama 3 BF16/int8): load, synthesize, `synthesize_unit` for the Studio |
| `normalize.py` | scientific-text normalization (symbols, units, Greek, notation) |
| `audio.py` | trim, gain, plausibility checks, encoding |
| `cache.py` | bounded on-disk audio cache for OpenReader requests |
| `config.py` | settings: `config/academic-tts.toml` + git-ignored `config/local.toml`; `STUDIO_DEFAULTS` |
| `cli.py` | `atts …` (service control, models, `studio …`, `menubar`, install helpers) |
| `doctor.py` | `atts doctor` |
| `menubar.py`, `macapp.py` | the old PyObjC menu (fallback: `atts menubar --python`) and its launcher app |

### Studio: `src/academic_tts/studio/`

```
import ─ ingest.py (EPUB lxml / PDF PyMuPDF) → textmodel.py (Book → Section → Paragraph) ─ store.py
take/render job (jobs.py JobManager, one at a time, resumable steps) runs a pipeline (pipelines.py):
  enrich ─ enrich.py + llm.py (LM Studio; JSON edits → cues.py offsets, verified)
  narrate ─ plan_units (≤ 1,200-byte units) → synth.py generate_unit (Drama 3, preemptible,
            cross-paragraph history, sentence pauses at chunk joins) → checks.py (Whisper WER,
            one retry) → align.py (word timings, takes only)
  package ─ assemble.py (FLAC units → AAC −18 LUFS .m4a per chapter → .m4b with chapters + cover)
api.py ─ /studio/* routes (local-only); report.py ─ HTML/Markdown sample reports
```

| Module | Role |
|---|---|
| `jobs.py` | `JobManager`: picks the next job (takes > renders > calibration; renders by `queue_pos`), waits for Zotero, swaps LLM ↔ Drama 3, pause/resume/cancel, queue hold, resume after restart |
| `pipelines.py` | `TakePipeline`, `RenderPipeline`, `CalibratePipeline`; `StudioServices` (what the API calls: takes, renders, queue view, section states); `plan_units`, `narrate_unit`, `take_segments` |
| `api.py` | the router; thin — logic belongs in `StudioServices` |
| `cues.py` | cue grammar, palette (`config/cues.toml`), rendering cues into TTS text, escaping book brackets |
| `enrich.py` / `llm.py` | windows of paragraphs → LLM edits → applied cues; cache per window |
| `synth.py` | Drama 3 unit generation (mirrors mlx-audio 0.6.9 `Model.generate`) + `join_chunks` |
| `checks.py` / `align.py` | Whisper word-error check / Qwen3-ForcedAligner word timings |
| `assemble.py` | ffmpeg plumbing: FLAC, AAC, loudness, m4b |
| `store.py` | the on-disk state (below) |

### `/studio` API (see `api.py`)

`GET status, events (SSE), books, books/{id}, books/{id}/sections/{sid}, books/{id}/passages,
books/{id}/cover, books/{id}/takes, takes/{id}, takes/{id}/audio, books/{id}/chapters/{sid}/audio,
queue, jobs, jobs/{id}, palette, settings` ·
`POST books, books/{id}/takes, takes/{id}/align, books/{id}/renders, queue/order, queue/hold,
queue/release, jobs/{id}/{pause|resume|cancel}, calibrate, policy` ·
`PATCH books/{id}/sections, takes/{id}, settings` · `DELETE books/{id}, takes/{id}`

## App: `apps/AcademicTTS/`

| Path | Role |
|---|---|
| `Sources/AcademicTTS/AcademicTTSApp.swift` | `@main`: `MenuBarExtra` + `Window("Audiobook Studio")`; launch intent, single instance |
| `Sources/AcademicTTS/Snapshot.swift`, `StatusItemDump.swift` | dev aids: `--snapshot DIR [--demo]`, `--dump-status-item DIR` |
| `Sources/AcademicTTSKit/Models.swift` | every API type (lenient `Decodable`) |
| `…/APIClient.swift`, `EventStream.swift` | HTTP client (token from `~/Library/Application Support/academic-tts/api.token`), SSE |
| `…/AppState.swift` | the observable app state: status, books, jobs, takes, selection, player |
| `…/AudioPlayer.swift` | playback (word highlighting polls it at ~30 Hz while playing) |
| `…/GPUMonitor.swift` | GPU utilization from IOKit (`IOAccelerator` → `PerformanceStatistics`), sampled every 2 s, 10-minute history |
| `…/Panel/` | menu bar panel cards and the menu bar icon (`MenuBarIcon` draws a template image) |
| `…/Studio/` | Home, Rendering (queue + status), Library, Chapters, Tune (enriched text, timing, player), takes library, Render (chapter picker, plan), settings, commands |
| `…/Studio/RenderingView.swift`, `QueueModel.swift` | the Rendering page: now rendering, System (GPU, memory, models), Up Next (reorder, hold), History; queue order, start/finish times, speed |
| `…/Studio/ChapterPicker.swift`, `ChapterStates.swift` | the Render page's chapter picker: per-chapter state, filters and counts, search, groups, ranges, keyboard; why a chapter needs attention |
| `…/Studio/LibraryView.swift`, `LibraryModel.swift`, `BookActions.swift` | the Library table (status, search, filter, sort, multi-select), Add to Render Queue, the book menu shared by Home, sidebar and Library |
| `…/PreviewData.swift` | demo data for `--demo`, previews and snapshots |

Pure logic sits in small types next to the views (e.g. `Timing.swift`, `RenderPlan.swift`,
`TakesLibrary.swift`, `HomeModel.swift`, `ChapterStates.swift`, `QueueModel.swift`, `LibraryModel.swift`)
so it can be tested without UI.

## State on the Mac (not in git)

| What | Where |
|---|---|
| API token | `~/Library/Application Support/academic-tts/api.token` (0600) |
| Studio data: books, takes, jobs, enrichment cache, `settings.json`, `queue.json` | `~/Library/Application Support/academic-tts/studio/` |
| Finished audiobooks | `~/Audiobooks/<Author> – <Title>/` |
| Model weights (pinned) | `~/.cache/huggingface/hub/` |
| Logs | `~/Library/Logs/academic-tts/` |
| Machine-specific config | `config/local.toml` (git-ignored) |

## Everything else

| Path | What |
|---|---|
| `config/` | `academic-tts.toml` (service + `[studio]`), `models.toml` (pinned revisions), `voices.toml`, `pronunciations.toml`, `cues.toml` (calibrated palette) |
| `voices/` | synthetic reference voices (personal recordings are git-ignored) |
| `launchd/` | LaunchAgent templates; `scripts/install.sh`, `build-app.sh`, `uninstall.sh`, `readme-images.sh`, `fetch-openreader.sh` |
| `bench/` | benchmarks and measurements: `run_benchmark.py`, `priority_test.py`, `normalization_eval.py`, `sentence_gaps.py`, … |
| `results/` | measured results (BENCHMARKS, PRIORITY, cue calibration, samples, app screenshots in `results/app/`) |
| `tests/openreader/` | OpenReader's own provider code run against the server (`atts contract-test`) |
| `docs/` | user and design docs; `docs/superpowers/specs|plans/` hold each round's design and plan |

## Recipes

- **New `/studio` field or endpoint:** `StudioServices` (+ `api.py` route) → pytest in
  `tests/studio/test_api_studio.py` → Swift model in `Models.swift` (lenient) + `APIClient` method
  → fixture + decoding test → UI → docs.
- **New job step:** yield a `Step(phase, stable_key, run, needs)` from a pipeline; `needs` is
  `none | llm | tts` (the manager arranges memory and waits for Zotero before model steps).
- **New cue:** add it as a candidate in `pipelines.CANDIDATES`, run `atts studio calibrate`, and keep
  it only if it passes (`config/cues.toml`, report in `results/cues/`).
- **New screen:** view + pure model type in `AcademicTTSKit/Studio/`, demo data in `PreviewData`,
  a shot in `Snapshot.swift`, tests for the model type.
- **New voice:** `bench/design_voices.py` → `voices/` + `config/voices.toml`.
