# Passage picker: tune any run of sentences, chosen from the whole chapter

Status: approved by Scott 2026-12-08 ("Any run of sentences"; "Yes, build it"). Builds on the
Reader (`2026-12-08-reader-design.md`): it reuses the reader's text view.

## Why

Tune's "Choose…" sheet lists a chapter's paragraphs cut to three lines and selects whole
paragraphs (⇧-click). Scott wants to read the chapter and pick exactly the passage to tune,
e.g. the two sentences that sounded wrong in the render. A paragraph of Muir runs 300+ words,
over two minutes of audio, which makes whole-paragraph takes slow to try.

## Goals

- Choose… opens a larger, resizable picker (≥ 900×600): chapter list on the left with a search
  field over the whole book (phrase → results with chapter and a snippet; a result opens its
  chapter, scrolls to it and selects that sentence); on the right the whole chapter as running
  text in the reader's layout.
- Drag across the text to select; the selection snaps to whole sentences and may start and end
  inside paragraphs; ⇧-click extends; a single click selects one sentence. The footer shows
  sentences · words · ≈ audio, and "Use Passage" (default action).
- In the Reader's Text view, selecting sentences offers **Tune This Passage** (toolbar button and
  context menu): it sets the book's passage and switches to Tune.
- Surprise me stays. Existing takes and old passages (whole paragraphs) keep working.

## Non-goals
Selecting part of a sentence; passages across chapters.

## Approaches considered
Whole paragraphs (no service change) vs any run of sentences (service change). Scott chose
sentences.

## Design

