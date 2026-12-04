# Audiobook Studio Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn EPUB/PDF books into chapter-split audiobooks with LLM-inserted Drama 3 delivery cues, tuned on samples first, driven from a SwiftUI menu bar + Studio app, while Zotero/OpenReader keeps absolute priority.

**Architecture:** Everything runs inside the existing `academic-tts` FastAPI service: the GPU runtime gains an interactive lane (OpenReader) and a preemptible batch lane (Studio); a new `academic_tts.studio` package ingests books, asks LM Studio (Qwen3.8 27B, identifier `atts-enricher`) for cue edits as JSON, narrates paragraphs with Drama 3 (cross-paragraph history), checks them with Whisper, and packages `.m4a` chapters + an `.m4b`. A SwiftPM SwiftUI app replaces the PyObjC menu bar item and talks to `/studio/*`.

**Tech Stack:** Python 3.12 (uv), FastAPI, MLX 0.32.5 + mlx-audio 0.6.9 (pinned), lxml, PyMuPDF, httpx, ffmpeg; LM Studio 127.0.0.1:1234; Swift 6.4 / SwiftUI (macOS 27), SwiftPM.

**Spec:** `docs/superpowers/specs/2026-12-03-audiobook-studio-design.md` (read §6–§13 and §17 before any task). Cue syntax: `docs/DRAMA3-CUES.md`.

## Global Constraints

- Branch `feature/audiobook-studio`. Commits under Scott's git identity, **no `Co-Authored-By` or other Claude trailer**. Never push.
- Python 3.12 only; `mlx-audio==0.6.9` stays pinned. New runtime deps: `lxml>=5`, `pymupdf>=1.25` (add to `pyproject.toml`, then `uv lock && uv sync --extra dev`). No other new Python deps (no soundfile/jiwer/sse libs: use ffmpeg pipes, our own WER, Starlette `StreamingResponse`).
- Service binds 127.0.0.1 only; every `/studio/*` route requires the Bearer token (reuse `authorize`).
- Never log book text (log a 10-hex sha256 prefix), honoring `server.log_text = false`.
- Studio data under `~/Library/Application Support/academic-tts/studio/` (dirs 0700, files 0600); outputs in `~/Audiobooks/<Author> – <Title>/`.
- The Studio only ever loads/unloads the LM Studio instance with identifier `atts-enricher`, loaded with `--ttl 900 -c 16384`.
- OpenReader contract (`/v1/audio/speech`, `/v1/models`, `/v1/audio/voices`) must not change; `tests/test_api.py` keeps passing.
- Interactive lane: `/v1/audio/speech` and `/admin/*`. Batch lane: all Studio work. Defaults: `batch_holdoff_s = 60`, `enrich_holdoff_s = 300` (takes use 60).
- Book text is never altered: enrichment is stored as cue *offsets* over the unchanged paragraph text (see Task 5); TTS text is rendered from (text, cues).
- Expressiveness levels: Monotone 0–15, Natural 16–40, Lively 41–70, Theatrical 71–100; density targets per 1,000 words 0–4 / 4–10 / 10–20 / 20–35 (spec §8).
- Assembly defaults: paragraph gap 0.75 s, before sub-heading 1.2 s, after chapter title 1.8 s, chapter end 2.5 s; loudnorm −18 LUFS / −1.5 dBTP; AAC 64 kb/s mono.
- Swift app: SwiftPM package `apps/AcademicTTS`, bundle id `local.academic-tts.app`, installed to `~/Applications/Academic TTS.app`, `LSUIElement = true`, ad-hoc signed.

## Review Focus

1. **Book text that looks like cue syntax** (`[Illustration]`, `[1]`, `<`, `>`, `(aside)`, `<|`) must be read as text, never as a cue, and must never break the fidelity check → Task 5 test `test_book_brackets_render_as_text`.
2. **LM Studio down / model missing / not enough memory for the LLM** → the job pauses with a readable reason (`pause_reason="llm_unavailable"` + message), never crashes the service → Task 6 `test_unavailable_server_raises_llmerror`, Task 9 `test_llm_failure_pauses_job`.
3. **Service killed mid-render** → on restart the job resumes from the last completed unit; the chapter has no duplicated or missing paragraphs → Task 9 `test_resume_after_crash_skips_done_units`.
4. **Very long paragraph** (2,000+ words, e.g. legislation appendix) → split into units of ≤ 1,200 UTF-8 bytes at sentence ends, so no unit hits the watchdog or the 1,024-frame cap → Task 10 `test_long_paragraph_splits_into_units`.
5. **EPUB without nav/NCX titles, or with DRM** → titles fall back to the first heading, then "Section N"; encrypted content (`META-INF/encryption.xml` listing spine files) → `IngestError("This EPUB is DRM-protected")` → Task 3 tests `test_epub_without_nav_uses_headings`, `test_drm_epub_rejected`.

---

## API contract (shared by Python Tasks 11–12 and Swift Tasks 14–16)

All JSON; times in seconds; timestamps are Unix epoch floats. Field names are fixed here.

