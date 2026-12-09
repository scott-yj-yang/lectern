# Live reading, chapter to chapter, and page turning on the Read page

Status: decided on Scott's behalf by the agent building it (2026-12-08), from his three requests and
the decisions handed over with them; every choice below is revisable. Built on `feature/live-reading`.

## What Scott asked (2026-12-08)

1. "Load any random epub and start listening (like the zotero open read functionality) … for live
   reading, we can just skip the text enrichment step, and just directly use the Drama3 text to audio
   to read out … for the chapter and text that are not already rendered, we can just click to play."
2. "After it reach the end of the chapter I need to click the upper left arrow to advance to next
   chapter. This is a lot of friction … Can you make it easier?"
3. "For the apple native book app, they have different methods of scrolling thru the page
   (continuous scroll, page turning etc). Can you also implement those features as well?"

## Decisions (made for Scott; revisable)

### 1. Live reading

- On the Read page an unrendered chapter plays like a rendered one: click a sentence (or the title,
  or ▶) and Drama 3 reads from there. No enrichment, no LLM, no job queue: the book's words (its
  brackets escaped, normalized like a render), the normal sentence pauses, the pauses a render leaves
  after titles, headings and paragraphs.
- Voice: the book's last render or take (whichever is newer), else the Studio `default_voice`. A
  voice menu in the player bar (cheap: the voices are already loaded) picks another Drama 3 voice per
  book (remembered with the book's place); the sentence playing starts again in it.
- Priority: the runtime's **interactive lane**, the same as Zotero/OpenReader, so it goes before
  Studio renders. Nothing new in `runtime.py` or `jobs.py`: a live request is a `runtime.submit` on
  the interactive lane, which already (a) sets the batch preemption flag, so a running render
  abandons its paragraph within a frame and redoes it later, (b) restarts the batch hold-off, and
  (c) runs the memory-yield hook when Drama 3 must load, so a render's LLM is unloaded first (one big
  model at a time). While a render is active the player says *Rendering pauses while you listen.*;
  while Drama 3 is not resident (≈ 12 s load) or the LLM is still loaded, *Loading the voice…*.
- Same priority means FIFO with Zotero: a paper requested while a chapter is read live waits for at
  most the pieces already queued (two at a time, each ≤ ~13 s of speech). Not a problem for one
  reader at a time; noted because it is the one way live reading can delay Zotero.

### Service API

`POST /studio/books/{book_id}/sections/{section_id}/live` (local-only like all of `/studio`)

```json
{"paragraph_id": "s05.p003", "start_sentence": 0, "end_sentence": 2, "voice": null}
```

- `paragraph_id`: a paragraph of the section, or `sNN.title` (the spoken title, as renders read it).
- Sentences index the paragraph's `sentences` from `GET …/sections/{sid}`; `end_sentence` exclusive,
  null = to the paragraph's end. `voice` null = the book's voice (above).

Answer `200`:

```json
{"key": "<sha256>", "section_id": "s05", "paragraph_id": "s05.p003", "start_sentence": 0,
 "end_sentence": 2, "voice": "drama3-narrator", "cached": false, "format": "mp3",
 "duration_s": 14.62, "pause_after_s": 0.6,
 "sentences": [{"start": 0, "end": 131, "t0": 0.02, "t1": 8.11}, {"start": 132, "end": 252, "t0": 8.73, "t1": 14.02}],
 "audio": "<base64 MP3>"}
```

- Each sentence is its own Drama 3 chunk (`synth.generate_unit(pieces=…)`, history still runs across
  the call), so `t0`/`t1` come from the synthesis: sentence highlighting with no alignment.
