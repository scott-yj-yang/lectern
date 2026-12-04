# Audiobook Studio — design

Status: approved by Scott on 2026-12-03 (conversation; final answers via the question card).
Branch: `feature/audiobook-studio`. Machine: Mac Studio M4 Max, 128 GB, macOS 27.2.

## 1. Intent

Turn books Scott owns (EPUB mainly, PDF too) into personal audiobooks with the Drama 3 voice the
academic-tts service already runs for Zotero, and make them *better than a flat read*: an on-device LLM
inserts Drama 3 delivery cues (pauses, emphasis, tone) before synthesis. The workflow is always
**tune on a sample → render the whole book by chapter**, driven from a SwiftUI app that lives in the
menu bar. Everything stays on the Mac.

First book: `~/Developer/books/The Yosemite - John Muir.epub` (Project Gutenberg, 16 chapters +
3 appendices, ~60.6k readable words ≈ 6.5 h of audio ≈ 3.8 h of synthesis at BF16's RTF 0.58).

## 2. Goals, non-goals, anti-goals

**Goals**
1. Researched cue schema for Drama 3, verified on this machine (`docs/DRAMA3-CUES.md`, calibration).
2. Pipeline: extract readable text → LLM enrichment (system prompt + Scott's direction + cue palette)
   → Drama 3 synthesis → per-chapter audio + one `.m4b` with chapter markers.
3. Test clips Scott can open easily, with the enriched text and quality metrics next to the audio.
4. SwiftUI app: rich menu bar panel (status, progress, model/memory/service controls) + Studio window
   (Chapters / Tune / Render), exactly as in the approved mockups.
5. Zotero/OpenReader keeps absolute priority over all book work.
6. LLM and Drama 3 are never in memory together; each is loaded for its phase and released after.

**Non-goals (v1)**: multiple character voices (later: speaker tags exist); using the Studio from the
MacBook over Tailscale (later: the API is URL-based); DRM-protected books; sharing audiobooks with
others (Fish Audio Community License: personal, non-commercial); cloud anything.

**Anti-goals (a failure even if everything "works")**
* The audiobook says words that are not in the book, or silently drops words.
* A Zotero sentence stalls, times out (OpenReader gives up after 60 s), or waits behind book work.
* Two big models resident at once → swapping / memory pressure.
* The Studio unloads or reconfigures any LM Studio model it did not load itself.
* A restart, crash or sleep loses hours of render progress.

## 3. Constraints and measured facts

| Fact | Value | Source |
|---|---|---|
| Drama 3 BF16 resident / peak | 72.7 / 76.9 GB; load 11–16 s from page cache | `results/BENCHMARKS.md` |
| Drama 3 BF16 warm RTF | 0.58 (p50) | same |
| LLM | `qwen3.8-27b-mlx` (LM Studio, MLX 8-bit, 29.5 GB on disk) | `lms ls` |
| LLM memory at 16k context | ~38.5 GiB (LM Studio estimate, low confidence) | `lms load --estimate-only` |
| LLM load | 22.7 s (27.5 GiB resident at 16k context, `--identifier atts-enricher`) | measured 2026-12-03 |
| LLM throughput | ~12–15 tok/s single stream; 4 concurrent windows ≈ 24 tok/s aggregate ≈ 3,600 words/min (Lively, cap-limited edits) → whole book ≈ 17–35 min | measured 2026-12-03 |
| LLM quirk | thinking cannot be turned off (`reasoning_effort`, `enable_thinking`, `/no_think` ignored); with `json_schema` the JSON arrives in `reasoning_content`, `content` is empty → client reads whichever is filled | measured |
| LLM JSON shape | descriptive keys + integer sentence numbers work (all anchors exact in 28/28 edits); single-letter keys produced empty edits | measured |
| LM Studio | server on 127.0.0.1:1234 (OpenAI-compatible); `lms load --identifier --ttl -c`, `lms unload <id>`, `lms ps`, REST `GET /api/v1/models` (`loaded_instances`) | probed |
| Free disk | 79 GB | `df` |
| OpenReader | `POST /v1/audio/speech` {model, voice, input, mp3}; whole clips (no streaming); 60 s timeout; prefetch 5 sentences ahead, 2 at once | `docs/OPENREADER.md` |
| Toolchain | Python 3.12 + uv, mlx 0.32.5, mlx-audio 0.6.9 (pinned), FastAPI; Swift 6.4.2 + Xcode | |
| ASR for checks | `mlx-community/whisper-large-v3-turbo-asr-fp16` (cached, used by `bench/`) | |

## 4. Approaches considered

* **A. Pipeline inside the existing TTS service (chosen).** One process owns the GPU worker, model
  lifecycle and Zotero's priority, so "Zotero first" and "one big model at a time" are enforced in one
  place. The SwiftUI app is a client of the service's local API. Cost: more code in the process Zotero
  relies on → book jobs are isolated in their own threads and fully resumable from disk.
* **B. Separate studio service.** Crash isolation, but every model hand-over (evict LLM so Zotero can
  load Drama 3; unload Drama 3 before enrichment) becomes a cross-process handshake with failure modes
  of its own, plus a second service to install and monitor.
* **Dropped: pipeline in the Swift app.** A 4-hour job would die with the app; the text/audio code
  already lives in Python.

Scott chose **A**, and asked to keep the menu bar component (the SwiftUI app *is* the menu bar item).

## 5. Architecture

```
SwiftUI app "Academic TTS" (menu bar panel + Studio window)
        │  HTTP 127.0.0.1:8000, Bearer token (same token file as OpenReader)
        ▼
academic-tts service (one process, launchd)
  ├─ /v1/audio/speech, /admin/*        (OpenReader, CLI — unchanged contract)
  ├─ /studio/*                          (new router: books, takes, renders, jobs, status, events)
  ├─ Runtime: GPU worker thread         (two lanes: interactive > batch; preemption; hold-off;
  │                                       memory-yield hooks)
  │     engines: Drama 3 (BF16/int8), Whisper (checks)
  └─ Studio: job manager thread         (extract → enrich → narrate → package; resumable)
        │ enrichment HTTP (OpenAI-compatible) + `lms` CLI for load/unload
        ▼
LM Studio (127.0.0.1:1234): model instance "atts-enricher" (qwen3.8-27b-mlx), loaded only for Enrich
```

New Python package `academic_tts.studio`:

| Module | Responsibility |
|---|---|
| `ingest.py` | EPUB / PDF → `Book` (sections, paragraphs, metadata, cover); default include/exclude |
| `textmodel.py` | dataclasses: Book, Section, Paragraph, Sentence ids (`s{section}.p{para}.{sent}`) |
| `sentences.py` | sentence splitter (abbreviations, decimals, quotes, initials) |
| `cues.py` | cue grammar: parse / strip / validate / render; palette loading (`config/cues.toml`) |
| `llm.py` | LM Studio client: ensure loaded (own identifier), chat with JSON schema, unload, memory checks |
| `enrich.py` | prompt building, windowing, edit application, fidelity verification, density caps, cache |
| `synth.py` | preemptible Drama 3 generation with cross-paragraph history (built on mlx-audio internals) |
| `render.py` | units plan, narration (batch lane), audio storage, ASR verification, assembly, packaging |
| `jobs.py` | persistent job state machine, queue, pause/resume/cancel, ETA, events, keep-awake |
| `store.py` | on-disk layout under Application Support |
| `calibrate.py` | cue calibration harness → `results/cues/` + `config/cues.toml` |
| `api.py` | FastAPI router `/studio/*` + SSE |

## 6. Zotero priority (runtime changes)

The runtime keeps its single GPU worker thread but gets **two lanes**:

* **Interactive**: everything from `/v1/audio/speech` (OpenReader), `/admin/warmup|load|unload|design`.
* **Batch**: all Studio work (tune takes, renders, calibration), with a sub-priority
  (take > render > calibration).

Rules:

1. **Interactive always first.** The worker takes an interactive job whenever one is queued.
2. **Preemption.** Batch synthesis runs in a generation loop that checks a `preempt` event between
   frames (one frame ≈ 46 ms of audio). An interactive submit sets the event; the batch unit aborts,
   its partial audio is discarded, and it is re-queued. Target: interactive job starts < 0.5 s after
   arrival when a batch unit is running (measured in M1).
3. **Hold-off.** Batch jobs start only when no interactive request has arrived or finished for
   `studio.batch_holdoff_s` (default 60 s; adjustable in the app). OpenReader's prefetch keeps
   requests flowing every few seconds while Scott reads, so book work stays paused while he reads.
4. **Memory yield.** If an interactive job needs a Drama 3 model that is not loaded and available
   memory is short, the runtime calls registered *yield hooks* before giving up: the Studio cancels its
   in-flight LLM request, unloads its LM Studio instance (`lms unload atts-enricher`), marks the job
   "paused for Zotero", and the load proceeds (≈ 20–30 s total, like today's cold start).
5. **Enrichment needs a quiet Zotero.** Enrich phases evict Drama 3, so they start only after
   `studio.enrich_holdoff_s` of Zotero silence (default 300 s for renders; takes use the 60 s batch
   hold-off because Scott is in the Studio). The Studio never unloads Drama 3 while an interactive job
   is queued or within the hold-off window.
6. **Model mismatch.** If Zotero uses a different Drama 3 variant than the book (e.g. int8 vs BF16),
   the runtime's normal budget logic swaps models; the book pauses and resumes after the hold-off.
7. Today's idle-unload, memory-pressure release and watchdog keep working; batch jobs update
   `last_used`, so a model is not idle-unloaded mid-render. The watchdog's `max_job_s` applies per
   unit (a unit is ≤ a few minutes).

## 7. Text extraction ("scope out the readable text")

**EPUB**: read the OPF (spine, metadata, cover), the nav document or NCX for titles; parse each spine
XHTML with lxml. Block elements → paragraphs; headings → section/sub-section titles; `<table>` →
flagged; images, page-number spans, footnote reference marks (`<sup><a>`), and `<pre>` are skipped;
poetry lines join with a pause. **PDF**: PyMuPDF (personal use; AGPL acceptable locally) — outline
(bookmarks) → chapters, else font-size heading detection, else 10-page sections; running headers /
footers / page numbers removed (repeated lines across pages), hyphenation joined, footnotes (small font
at page bottom) dropped.

**Default inclusion** (user can override any row): exclude cover/title/copyright/contents pages,
Project Gutenberg header and license (`*** START/END OF THE PROJECT GUTENBERG EBOOK` markers and the
"Project Gutenberg" header/footer items), index, sections that are mostly tables, and sections with
< 40 words that are not chapters. For The Yosemite this yields 17 of 21 spine sections, 60,584 words.

Chapter titles are spoken ("Chapter 3. Snow-Storms.") followed by a pause; sub-headings
("A Ride on an Avalanche") are spoken with a shorter pause.

## 8. Enrichment (LLM adds cues; the text never changes)

**Unit of work**: a window of consecutive paragraphs, ≈ 900–1,200 words, plus the previous window's
last paragraph as read-only context. Each sentence carries an id: `[s3.p12.2] text`.

**Output contract** (LM Studio `response_format: json_schema`, temperature 0.3, reasoning off):

```json
{"edits": [
  {"sentence": "s3.p12.2", "kind": "line",  "cue": "with quiet wonder"},
  {"sentence": "s3.p12.4", "kind": "point", "cue": "pause", "before": "though at such times"},
  {"sentence": "s3.p13.1", "kind": "span",  "cue": "emphasis", "text": "as if by enchantment"}
]}
```

* `line` → `[cue] ` prefixed to the sentence; `point` → `[cue] ` inserted before the anchor phrase;
  `span` → `<cue>text</cue>` around the exact phrase.
* **Application is deterministic** in Python. An edit is dropped if its sentence id is unknown, its
  anchor/phrase does not occur exactly once in that sentence, its cue is not allowed by the palette
  for that kind, it contains brackets/parentheses/angle brackets, or it is longer than 5 words.
* **Fidelity check**: strip all cues from the enriched paragraph → must equal the source paragraph
  byte for byte. True by construction; verified anyway, and a failure drops that paragraph's cues.
* **Density**: Expressiveness 0–100 maps to a level and a cap, enforced after application (keep the
  first edits in reading order per paragraph up to the cap; the prompt also states the target):

| Level | Slider | Allowed | Target cues / 1,000 words |
|---|---|---|---|
| Monotone | 0–15 | `pause` only | 0–4 |
| Natural | 16–40 | + `emphasis` spans, gentle line styles | 4–10 |
| Lively | 41–70 | + emotional line styles, `slow` spans | 10–20 |
| Theatrical | 71–100 | + vocal events (sighs, laughs…), `whisper` | 20–35 |

  Only cues present in the calibrated palette are ever allowed, whatever the level.
* **Direction**: Scott's plain-English direction goes into the prompt verbatim as "the listener's
  direction", subordinate to the hard rules (never change words; only palette cues).
* **Cache**: per window, keyed by (window text hash, palette version, prompt version, model id,
  level, slider value, direction). A tune take's paragraphs are reused by the render when settings
  match.
* **Throughput**: windows are sent 4 at a time (LM Studio runs parallel predictions); measured
  ≈ 3,600 words/min → ~17–35 min for this book. Sentences are numbered 1…n *within a window*; the
  model returns `{"edits":[{"sentence": int, "kind": "line"|"pause"|"emphasis"|…, "cue": str,
  "phrase": str}]}` and the per-window edit cap is computed from the density target.

## 9. Narration

* **Unit** = one paragraph (headings are their own units). Text = enriched paragraph, then the
  service's normalizer (cue spans protected from normalization).
* **Generation** (`synth.py`): reproduces `Model.generate` from mlx-audio (`split_text` →
  `build_frames` → `_frames` → `_result`) with two additions: a preemption check per frame and
  **cross-paragraph history** — the chapter's first chunk is pinned and the previous unit's last chunk
  is passed as history (the same scheme mlx-audio uses inside one text), so voice and prosody carry
  across paragraphs. The last chunk's (text, codes) is saved with each unit, so a resume restores
  continuity. Any change to mlx-audio's version must re-verify this module (pinned 0.6.9).
* **Checks per unit**: the existing plausibility check (duration vs. text, level) and a Whisper
  transcript compared with the plain text (word error rate after normalization; threshold 12 %,
  tunable). Failing units are regenerated once; a second failure keeps the better take and is listed
  in the job report.
* **Storage**: silence-trimmed audio as 16-bit FLAC per unit + JSON metadata (duration, attempts,
  WER, cue list). ~1–1.5 GB for this book; kept until the book is deleted (lets single chapters be
  re-rendered).

## 10. Assembly and output

Pauses (defaults, Advanced settings): 0.75 s between paragraphs, 1.2 s before a sub-heading, 1.8 s
after a chapter title, 2.5 s at the end of a chapter. Per chapter: concatenate → two-pass loudness
normalization (ffmpeg `loudnorm`, −18 LUFS integrated, −1.5 dBTP) → AAC 64 kb/s mono `.m4a`.
Book: chapter files joined into one `.m4b` with chapter markers, title/author tags and the cover.
Output folder: `~/Audiobooks/<Author> – <Title>/` (`<Author> – <Title>.m4b` + `NN – <Chapter>.m4a`).

## 11. Jobs

* Kinds: `take` (sample), `render` (book or selected chapters), `calibrate`.
* Phases: `extract → enrich → narrate → package`, each resumable at window/unit granularity; state in
  `jobs/<id>/state.json` written atomically after every unit.
* One job runs at a time; others queue. Pause/resume/cancel at any time.
* While a job is active the service holds a no-idle-sleep power assertion (`caffeinate -i -w <pid>`).
* On service start, interrupted jobs come back as *paused* (never auto-resumed after a crash; resume is
  one click) — except renders that were running, which resume automatically after the hold-off.
* ETA: enrich from measured tokens/s; narrate from remaining words × measured seconds-per-word.
* Events (state changes, progress, Zotero pauses, failures) go to `jobs/<id>/events.jsonl` and to the
  SSE stream.

**On-disk layout** (`~/Library/Application Support/academic-tts/studio/`, 0700):

```
books/<book_id>/book.json            metadata, sections, include flags, source hash
books/<book_id>/source.<epub|pdf>    copy of the imported file
books/<book_id>/text/<section>.json  paragraphs + sentence ids
books/<book_id>/cover.jpg
enrich/<cache_key>.json              enriched windows (shared by takes and renders)
units/<voice_fp>/<text_hash>.flac|.json|.npz   narrated units (+ last-chunk codes)
takes/<take_id>/take.json, take.m4a  tune samples
jobs/<job_id>/state.json, events.jsonl
```

## 12. Studio API (`/studio`, same Bearer token)

| Method & path | Purpose |
|---|---|
| `GET /studio/status` | one call for the menu bar panel: service, models, memory, LLM state, Zotero activity, active job summary |
| `GET /studio/events` | SSE: job progress, status changes |
| `GET /studio/books` · `POST /studio/books {path}` · `GET/DELETE /studio/books/{id}` | library; import by local path (Mac Studio only in v1) |
| `PATCH /studio/books/{id}/sections` | include/exclude rows |
| `GET /studio/books/{id}/sections/{sid}` | cleaned text of a section |
| `GET /studio/books/{id}/passages?mode=suggest|random` | passage suggestions for Tune ("Surprise me") |
| `POST /studio/books/{id}/takes` | {passage, voice, expressiveness, direction, advanced} → take job |
| `GET /studio/takes/{id}` · `GET /studio/takes/{id}/audio` | enriched text (segments + cues), checks, unit timings, audio |
| `POST /studio/books/{id}/renders` | {settings or from_take, sections?} → render job |
| `GET /studio/jobs` · `GET /studio/jobs/{id}` · `POST /studio/jobs/{id}/pause|resume|cancel` | jobs |
| `GET /studio/books/{id}/chapters/{n}/audio` | finished chapter audio |
| `GET /studio/palette` · `GET /studio/settings` · `PATCH /studio/settings` | calibrated cues; hold-offs, output folder, ASR check |

## 13. SwiftUI app

* SwiftPM package `apps/AcademicTTS/` (library target with views/models for previews and tests +
  executable target); `scripts/build-app.sh` builds release and assembles
  `~/Applications/Academic TTS.app` (Info.plist with `LSUIElement`, icon, ad-hoc signature).
  It replaces today's shell-launcher bundle and the PyObjC menu bar process: the launchd agent
  `local.academic-tts.menubar` launches the app binary (same KeepAlive semantics).
  `atts install` / `atts menubar` build-or-install it; `menubar.py` stays in the repo as a fallback
  (`atts menubar --python`) until removed later.
* **Menu bar panel** (`MenuBarExtra`, `.window` style) — approved mockup B: header with service state and
  ⋯ menu (restart/stop/start service, copy API key, open log, quit); Zotero card; Audiobook card
  (cover, title, phase steps, progress, chapter, time left, Pause/Resume, Play last finished chapter,
  Open Studio); Memory card (stacked bar, LLM state, idle-unload picker, Load/Unload). Icon states:
  nothing loaded · Drama 3 loaded (GB) · enriching % · narrating % · paused for Zotero.
* **Studio window** (`Window` scene, `NavigationSplitView`) — approved mockups: Library sidebar with
  drop target; toolbar segmented control **Chapters | Tune | Render**; Tune = passage chooser +
  "Surprise me", enriched text with cue pills (purple line style, gray pause, blue emphasis span,
  orange emotion) and the playing unit highlighted, check badges, player with A/B; inspector with
  Voice, Expressiveness slider (Monotone/Natural/Lively/Theatrical), Direction text, Advanced, Generate,
  Takes, "Use Take N for the whole book"; Chapters table; Render view with phases, per-chapter list
  (play finished ones), Zotero-pause log, Pause/Cancel, output folder.
* Networking: `URLSession` async/await + SSE; token read from the service's token file; base URL
  `http://127.0.0.1:8000` (a setting, so Tailscale use is a later change). Audio: `AVPlayer`.
* Follows system appearance (dark mode shown in the mockups).

## 14. Testing and quality assessment

* **pytest (hermetic, FakeEngine)**: lanes/priority/preemption/hold-off/memory-yield; EPUB extraction
  on The Yosemite (section count, defaults); cue grammar; edit application, fidelity, density caps;
  LLM client against a fake LM Studio; jobs resume after a simulated crash; assembly timing; API.
* **On-device checks** (scripts, results in `results/`):
  * `atts studio calibrate` → `results/cues/` + `config/cues.toml` (palette).
  * `atts studio sample` → `results/audiobook-samples/<run>/index.html`: per take, the enriched text
    (cues highlighted), audio player, metrics (cue density, fidelity, WER, durations, failures).
    Superseded runs move to `results/audiobook-samples/_archive/`.
  * Priority test: simulated OpenReader traffic (prefetch 5, 2 concurrent) against a running batch
    render: time-to-audio p50/p95, zero timeouts; LLM-resident → Zotero request → time to audio.
  * End to end: Chapter 5 of The Yosemite → `.m4a` + one-chapter `.m4b`.
* **Swift**: `swift build`, unit tests for the API models/decoding; app launched and screenshotted.

## 15. Milestones

1. **M1 Priority**: two lanes, hold-off, preemptible batch synthesis (`synth.py`), memory-yield hooks;
   tests; deploy; measure.
2. **M2 Cues**: cue grammar, calibration harness, palette from real measurements.
3. **M3 Text + enrichment**: ingest (EPUB/PDF), sentences, LLM client, enrichment; sample CLI;
   **test clips for Scott** (expressiveness 10 / 35 / 60 / 85 on 2–3 passages).
4. **M4 Render**: jobs, narration with checks, assembly, packaging; Chapter 5 end to end.
5. **M5 Studio API** + SSE + CLI (`atts studio …`).
6. **M6 SwiftUI app**: panel + Studio window; build/install script; launchd switch.
7. **M7 Docs**: README, ARCHITECTURE, `docs/AUDIOBOOKS.md`; session log.

## 16. Decisions left to the builder (and the calls already made)

Calls made in this design (Scott can revisit): Qwen3.8 27B via LM Studio under identifier
`atts-enricher`; JSON-anchored edits instead of rewriting; PyMuPDF for PDF; lxml for EPUB; SSE for
live progress; SwiftPM instead of an Xcode project; AAC 64 kb/s mono + `.m4b`; −18 LUFS; default
hold-offs 60 s / 300 s; ASR check on by default; Mac Studio only.

Left to the builder: exact prompt wording; window sizes; sentence splitter details; Swift view
structure and styling details within the mockups; thresholds after calibration data exists.

## 17. Builder-check resolutions (2026-12-03, decided by Claude while Scott was away)

1. **Takes vs. a running render.** A take interrupts a render at the next window/unit boundary
   (state is on disk, steps are idempotent); the render shows "paused for a sample", and resumes when
   the take finishes and the batch hold-off has passed. Model swaps follow the phase each job needs.
   Calibration never interrupts; it queues. Implemented as a job queue with priorities
   (take > render > calibrate) where the runner checks for a higher-priority job between steps.
2. **No stop-and-wait gates between milestones** (Scott approved building through). If calibration
   passes only a thin palette, the Expressiveness levels use whatever passed (a level with no allowed
   cues behaves like the one below it) and this is reported. "Better than a flat read" is judged by
   Scott by ear: every test-clip set includes an Expressiveness 0 (no cues) take of the same passage
   and voice as the baseline; the metrics only check fidelity and failures, not quality.
3. **LM Studio ownership.** The identifier `atts-enricher` is reserved for the Studio (the instance
   seen during the check was the Claude measurement run, since unloaded). The Studio loads it with
   `--ttl 900`, so an instance orphaned by a crash frees itself within 15 min, and it only ever
   unloads that identifier.
4. **Export button**: a menu with "Show in Finder" and "Open in Books" for the book's `.m4b`
   (disabled until one exists). ★ on takes = favorite flag; ⚙ in the panel opens the Studio settings.
5. **PDF scope**: PDFs with a text layer (outline → chapters, else headings by font size; running
   headers/footers and page numbers removed). Tested on a PDF generated from the EPUB text with headers
   and page numbers. Scanned PDFs (no text layer) are rejected with a clear message; OCR is out of scope.
