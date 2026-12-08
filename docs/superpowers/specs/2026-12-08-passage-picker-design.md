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