- The audio is trimmed like a render's unit, levelled like OpenReader's (voice gain, peak limit) and
  ends with the pause a render would leave after it (`pause_after_s`: the sentence pause inside a
  paragraph, the paragraph pause, 1.2 s before a heading, 0.9 s after one, 1.8 s after the title,
  2.5 s at the chapter's end), so pieces play back to back as a chapter would.
- Errors: 404 (book, section, paragraph), 400 (sentences outside the paragraph, unknown or non-Drama 3
  voice), 503 with `Retry-After` (queue full, model unavailable, not enough memory), 499 when the app
  went away (a request still queued is dropped; one already on the GPU finishes and is cached).
- Cache: the OpenReader cache (`~/Library/Caches/lectern/audio/`), key = SHA-256 of the voice
  fingerprint, what Drama 3 reads, the pauses, the normalizer version and the encoding; the stored
  value is the answer above. Not a render: no Studio files, no job, nothing in the queue.
- Privacy: logs say section, paragraph id, sentence range, voice, length and a text hash, never text.

### App: what is asked for and when

- A chapter read live is split into **pieces**: whole sentences of one paragraph up to 200 bytes
  (~13 s of speech; a longer sentence is a piece alone; the title and each heading are one). The
  split depends on the text only, never on where you start, so a piece is the same request and the
  same cache entry every time; a click inside a piece plays it from the clicked sentence.
- The clicked piece is asked for first; then, while it plays, the pieces up to the end of the next
  paragraph (at least 2, at most 8 ahead), two requests on their way at a time. Drama 3 reads at
  ≈ 0.6× real time, so after the first piece the GPU stays ahead of the voice. Pieces play in an
  `AVQueuePlayer`, which loads the next one ahead: no gap beyond the pause each piece ends with.
- Clicking elsewhere drops the requests no longer wanted (a queued one is cancelled on the service);
  pieces already here play at once. ⏮ / ⏭ in the player step by sentence for a live chapter.

### 2. Chapter to chapter

- At a chapter's end the voice goes on into the next included section that has text: its rendered
  audio if it has some, else read live. The page goes with it (it moves to the new chapter and
  follows the voice) whenever it showed the chapter that ended; if you were reading elsewhere it
  stays, and *Back to Playing* takes you there.
- **Continue to Next Chapter** (on by default; the reader's ⋯ menu, remembered) turns it off; then
  playback stops at the chapter's end and *Next: ‹chapter›* shows over the page.
- The end of the chapter shows *Next: ‹chapter›* as a button (in both modes), with whether it is
  rendered or will be read live; in the last 20 s of a rendered chapter (the last piece of a live
  one) the player shows *Next: ‹chapter›* when going on is on.
- **⌘]** / **⌘[** go to the next / previous chapter (Go menu, enabled on the Read page). The
  toolbar's arrows do the same.
- Sections switched off for the audiobook (front matter, tables) are skipped by auto-advance; the
  arrows and ⌘[ / ⌘] still visit them.

### 3. Scroll and Pages

- A **Scroll | Pages** switch in the Read page's toolbar, remembered with the look (per book, and the
  last used for a new book).
- **Scroll**: the chapter as one column (as before), plus going on to the next chapter.
- **Pages** (Text view): the chapter laid out in pages the size of the window, like Apple Books; two
  pages side by side when each can be at least max(340 pt, 21 × text size) wide (17 pt text: 357 pt;
  a page never grows past the 680 pt reading measure). With the app's sidebar and the reader's
  contents shown that takes a window of about 1360 pt; hiding the contents gives two pages sooner.
  ← / → (also ↑ / ↓, Page Up / Down, Space / ⇧Space), a trackpad swipe sideways or up and down (one
  page per gesture, the glide ignored), a mouse-wheel notch, or a click left of the first page /
  right of the last turn pages; past the last page goes to the next chapter, before the first to the
  previous one's last page. While the voice reads, the page turns when the sentence being read moves
  off the spread (unless you turned pages yourself: *Back to Playing* then brings you back). A click
  on a sentence plays from it, as in Scroll (rendered or live). Page numbers (*5–6 of 10*) sit under
  the pages, with *Next: ‹chapter›* on the last spread. Selecting sentences for *Tune This Passage* is
  done in Scroll. The paragraph at the top of the first page shown is remembered as your place.
- Pages are laid out with TextKit (one layout manager, one text container per page), so a page always
  breaks between lines; the look (Iowan Old Style, size, spacing, themes) is the Scroll view's.
- **Original view**: Scroll only. Paginating the EPUB's own pages with CSS columns fights the books'
  own CSS (fixed heights, floats, page-break rules, wide images) and needs the page script to follow
  the voice across columns; left for a later round. In Original the switch is disabled with a tooltip.

## As built: choices beyond the brief

- Live pieces: ≤ 200 bytes of whole sentences per piece, two requests in flight, prefetch to the end
  of the next paragraph (2–8 pieces ahead); the audio comes back as base64 MP3 inside the JSON (one
  round trip, sentence timings alongside).
- Near the end of a live chapter (≤ 2 pieces left) the next chapter's first piece is asked for, so
  going on into an unrendered chapter doesn't wait; going from a rendered chapter into a live one is
  not pre-warmed (first piece waits).
- A voice menu in the player for live chapters (*The Book's Voice* + the Drama 3 voices), remembered
  per book; changing it restarts the sentence playing in the new voice.
- Auto-advance skips sections switched off for the audiobook and sections without words; the page
  moves with the voice even if you had scrolled within the chapter that ended.
- The reader's ⋯ menu holds *Continue to Next Chapter*; ⌘[ / ⌘] live in the Go menu.
- Pages: Back to Playing and the stopped-at-end *Next* capsule sit above the page numbers; the
  contents column's visibility moved into `AppState` (`readerShowsContents`, not remembered) so the
  demo snapshot can show two pages.

## Non-goals

- Streaming audio while Drama 3 generates (first audio waits for one piece).
- Word highlighting while reading live (would need the aligner: GPU time and a second model).
- Pagination of the Original view, page numbers that survive a resize, bookmarks.

## Tests

- Service: `tests/studio/test_live.py` (API contract, cache, sentence ranges, title, voice choice,
  interactive lane + LLM yield, no text in logs, pauses), `tests/studio/test_synth.py` (pieces).
- App: `LiveReadingTests` (pieces, window, requests, cursor, status lines, decoding with fixtures
  `live_piece.json` / `live_piece_minimal.json`), `ReaderTests` (live documents, the live flow against a
  stub service, auto-advance), `PaginationTests` (page math, spreads, page turns while playing).

## Needs a live check after deploy (not measurable here: renders were running on the GPU)

- First audio after a click: Drama 3 resident vs. cold (≈ 12 s load) vs. LLM resident (unload first).
- Gaplessness between pieces and across paragraphs, at 1× and 1.5×.
- A render running: does it pause within a frame and resume 60 s after the last piece? Zotero while
  a chapter is read live (FIFO wait).
- `bench/priority_test.py` was not re-run; `runtime.py` and `jobs.py` are unchanged.
- Live audio level next to rendered chapters (renders are normalized to −18 LUFS; live pieces get
  the voice's gain and the peak limit only).
- Pages by hand (window snapshots only were possible here): swipe and wheel direction with natural
  scrolling on and off, three-finger swipes, keyboard focus after clicking the toolbar, relayout speed
  while resizing a long chapter, and turning back into the previous chapter's last page.
