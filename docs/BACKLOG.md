# Backlog

These are features we've decided to build later but haven't started. Each entry says:
- what's wrong today, with file and line references;
- what has to be settled before building;
- roughly what the work is.

When an entry is picked up, it gets a design doc in `docs/superpowers/specs/` and is removed from this list.

## Paused work

- **The remote client (the app on a second Mac):** all four parts are built and pushed but not
  merged. Where each part is, and the steps left, are in
  `docs/superpowers/plans/2026-12-09-remote-client-handoff.md` on branch `feature/remote-client`.

## Multi-language support (Chinese first)

*Reported on 2026-12-09.* On a Chinese book, the Studio's time estimates are wrong because the text isn't split into
words or characters correctly.

### Why it happens

The Studio assumes text where words are separated by spaces, as in English.

**Word counts.** `Paragraph.words` is `len(text.split())` (`src/lectern/studio/textmodel.py:41`).
Chinese has no spaces between words, so a whole paragraph counts as one "word", or a few.

**Estimates.** Every estimate is built on that count:
- Audio length is words ÷ 155 words a minute (`WORDS_PER_MINUTE`, `textmodel.py:16`; `est_audio_s`, `textmodel.py:117`).
- Queue times use `SECONDS_PER_WORD_GUESS = 0.26` (`studio/pipelines.py:61`), then measured seconds per word (`_job_estimate`, `pipelines.py:555`).
- The app falls back to 155 words a minute (`RenderPlan.wordsPerMinute`, `apps/Lectern/Sources/LecternKit/Studio/RenderPlan.swift:115`) and derives its pace from job stats (`QueueModel.wordsPerMinute`, `Studio/QueueModel.swift:181`).

**Sentences.** `split_sentences` (`studio/sentences.py`) only splits after `.`, `!`, `?` or `…` when a space and a
capital letter or digit follow. It never splits after `。`, `！` or `？`, so each Chinese paragraph is one sentence. Two
things then work per paragraph instead of per sentence:
- the reader's sentence highlighting and the sentence-level alignment;
- the pauses between sentences.

### What else the same assumption probably breaks

These come from reading the code. None has been tested on a Chinese book.

- **Ingest may leave out Chinese chapters as too short.** It uses `MIN_WORDS = 40` (`studio/ingest.py:55`, applied at
  `:423`, `:427` and `:585`).
- **Calibration may find no sample paragraph.** It picks paragraphs of 120 to 450 words (`pipelines.py:330`).
- **Enrichment.**
  - Windows are about 1,000 words (`make_windows`, `studio/enrich.py:85`), and the edit cap grows with the word
    count. A Chinese chapter may become one window that allows almost no edits.
  - Cue text is checked against an ASCII-only pattern (`_WORDS`, `studio/cues.py:18`; used at `enrich.py:198` and
    `:212`).
- **Checks.**
  - Whisper is called with `language="en"` (`studio/checks.py:138`).
  - `compare` counts word edits (word error rate), but Chinese needs a character error rate.
- **Take records** store a word count per unit (`pipelines.py:963`).
- **The sentence splitter's invariant** is `" ".join(split_sentences(t)) == t`: it assumes one space between
  sentences. Chinese sentences have none, so the invariant has to become one about offsets, or about joining with
  no separator.

### Settle these before building

1. **Can Drama 3 narrate Mandarin well enough?** This is unverified. Test a short passage before anything else; if
   it can't, choose a model (and downloading one needs the owner's OK).
2. **The unit to count.** Chinese, Japanese and Korean (CJK) text would count characters; other languages keep
   counting words. The reading pace for characters has to be measured on samples, the way 155 words a minute was;
   there's no number yet.
3. **Where a book's language comes from.** Options:
   - the EPUB's `dc:language`, or the PDF's metadata;
   - detecting it from the text;
   - a setting in the Studio.
   
   Perhaps all three, in that order.
4. **Mixed text.** For example, English terms or Latin names inside Chinese prose: how are they counted, split and
   checked?
5. **Script and punctuation:**
   - traditional and simplified characters;
   - full-width punctuation;
   - corner-bracket quotes (`「」『』`).

### The work, roughly

This is a sketch, not a plan.

- **A `language` field on the book.**
  - Python side, with a pytest API test.
  - Swift model with lenient decoding (older books don't have the field), with a decoding test.
  - A line in `docs/AUDIOBOOKS.md`.
- **One counting helper,** for example `count_units(text, language)`, that returns words or CJK characters.
  Everything that now counts words with `.split()` calls it instead.
- **CJK sentence splitting.**
  - Split after `。！？；…`, keeping any closing `」』”）` with the sentence.
  - Sentence spans still map exactly back to the paragraph's offsets.
- **A reading pace per language** for estimates, on both the service and the app.
- **Language-aware thresholds** for the ingest, calibration and enrichment steps.
- **Checks in the book's language:**
  - Whisper is told the book's language;
  - Chinese is scored by character error rate.
- **A short Chinese test book** that runs through ingest, then the render plan, then estimates, then sentence spans.
