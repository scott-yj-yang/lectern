# Studio UI round 2 — design (2026-12-04)

Scott's requests after using the Studio (branch `feature/studio-ui-2`):

1. **Landing.** Opening the Studio lands on the first book's Chapters tab: the table shrinks
   into the middle and the preview is blank until a row is clicked. Wanted: a landing view that
   is easy, accessible and easy to move around.
2. **Takes library.** Takes show as "Take 23 · Expr 100" with no chapter or passage, and A/B
   always pairs with the last take played (even another passage). Wanted: know each take's
   chapter/passage and which takes to compare.
3. **Word-level highlighting** if possible; otherwise click a sentence to play from there
   without waiting for the whole take.
4. **Render page.** No way to choose which chapters to render or the style (only "Use Take N").
   Wanted: choose sections (multi-select, bulk unselect), choose the style, see what will happen.
5. **Weak sentence breaks.** Measured (results in the session log): silence at sentence
   boundaries where mlx-audio's ~300-byte chunks join has median 0.19 s (n = 25), against
   0.68 s inside a chunk (n = 41). Hypothesis: the weak breaks come from chunk joins, which
   generate each chunk as a separate turn and concatenate with no added pause. Test: pad joins
   to a target pause and re-measure on the same passages.

## Approaches (picked: A, approved "go ahead")

* **A. Word timings from a forced aligner (picked).** `mlx-community/Qwen3-ForcedAligner-0.6B-8bit`
  (1.28 GB, Apache-2.0, supported by mlx-audio 0.6.9) times every word after a unit is
  narrated; the app highlights words as they play and seeks on click.
* B. Sentence timings only (no download): exact at chunk joins, ±0.2 s from Whisper segments.

## Contract changes (service → app; JSON is snake_case, the app decodes camelCase)

### Take segments
Each `segments[]` entry (one per paragraph) gains two arrays. Offsets are Unicode scalar
offsets (Python `str` indices) into the segment's `text`; times are seconds in the take audio
(absolute, same clock as `start_s` / `end_s`).

```json
{"paragraph_id": "s09.p020", "kind": "text", "start_s": 0.0, "end_s": 105.14, "text": "…", "cues": [],
 "words":     [{"start": 0, "end": 3, "t0": 0.12, "t1": 0.31}, …],
 "sentences": [{"start": 0, "end": 88, "t0": 0.12, "t1": 5.84}, …]}
```

* `words`: every whitespace-separated word of `text` (punctuation attached), in order, aligned
  by the forced aligner. Missing or empty when the take has no word timings (old takes not yet
  backfilled, or the aligner failed): the app falls back to `sentences`, then to the paragraph.
* `sentences`: the paragraph's sentences. From the words when present; otherwise from the
  chunk joins (exact) with sentences inside a chunk spread by character length.
* Headings: `words`/`sentences` cover the heading text too.

### Takes
* `take.name`: `string | null` — a label you give a take (null = "Take N").
* `PATCH /studio/takes/{id}` accepts `{"favorite"?: bool, "name"?: string | null}` (either or both).
* `DELETE /studio/takes/{id}` removes the take and its audio → `{"deleted": "<id>"}`.

### Style
* `settings.advanced.sentence_pause_s` (float, 0–2, default 0.6): the pause between sentences
  where Drama 3's chunks join (existing silence counts toward it; never shortened).

### Books
* Each `sections[]` entry gains `rendered`: `{"file": str, "duration_s": float,
  "finished_at": float} | null` — the newest rendered chapter file that still exists.

## App (SwiftUI) — what each screen does

* **Home (landing):** a "Home" item at the top of the sidebar, selected when the app opens.
  Continue card for the most recent book (cover, title, status, progress, next actions: Tune,
  Render, Show in Finder); library grid of every book; import drop zone (EPUB/PDF) with a
  Choose File button; activity (running job with progress, recent takes and renders); service
  strip (Drama 3 / LLM / Zotero priority). Keyboard-navigable, VoiceOver labels.
  Chapters tab: the table fills the height and the first readable chapter is selected, so the
  preview is never blank.
* **Takes library (Tune):** takes grouped by passage ("Ch. 7 · The Big Trees · ¶ 20 · 212
  words"), newest first; each row: name or "Take N", level + expressiveness, voice, direction
  excerpt, duration, when, WER / cue count, favorite. Filters: this passage / all, favorites.
  Rename and delete from the row's menu. A/B: pick two takes of the same passage ("Compare"),
  the player switches between them at the same position.
* **Text while playing:** the word being spoken is highlighted and its sentence tinted; click
  any word to play from there (fallback: sentence, then paragraph).
* **Render page:** section picker (checkbox per section with number, title, words, length,
  "rendered" badge; click / shift-click range / ⌘-click; All, None, Chapters only, Invert, Not
  yet rendered); style: from a take (shows its settings) or custom (voice, expressiveness,
  direction, advanced incl. sentence pause); summary (chapters, words, audio length, estimated
  time, output folder, chapters that will be replaced) and Start. Sends `sections` explicitly.

## Builder's calls (mine)

* Word timings are computed for takes only (renders keep today's path; chapter highlighting
  can reuse the same code later).
* Alignment runs on the batch lane after a unit passes its checks; a failure leaves the unit
  without words (never fails the take). The aligner is unloaded with Whisper after a take.
* Existing takes are backfilled once by `atts studio align-takes` (reads the stored unit FLACs).
* The aligner model is pinned by revision like the ASR model (`aligner_repo`, `aligner_revision`).
