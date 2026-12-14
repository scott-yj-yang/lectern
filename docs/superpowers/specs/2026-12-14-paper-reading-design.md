# Paper reading: narrating the main text of an academic paper (design)

**Date:** 2026-12-14.

**Status:** approved by the owner on 2026-12-14, with every builder's call below accepted. **Building waits for the owner's
go-ahead** ("hold on building it. Wait for my command").

**Backlog entry:** `docs/BACKLOG.md`, "Paper reading". This doc replaces that entry once it's approved.

## Why

The owner is a researcher who listens to papers. Today a paper read aloud, whether by Zotero's Read Aloud or by
importing the PDF into the Studio, comes out full of things nobody wants to hear:
- text drawn inside figures (axis labels, panel letters);
- captions and table cells;
- running headers, DOIs, author affiliations;
- preprint line numbers;
- citations read in full in the middle of sentences.

The Studio's PDF importer (`ingest_pdf`, `studio/ingest.py:472`) was built for books. It also reads two-column pages in
the order the PDF stores them, which isn't always reading order.

The owner wants "Zotero's Read Aloud, but better for academic papers":
- the paper's own words only, nothing reworded;
- clutter skipped completely, from the audio and from the text shown while listening;
- the categories that are usually less relevant (captions, figure text, tables and the like) sorted into their own
  categories and off by default;
- a preview with switches before any audio is made.

## What Zotero does today (prior art)

This is from reading Zotero's open-source code; the research notes are in the appendix.

- **Labels:** Zotero's worker (`zotero/pdf-worker`, `src/pdf/structure/`) labels PDF blocks with two small ONNX models.
  The types are title, paragraph, caption, image, table, list item and equation, plus a flow of body, auxiliary or
  excluded.
- **What Read Aloud drops:** only blocks whose flow is *excluded* (`zotero/reader`,
  `src/common/read-aloud/sdt-segments.ts`). It has no per-category control and no view of what was skipped.
- **Running headers and footers** are removed by a rule (`page-furniture.js`). A block counts if it sits in the top or
  bottom 12%, is 8 to 160 characters long, and its text, with digits normalized, repeats on at least max(3, 25% of
  pages).
- **Inline citations** are removed only when the PDF has links for them. A bracketed group is dropped when at least 25%
  of its characters are linked (`getElidedRanges`). Unlinked "(Smith et al., 2020)" is read.
- **Paragraphs split across columns or pages** are joined into one logical paragraph. A trailing hyphen is dropped only
  at such a join.
- **Sentences and highlighting:** text is spoken one sentence at a time. Superscript footnote marks are masked before
  sentences are split. Highlighting maps offsets back to the source.
- **What users report on Zotero's forums:**
  - the references section is read;
  - DOIs, author contacts and footnote numbers are read;
  - reading jumps into tables;
  - there's no way to see or fix what was skipped;
  - some want citations kept as an option.

**What we copy:**
- the furniture rule;
- logical paragraphs across columns and pages;
- hyphen joins only at part boundaries;
- masking superscripts before sentences are split;
- keeping every removal as a range over the original text.

**Where we do better:**
- explicit categories, each with a switch;
- the references section and front matter skipped by default;
- unlinked citations and figure pointers cut too, through the LLM and verified;
- a visible preview the owner can correct before any audio is made.

## Goals, non-goals, anti-goals

**Goals:**
- A paper's narration and reading text contain only the parts worth hearing, and every word of them is the paper's own.
- The owner can see, before any audio is made, exactly what will be read and what is skipped and why, and change it
  with a click.
- Two-column layouts read in the right order.
- Citations and figure pointers inside sentences are cut, linked or not.
- The resulting paper is an ordinary Studio book from then on: render queue, Read page with sentence highlighting,
  chapters, `.m4b`, the remote client, downloads.

**Non-goals for now:**
- scanned PDFs (OCR);
- a vision model reading page images;
- summarizing or rewording anything;
- starting from a Zotero item, which comes later;
- reading equations as spoken math.

**Anti-goals** (failure even if it technically works):
- any word read aloud that isn't in the PDF;
- skipping the owner can't see or undo;
- extraction that competes with Zotero's live reading for the GPU (invariant 1);
- the LLM and Drama 3 loaded at the same time (invariant 2).

## Approaches considered