```jsonc
// GET /studio/status  (also pushed as SSE `event: status`)
{ "service": {"up": true, "uptime_s": 812, "version": "0.2.0"},
  "models":  {"loaded": [{"key": "drama3-bf16", "resident_gb": 72.7, "idle_s": 120, "unloads_in_s": 1680, "pinned": false}],
              "busy": "synth:drama3-narrator" /* or null */},
  "memory":  {"total_gb": 137.4, "available_gb": 41.0, "pressure": "normal", "drama3_gb": 72.7, "llm_gb": 0.0},
  "llm":     {"model": "qwen3.8-27b-mlx", "identifier": "atts-enricher", "loaded": false, "reachable": true},
  "zotero":  {"active": false, "last_request_s_ago": 840 /* null if never */, "queued": 0},
  "policy":  {"idle_unload_s": 1800, "pinned": false},
  "job": JobSummary /* or null */ }

// JobSummary  (GET /studio/jobs -> {"jobs": [JobSummary]}, GET /studio/jobs/{id}, SSE `event: job`)
{ "id": "j_20261204_0941_ab12", "kind": "render" /* take | render | calibrate */,
  "book_id": "b_ab12cd34", "book_title": "The Yosemite", "author": "John Muir",
  "status": "running" /* queued | waiting | running | paused | done | failed | cancelled */,
  "pause_reason": null /* zotero | take | user | llm_unavailable | memory | null */, "message": null,
  "phase": "narrate" /* extract | enrich | narrate | package */,
  "phases": {"extract": {"done": 1, "total": 1}, "enrich": {"done": 61, "total": 61},
             "narrate": {"done": 412, "total": 1004}, "package": {"done": 0, "total": 18}},
  "progress": 0.41, "current": "Ch. 6 · The Forest Trees in General", "eta_s": 8100,
  "audio_done_s": 9600.0, "audio_total_s": 23400.0, "created_at": 0.0, "started_at": 0.0, "finished_at": null,
  "settings": Settings, "take_id": null, "output": {"folder": null, "m4b": null},
  "chapters": [{"section_id": "s03", "title": "Chapter 1. The Approach to the Valley", "status": "done" /* pending|running|done */,
                "progress": 1.0, "duration_s": 4262.0}],
  "events": [{"at": 0.0, "text": "Paused 7 min: you were reading in Zotero"}] /* last 20 */ }

// Settings (a take's or render's style settings)
{ "voice": "drama3-narrator", "expressiveness": 55, "direction": "Calm and unhurried…",
  "advanced": {"paragraph_pause_s": 0.75, "read_titles": true, "allowed_kinds": null /* or ["line","point","span"] */} }

// Book  (GET /studio/books -> {"books": [Book]}, POST /studio/books {"path": "/abs/file.epub"} -> Book)
{ "id": "b_ab12cd34", "title": "The Yosemite", "author": "John Muir", "language": "en", "source": "epub",
  "added_at": 0.0, "has_cover": true, "status": "tuning" /* new | tuning | rendering | done */,
  "words_included": 60584, "est_audio_s": 23450.0,
  "sections": [{"id": "s03", "index": 3, "label": "Chapter 1", "title": "The Approach to the Valley",
                "kind": "chapter" /* chapter | front | back | appendix | other */, "include": true,
                "reason": null /* "front matter" | "back matter" | "table" | "too short" */, "words": 10936, "est_audio_s": 4233.0}],
  "output": {"folder": null, "m4b": null} }

// Take  (POST /studio/books/{id}/takes {"passage": Passage, "settings": Settings} -> JobSummary;
//        GET /studio/books/{id}/takes -> {"takes": [Take]}, GET /studio/takes/{id} -> Take)
{ "id": "t_0004", "book_id": "b_ab12cd34", "number": 4, "created_at": 0.0, "status": "done", "favorite": false,
  "settings": Settings, "passage": Passage, "duration_s": 178.2, "audio_url": "/studio/takes/t_0004/audio",
  "segments": [{"paragraph_id": "s05.p01", "start_s": 0.0, "end_s": 61.3, "text": "Few Yosemite visitors…",
                "cues": [{"kind": "line", "name": "with quiet wonder", "start": 0, "end": 0},
                         {"kind": "point", "name": "pause", "start": 211, "end": 211},
                         {"kind": "span", "name": "emphasis", "start": 640, "end": 660}]}],
  "checks": {"fidelity_ok": true, "cues": 6, "cues_per_1000": 13.0, "wer": 0.04, "dropped_edits": 1, "failed_units": 0} }

// Passage
{ "section_id": "s05", "start": 0, "end": 1 /* paragraph indices, end exclusive */, "title": "Ch. 3 · A Ride on an Avalanche", "words": 468 }
```

Other routes: `GET /studio/books/{id}` · `DELETE /studio/books/{id}` · `PATCH /studio/books/{id}/sections {"include": {"s01": false}}` → Book ·
`GET /studio/books/{id}/sections/{sid}` → `{"id", "title", "paragraphs": [{"id","kind","text"}]}` ·
`GET /studio/books/{id}/passages?mode=suggest|random` → `{"passages": [Passage]}` · `GET /studio/books/{id}/cover` (jpeg/png) ·
`PATCH /studio/takes/{id} {"favorite": true}` · `GET /studio/takes/{id}/audio` (audio/mp4) ·
`POST /studio/books/{id}/renders {"settings": Settings, "sections": null | ["s03",…], "from_take": null | "t_0004"}` → JobSummary ·
`POST /studio/jobs/{id}/pause|resume|cancel` → JobSummary · `GET /studio/books/{id}/chapters/{section_id}/audio` (audio/mp4) ·
`GET /studio/palette` → `{"version": 1, "calibrated": true, "point": [...], "span": [...], "line": {"free_form": true, "examples": [...]}}` ·
`GET /studio/settings` / `PATCH /studio/settings` → `{"batch_holdoff_s": 60, "enrich_holdoff_s": 300, "output_dir": "~/Audiobooks", "asr_check": true, "llm_model": "qwen3.8-27b-mlx", "default_voice": "drama3-narrator"}` ·
`POST /studio/policy {"idle_unload_s": 1800}` (applies + persists like the old menu) · `GET /studio/events` (SSE: `event: status` every 2 s when changed, `event: job` on every job change, `: ping` every 15 s).

---

## File structure

```
src/academic_tts/runtime.py          MODIFY lanes, hold-off, preemption, yield hooks
src/academic_tts/engines.py          MODIFY Drama3Engine.synthesize_unit
src/academic_tts/config.py           MODIFY Settings.studio section
src/academic_tts/app.py              MODIFY lane tagging; mount studio router; Studio startup/shutdown
src/academic_tts/cli.py              MODIFY `atts studio …`, app install/menubar switch
config/academic-tts.toml             MODIFY [studio] section
config/cues.toml                     CREATE palette (provisional; calibration rewrites)
src/academic_tts/studio/__init__.py
  textmodel.py   Book/Section/Paragraph dataclasses + JSON
  sentences.py   split_sentences
  ingest.py      ingest(), ingest_epub(), ingest_pdf(), IngestError
  cues.py        Cue, Palette, load_palette, render_tts_text, cue_positions
  llm.py         LMStudio client, LLMError
  enrich.py      Level, level_for, make_windows, build_request, apply_edits, Enricher
  synth.py       Turn, UnitAudio, generate_unit (preemptible, history)
  checks.py      Checker (Whisper), word_error_rate
  assemble.py    ffmpeg helpers: flac io, concat, loudnorm m4a, m4b
  store.py       Store (paths, atomic json, books, takes)
  jobs.py        JobRecord, JobManager
  pipelines.py   TakePipeline, RenderPipeline, CalibratePipeline, plan_units
  api.py         router
  report.py      sample/calibration HTML report
tests/studio/…   one test file per module (+ fixtures: tests/studio/fixtures/)
apps/AcademicTTS/                    CREATE SwiftPM package (Tasks 14–16)
scripts/build-app.sh                 CREATE
launchd/local.academic-tts.menubar.plist.in  MODIFY (launch the app binary)
docs/AUDIOBOOKS.md, README.md, docs/ARCHITECTURE.md   (Task 17)
```

---

### Task 1: Runtime lanes, hold-off, preemption, memory-yield hooks

**Files:** Modify `src/academic_tts/runtime.py`, `src/academic_tts/config.py`, `config/academic-tts.toml`, `src/academic_tts/app.py` (pass `lane="interactive"` explicitly where jobs are submitted); Test `tests/test_runtime_lanes.py`

**Interfaces — Produces:**
- `Runtime.submit(label: str, fn: Callable[[], Any], deadline: float | None = None, *, lane: Literal["interactive","batch"] = "interactive", priority: int = 0) -> Job` (batch: lower `priority` value runs first; FIFO within a priority; batch queue unbounded).
- `class Preempted(Exception)`; `Runtime.preempt_requested() -> bool` (true while an interactive job is waiting and a batch job runs).
- `Runtime.last_interactive: float` (monotonic; updated on interactive submit *and* completion); `Runtime.interactive_idle_s() -> float` (inf if never).
- `Runtime.batch_holdoff_s: float` (settable at run time).
- `Runtime.add_memory_yield_hook(hook: Callable[[float], bool]) -> None` — called from `_make_room` with the GB still missing, before raising `MemoryBudgetExceeded`; then availability is re-checked (existing `_available_after_release`).
- `Runtime.status()` adds `"batch_depth"`, `"interactive_idle_s"`, `"busy_lane"`.
- `Settings.studio: dict` (defaults when the table is absent: `batch_holdoff_s=60, enrich_holdoff_s=300, output_dir="~/Audiobooks", asr_check=true, llm_model="qwen3.8-27b-mlx", llm_identifier="atts-enricher", llm_base_url="http://127.0.0.1:1234", llm_context=16384, llm_ttl_s=900, llm_parallel=4, data_dir="~/Library/Application Support/academic-tts/studio"`).

