# Reader: read the book, play the audiobook from any sentence

Status: approved by Scott 2026-12-08 ("Yes, build it"; both views, with a switch in the app).

## Why

The audiobook is long (The Yosemite: 21 sections, Ch. 1 alone is 87 min). Scott wants to read it
like a book in Apple Books, and when a chapter is rendered, start the narration at the sentence
he is looking at, with the text following the voice. Lectern already has word timings for takes
(Qwen3-ForcedAligner; sentence starts within 120 ms of a pause, `docs/AUDIOBOOKS.md`) and plays
from any clicked word in Tune. Renders do not time words yet (`narrate_unit(align=False)`).

## Goals

- A **Read** page per book (Chapters · Read · Tune · Render) with a chapter list, the text in a
  comfortable reading layout, text size, light / sepia / dark, and the last position remembered.
- Two views, switched in the toolbar:
  - **Text**: the text Lectern extracted (the words the narrator read). Exact sync.
  - **Original**: the EPUB's own pages (styles, images) in a web view, with the same sync on the
    paragraphs Lectern read. EPUB books only; PDF books show Text only (the switch is disabled
    with a tooltip saying why).
- In a rendered chapter: click a sentence to play the chapter's audio from it (a ▶ shows beside
  the hovered sentence as the affordance). While playing, the sentence (and word, when timed) is
  highlighted and the page follows; scrolling away stops following and shows "Back to playing".
  At a chapter's end, playback goes on to the next rendered chapter.
- Chapters not rendered are readable with no ▶ and a quiet "Not rendered yet" note.

## Non-goals

- Pagination (scroll per chapter is enough for now), annotations, bookmarks beyond "last position",
  search (the passage picker adds search), PDF original pages.

## Anti-goals

- Never change the book's words (invariant 3). Never load anything from the network in the
  Original view. Never slow Zotero (invariant 1): all alignment runs on the batch lane.

## Approaches considered

- Text view source: extracted text (exact sync, no images) vs original EPUB pages (faithful,
  looser sync). Scott chose **both, with a switch**.
- Sentence timing for rendered chapters: (a) run the aligner over the stored unit audio
  (accurate, like `align_take`); (b) estimate from `chunk_starts` and character counts (free,
  coarse). Chosen: (a), with paragraph starts (exact today, from unit durations) as the fallback
  until a chapter is timed.

## Design

### Service

1. `GET /studio/books/{book_id}/sections/{section_id}/reading` →
   ```json
   {"section_id": "s05", "rendered": true,
    "audio": {"file": "/abs/path/04 – Snow-Storms.m4a", "url": "/studio/books/{id}/chapters/s05/audio",
              "duration_s": 864.2, "job_id": "j_…"},
    "timing": "words",            // "words" when every text unit has word_times, else "paragraphs"
    "aligning": false,            // an align job for this chapter is queued or running (false while it waits for Resume)
    "segments": [ … ]}            // same shape as a take's segments (take_segments)
   ```
   Built from the newest rendered chapter (`section_states` → `rendered[sid]`): re-plan the units
   with that job's cues and settings, `assemble_units` spans, unit metas → `take_segments`.
   Not rendered → `rendered: false, audio: null, segments: []`. The times must match the m4a
   (it is the same assembled audio).
2. `POST /studio/books/{book_id}/sections/{section_id}/align` → queues (or returns the existing)
   batch job that runs the aligner over that rendered chapter's stored units that lack
   `word_times` and writes them into the unit metas. Step keys `align:{sid}:{unit.key}`
   (resumable, invariant 6); unloads the aligner when done. Reading reports `aligning` while it runs.
3. Renders time words as they go **if measured cheap**: bench the aligner on real units
   (seconds per unit vs narration seconds; `bench/`, result in `results/`). If it adds ≤ 5 % to
   render time, renders pass `align=True` (config `studio.align_renders`, default true); otherwise
   default false and the reader's on-demand align covers it. Record the numbers either way.
