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

**Status, 2026-12-14:** the first pass is merged in `feature/chinese-support`.
- **Done.** Each of these now handles Han text:
  - counting (`text_units.reading_units`), so estimates and thresholds see Han characters;
  - sentence splitting on `。！？` and `……`;
  - enrichment windows and cue length;
  - the speech check: Whisper runs in Mandarin, and Han is scored by character;
  - the plausibility check on audio length;
  - the front-matter titles.
- **Still open:**
  - a measured narration pace for Han characters (estimates still use 155 a minute);
  - whether Drama 3's Mandarin is good enough (not measured);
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

## Library: a cover grid like the Books app

*Requested on 2026-12-09.* The Studio's Library is a list, which makes it hard to find a book. Redo it to look and
work more like the Books app on macOS.

### Today

- **The Library page** (`apps/Lectern/Sources/LecternKit/Studio/LibraryView.swift`) is a table. Each row shows:
  - a 24-pt cover, then the title and author;
  - reading status, tags and render status;
  - chapters, audio length and last activity.
- **Above the table** are a search field (title or author) and four filter menus: Reading, Tags, Source and Show.
  Next to them are Sort (Recently Added, Recently Opened, Title, Author, Render Status), Group by Status, and an
  action bar for the selected books. The filters and sort live in `LibraryModel`.
- **Apple Books entries** that haven't been imported yet are mixed into the same list.
- **The sidebar** (`LibrarySidebar.swift`) lists Home, Rendering and Library, then the books with their covers.
- A screenshot of the current Library is `results/app/studio-library-light.png`.

**Why it's hard to find a book.** This is a guess from the screenshot, not the owner's words:
- the covers are too small to recognize a book by;
- most of each row goes to status columns;
- two rows of controls sit above the list;
- the Apple Books entries add rows.

Confirm with the owner which of these is the real problem.

### What to mirror from Books

This is from memory of the Books app; check it against the current macOS before designing.
- **A grid of large covers,** with the title and author under each one, and progress marked on the cover.
- **Collections in the sidebar,** such as All, Want to Read, Finished, Books, Audiobooks and PDFs, plus the user's
  own collections.
- **View as Grid or as List,** with Sort by Recent, Title, Author or Manually.
- **Search in the toolbar,** and a menu on each cover when you right-click it.

### Sketch

- **The grid is the default view,** and today's table stays as the List view, for bulk work on status, tags and the
  render queue.
- **Each cover** is big enough to recognize, with the title and author under it.
  - Small badges on the cover show the render state: rendering %, queue position, needs attention, done.
  - The reading status shows too.
  - A book with no cover keeps today's generated `BookCover`.
- **Sidebar collections replace most filter menus.** They map onto what already exists:
  - reading status: To read, Reading, Finished;
  - render state: Rendering or Queued, Needs Attention, Done (the books with audio);
  - source: Imported, Apple Books;
  - tags as the user's collections.
- **Search** moves to the toolbar, and typing a title's first letters selects that book in the grid.
- **A menu on each cover** has today's actions: Add to Render Queue, Set Status, Tags, Open, Show in Finder, Open in
  Books, Remove or Delete. Selecting several books works in the grid too (⌘-click and ⇧-click).
- **The app remembers** the view, the sort and the cover size between launches.

### Settle these before building

1. **What makes finding a book hard today,** in the owner's words: recognizing covers, too many Apple Books entries,
   search, or the filters?
2. **Grid only, or Grid and List.** The proposal is both: the table is still useful for bulk actions and render
   details.
3. **What goes in the sidebar and what stays a filter.**
   - Whether tags become collections.
   - How Apple Books entries that aren't imported yet appear: their own collection, or dimmed in All.
   - Whether the sidebar's list of books stays.
4. **What a cover shows:** which badges, and how many before it looks busy.
5. **Large libraries.** Covers come from the book's own image (`APIClient.coverData`, `AppState.loadCover`) and
   load as rows appear. Hypothesis: a grid of hundreds of Apple Books entries needs lazy loading and smaller cached
   images. Measure with a demo library of about 500 books.

### Rules and conflicts

- **Logic in `LecternKit`.** Collections, sort and selection logic go in testable types (extend `LibraryModel`),
  with Swift Testing tests. The views stay thin.
- **The service shouldn't need to change;** the app already has the data. If it does change, the contract changes on
  both sides.
- **Screenshots.**
  - Regenerate with `--demo --snapshot`, move the old `studio-library-*` images to `results/app/_archive/`, then run
    `scripts/readme-images.sh`.
  - Window snapshots can't draw the sidebar, so the sidebar collections need another way to check them.
- **Accessibility.** Covers get VoiceOver labels, the grid works from the keyboard, and it's checked in light and
  dark mode.
- **Order of work.** Do this after the remote client is merged. Its unmerged parts change `LibraryView.swift` (about
  70 lines), `LibraryModel.swift`, `LibrarySidebar.swift` and `HomeView.swift`.