| | What | Trade-off |
|---|---|---|
| A | The LLM labels whole blocks only | Simplest and fastest (about a minute a paper), but it can't remove clutter inside a paragraph |
| **B (chosen)** | **The LLM labels blocks and lists exact snippets to cut inside the blocks it keeps; code checks each one verbatim** | **Cleans inside sentences with small output (about 1–2 min a paper, unmeasured); every kept word is provably from the PDF** |
| C | The LLM writes out the cleaned text, and code checks it is the source with pieces removed | The most thorough, but the whole paper is generated again (about 10–15 min, unmeasured), and any reworded word fails the check |

**The owner picked B,** "but aim for C's flexibility": the LLM may cut any span inside a kept block, not only from a
fixed list of kinds, as long as each cut is verbatim and carries a category.

## The design

### 1. Import

- A PDF that looks like a paper is imported as a **paper**; anything else stays a book.
  - It looks like a paper when it is 60 pages or fewer and has two or more of these: an "Abstract" heading, a
    "References" or "Bibliography" heading, a DOI, or two-column pages.
  - *(Builder's call; the owner may prefer an explicit choice. See the open questions.)*
- A paper's page has **Read as a book instead**, and a book from a PDF has **Read as a paper**.
  - Each one re-imports the same PDF in place, the other way.
  - It is allowed only while nothing of it is rendered, the rule `reingest_book` already applies.
  - After a render, import the PDF again as a new copy.
- Upload from the remote client works as it does for books today.
- **Contract:** a book carries a new `kind` field, `"book"` or `"paper"`. Old data has none and decodes as `"book"`.
  `source` stays `"pdf"`.
- **Between import and commit,** a paper is a book whose text is the rule-based extraction:
  - Its sections are built from the rules alone, so it can be previewed straight away.
  - It **can't be rendered until it is committed**: the render endpoint refuses with `paper_not_committed`, and the app
    shows "Review the paper's text first" with a button to the Preview.
  - The `extract` job (the LLM step) is **queued automatically on import**, like any job. It waits its turn behind
    renders and Zotero, and the owner can move it up the queue.
  - If LM Studio can't be reached, the job fails resumably. The preview stays usable on the rules alone, with a note
    saying so, and the owner may commit without the LLM.

### 2. Extraction (code)

- **Blocks:** PyMuPDF text blocks with page, bounding box, font size, bold and italic, superscript spans, and link
  annotations.
- **Cleanup by rule,** before the LLM sees anything:
  - running headers and footers, with Zotero's rule above;
  - page numbers;
  - preprint line numbers: a column of short numeric lines at a page's left or right edge;
  - reading order: columns found from where blocks start on the line, ordered left column then right, top to bottom;
  - logical paragraphs joined across a column or page break when the text continues;
  - hyphens dropped only at those joins and at line ends followed by a lowercase continuation, as the book importer
    does now.
- **Masks and first-pass cuts:**
  - Superscript footnote marks are masked before sentences are split.
  - Linked bracketed citations are cut by Zotero's 25% rule.
  - The existing citation patterns in `normalize.py` (`_CITATION`, `_NUMERIC_CITATION`) give the first pass for
    unlinked citations.
- **Nothing is deleted.** Every rule produces either a category for a block or a cut range over the original text.

### 3. Labelling (the local LLM)

- **The model:** the Studio's LM Studio model (`atts-enricher`, `qwen3.8-27b-mlx`, context 16,384), loaded and
  unloaded the way enrichment does it.
- **Windows:** about one page each, with the previous page's last block for context. A window that's too long is split
  (the Chinese work added a "context length" retry).
- **The LLM sees:**
  - each block's text, with an id;
  - its position (page, column, top/bottom), font size relative to the body, bold and italic;
  - whether it is near an image.
- **It returns JSON** (schema-constrained):
  - **For each block, one category:**
    - title, authors (names, affiliations, emails, ORCIDs, "corresponding author"), abstract, heading, body, list;
    - caption, figure_text, table, equation, footnote;
    - references, back_matter (acknowledgements, funding, contributions, competing interests, data and code
      availability, supplementary pointers);
    - furniture, other.
  - **For each kept block, any number of cuts:**
    - each cut is `{text, occurrence, kind}`, where `text` is an exact substring of the block;
    - the kinds are citation, figure_ref (for example "(Fig. 2B)" or "(see Table 1)"), footnote_mark, figure_text
      (figure or axis text merged into a line), equation_inline and other.
    - Cuts may be anywhere, but a cut may not take more than half of a block's words. Past that, the block should
      have had a different category.
- **Checked by code** (invariant 3):
  - every category id must exist;
  - every cut must be an exact substring at the stated occurrence;
  - cuts may not overlap.
  - Bad output for a window is retried once with smaller windows. After that the page keeps only the rule-based
    result, and it is flagged "not checked by the model" in the preview.

### 4. What is read by default

| On | Off |
|---|---|
| title, abstract, headings, body, lists | authors, captions, figure text, tables, equations, footnotes, references, back matter, furniture, other |

- **Cuts:** citation, figure_ref, footnote_mark, figure_text and equation_inline are all cut by default.
- **Switches:** citations have their own switch ("Keep citations"), since some readers want to hear who is cited.
- **Sections:**
  - **Top-level headings start chapters.** The level comes from numbering ("2", not "2.1") or else from font size
    relative to the other headings.
  - Lower headings stay inside their chapter as subheadings, the way the book importer treats them.
  - The abstract is its own first chapter, which begins with the paper's title.
  - A chapter made only of references or back matter is excluded, the same way a book's back matter is today.
- **Title and author:** from the paper's own title and authors blocks, falling back to the PDF's metadata. The title is
  read, the author list isn't.

### 5. The preview, before rendering

- **Shown** on the paper's page as a new **Preview** tab, before the first render and any time after:
  - **The paper in reading order.** Each block shows a small category chip. Kept text is normal. Skipped blocks are
    dimmed, and cut snippets are dimmed inline with a strike, so you see exactly what is dropped.
  - **Category switches** at the top (Captions, Figure text, Tables, Equations, Footnotes, References, Back matter,
    Citations), and **Hide skipped**, which shows only the clean text that will be read.
  - **Clicking a block** switches it in or out. Clicking a cut snippet restores it.
  - Pages that kept only the rule-based result carry a note.
- **Use this text** commits the choice:
  - The book's sections and paragraphs become exactly the kept text.
  - Skipped parts are entirely absent from the narration and from the Read page's text.
- **Switches and overrides,** in order of precedence:
  1. an explicit choice for one block, or for one cut;
  2. the category switch;
  3. the default.
  
  Block ids come from the rule-based extraction (page and position), not from the LLM, so a rerun of the LLM keeps the
  owner's choices.
- **Changing the choice after rendering:** committing again asks first, then discards the paper's rendered audio, and
  its chapters go back to "not rendered". Papers render in minutes, not hours, so this replaces the per-chapter
  re-render tracking the Studio doesn't have. This is a builder's call; see below.
- **What "the words never change" means for a paper:** the committed text is the PDF's text with only removals and
  joins:
  - skipped blocks and cuts;
  - masked superscripts;
  - a hyphen dropped where a word was split across a line, column or page;
  - whitespace normalized.
  
  The check confirms that the committed words, in order, are the source's words with those removals and joins and
  nothing else. From the commit on, invariant 3 applies to the committed text exactly as it does to a book's.

### 6. Narration

From the commit on, a paper is a book: render, align, package, Read page, remote client and downloads all work
unchanged. Speech normalization already handles Greek letters, units, scientific notation and abbreviations such as
"Fig." and "et al." (`normalize.py`).

*Builder's call:* papers default to the plain narrator style (expressiveness 0, no cues), because emotional cues don't
suit papers; the owner can change it per paper.

### 7. Where it lives

- **On disk:** the source blocks, rule results, LLM labels and cuts, and the owner's switches, under the book's folder
  (`paper/`). They are kept so the preview can be reopened and committed again. Files are 0600, folders 0700.
- **Logs** carry only counts and hashes, never text.
- **Extraction is a job:** a new `extract` job with stable step keys per window (invariant 6), `needs: llm`. It runs on
  the batch lane behind Zotero (invariant 1), and never while Drama 3 is loaded (invariant 2).
- **API:**
  - `GET /studio/books/{id}/paper`: blocks, categories, cuts and switches, with no file paths;
  - `PATCH /studio/books/{id}/paper`: switches;
  - `POST /studio/books/{id}/paper/commit`.
  - These are reachable remotely, like the include and exclude endpoints, because they take no paths.
  - The contract changes on both sides: pytest API tests; Swift models with lenient decoding, fixtures and a decoding
    test; and the docs.

### 8. Measuring it

- **Test set:** a small set of papers, with the main text marked by hand, covering:
  - a two-column conference paper;
  - a one-column journal article;
  - a preprint with line numbers;
  - a figure-heavy biology paper;
  - a math-heavy paper.
- **Script:** `bench/paper_extract.py` reports three numbers for each paper:
  - **recall:** the share of hand-marked main-text words that are kept;
  - **precision:** the share of kept words that are main text;
  - **leaked words:** caption, figure, table and citation words that are kept.
- **Compared against:** today's `ingest_pdf`, and the rules alone without the LLM.
- **Results:** stored in `results/PAPER_EXTRACT.md`.
- **No claims without the numbers.** Where the papers come from is an open question below.

## Constraints

- The CLAUDE.md invariants, especially 1 (Zotero first), 2 (one big model at a time), 3 (the words never change),
  4 (privacy), 5 (pinned and offline: no new model) and 6 (resumable).
- No new dependency beyond what is installed (PyMuPDF, httpx to LM Studio). No model download.
- Tests are hermetic:
  - a fake LLM;
  - test PDFs generated in the tests with PyMuPDF: two columns, a figure with text, a caption, linked and unlinked
    citations, line numbers, running headers and a references section;
  - never the live service or LM Studio.

## Builder's calls

- **The state before commit:**
  - a rule-based paper that can be previewed but not rendered;
  - the LLM step queued automatically on import;
  - usable on the rules alone if LM Studio is down.
- **Recommitting after a render** discards the paper's audio, after a confirmation. There is no per-chapter staleness.
- **Switching between book and paper** happens in place, and only before any render.
- **Chapters** come from top-level headings. The abstract is the first chapter, with the title.
- **Overrides** apply per block and per cut, over the category switches. Block ids come from the rules, so they stay
  stable across LLM reruns.
- **The paper-detection rule.**
- Page-sized windows; the categories and cut kinds listed above; the 50% cap on cuts per block.
- The plain narrator style by default for papers.
- No caption placement logic. Captions are off by default, and when switched on they are read where they appear in
  reading order.
- Equations off. Inline math that is kept goes through the existing speech normalization.

## The owner's answers

1. **Which papers to measure on:** papers from the owner's Zotero library.
   - About five varied PDFs: two-column, one-column, a preprint with line numbers, figure-heavy, math-heavy.
   - Used only on this Mac. The PDFs, their text and the hand marks are never committed.
   - `results/PAPER_EXTRACT.md` reports only per-paper numbers, with papers named by an opaque id.
2. **How a paper is recognized:** automatically, with the rule in section 1, and "Read as a book instead" and the
   reverse available until anything is rendered.

## Appendix: research notes on Zotero

Read from GitHub on 2026-12-14. The full report is in the session notes.

- **Extraction:**
  - `zotero/pdf-worker`, `src/pdf/structure/structure.js` (`getFullStructure`) builds Zotero's structured document
    text, whose schema is in `zotero/structured-document-text`.
  - The ML block labels are in `src/pdf/structure/model/block-seg/`.
  - The furniture rule is in `page-furniture.js` (`excludeRepeatedPageFurniture`).
  - Paragraph parts are linked in `block-cleanup.js` (`markParagraphParts`).
  - Hyphens are handled by `structured-document-text/src/parts.js` (`shouldDropHardHyphenAtPartBoundary`).
- **Read Aloud:**
  - `zotero/reader`, `src/common/read-aloud/sdt-segments.ts` (`collectChainTexts`, which drops only excluded blocks;
    `getElidedRanges`, the 25%-linked citation rule; `maskSuperscriptMarkers`);
  - `segment-split.ts` splits long sentences;
  - sentences come from the `sentencex-ts` library.
- **User reports:**
  - forums.zotero.org discussions 130097 (beta: headers, footers, tables, citations read), 132831 (Zotero 10:
    analysis "still being refined"), comment 519469 (references, DOIs, author contacts and footnote numbers read),
    and 134774 (an option to keep citations requested).