4. Original pages: `GET /studio/books/{book_id}/pages/{section_id}` → the section's XHTML from
   the stored `source.epub` (section `sNN` = spine item NN), with `data-pid` on every element that
   became a paragraph (re-run ingest's `_blocks` walk on the same file; the heading taken as the
   label/title gets `data-pid="sNN.title"`), `<script>` removed. `GET /studio/books/{book_id}/epub/{path}`
   serves the EPUB's resources (CSS, images, fonts) — only paths in the OPF manifest. 404 for PDFs.
   All local-only like the rest of `/studio`.

### App

- `BookPage.read`. `ReaderView`: chapter list (rendered ones marked), toolbar (Text | Original,
  A− A+, theme), the text, and a player bar for the chapter audio (play/pause, ±15 s, speed,
  position in the chapter).
- Text view: serif ~17 pt, measure ≤ 680 pt, headings styled; reuse Tune's timing/hit-testing
  (`Timing.swift`, `EnrichedTextView`) by generalizing it from a take to segments + an audio file,
  rather than writing a second one. Design the text view so a later change can add selecting a
  run of sentences (the passage picker builds on it).
- Original view: `WKWebView` with content JavaScript disabled; a `WKURLSchemeHandler`
  (`lectern-book://`) fetches pages and resources from the service and nothing else (other
  navigations cancelled); an injected script in its own content world wraps each `[data-pid]`
  element's sentences (offsets from the segments, using ingest's whitespace normalization),
  highlights the playing one, and posts clicks back.
- Opening a rendered chapter whose `timing` is `paragraphs` and not `aligning` asks the service
  to align it; until then a click plays from its paragraph's start.
- Audio: `AudioPlayer.load(file:)` with the local m4a path from `audio.file`.
- Remember per book: section, paragraph, view, theme, text size.
- Contract on both sides: Swift models with lenient decoding + fixture tests; pytest API tests.

### Docs
`docs/AUDIOBOOKS.md` (Read page), `PROJECT.md` (new files/endpoints), README feature list,
screenshots via `--demo --snapshot` (old ones to `results/app/_archive/`).

## Left to the builder
Exact layout and spacing, how the ▶ affordance looks, theme colors, the player bar's controls,
whether the reader's text is SwiftUI or AppKit-backed (performance on a 10,800-word chapter decides).

## As built (2026-12-08)

Service (`feature/reader-service`) and app (`feature/reader-app`) were built in parallel and merged;
the branch was then renamed with `scripts/rename_to_lectern.py` and merged with the rename.
Where it differs from the design above:

- `timing` is `"words"` or `"paragraphs"` only: without word times, `take_segments` places
  sentences by character position, so a sentence carries its paragraph's `start_s`/`end_s` and a
  click plays from the paragraph's start. (A Snow-Storms paragraph runs 292 s, which is why the
  Read page asks for alignment as soon as a rendered chapter opens.)
- The title segment is `paragraph_id: "sNN.title"`, `kind: "heading"`, `text` = the spoken title.
- Pages come back as `text/html` with their EPUB path in `X-Epub-Path` / `Content-Location`; the
  app inserts a `<base>` so relative resources load through `epub/{path}`. HTML resources get the
  same cleaning as pages.
- Align jobs go after takes and before renders (`KIND_PRIORITY` 0.5): a running render pauses at
  its next unit while a chapter is timed; they are not in `/studio/queue` and run when it is held.
- `studio.align_renders` defaults to **false** until `bench/align_cost.py` has measured the cost on
  this Mac with the GPU free (not yet run: a render was running).
- The Text view is a lazy stack (first layout 20 ms vs ~1,060 ms eager on a 22.6k-word chapter).
- `studio/jobs.py` changed (job priority is a float): re-run `bench/priority_test.py` when the GPU is
  free (CLAUDE.md invariant 1).
