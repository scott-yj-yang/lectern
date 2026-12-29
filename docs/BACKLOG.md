# Backlog

These are features we've decided to build later but haven't started. Each entry says:
- what's wrong today, with file and line references;
- what has to be settled before building;
- roughly what the work is.

When an entry is picked up, it gets a design doc in `docs/superpowers/specs/` and is removed from this list. (The Library cover grid was one: see `docs/superpowers/specs/2026-12-14-library-grid-design.md`.)

## Multi-language support (Chinese first)

*Reported on 2026-12-09.* On a Chinese book, the Studio's time estimates are wrong because the text isn't split into
words or characters correctly.

**Status, 2026-12-14:** the first pass is merged in `feature/chinese-support`.
- **Done.** Each of these now handles Han text:
  - counting (`text_units.reading_units`), so estimates and thresholds see Han characters;
  - sentence splitting on `。！？` and `……`;
  - enrichment windows and cue length;
  - the speech check: Whisper runs in Mandarin, and Han is scored by character;
  - the plausibility check on audio length;
  - the front-matter titles;
  - word timing: the aligner's result is mapped by character, and the reader highlights one Han character at a time.
- **Done since (28 December 2026):** voices made from Mandarin speech, a default voice for Chinese books, and symbols
  read in Chinese inside Chinese text (see *Voices for Chinese books* in `docs/AUDIOBOOKS.md`).
- **Still open:**
  - a measured narration pace for Han characters (estimates still use 155 a minute);
  - whether Drama 3's Mandarin is good enough for the ear. The words are right: 72 of 72 takes in 12 voices
    (`results/MANDARIN_VOICES.md`, 29 December 2026);
  - whether the voice's language matters. The words, the pace and the pitch don't tell the two kinds apart (same file).
    *Hypothesis:* Chinese read in a voice made from Mandarin speech sounds less accented than in one made from English
    speech. *Experiment that would test it:* the owner rates the accent without knowing which voice is which, on the page
    that `bench/mandarin_voices.py` wrote (`voices/candidates/mandarin-check/index.html`: 4 English and 8 Mandarin voices,
    the same texts and seeds). Two voices differ in more than their language, so one pair can't settle it;
  - Japanese and Korean;
  - setting the book's language for PDFs.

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

- **Use the book's `language` field.**
  - Book records already have one: EPUB import reads it from `dc:language` (`ingest.py:437`), and PDF import always
    sets `"en"` (`ingest.py:591`). Nothing uses it yet for counting or splitting.
  - Fill it in properly for PDFs.
  - Let the Studio override it. If that changes the `/studio` contract, change both sides: the Python side with a
    pytest test, and the Swift model with lenient decoding and a decoding test.
  - Add a line to `docs/AUDIOBOOKS.md`.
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

## Voices page: loose ends

*Noted on 2026-12-28, when the page was built.*

- **No time left while voices are made.** The page shows "Voice 3 of 12" and a bar. The job never sets `eta_s`
  (`src/lectern/studio/voice_job.py`), though the app shows it when it is there (`CandidateList.swift`). To settle: the time
  per voice has to come from finished ones, and differs between the two methods.
- **A reference recording that isn't a WAV may not play.** The service sends a voice's recording as it is
  (`recording`, `src/lectern/studio/voices_api.py`), and the app saves whatever isn't a WAV as `.m4a` (`downloadAudio`,
  `APIClient.swift`). An MP3 or FLAC added by hand would get the wrong name. Read in the code, not
  tried. The work: name the file from the answer's `Content-Type`, with a test.

## Paper reading: narrate the main text of an academic paper

*Requested on 2026-12-09.* The idea:
1. Upload a paper's PDF.
2. Let the local LLM pick out the main text.
3. Narrate it with Drama 3.

The narration should follow the paper's own words closely and skip the figures. Today, the paper's formatting and its
figures make the reading much worse.

### Why it's hard today

Papers already import as PDF books (`ingest_pdf`, `src/lectern/studio/ingest.py:470`), but that importer was built for
books.

**Reading order.** It takes text blocks in the order PyMuPDF returns them, with no handling of columns. A
two-column page may come out interleaved. Hypothesis: this depends on how each PDF was made; it hasn't been measured.

**What it keeps.** It drops image blocks but keeps every text block, so it also reads:
- text drawn inside figures: axis labels, panel letters, legends;
- figure and table captions, and table cells;
- footnotes, author affiliations and email addresses;
- line numbers in preprints;
- journal, DOI and preprint-server lines that its header and footer rule misses. That rule only removes lines in the
  top or bottom 8% of the page that repeat on at least half the pages.