Worker selection rule (the algorithm the tests pin): take the oldest interactive job if any; else, if a batch job exists and `interactive_idle_s() >= batch_holdoff_s`, take the best batch job; else wait on a `threading.Condition` with timeout = remaining hold-off (or until notified). `idle_sweep` also skips while batch jobs wait.

- [ ] **Step 1: Write failing tests** (use a `Runtime` built from the `settings` fixture; jobs are plain lambdas, no models)
  - `test_interactive_runs_before_queued_batch`: submit batch A (priority 0) with hold-off 0 while a blocker job runs, then interactive B → completion order `[B, A]`.
  - `test_batch_waits_for_holdoff`: `batch_holdoff_s = 0.5`; submit interactive, wait for it, submit batch → batch starts ≥ 0.45 s after the interactive finished.
  - `test_preempt_flag_set_while_batch_runs`: a batch fn loops `while not rt.preempt_requested(): sleep(0.01)` then raises `Preempted`; submit interactive after 0.1 s → batch future raises `Preempted` within 0.3 s and the interactive result arrives.
  - `test_batch_priority_order`: hold-off 0, three batch jobs priorities 2, 0, 1 queued behind a blocker → run order 0, 1, 2.
  - `test_memory_yield_hook_called_before_refusing`: monkeypatch `psutil.virtual_memory` to report 10 GB available, a hook that flips it to 200 GB and returns True → `rt.engine("drama3-bf16")` loads (FakeEngine) and the hook was called once with a positive number.
  - `test_existing_queue_full_still_503`: interactive queue limit unchanged (`max_queue`).
- [ ] **Step 2:** `uv run pytest tests/test_runtime_lanes.py -v` → FAIL (no `lane` parameter).
- [ ] **Step 3:** Implement per the interfaces above; add the `[studio]` table to `config/academic-tts.toml` with the defaults listed; `config.load_settings` fills defaults for a missing table.
- [ ] **Step 4:** `uv run pytest -q` → all pass (new + existing `tests/test_api.py`).
- [ ] **Step 5:** Commit `runtime: interactive/batch lanes with hold-off, preemption and memory-yield hooks`.

### Task 2: Preemptible Drama 3 unit generation with cross-paragraph history

**Files:** Create `src/academic_tts/studio/__init__.py`, `src/academic_tts/studio/synth.py`; Modify `src/academic_tts/engines.py`; Test `tests/studio/test_synth.py`

**Interfaces — Produces:**
- `@dataclass Turn: text: str; codes: np.ndarray  # int32 [num_codebooks, frames]` with `to_npz(path)` / `Turn.from_npz(path)`.
- `@dataclass UnitAudio: audio: np.ndarray (float32 mono); sample_rate: int; first: Turn | None; last: Turn | None; chunks: int`.
- `generate_unit(model, text: str, ref_samples: np.ndarray, ref_text: str, *, pinned: Turn | None, previous: Turn | None, should_stop: Callable[[], bool], max_frames: int = 1024, temperature: float | None = None, top_p: float | None = None, top_k: int | None = None) -> UnitAudio` — raises `runtime.Preempted` when `should_stop()` turns true (checked before every frame). Mirrors `Model.generate` (mlx-audio 0.6.9, `drama3.py:461-560`): `validate_text`, `split_text`, `model._voice`, `model.build_frames(voice.references, history, chunk)`, `model._frames(...)`, `model._result(...)`, `codec.reset_streaming_state()` at start, `mx.clear_cache()` after each chunk and in `finally`. History per chunk = `[pinned or first chunk of this unit, latest]` where `latest` starts as `previous`.
- `Drama3Engine.synthesize_unit(text, voice: VoiceSpec, *, pinned, previous, should_stop) -> UnitAudio` (uses `self._reference`, `_sampling(voice)`).
- `tests/conftest.py::FakeEngine.synthesize_unit` with the same signature (tone audio; records `pinned`/`previous` texts; honors `should_stop`).

- [ ] **Step 1: Write failing tests** with a fake model object (`build_frames` records its `history` argument and returns dummy frames; `_frames` yields 5 frames of `np.zeros(10, int32)`; `_result` returns an object with `.audio = np.ones(frames*1024)`; `codec.reset_streaming_state` no-op; `_voice` returns an object with `.references`):
  - `test_history_uses_pinned_and_previous`: two-chunk text (> 300 bytes), `pinned=Turn("P",…)`, `previous=Turn("Q",…)` → first `build_frames` history texts `["P","Q"]`, second `["P", <chunk 1 text>]`.
  - `test_without_pinned_first_chunk_is_pinned`: `pinned=None, previous=None` → second chunk's history texts `[<chunk 1>, <chunk 1>]` deduplicated to `[<chunk 1>]` (exactly what mlx-audio does: `[t for t in (pinned, latest) if t is not None]` with pinned is latest after chunk 1 → keep as one entry).
  - `test_should_stop_raises_preempted`: `should_stop` true after 3 frames → `Preempted`, and `mx.clear_cache` was called.
  - `test_returns_first_and_last_turns`: `result.first.text == chunk1`, `result.last.text == chunk2`, `chunks == 2`.
- [ ] **Step 2:** `uv run pytest tests/studio/test_synth.py -v` → FAIL.
- [ ] **Step 3:** Implement `generate_unit`, `Drama3Engine.synthesize_unit`, `FakeEngine.synthesize_unit`.
- [ ] **Step 4:** Tests pass. **On-device smoke** (Drama 3 BF16 must be loadable): `uv run python -m academic_tts.studio.synth --smoke` synthesizes two consecutive paragraphs (the second with `previous=first.last`) to `results/studio-smoke/` and prints durations + RTF; expect RTF 0.5–0.7 and no exception.
- [ ] **Step 5:** Commit `studio: preemptible Drama 3 generation with cross-paragraph history`.

### Task 3: Text model, sentence splitter, EPUB ingest

**Files:** Create `studio/textmodel.py`, `studio/sentences.py`, `studio/ingest.py`; Modify `pyproject.toml` (lxml, pymupdf) + `uv.lock`; Test `tests/studio/test_sentences.py`, `tests/studio/test_ingest_epub.py`, fixtures built in `tests/studio/conftest.py`