### Contract
`Passage` gains optional `start_sentence` (index into the first paragraph's sentences, default 0)
and `end_sentence` (exclusive index into the last paragraph's sentences; null = to its end).
Python: the take request and the stored take's `passage` accept and echo them; Swift: optional
fields, lenient decoding, fixture tests for old and new JSON.

### Service
`create_take` trims the first and last paragraphs of the range to those sentences using the
paragraph's own sentence spans (`_sentence_spans(p.text, p.sentences)`); the trimmed text is a
substring of the book's text, so cues, fidelity checks and segments work on it unchanged
(invariant 3: words never change, only fewer of them). Paragraph ids stay the same. Word counts
and the estimate use the trimmed text. pytest: a take of sentences 2–3 of one paragraph narrates
exactly that text; a range across paragraphs trims both ends; old requests behave as before.

### App
`Passage.rangeText`: "¶ 3 · sentences 2–3 · 41 words", "¶ 3.2–5.1 · 212 words" for ranges that
start or end inside a paragraph, unchanged for whole paragraphs. The picker and the reader share
the text view; selection is a (paragraph, sentence) start and end. Search runs over the loaded
book text in the app (sections loaded on demand) or a small service endpoint if loading every
section is slow — builder's call, measured.

### Docs
`docs/AUDIOBOOKS.md` (Tune: choosing a passage), screenshots.

## Left to the builder
Selection look, snippet length, keyboard handling in the picker (↑↓ in results, ⏎ to use).

## As built (2026-12-08)

Built on `feature/passage-picker` (from `feature/reader`). Where it differs from, or adds to, the
design above:

**Contract.** As designed, plus one field the app needs to select exactly what the service will
read: `GET books/{id}/sections/{sid}` gives each paragraph `sentences: [[start, end], …]`, the
spans (Unicode scalar offsets) of the sentences passages count. An older service without it reads
as one sentence per paragraph. A take request and the stored take echo the bounds:

```
POST /studio/books/{id}/takes   {"passage": {"section_id": "s01", "start": 0, "end": 2,
                                  "start_sentence": 1, "end_sentence": 1}, …}
→ take.passage  {"section_id": "s01", "start": 0, "end": 2, "start_sentence": 1,
                 "end_sentence": 1, "title": "Ch. 1 · Snow", "words": 25}
```

Normalized so one passage has one spelling: `end_sentence` equal to the last paragraph's sentence
count becomes null (whole paragraph), so sentence bounds that cover whole paragraphs are the old
passage, with the same key in the takes library. Bounds outside the paragraphs, or an empty run
inside one paragraph, are refused with a 400 (422 for negative numbers) before anything is queued.
Old requests echo `start_sentence: 0, end_sentence: null`; old take jobs (no keys in their payload)
run as before.

**Trimming.** `textmodel.py`: `sentence_spans(text, sentences)` (moved from `pipelines.py`),
`Paragraph.sentence_spans`, `Paragraph.excerpt(start, end)` (a `Paragraph` with the same id whose
text is `text[a:b]`, carrying its own sentences and spans) and `Section.excerpt(start, end,
start_sentence, end_sentence)`, which trims only the first and last paragraph. The take pipeline
and `align_take` get their paragraphs from `passage_paragraphs(section, passage)`, so enrichment,
narration, the Whisper check, cues, segments and word timings all run on the excerpt; the words
of the passage and its estimate count the excerpt. A paragraph whose sentences can't be located
in its text (never seen) is one sentence. Tests: `tests/studio/test_passages.py` (spans, excerpt
is a substring with the same id, one paragraph, across paragraphs, bounds refused) and in
`test_pipelines.py` / `test_api_studio.py` (the engine is given exactly the selected text, cues
inside it, `fidelity_ok`, word-timing backfill, old passages and old jobs unchanged).

**Search runs in the app; no endpoint.** Measured with `bench/picker_search.py`
(`results/picker-search-20261208-1515/`): serving every section of a 21-section book through the
Studio router took 31.7 ms (median of 5; 29.9 ms four at a time) for a synthetic 78,046-word book
(488 KB of JSON) and 36.4 ms for the real Yosemite (63,652 words, 416 KB), about 1.6 ms a
section. In the app (debug build, `PassagePickerTests.searchingABookTheSizeOfTheYosemiteIsQuick`,
76,903 words): decoding 0.004 s, building the index 0.03 s, four queries 0.018 s together. So the
picker loads the included sections it hasn't loaded yet (one after another, in the background)
when it opens, and searches what is loaded; until all are in, the summary says "so far (n of m
chapters)". Matching ignores case and accents and treats curly quotes and dashes as straight
ones (`BookSearchIndex`: a literal search over a folded copy when folding keeps the length, else
Foundation's insensitive search); at least 2 characters, 120 ms after the last keystroke, up to
300 results listed. A snippet is about 42 characters before and 90 after, cut at words.

**Picker.** `PassagePicker` replaces `PassageChooser`. SwiftUI sheets are not resizable, so the
sheet uses `.presentationSizing(.fitted)` plus an AppKit configurator that makes its window
resizable with a 900×600 minimum and opens it at 1080×720; checked in the snapshot run (prints
`resizable=true min=(900.0, 600.0)` and that a size you set survives a change of content).
It opens at the current passage: its chapter, scrolled to it, its sentences selected.
Keyboard: in the search field ↑↓ move through the results and open each; ⏎ opens the highlighted
(or first) result and, once it is shown, uses it; elsewhere ⏎ is *Use Passage*. ⎋ cancels.

**One text view.** `ChapterText.swift` holds `ChapterTextColumn`, taken out of `ReaderTextView`
(the Read page's snapshots were pixel-identical before and after); the Read page and the picker
both draw it. `TimedParagraph` gained `click` (`.play`, `.select`, `.none`) and `selected`, drawn by
`CueTextRenderer` as one band per line that meets the next line's. Selection logic is pure and
tested: `SentenceSelection` (click, ⇧-click from the anchor, drag snapping to whole sentences),
`PassageBuilder` (selection → `Passage`, normalized like the service), `SentenceHitTest` (a point
between paragraphs belongs to the nearest one).

**Read page.** In a rendered chapter a click still plays (and drops the selection); drag or ⇧-click
selects. In a chapter that isn't rendered a click selects. The selection belongs to the chapter it
was made in. *Tune This Passage* (toolbar, with "n sentences", and the context menu) sets the
book's passage and switches to Tune.

**Not verified.** The app was not run interactively (snapshots only), so these were not tried with
a real mouse and keyboard: dragging next to the tap that plays, ⏎ in the search field against the
default button, the context menu, and resizing the sheet by its edge (checked programmatically).
Dragging past the top or bottom of the visible text does not scroll.