**Headings.** They are found by font size, but papers often set section headings at body size, in bold or small caps.

**Clutter inside real sentences:**
- citations such as `[12]` or `(Smith et al., 2020)`;
- figure references such as `(Fig. 2B)`;
- equations, and superscript footnote marks.

### Rules it must keep

- **The paper's words never change (invariant 3).**
  - The LLM labels the extracted text; it never writes text. Labels include: main text, heading, caption, text
    inside a figure, table, footnote, references, front matter.
  - The text that's read is copied from the PDF by code, and every span kept is checked to be verbatim in the PDF
    text, as takes check `fidelity_ok`.
  - Inline clutter is skipped by marking spans to skip over unchanged text, the way cues are offsets
    (`studio/cues.py`), not by rewriting sentences.
- **One big model at a time (invariant 2).** Extraction loads the LLM and unloads it before Drama 3 narrates, as
  enrichment does now.
- **Zotero first (invariant 1).** This is Studio batch work, on the batch lane.
- **Resumable (invariant 6).** Extraction is a job step with a stable key; a failure can be resumed, never terminal.
- **Privacy and offline (invariants 4 and 5).** Logs never contain the paper's text. Downloading a new model needs
  the owner's OK.

### Settle these before building

1. **What gets read, by default and as options.**
   - Title, abstract, section headings and the main sections are read.
   - Text inside figures is skipped.
   - Captions: skip them; read them where they sit; or read each one after the paragraph that first cites its
     figure? The owner said to skip "some of the figure", so which parts are kept is their call.
   - Tables are skipped. Maybe their captions are read.
   - Inline citations and figure references: skipped by default?
   - Equations: skip them, or read simple inline math?
   - Footnotes: skip them, or read each at the end of its paragraph?
   - References, acknowledgements, author contributions, funding, competing interests and data availability are left
     out by default; the chapter picker can bring them back. Methods and supplementary material are the owner's
     choice.
2. **What the LLM sees.**
   - Either text with layout features (page, position, font size, bold), or page images given to a vision model.
   - Which local model, whether it fits in memory and time, and whether it needs a download.
3. **What the LLM labels.** PyMuPDF blocks are cheap, but one block can mix a caption with body text. Labelling
   lines or sentences is the alternative.
4. **Who orders columns.**
   - Either code fixes the reading order and the LLM only labels, or the LLM orders blocks too.
   - If the LLM orders them, check that every kept block appears exactly once.
5. **A review step before rendering.**
   - The reader would show the extracted text with skipped parts visible, and a block could be switched in or out.
   - The Studio already has a reader and a chapter picker to build on.
6. **Where papers come from.** A file upload in the Studio, `lectern studio import`, or (later) straight from a
   Zotero item.
7. **How to measure "follows the main text closely".**
   - Build a small set of papers with the main text marked by hand. Use open-access papers for anything that's
     committed.
   - Score how much of the main text is kept and how much of what's kept is main text, and count the words read
     from figures and captions.
   - Compare against today's `ingest_pdf`. Claim nothing better without these numbers.

### Baselines to compare against

The chosen direction is the local LLM. These are for measuring it against, not instead of it unless the numbers say so:
- Better layout rules with no LLM: column detection, captions found by "Figure N", and stripping line numbers. This
  is cheaper and deterministic; the LLM may only be needed for what the rules miss.
- A dedicated parser for scientific PDFs, such as GROBID, which separates the body, figures and references. Installing
  it is a new download and needs the owner's OK.

### The work, roughly

This is a sketch, not a plan.

- **A paper importer,** either `ingest_paper` or a paper option on `ingest_pdf`.
  - It extracts blocks with their page, position and font features.
  - Then cleanup by code: headers and footers, line numbers, hyphenation, column order.
- **An extraction step in the pipeline.**
  - The LLM labels blocks in page-sized windows, returning JSON that matches a schema (through `studio/llm.py`).
  - The labels are applied by code and checked.
- **Skip spans for inline clutter.** Regular expressions catch citations and figure references first; the LLM labels
  what's left. The spans are stored as offsets.
- **Sections.**
  - Paper sections are built from the labelled headings and become the "chapters".
  - Each kind of section is included or left out by default.
- **Review in the app.**
  - Skipped text is shown dimmed and can be switched per block.
  - API changes are made on both sides: Python, Swift with lenient decoding, and docs.
- **A benchmark,** `bench/paper_extract.py`, with results in `results/`.
- **Tests.**
  - Test PDFs are generated in the tests with PyMuPDF: two columns, a figure with text inside it, a caption,
    citations and line numbers.
  - The tests use a fake LLM and stay hermetic.