**Interfaces — Produces:**
- `Paragraph(id: str, kind: Literal["text","heading","subheading"], text: str)` with `sentences -> list[str]` (cached property using `split_sentences`); text is whitespace-normalized (single spaces, stripped).
- `Section(id: str, index: int, label: str, title: str, kind: Literal["chapter","front","back","appendix","other"], include: bool, reason: str | None, paragraphs: list[Paragraph])` with `words -> int` and `spoken_title -> str` (e.g. `"Chapter 1. The Approach to the Valley."`).
- `Book(id, title, author, language, source: Literal["epub","pdf"], source_sha256, sections, cover: bytes | None, cover_mime: str | None)`; `book.to_json() / Book.from_json()` (cover stored separately); ids: book `"b_" + sha256[:8]`, section `f"s{index:02d}"`, paragraph `f"{section_id}.p{n:03d}"`.
- `split_sentences(text: str) -> list[str]` — invariant `" ".join(split_sentences(t)) == t`; split after `.`, `!`, `?`, `…`, `;` is NOT a split; respects abbreviations (`Mr. Mrs. Dr. St. Mt. Ft. vs. etc. e.g. i.e. No.`), single initials (`J. Muir`), decimals, closing quotes/brackets after the terminator.
- `ingest(path: Path) -> Book`; `class IngestError(Exception)`.
- EPUB rules (spec §7): spine order; title from nav/NCX, else first `h1–h3`, else `"Section N"`; `label`/`title` from a heading split at `<br/>` (`"Chapter 1"` / `"The Approach to the Valley"`); `h1–h3` at the start of a spine item → section heading, later ones → `subheading` paragraphs; `p`, `blockquote`, `li`, `div` (leaf text) → text paragraphs; skip `img`, `figure`, `figcaption`, `pre`, `sup > a` footnote refs, elements with class containing `pagenum`/`caption`; tables → section reason `"table"` if > 50% of its words are in tables. Default excludes: Gutenberg header/footer (text contains `Project Gutenberg` in the first heading or `*** START`/`*** END` markers) → `front matter`/`back matter`; cover/toc/copyright → `front matter`; `< 40` words and not a chapter → `too short`; titles starting with "Appendix" → kind `appendix` (included unless table). Cover: OPF `meta name="cover"` or manifest item with `properties="cover-image"`. DRM: `META-INF/encryption.xml` referencing a spine file → `IngestError("This EPUB is DRM-protected")`.

- [ ] **Step 1: Write failing tests**
  - `test_split_sentences_roundtrip` on 6 tricky strings (abbreviation, initials, decimal `3.14`, `"Go!" he said.`, ellipsis, em-dash) — assert exact splits and the join invariant.
  - `test_yosemite_sections` (skip if the EPUB is absent): 21 sections with text; included = 17; first included section `label == "Chapter 1"`, `title == "The Approach to the Valley"`; excluded reasons for the Gutenberg header/license (`front matter`/`back matter`) and Appendix B/C (`table`); included words between 59,000 and 61,500; `s05` (Chapter 3) contains a subheading paragraph with text `"A Ride On An Avalanche"`.
  - `test_epub_without_nav_uses_headings` and `test_drm_epub_rejected` on tiny EPUBs written by a fixture helper `make_epub(tmp_path, chapters, nav=True, encrypted=False)`.
  - `test_book_json_roundtrip`.
- [ ] **Step 2:** Run → FAIL. **Step 3:** Implement. **Step 4:** Pass. **Step 5:** Commit `studio: text model, sentence splitter and EPUB ingest`.

### Task 4: PDF ingest

**Files:** Modify `studio/ingest.py` (add `ingest_pdf`); Test `tests/studio/test_ingest_pdf.py` (fixture generates a PDF with PyMuPDF: 3 chapters, 14-pt headings, 10-pt body, running header `"THE TEST BOOK"` and page numbers on every page, a hyphen-wrapped word, an outline)

Rules: outline (`doc.get_toc()`) level-1 entries → sections; else lines whose font size ≥ body size × 1.25 start sections; else 10-page sections. Lines repeated on ≥ 50% of pages at the same position (top/bottom 8%) and bare page numbers are removed; paragraphs = PyMuPDF text blocks joined; `word-\nnext` → `wordnext` when lowercase continues; text in fonts ≤ body × 0.8 in the bottom 15% → footnote, dropped. No text layer (< 20 chars per page on average) → `IngestError("This PDF has no text layer (scanned pages); OCR is not supported")`.

- [ ] **Step 1: Write failing tests:** `test_pdf_outline_sections` (3 sections, titles match), `test_pdf_running_header_and_page_numbers_removed`, `test_pdf_hyphenation_joined`, `test_pdf_without_outline_uses_font_size`, `test_scanned_pdf_rejected` (page with only an image).
- [ ] **Step 2–4:** Run → FAIL → implement → PASS.
- [ ] **Step 5:** Commit `studio: PDF ingest`.

### Task 5: Cue grammar, palette, TTS rendering

**Files:** Create `studio/cues.py`, `config/cues.toml`; Test `tests/studio/test_cues.py`

**Interfaces — Produces:**
- `@dataclass(frozen=True) Cue: kind: Literal["line","point","span"]; name: str; start: int; end: int` — offsets into the *unchanged* paragraph text (`line`: start=end=sentence start; `point`: start=end=insertion offset; `span`: [start, end)).
- `Palette(version: int, calibrated: bool, point: dict[str, str], span: dict[str, str], line_free_form: bool, line_min_level: str, line_examples: list[str])` where dict values are the minimum level name; `load_palette(path) -> Palette`; `Palette.allowed(level: str) -> dict[str, list[str]]` returning `{"point": [...], "span": [...], "line": bool}`; `Palette.to_json()`.
- `valid_cue_words(name: str) -> bool` — 1–5 words of letters, spaces, hyphens, apostrophes, commas.
- `render_tts_text(text: str, cues: list[Cue]) -> str` — escapes book text first (`[`→`(`, `]`→`)`, `<`→` less than ` only between digits/spaces else `‹`, `>` likewise `›`, `<|`→`‹|`), then inserts `[name] ` for line/point and `<name>…</name>` for spans; cues sorted by position, line before point at equal offsets.
- `cue_positions_valid(text, cues) -> list[str]` (reasons for any overlapping spans, point inside span, two lines on one sentence).
- Provisional `config/cues.toml` (`calibrated = false`): point `pause`=monotone, `long pause`=natural, `sighs`=theatrical, `laughs softly`=theatrical; span `emphasis`=natural, `slow`=lively, `whisper`=theatrical; line `free_form=true`, `min_level="natural"`, examples `["with quiet wonder","calm and warm","with rising excitement","solemnly","gently amused"]`.

- [ ] **Step 1: Write failing tests:** `test_render_line_point_span` (exact expected string), `test_book_brackets_render_as_text` (`"See [Illustration] and x<y."` with no cues → `"See (Illustration) and x‹y."`; with a point cue the cue stays `[pause]`), `test_overlap_rejected`, `test_palette_levels` (natural allows `emphasis`, `long pause`, `pause`, line; not `whisper`), `test_valid_cue_words` (rejects `"(soft)"`, `"a b c d e f"`, `"<x>"`).
- [ ] **Step 2–4.** **Step 5:** Commit `studio: cue grammar, palette and TTS rendering`.

### Task 6: LM Studio client

**Files:** Create `studio/llm.py`; Test `tests/studio/test_llm.py`

