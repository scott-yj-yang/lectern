# Pauses at chapter ends, headings and section breaks; repackaging — design

*2026-12-09. Branch `fix/chapter-pauses`.*

## Why

Scott, after listening to *Ace* (render `j_20261208_223212_5bde`, 17 chapters, 10.7 h): "I want to
have a brief pauses between the subchapter header and the content, and a slightly longer pause at the
end of the chapter. Currently it goes straight into the next chapter when the first chapter finished,
and the breaking between the sub chapter paragraph is not so clear."

The code meant to leave these pauses (`plan_units`: 1.2 s before a heading, 0.9 s after one, 1.8 s
after the chapter title, 2.5 s at the chapter's end; the 2026-12-03 design §10 says the same). What the
listener heard was measured before anything was changed.

## Evidence (measured on the files of that render, read-only)

Silence = the run of 10 ms frames below −50 dBFS around each boundary between narrated units, in the
chapter `.m4a` files decoded at 24 kHz; the boundary positions are the reader's own spans
(`unit_spans`). Section breaks were found in the book's EPUB. Scratch scripts, not in the repo.

| Boundary | n | planned | measured (median, range) |
|---|---|---|---|
| end of a chapter file (after the last word) | 17 | 2.5 s | **0.06 s** (0.05–0.08) |
| between chapters in the `.m4b` | 16 | 2.5 s | **0.12 s mean** (0.10–0.20) |
| chapter title → the chapter's name (a heading) | 11 | 1.8 s | 1.88 s (1.88–1.91) |
| the chapter's name → its first paragraph | 11 | 0.9 s | **0.99 s** (0.98–1.00) |
| paragraph → paragraph | 876 | 0.75 s | 0.84 s (0.77–0.93) |
| paragraph → paragraph across a section break | 83 | 0.75 s | **0.84 s** (0.82–0.86) |
| parts of one long paragraph | 10 | 0.25 s | 0.33 s |

Every measured gap is the planned one plus the units' trimmed pads (20 ms lead, 60 ms tail, ≈ 0.09 s)
— except the end of the chapter.

What Ace's chapters are made of (the EPUB, structure only): `<h1 class="chap_num">CHAPTER N</h1>`
(the section title), `<h1 class="chapter">…</h1>` (the chapter's name: ingest's one `subheading`, at
the top of 11 chapters), then paragraphs, with the chapter's sections separated by
`<p class="center"><img alt="" src="common.gif"/></p>` — 89 of them, 83 between two paragraphs and 6
right after the chapter's name. Ace has no other headings inside its chapters.

## Root causes

1. **The chapter's end pause was dropped.** `assemble_units(…, trailing_gap=False)` left out the gap
   after the last unit, and `unit_spans` matched it, so every chapter file ended 60 ms after its last
   word. `build_m4b` concatenates the files as they are (it trims nothing: hypothesis 4 refuted), so the
   next chapter's title followed 0.10–0.20 s later.
2. **Section breaks never reached the narration.** Ace's "sub-chapters" are separated by an ornament
   image in a paragraph of its own. Ingest keeps text only, so the break left no trace in the text
   model, and the paragraph after it got the plain paragraph pause: 0.84 s at the 83 breaks, the same
   as at the other 876 joins. (Hypothesis 2 — the sub-chapter headers are not classified as headings —
   doesn't apply: Ace's only in-chapter heading is the chapter's name, and it *is* a `subheading`.)
3. **The pause after a heading barely differs from a paragraph's.** It was there as planned (0.99 s,
   hypothesis 3 — the heading audio or trimming eats the gap — refuted), but only 0.15 s longer than
   between paragraphs, and 0.06 s longer than the longest paragraph join. *Hypothesis* (not tested by a
   listening comparison): it is too close to the paragraph pause to be heard as the break between a
   header and its content, which is what Scott asked for. The test is his ear on the repackaged book.

## What changes

* **Pauses** (`pipelines.py`; the Read page's live reading mirrors the ones it uses, `live.py`):

  | after the title | before a heading | after a heading | section break | paragraph | chapter end |
  |---|---|---|---|---|---|
  | 1.8 s | 1.2 s | **1.2 s** (was 0.9) | **1.2 s** (new) | 0.75 s (setting) | 2.5 s, **now in the file** |

  The section break reuses the before-a-heading pause: it is an untitled sub-section. 2.5 s at the end
  is within ACX's 1–5 s of room tone at the end of a chapter file; it is kept, not raised.
* **Section breaks** (`pages.section_breaks`): the paragraphs that follow an `<hr>` or an image
  (`img`, `svg`) between two things that are read, found by walking the spine document the way ingest
  does (`section_blocks`) and pairing its elements with the stored paragraphs (`_match`, as the
  original pages do). An image inside a paragraph or the title, or before anything is read, is not a
  break. The book JSON doesn't change: rendered books can't be re-ingested (their audio follows the
  text), and the breaks are only needed when a chapter is packaged. A PDF has none. On Ace: the 89
  breaks above.
* **Chapter files keep the chapter's end** (`chapter_gaps`): every unit is followed by its pause, the
  last one too; the `.m4b` therefore has 2.5 s between chapters. Takes are unchanged (no pause after
  their last paragraph).
* **A package record per chapter file**, `jobs/<render>/package/<sid>.json`: `layout` (2), `gaps` (the
  silence after each unit, in seconds), `duration_s`, `packaged_at`, `packaged_by` (the render or
  repackage job). Written right after the file is in place, before the chapter counts as done.
* **Read-along stays exact.** `reading` times a chapter with its record's gaps; a chapter without one
  was packaged before today and is timed with `legacy_gaps`, that layout frozen in code (1.8 / 0.9 /
  0.25 / paragraph pause / ≥ 1.2 before a heading / nothing after the last unit). Checked on Ace: for
  all 1,014 units of its 17 chapters, `legacy_gaps` equals what master's assembly used and the spans are
  bit-identical to master's `unit_spans` — once the sums were kept in the assembly's order (adding a
  unit and its gap in one step changed the last bits on chapter s16). `audio.duration_s` is now the
  file's length (the last word ends 2.5 s before it in a new chapter).
* **Repackaging** (`RepackagePipeline`, job kind `repackage`; `POST /studio/books/{id}/repackage`;
  `lectern studio repackage BOOK [--wait]`): for each rendered chapter (its newest file), step
  `repackage:{sid}` plans the render's units again (its cues and settings, with the section breaks),
  assembles the stored FLAC units with `chapter_gaps`, encodes over the same path (`encode_m4a` writes a
  temporary file and renames it; title, album, artist and track are read from the old file), writes the
  package record and the chapter's new length into the render's record. A chapter whose record already
  says layout 2 is skipped (stable keys, idempotent: invariant 6); one whose units are gone is kept and
  named in the job's events. Then `repackage:m4b` rebuilds the `.m4b` at the path the book records,
  from every readable rendered chapter (`StudioServices.m4b_chapters`, shared with renders). No model is
  loaded, nothing is narrated, the words are not touched (invariant 3). Asking again while one is
  unfinished returns it. 409 when nothing is rendered.
* **Scheduling**: `jobs.py` is not changed (its rule: re-run `bench/priority_test.py` against the live
  service when it is), so a repackage job has the default priority of an unlisted kind — after takes,
  chapter timing, renders and calibration, and not held by a held queue — and after a restart it waits
  paused (*Interrupted by a restart*); `resume` continues it. Its steps need no model, so Zotero is never
  delayed by it.
* **The app** needs no change: the job decodes as an unknown kind (shown as *Audiobook* / *Render*),
  `reading` keeps its shape. It does not reload a chapter's reading when a repackage finishes; opening
  the chapter again does.

## Measured on a copy of Ace's chapter 10 (s21) after repackaging

A scratch copy of the chapter's units, EPUB, cues and file (every path rewritten into the scratchpad;
the data folder's listing hashed identically before and after), repackaged by the real pipeline:

| | before | after |
|---|---|---|
| file length / reader's `duration_s` | 1582.138 / 1582.138 s | 1587.638 / 1587.638 s |
| silence after the last word | 0.05 s | 2.56 s |
| the chapter's name → first paragraph | 1.00 s | 1.30 s |
| the 6 section breaks | 0.82–0.86 s (as paragraphs) | 1.28–1.30 s |
| the other 37 paragraph joins | 0.84 s median | 0.84 s median |

## Not done / open

* Live reading doesn't pause at section breaks yet (it would need the breaks per section, cached).
* ACX also asks for 0.5–1 s of room tone at the *start* of a chapter file; files start 20 ms before the
  title. Not asked for; not changed.
* A text ornament paragraph (`* * *`, `⁂`) is still read as a paragraph; only image ornaments and
  `<hr>` count as breaks.
* The remote-client round keys a chapter's downloaded audio by its render `job_id`; repackaging changes
  the file and its timings under the same `job_id`, so that cache needs another sign (e.g. the package
  record's `packaged_at`) to notice.