**Interfaces — Produces:**
- `class LLMError(Exception)` with `.reason: Literal["unreachable","missing_model","memory","bad_output","cancelled"]`.
- `LMStudio(base_url: str, model_key: str, identifier: str, context: int, ttl_s: int, *, lms_path: Path = ~/.lmstudio/bin/lms, transport: httpx.BaseTransport | None = None, run: Callable[[list[str]], subprocess.CompletedProcess] = subprocess.run, min_free_gb: float = 32.0)`
  - `reachable() -> bool` (`GET /api/v1/models`, 3 s timeout)
  - `is_loaded() -> bool` (any `loaded_instances[].id == identifier` in `GET /api/v1/models`)
  - `load() -> float` (no-op if loaded; checks model key exists, `psutil` available ≥ `min_free_gb` else `LLMError("memory")`; runs `lms load <model_key> --identifier <identifier> --ttl <ttl_s> -c <context> -y`; returns seconds)
  - `unload() -> bool` (`lms unload <identifier>` only if loaded; returns whether it was)
  - `chat_json(system: str, user: str, schema: dict, *, max_tokens: int = 1500, temperature: float = 0.3, timeout: float = 600) -> tuple[dict, dict]` → (parsed JSON, usage). Reads `message.content`, falling back to `message.reasoning_content` (measured quirk, spec §3); invalid JSON → `LLMError("bad_output")`; connection errors → `LLMError("unreachable")`.
- [ ] **Step 1: Write failing tests** with `httpx.MockTransport` + fake `run`: `test_chat_json_reads_reasoning_content`, `test_load_refuses_without_memory`, `test_unload_only_own_identifier` (another instance `"user-chat"` loaded → `run` never called with it), `test_unavailable_server_raises_llmerror` (`reason == "unreachable"`), `test_missing_model_key`.
- [ ] **Step 2–4.** **Step 5:** Commit `studio: LM Studio client`.

### Task 7: Enrichment

**Files:** Create `studio/enrich.py`; Test `tests/studio/test_enrich.py`

**Interfaces — Produces:**
- `LEVELS = {"monotone": (0, 15, 0, 4), "natural": (16, 40, 4, 10), "lively": (41, 70, 10, 20), "theatrical": (71, 100, 20, 35)}`; `level_for(expressiveness: int) -> str`.
- `@dataclass Window: paragraphs: list[Paragraph]; context: Paragraph | None`; `make_windows(paragraphs: list[Paragraph], target_words: int = 1000) -> list[Window]` (headings never enriched; never split a paragraph; a paragraph > target is its own window).
- `build_request(window, settings: dict, palette: Palette) -> tuple[str, str, dict, int]` → (system, user, json_schema, edit_cap). Numbering: sentences 1…n across the window. Schema: `{"edits":[{"sentence": int, "kind": enum, "cue": str, "phrase": str}]}`, kind enum = `"line"` (if allowed) + allowed point names + allowed span names; cap = `round(window_words * hi / 1000)` (hi = level's upper density), 0 for monotone-with-no-point → skip the LLM entirely. Prompt text: hard rules (never change words; phrase copied exactly, 2–8 words; cue words 1–4 for line; no brackets/parentheses), level description, `Listener's direction: …` verbatim, the read-only context paragraph prefixed `Context (do not edit):`. `PROMPT_VERSION = 1`.
- `apply_edits(window, edits: list[dict], palette, level) -> EnrichedWindow` where `EnrichedWindow = {paragraph_id: list[Cue]}` plus `.dropped: list[tuple[dict, str]]`; rules from spec §8 (unknown sentence, phrase not exactly once in the sentence, kind not allowed, invalid words, overlap) and per-paragraph cap (keep in reading order).
- `class Enricher(llm: LMStudio, palette: Palette, cache_dir: Path)`: `enrich(paragraphs, settings, *, parallel: int = 4, should_stop: Callable[[], bool] = lambda: False, on_window: Callable[[int, int], None] | None = None) -> dict[str, list[Cue]]`; per-window cache key = sha256 of (window texts, context text, level, expressiveness, direction, palette.version, PROMPT_VERSION, model_key) → `cache_dir/<key>.json`; windows run on a `ThreadPoolExecutor(parallel)`; `should_stop` checked before each window submit; LLM `bad_output` retried once at temperature 0.1, then the window gets no cues (recorded).

- [ ] **Step 1: Write failing tests** (fake LLM returning canned edits): `test_level_boundaries` (0→monotone, 15→monotone, 16→natural, 70→lively, 71→theatrical), `test_windows_respect_paragraphs`, `test_apply_edits_offsets` (line at sentence start; point before phrase; span exact), `test_apply_drops_bad_edits` (each drop reason), `test_density_cap`, `test_monotone_skips_llm_when_no_cues_allowed`, `test_cache_hit_skips_llm`, `test_text_never_changes` (property: for 50 random edit sets, rendered text with cues stripped by a regex for our cue forms == escaped source).
- [ ] **Step 2–4.** **Step 5:** Commit `studio: LLM enrichment with anchored, verified cue edits`.

### Task 8: Audio assembly, packaging, ASR checks

**Files:** Create `studio/assemble.py`, `studio/checks.py`; Test `tests/studio/test_assemble.py`, `tests/studio/test_checks.py`

**Interfaces — Produces:**
- `write_flac(path: Path, audio: np.ndarray, sr: int) -> None`; `read_flac(path: Path) -> tuple[np.ndarray, int]` (ffmpeg pipes, float32).
- `silence(seconds: float, sr: int) -> np.ndarray`; `concat(pieces: list[np.ndarray]) -> np.ndarray`.
- `encode_m4a(audio, sr, out: Path, *, title: str, album: str, artist: str, track: int | None) -> float` — two-pass ffmpeg `loudnorm=I=-18:TP=-1.5:LRA=11` (first pass `print_format=json`, second pass with measured values, `linear=true`), AAC 64k mono, `-movflags +faststart`; returns duration.
- `build_m4b(chapters: list[tuple[Path, str]], out: Path, *, title: str, author: str, cover: bytes | None) -> Path` — concat demuxer + `-c copy`, ffmetadata `[CHAPTER]` blocks (TIMEBASE=1/1000) from measured durations, cover as attached pic, `-f ipod`.
- `word_error_rate(reference: str, hypothesis: str) -> float` (lowercase, strip punctuation, numbers spelled via the service normalizer's number words where possible; Levenshtein over words).
- `class Checker(model_dir: Path)`: `transcribe(audio: np.ndarray, sr: int) -> str` (lazy-loads Whisper large-v3-turbo from the pinned snapshot `mlx-community/whisper-large-v3-turbo-asr-fp16@624c19c`, resampling to 16 kHz); `unload()`. Must run on the GPU worker (callers submit it as a batch job).
- [ ] **Step 1: Write failing tests:** `test_flac_roundtrip` (max abs diff < 1e-4), `test_encode_m4a_loudness` (−18 ± 1 LUFS via `ffmpeg -af ebur128` on output), `test_build_m4b_chapters` (`ffprobe -show_chapters` → 2 chapters with given titles, start of chapter 2 ≈ duration of 1 ± 0.05 s), `test_wer` (`"the cat sat"` vs `"the cat sat"` = 0; one substitution in 4 words = 0.25; punctuation ignored).
- [ ] **Step 2–4.** **Step 5:** Commit `studio: assembly, packaging and ASR checks`.

### Task 9: Store and job manager

**Files:** Create `studio/store.py`, `studio/jobs.py`; Test `tests/studio/test_store.py`, `tests/studio/test_jobs.py`

**Interfaces — Produces:**
- `Store(root: Path)`: `write_json(rel, obj)` (atomic: temp + `os.replace`, 0600), `read_json(rel, default=None)`; `import_book(path: Path) -> Book` (copies source to `books/<id>/source.<ext>`, ingests, saves `book.json`, `text/<sid>.json`, `cover`; re-import of the same file returns the existing book); `books() -> list[Book]`; `book(id) -> Book` (raises `KeyError`); `save_book(book)`; `delete_book(id)`; `book_dir(id) -> Path`; `take_dir(take_id) -> Path`; `job_dir(job_id) -> Path`; `enrich_cache_dir() -> Path`.
- `JobRecord` dataclass mirroring the JobSummary contract (`to_summary() -> dict`), persisted as `jobs/<id>/state.json`; events appended to `jobs/<id>/events.jsonl`.
- `class Pipeline(Protocol)`: `phases(job) -> dict[str, int]` (totals) and `steps(job) -> Iterator[Step]`, where `Step = (phase: str, key: str, run: Callable[[JobContext], None], needs: Literal["none","llm","tts"])`; done step keys are stored in `state.json["done"]` so a resumed job skips them (`key` is stable, e.g. `"narrate:s05.p003#0"`).
- `JobManager(store, runtime, settings, llm, pipelines: dict[str, Pipeline])`: `start()`/`stop()`; `submit(kind, book_id, payload) -> JobRecord`; `pause(id)`, `resume(id)`, `cancel(id)`; `active() -> JobRecord | None`; `jobs() -> list[JobRecord]`; `subscribe() -> queue.Queue` (events for SSE).
  - One job thread. Priority take(0) > render(1) > calibrate(2): between steps, if a higher-priority job is queued, the running job becomes `paused` with `pause_reason="take"` and is re-queued at the front of its priority; it resumes automatically.
  - Before an `llm` step: wait until `runtime.interactive_idle_s() >= (enrich_holdoff_s for render | batch_holdoff_s for take)` (status `waiting`, `pause_reason="zotero"`), then unload Drama 3 via `runtime.submit("unload:…", …, lane="batch", priority=-1)` and `llm.load()`. Before a `tts` step: `llm.unload()` if loaded.
  - Registers a runtime memory-yield hook: if `llm.is_loaded()`, set a flag that makes the running `llm` step stop, `llm.unload()`, return True; the job shows `pause_reason="zotero"` and later continues.
  - `Preempted` from a `tts` step → the step is retried (not marked done); each Zotero pause/resume appends an event ("Paused N min: you were reading in Zotero").
  - LLMError → job `paused`, `pause_reason="llm_unavailable"` (or `"memory"`), `message` = error text.
  - Keep-awake: while any job is `running`/`waiting`, a child `caffeinate -i -w <service pid>` runs; killed when idle.
  - On start: jobs found `running`/`waiting` → renders resume automatically; takes/calibrations become `paused` (`pause_reason="user"`).
  - ETA: enrich = remaining windows × mean seconds per completed window; narrate = remaining words × mean seconds per word so far (or 0.58 × 0.39 s/word before data).
- [ ] **Step 1: Write failing tests** (fake pipeline with 5 `none` steps that sleep 0.01 s, fake runtime with controllable `interactive_idle_s`, fake LLM): `test_job_runs_steps_in_order`, `test_resume_after_crash_skips_done_units` (run 3 steps, stop manager abruptly, new manager on same store → steps 4–5 only), `test_take_preempts_render_between_steps`, `test_llm_step_waits_for_zotero_holdoff`, `test_llm_failure_pauses_job`, `test_pause_resume_cancel`, `test_import_book_idempotent`.
- [ ] **Step 2–4.** **Step 5:** Commit `studio: persistent store and priority job manager`.

### Task 10: Pipelines — take, render, calibrate

**Files:** Create `studio/pipelines.py`, `studio/report.py`; Test `tests/studio/test_pipelines.py`

**Interfaces — Produces:**
- `plan_units(section: Section, cues: dict[str, list[Cue]], *, read_titles: bool) -> list[Unit]` where `Unit(key: str, paragraph_id: str, kind: Literal["title","heading","text"], tts_text: str, plain_text: str, gap_after_s: float, part: int)`; paragraphs whose rendered TTS text exceeds 1,200 UTF-8 bytes are split at sentence ends into parts (cues re-based per part).
- Narration step (per unit, `needs="tts"`): batch-lane job calling `engine.synthesize_unit(normalize(tts_text with cue spans protected), voice, pinned=<section's first unit .first>, previous=<previous unit .last>, should_stop=runtime.preempt_requested)`; trims silence (`audio.trim_silence`, 20/60 ms), runs `audio.plausibility`; if `asr_check`: `Checker.transcribe` (batch job) and WER vs `plain_text`; regenerate once if implausible or WER > 0.12; writes `units/<key>.flac`, `.json` (duration, attempts, wer, cue names), `.npz` (last turn, first turn for the section's first unit).
- `TakePipeline`: payload `{"passage": Passage, "settings": Settings}`; steps: `enrich` (one Enricher call over the passage paragraphs) → `narrate` units → `package` (`takes/<take_id>/take.m4a` via `encode_m4a`, `take.json` matching the Take contract with segment timings from unit durations + gaps).
- `RenderPipeline`: payload `{"settings", "sections": list[str] | None}`; steps: `extract` (snapshot included section ids) → `enrich` (one step per 4 windows) → `narrate` (per unit) → `package` (per chapter `encode_m4a` → `~/Audiobooks/<Author> – <Title>/NN – <Title>.m4a`, then `build_m4b`); updates `book.output`.
- `CalibratePipeline`: candidates = palette candidates + `["pause","long pause","sighs","laughs softly","gasps","clears throat"]` (point), `["emphasis","slow","whisper","soft","fast"]` (span), `["with quiet wonder","with rising excitement","solemnly","calm and warm","tense and urgent"]` (line); two probe sentences from The Yosemite (no book needed: fixed strings in the module); baseline: 3 takes without cues per probe; each cue: 2 takes per probe; metrics: spoken (`cue words found in transcript but not in probe`), WER, duration delta (s), max silence gap (≥ 300 ms counts), RMS delta in the cued span region estimated by proportional position; pass rule: never spoken, WER ≤ 0.15 in all takes, and (for `pause`/`long pause`/`slow`/`whisper`/`soft`) an effect outside the baseline's min–max range; line styles and vocal events pass on "not spoken + no failure" and are marked `effect="unmeasured"`. Writes `results/cues/<YYYYMMDD-HHMM>/report.md|html` + clips (moving older runs to `results/cues/_archive/`), and rewrites `config/cues.toml` with `calibrated = true` and only passing cues (keeping each cue's min level).
- `report.write_sample_report(out_dir: Path, takes: list[dict]) -> Path` → `index.html` with, per take: settings, enriched text (cue pills, same colors as the app), `<audio>` player, checks; used by the CLI (Task 12).
- [ ] **Step 1: Write failing tests** (FakeEngine + fake LLM + fake Checker, tmp store, The Yosemite fixture or a small EPUB): `test_take_pipeline_produces_take_json` (contract keys present, segments cover the audio, cue offsets valid), `test_render_pipeline_outputs_m4b` (2 short sections → 2 `.m4a` + `.m4b` with 2 chapters), `test_long_paragraph_splits_into_units` (2,300-word paragraph → ≥ 10 parts, each ≤ 1,200 bytes, joined plain text == paragraph), `test_history_passed_between_units` (FakeEngine saw `previous` = prior unit's last turn), `test_asr_failure_regenerates_once`, `test_calibration_pass_rule` (synthetic metrics table → expected pass/fail per cue).
- [ ] **Step 2–4.** **Step 5:** Commit `studio: take, render and calibration pipelines`.

### Task 11: Studio API, status, SSE, policy; wire into the service

**Files:** Create `studio/api.py`; Modify `src/academic_tts/app.py` (construct `Store`, `LMStudio`, `JobManager` in `create_app`, include router, start/stop in lifespan, version `0.2.0`); Test `tests/studio/test_api_studio.py`

Implements every route in the **API contract** above, exactly those field names. `/studio/events` uses `StreamingResponse(media_type="text/event-stream")`. `POST /studio/books` accepts only absolute paths to existing `.epub`/`.pdf` files (400 otherwise; `IngestError` → 422 with its message). `POST /studio/policy` calls `cli.persist_policy(keys, idle_unload_s=…, pinned=False, preload=False)` and `runtime.set_policy` for every model. `GET /studio/status` composes runtime status, LM Studio `reachable()/is_loaded()`, Zotero info (`interactive_idle_s`, interactive queue depth) and the active job.

- [ ] **Step 1: Write failing tests** (TestClient, FakeEngine, fake LLM injected via `create_app(settings, runtime, studio_deps=…)`): `test_status_shape` (all contract keys), `test_import_and_list_books`, `test_sections_patch`, `test_take_roundtrip` (POST → job done → GET take → audio 200 `audio/mp4`), `test_render_job_and_chapter_audio`, `test_events_stream_emits_status`, `test_studio_requires_token` (401), `test_policy_persists` (local.toml written in the tmp config dir).
- [ ] **Step 2–4.** **Step 5:** Commit `studio: HTTP API, live events and service wiring`.

### Task 12: CLI and sample report

**Files:** Modify `src/academic_tts/cli.py`; Test `tests/studio/test_cli_studio.py`

Commands (all talk to the running service via `api()`; long ones poll the job and print phase/progress lines):
`atts studio import PATH` · `atts studio books` · `atts studio sample BOOK_ID --section S05 --paras 0:1 --expr 0,35,60,85 [--voice V] [--direction TEXT]` (one take per expressiveness value, then `report.write_sample_report` into `results/audiobook-samples/<YYYYMMDD-HHMM>/` with audio copied in, older runs moved to `results/audiobook-samples/_archive/`; prints the `index.html` path) · `atts studio render BOOK_ID [--sections s07] [--from-take T] [--expr N] [--direction TEXT]` · `atts studio jobs` · `atts studio calibrate` · `atts studio status`.

- [ ] **Step 1:** failing tests for argument parsing + `sample` report generation against a fake `api()` (monkeypatched) → `index.html` contains 4 `<audio` tags and the expressiveness values.
- [ ] **Step 2–4.** **Step 5:** Commit `studio: atts studio CLI and sample report`.

### Task 13: Deploy and on-device validation (needs the real models)

No new code unless a check fails (then fix with a test first). Results go to `results/`.

- [ ] **Step 1:** `uv run pytest -q` → all pass. `atts restart`; `atts doctor` OK; `atts contract-test` passes (OpenReader contract unchanged).
- [ ] **Step 2: Priority measurement** — `bench/priority_test.py` (create): start a render job on Chapter 5 (narrate phase forced by pre-enriching), then replay OpenReader traffic (25 sentences from `bench/passages/academic.json`, prefetch 5 ahead, 2 concurrent, real playback timing) → record time-to-audio p50/p95 and timeouts; then load the LLM (`llm.load()`), send one speech request and record time-to-audio. Write `results/PRIORITY.md`. Pass: 0 timeouts, p95 time-to-audio within 1.5 s of the no-render baseline measured the same way; LLM-resident cold start < 45 s.
- [ ] **Step 3: Calibration** — `atts studio calibrate` → `results/cues/<run>/report.md`, `config/cues.toml` (`calibrated = true`). Commit palette + report (clips are git-ignored).
- [ ] **Step 4: Test clips for Scott** — `atts studio import "~/Developer/books/The Yosemite - John Muir.epub"`; `atts studio sample <id> --section s05 --paras 0:1 --expr 0,35,60,85 --direction "Calm and unhurried, like a ranger telling a story by the fire. Let the excitement build during the avalanche, then settle."` and a second passage (Chapter 1, paragraph 1, a descriptive one) → `results/audiobook-samples/<run>/index.html`. Inspect metrics: fidelity_ok everywhere, WER ≤ 0.12, no failed units; listen-free checks only — quality is Scott's call.
- [ ] **Step 5: Chapter 5 end to end** — `atts studio render <id> --sections s07 --expr 35` (Chapter 5, ~1,150 words) → `~/Audiobooks/John Muir – The Yosemite/05 – The Trees of the Valley.m4a` + `.m4b`; verify with `ffprobe` (duration ≈ 7–9 min, 1 chapter) and the job's events.
- [ ] **Step 6:** Commit `results: priority, cue calibration and sample runs` (reports only).

### Task 14: SwiftUI app — package, models, API client, menu bar panel

**Files:** Create `apps/AcademicTTS/Package.swift`, `Sources/AcademicTTSKit/{Models.swift, APIClient.swift, EventStream.swift, AppState.swift, ServiceControl.swift, Format.swift}`, `Sources/AcademicTTSKit/Panel/{PanelView.swift, ZoteroCard.swift, AudiobookCard.swift, MemoryCard.swift, MenuBarLabel.swift}`, `Sources/AcademicTTS/AcademicTTSApp.swift`, `Tests/AcademicTTSKitTests/{DecodingTests.swift, FormatTests.swift}` + `Tests/AcademicTTSKitTests/Fixtures/*.json` (copies of the contract examples)

**Interfaces — Produces:**
- `Codable` structs exactly mirroring the contract: `StudioStatus`, `JobSummary`, `PhaseProgress`, `ChapterProgress`, `StyleSettings`, `Book`, `BookSection`, `Take`, `TakeSegment`, `CueMark`, `Passage`, `Palette`, `StudioPrefs` (`keyDecodingStrategy = .convertFromSnakeCase`).
- `actor APIClient(baseURL: URL = http://127.0.0.1:8000, tokenURL: URL = ~/Library/Application Support/academic-tts/api.token)` with async methods named after the routes: `status()`, `books()`, `importBook(path:)`, `book(id:)`, `setIncluded(bookID:_:)`, `section(bookID:sectionID:)`, `passages(bookID:mode:)`, `createTake(bookID:passage:settings:)`, `takes(bookID:)`, `take(id:)`, `setFavorite(takeID:_:)`, `startRender(bookID:settings:sections:fromTake:)`, `jobs()`, `pause/resume/cancel(jobID:)`, `palette()`, `prefs()`, `updatePrefs(_:)`, `setIdlePolicy(seconds:)`, `warmup()`, `unloadModels()`, `audioURL(path:) -> URL` (adds `?token=` is NOT allowed: audio is fetched with the header into a temp file).
- `EventStream` (async sequence of `.status(StudioStatus)` / `.job(JobSummary)` from `/studio/events`, reconnects with backoff, falls back to 4 s polling).
- `@MainActor @Observable final class AppState` holding status, books, selection, takes, players; owned by the App.
- `ServiceControl`: runs `<ATTSProjectRoot>/.venv/bin/atts start|stop|restart` (`ATTSProjectRoot` read from Info.plist), copy API key, open log.
- `MenuBarExtra(isInserted:)` with `.menuBarExtraStyle(.window)`: `PanelView` per approved mockup B (header + ⋯ menu; Zotero card; Audiobook card with cover, phase steps, progress, chapter, time left, Pause/Resume, Play last chapter, Open Studio; Memory card with stacked bar, LLM line, idle picker 5/15/30 min/1 h/2 h/Never, Load now / Unload now; footer). `MenuBarLabel`: SF Symbols — nothing loaded `waveform` (dimmed), loaded `waveform` + "72 GB", enriching `sparkles` + "12%", narrating `waveform` + "41%", Zotero pause `book` + `pause.fill` + "41%".
- [ ] **Step 1:** failing `swift test` decoding tests for every fixture + `FormatTests` (`duration(4262) == "1 h 11 min"`, `eta(8100) == "≈ 2 h 15 min left"`).
- [ ] **Step 2:** `swift test --package-path apps/AcademicTTS` → FAIL. **Step 3:** implement. **Step 4:** PASS; `swift build -c release` succeeds with no warnings-as-errors.
- [ ] **Step 5:** Commit `app: SwiftUI menu bar panel and API client`.

### Task 15: SwiftUI Studio window

**Files:** Create `Sources/AcademicTTSKit/Studio/{StudioWindow.swift, LibrarySidebar.swift, ChaptersView.swift, TuneView.swift, EnrichedTextView.swift, InspectorView.swift, TakesList.swift, PlayerBar.swift, RenderView.swift, SettingsView.swift, ExportMenu.swift}`; Test `Tests/AcademicTTSKitTests/CueLayoutTests.swift`

Matches the approved mockups (`.superpowers/brainstorm/…/studio-window-v2.html`): `Window("Audiobook Studio", id: "studio")` with `NavigationSplitView` (Library sidebar + drop target accepting `.epub`/`.pdf` file URLs → `importBook`), toolbar segmented `Picker` Chapters | Tune | Render, `＋ Import` (NSOpenPanel), Export menu (Show in Finder / Open in Books, disabled until `output.m4b`). Tune: passage chip + Choose… (sheet listing sections → paragraph range) + Surprise me (`passages?mode=random`); mode picker With cues | Plain text | Changes; `EnrichedTextView` builds an `AttributedString` from `TakeSegment.text` + `cues` (pill colors: line purple `#BF5AF2`, point gray, span blue underline `#0A84FF`, vocal events orange `#FF9F0A`) and highlights the segment under the player time; check badges; `PlayerBar` (AVPlayer, play/pause, scrubber, time, 1×/1.25×/1.5× rate, A/B toggle that swaps to the other take at the same position); Inspector: voice picker (voices from `/v1/audio/voices`), Expressiveness slider 0–100 with Monotone/Natural/Lively/Theatrical labels and a caption from the palette, Direction `TextEditor`, Advanced disclosure (paragraph pause, read titles, allowed kinds), Generate Take N (disabled while a take runs; shows phase), Takes list (play, ★ favorite), "Use Take N for the whole book →" (switches to Render with its settings prefilled). Chapters: `Table` with include toggles, words, est. audio, reason badges; selecting a row shows its cleaned text. Render: settings summary, Start (estimates from words × 0.39 s/word × RTF 0.58 + enrich ≈ words/3,600 min), phase tiles, chapter list with play buttons for finished chapters, event log, Pause/Resume/Cancel, output folder. Settings: hold-offs, output folder, ASR check, LLM model.

- [ ] **Step 1:** failing `CueLayoutTests` (`cue pills inserted at offsets 0/211/640; span 640–660 gets underline attribute; highlight range for t=61.0 is segment 2`).
- [ ] **Step 2–4.** Build + tests pass; run the app against the live service and capture `screencapture -l<windowid>` screenshots of the panel and the three Studio tabs into `results/app/`.
- [ ] **Step 5:** Commit `app: Studio window (Chapters, Tune, Render)`.

### Task 16: App bundle, install, launchd switch

**Files:** Create `scripts/build-app.sh`, `apps/AcademicTTS/Resources/Info.plist.in`; Modify `src/academic_tts/macapp.py` (build via the script; keep icon drawing for `AppIcon.icns`), `src/academic_tts/cli.py` (`install_menubar` uses the app binary; `atts menubar --python` keeps the PyObjC fallback), `launchd/local.academic-tts.menubar.plist.in` (`ProgramArguments` = `@HOME@/Applications/Academic TTS.app/Contents/MacOS/AcademicTTS`)

`build-app.sh`: `swift build -c release --package-path apps/AcademicTTS`, assemble the bundle (binary, Info.plist with `CFBundleIdentifier=local.academic-tts.app`, `LSUIElement=true`, `ATTSProjectRoot=<repo>`, `LSMinimumSystemVersion=26.0`, icon), `codesign --force --sign - --timestamp=none`, `lsregister -f`.

- [ ] **Step 1:** `scripts/build-app.sh` → `~/Applications/Academic TTS.app` exists, `codesign -v` OK.
- [ ] **Step 2:** `atts menubar` → the old `academic-tts-menu` process is gone (`pgrep -f academic_tts.menubar` empty), `pgrep -x AcademicTTS` running, the icon is in the menu bar (screenshot `results/app/menubar.png`).
- [ ] **Step 3:** Quit from the ⋯ menu → stays closed; opening the app from `~/Applications` brings it back (launchd KeepAlive SuccessfulExit=false semantics as before).
- [ ] **Step 4:** Commit `app: bundle build, install and menu bar launch agent`.

### Task 17: Documentation, session log, final review

**Files:** Create `docs/AUDIOBOOKS.md` (workflow: import → chapters → tune → render; settings; where files live; Zotero priority behavior; troubleshooting: LLM not loading, memory, scanned PDFs); Modify `README.md` (feature summary, new commands, app), `docs/ARCHITECTURE.md` (lanes, studio package, app), `docs/UNINSTALL.md` (studio data, app); update `~/Developer/ClaudeCode_PromptHistory/2026-12-03-1-audiobook-studio-tts/SESSION_LOG.md`.

- [ ] **Step 1:** Write docs. **Step 2:** `uv run pytest -q` and `swift test` green. **Step 3:** Dispatch one fresh reviewer (most capable model) on the whole branch diff vs `master` (superpowers:requesting-code-review); fix confirmed findings with tests. **Step 4:** Commit `docs: Audiobook Studio`.
