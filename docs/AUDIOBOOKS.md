# Audiobook Studio

Turn your own DRM-free books (EPUB, or PDF with a text layer) into audiobooks read by the same
Drama 3 voice the service uses for Zotero, with an on-device LLM adding delivery cues (pauses
and pace). Everything runs on this Mac: Drama 3 in the Lectern service, the LLM in
LM Studio (`qwen3.8-27b-mlx`). Personal, non-commercial use (Fish Audio Community License).

Built with Fish Audio.

## The workflow: tune on a sample, then render the book

The Studio opens on **Home**: the book you worked on last (*Continue*: Tune, Render, Show in Finder),
your library (while it is empty, a drop area for the first book), what is running, and whether Drama 3,
the LLM and Zotero are busy. While a render runs or waits, it opens on **Rendering** instead (below). *Go* menu: ⇧⌘H Home,
⇧⌘R Rendering, ⇧⌘V Voices, ⇧⌘L Library, ⌘1–4 Chapters / Read / Tune / Render.

The row under the sidebar has *Import book…*, the service's status and Settings. The status is a dot and a
symbol; its tooltip says it in words (*Drama 3 in memory*, *Rendering*, *Zotero: reading now*, *Service not
running*…), and a click lists Drama 3, the LLM, Zotero and the free memory, under what the service is busy with, and
has *Connection settings…*. From another Mac these are the Studio's; offline, importing is off.

1. **Import** — drop the file anywhere in the Studio window (*Drop to import* shows while you drag it
   over), or use *Import book…* under the sidebar, *＋ Import* in the toolbar (⌘O), or
   `lectern studio import PATH`.
   Books from your Apple Books library work too: Books keeps each EPUB as a folder, which Lectern packs
   into a normal EPUB file when you import it.
   Front/back matter (e.g. the Project Gutenberg header and license), contents pages and table-only
   sections are switched off automatically; check the **Chapters** tab and override any row.
2. **Tune** — pick a passage (*Choose…*, *Surprise me*, or *Tune this passage* on the Read page;
   see *Choosing a passage* below), then set:
   * **Voice** — any Drama 3 voice the service offers (the BF16 narrator by default), those of the book's
     language first, each with its pitch and a ▶ to hear it. To make more, see [Voices](#voices) below;
   * **Expressiveness** — Monotone (0–20) · Natural (21–60) · Slightly lively (61–100): click a level, or
     drag the slider under the three for an exact number. The reading is shaped by **timing, not
     tone**: the LLM may only add pauses (Monotone and up), long pauses (Natural and up) and a slower
     pace for a few phrases (Slightly lively); never tone-of-voice lines, stress, soft or whispered
     phrases, or sighs and laughs, because Drama 3's emotional delivery can get strong enough to
     distract. How many cues rises smoothly with the slider: none at 0, 3 per 1,000 words at 20, 8 at 60,
     12 at 100. (Takes made before this change keep their audio; their number is now read on the new
     scale.)
   * **Your direction** — plain English, e.g. *"Calm and unhurried, like a ranger telling a story by the
     fire. Let the excitement build during the avalanche, then settle."*
   * **Details** — the pauses between paragraphs and sentences, whether chapter titles are read, and which
     types of cue the LLM may add (pauses, pace).

   These settings are **per book**. A book you haven't changed starts from its newest render (with the default voice, if
   an old render doesn't say which it had), else its newest
   starred take, else the default voice for its language at expressiveness 35; until the Studio has read
   those, the controls and *Generate* are off. *Use These Settings for the Next Take* copies a take's settings here.

   *Generate* makes a numbered take (about 1½–2 minutes for a paragraph: the LLM adds cues, then
   Drama 3 reads). The enriched text shows each cue where it landed — gray: a pause, underlined: a
   phrase read more slowly (older takes may also show purple tone lines, emphasis and orange vocal events). While a take plays, the word being
   spoken is marked in yellow and its sentence tinted; **click any word to play from there**.
   Take 0-expressiveness is the plain read, your baseline.

   **Choosing a passage.** *Choose…* opens the passage picker: the book's chapters on the left (with
   their word counts), the chapter on the right set as on the Read page. Click a sentence to select
   it, ⇧-click another to extend to it, or drag across sentences: the selection is always whole
   sentences, from one sentence to several paragraphs. The footer says how many sentences and words
   and roughly how long the audio will be; *Use Passage* (⏎) makes it the passage. The search field
   searches the whole book (case, accents and curly quotes ignored): results are grouped by chapter,
   each with a snippet; ↑↓ move through them and open each one (its chapter, scrolled to it, the
   sentence selected), ⏎ opens the first, and ⏎ again uses it. The sheet can be resized. Tune names
   the passage by its range: *¶ 3–5 · 212 words* for whole paragraphs, *¶ 3 · sentences 2–3 · 41
   words* inside one paragraph, and *¶ 3.2–5.1 · 212 words* when it starts or ends inside one
   (paragraph.sentence). A take reads exactly the sentences you selected.

   The **Takes** tab (next to *Style*) is the takes library: takes grouped by chapter and passage,
   newest first, each with its level, length, voice, direction, time, word errors and cue count.
   Rename a take, star it, delete it, or show only this passage / favourites. To compare, mark two
   takes of the same passage **A** and **B** (the A/B button on each row); ⌘B switches between them
   at the same word (when it does: *The player*, below). *Render the book with Take 4 →* under the list
   makes that take's style the book's and opens Render.
3. **Render** — choose the chapters, hear *How it will sound* (the voice, the expressiveness, your direction
   and where they come from; ▶ plays the take they are from) and press *Render Now*, or *Add to Queue* when
   something else is queued or the queue is paused. **Change…** opens the style: *From a take* or *Custom*;
   nothing changes before *Use This Style*, and what you once set under *Custom* is offered there again. Each book has its own
   style, starting from its last render, else its newest starred take, else the default voice for its language; a style you
   choose is the book's until you quit Lectern, and for good once a render has used it. If the last render or
   the takes can't be read, nothing is guessed, and *Use the default style* is yours to press. A style whose
   voice is gone says so, and the button becomes *Choose a voice*. Phases: Extract →
   Enrich (LLM, about 20–35 min for a 60k-word book) → Narrate (Drama 3, about 4 h for 60k words)
   → Package. Finished chapters can be played immediately; the rest keeps going in the background.
   Each chapter is packaged in the background while the next one is narrated, and the `.m4b` is
   rebuilt in the background after each chapter and once more at the end.

   **What to render** offers the jobs you come for: *Still to do* (included, never rendered, in no
   render yet — the default), *Need attention* (the problem states below), or *Choose chapters*. Each
   says how many chapters and how long; the first two only appear when they have chapters. Below, each
   chapter shows its **state**; its tooltip says the rest (the style it was made in, and when), and pointing
   at a rendered one shows its ▶ and ⓘ:

   | State | Means |
   |---|---|
   | Rendered | a chapter file exists (▶ plays it) |
   | *n* to check | rendered, but those paragraphs failed the speech check even after a retry |
   | Failed | the render that included it stopped before finishing it (the reason is shown) |
   | File missing | it was rendered, but the chapter file was deleted or moved |
   | Rendering *n* % / Queued / Paused | a render that hasn't finished includes it; it can't be selected again |
   | Not rendered | to do |

   Clicking a chapter ticks it, switches to *Choose chapters* and keeps what was ticked (⇧-click ticks a
   range of the rows shown; ↑↓ and space work too). Sections left out on the Chapters tab are folded away
   at the end; books of more than 12 sections get a search field and *Untick All*. The ⓘ on a chapter that
   needs attention lists the failed paragraphs (¶ number, what was wrong, word-error rate) and ticks it to
   render again. The lines above the button say how many chapters, how much audio, when it will be ready
   behind what is already queued, and which rendered chapters will be replaced; *Details* has the time each
   step takes, the pauses, chapter titles and cue types, and the output folder.

   Once you press the button the page shows that render: while it waits, its place in the queue, about when it
   starts and the chapters it will read; then its progress. A chapter that is still in the player when a new
   render of it is ready goes on in the new one: at once while it plays, else when you press ▶.

## The render queue and the Rendering page

Renders run **one at a time, in queue order**; takes you generate and voices you make while a book
renders go first, between two paragraphs. The **Rendering** page (sidebar, with a live badge) shows:

* **Now rendering** — the book, its phase, the chapters done / in progress (failed paragraphs
  marked; ▶ plays a finished one), audio narrated, speed (× real time and words a minute),
  time left and the finish time if nothing pauses it; *Pause*, *Cancel…*, *Open Book*, *Show in
  Finder*. A render that waits its turn says what it comes after (*Starts once the new voices are made*; *Goes on …* when
  part of it is done). Under the title is **how it is read**: voice, level, your direction (click it for all of
  its text; its tooltip says when a plain read doesn't follow it), pauses, whether chapter titles are read,
  the cue types, and the take the style came from. The Render page shows the same while the book renders. A render queued by an older version
  shows only what it recorded.
* **System** — GPU utilization now and over the last 10 minutes (read from the GPU driver's
  statistics every 2 s, no special permissions), memory (Drama 3, LLM, other, free) and which
  models are loaded.
* **Up Next** — every waiting render with its size, audio length and estimated start and finish.
  Under each title are its voice, level and direction; the chevron opens the rest in the row.
  Drag a row (or use the arrows, *Run Next*, *Remove*) to reorder; the running render always
  finishes first. Pause one render (*Paused by you*: it is skipped and has no times until you
  resume it) or the whole queue with **Pause Queue** — the paragraph being read finishes, then
  nothing new starts until *Resume Queue*; takes and new voices are still made. The queue and its pause survive restarts. When you
  paused every render, the first one shows at the top with its **Resume** button and the page's
  button becomes **Resume All** (each render goes back in line where it was and picks up at the
  paragraph where it stopped).
* **History** — renders that finished, failed or were cancelled, with their report. A failed one says why, and **Resume**
  goes on at the first step it hasn't done (also on the book's Render page), as long as a chapter of it is still missing and
  no newer render has it.

The panel in the menu bar shows the same: the running render, GPU %, and *Then 2 more · all
done ≈ 5:20 PM*. The menu bar, the panel and Home stand for one job: the one that runs, else the next that goes on by
itself, else a render you paused, which says *Paused by you* with **Resume** beside it (the menu bar says *Paused*; the same for
a paused queue). A take or a chapter's timing steps in front of a render for a moment, and the panel's button then is
*Pause render*: neither has a Pause of its own. New voices that you paused are resumed on the Voices page, a take that a restart
broke off in Tune.

**Estimates.** The length of the audio is counted at 117 words a minute, or 183 characters in Chinese, pauses included:
measured on 19 finished renders ([results/NARRATION_PACE.md](../results/NARRATION_PACE.md)). Once ten minutes of a book are
finished, the rest of it is estimated at that book's own pace. Narration time is measured too: the service keeps the seconds
per narrated word of the last 10 renders (≥ 100 words each) in the book's language and adds 7 % for paragraph handling
(measured 6–7 % on four uninterrupted renders); enrichment counts 60 words a second plus a minute to load the LLM.
Times assume Zotero doesn't interrupt; reading a paper pushes everything back by as long as you
read (plus the 60 s hold-off).

## Reading along: the Read page

**Read** (Chapters · Read · Tune · Render) shows the book like a reader app: one column of text and
nothing beside it. The library's sidebar goes away while you read and comes back when you leave (its
button in the title bar shows it meanwhile). Over the text is one slim toolbar in the page's own colour:

* **Contents** (⌘T) — the chapters, over the left of the page. A waveform marks those that are
  rendered; others say *Rendering*, *Queued*… ↑ and ↓ go through them and ⏎ opens one. Choosing a chapter
  closes them, as do a click on the page beside them and esc; then the keys are the page's again.
* **‹** and **›** — the previous and next chapter (⌘[ / ⌘]).
* **Text / Original** (EPUB books; a PDF has Text only) — *Text* is the words Lectern extracted, which
  are exactly the words the narrator reads. *Original* is the EPUB's own pages, with their styles and
  images, shown offline (page scripts off; only the book's own files load).
* **Aa** — how the page looks, how it goes on and how it marks what is read: *Reading your way*, below.
* **⋯** — *Continue to next chapter*, *Keep contents open* (as a column beside the text), *Keep library
  open* and *Fade the toolbar while playing*.

While something plays, the toolbar fades once the pointer has rested for 2.5 seconds; move the pointer
and it is back. The text doesn't move for it; where the toolbar was, its top line softens out. It stays while you use it, while the contents or a menu
are open and while it offers *Play this chapter* or *Tune this passage*; with Reduce Motion or VoiceOver
on it never fades.

In a rendered chapter, click a sentence (a ▶ shows beside the one under the pointer) to play the
chapter's `.m4a` from there. The sentence being read is highlighted — and the word, once the chapter
is timed (Chinese character by character) — and the page follows the voice; scroll away and it stops
following until you click *Back to playing*. It remembers, per book, the chapter and paragraph you
were at, Text or Original, and everything in the Aa menu. Listen on from another page, or with the
window closed or minimized, and it is the paragraph where the voice stopped. A chapter you play from a list (a book's
Render page, Rendering, the menu bar panel) leaves your place alone, and so do the chapters it goes on to,
until the Read page shows the chapter that plays and follows the voice: from then on your place goes with it.

The lines keep their place when a render of the chapter you are reading finishes, and when its words have been timed. If the
service is stopped or refuses requests, the page says so, with *Start Service* or *Restart Service* (from another Mac *Retry* or
*Connection settings…*), unless the chapter is already there; once the service answers, the chapter comes by itself, and so does
the book's own page in *Original*. A chapter whose text can't be loaded says why, with *Try again*.

### Reading your way: the Aa menu

What you choose applies at once; the lines at the top of the menu show it, also while you scroll the rest. A book you open for the first
time starts with the look you chose last.

| Choice | What there is |
|---|---|
| **Theme** | *Auto* (White or Night, with your Mac's light or dark), White, Paper, Sepia, Grey, Night, Black, for the page, the toolbar and the player. It is on *Auto* until you pick another, and can go back to it |
| **Font** | Iowan, New York, Charter, Georgia, Palatino, Athelas, Avenir Next, Seravek, San Francisco, or *Automatic*, the usual serif. A font this Mac doesn't have isn't listed |
| **Chinese font** | in a book with Chinese text: Songti, Kaiti, PingFang, Hiragino Sans, or *Automatic*, the one macOS sets beside the font above |
| **Size** | 13 to 30 pt, also with ⌘+ and ⌘− |
| **Line spacing** | Tight, Normal, Loose |
| **Width** | Narrow, Normal, Wide: how wide the column of text gets, or each page. Greyed out, and it says so, while one or two pages fill the window and none of them changes anything |
| **Advance** | how the page goes on: four ways, below |
| **Highlight** | how what is being read is marked: seven styles in six colours, or not at all, below |

*Use for all books* gives every book this look, and new ones too; each keeps its chapter, its voice, and
Text or Original. The line under it says how many other books have a look of their own, which this
replaces; for two minutes after it *Undo* stands there, also when you closed the menu and opened it
again. It gives the books their own looks back (but for a book you gave another look since).
*Back to the usual look* undoes what you chose in the menu, for this book and new ones.

In **Original** the theme, size, width and highlight apply too. The page keeps the book's own line spacing,
its fonts until you pick one, and its colours in White. It always scrolls, and opens where you were in
Text. Another size or width, also of the window, keeps your place, or the sentence being read, in both views.

**Advance: scroll or turn pages.** How the Text view goes on; changing it keeps the line you were on.

* *Scroll with the voice* — one long column that moves along sentence by sentence.
* *Scroll a screen at a time* — the text keeps still until the voice leaves the window, then moves once,
  so that the line being read is near the top, with the line before still in view.
* *Pages that slide* and *Pages that change at once* — pages the size of the window, like Books.
  With *Columns* on Two they stand two side by side when the window is wide enough (each at least about
  21 characters' width of the text size, so larger text shows one page sooner). *Columns* is *Only in Pages*.

Scrolling, ↑ ↓ move two lines and Page Up / Page Down a window, without a click in the text first. Turn
pages with ← / → (also ↑ / ↓, Page Up / Down, Space), a swipe on the trackpad, the mouse wheel, or a
click in the margin left or right of the pages; past the last page comes the next chapter, before the
first the previous chapter's end. The page numbers are under the pages, and on the last spread a *Next*
link. While the voice reads, the page turns with the word being read, also in the middle of a sentence
(where words aren't timed, about there: once as much of the sentence's time is over as of its text stands on
the page); turn pages yourself and it stays where you are until *Back to playing*. Selecting sentences for *Tune this passage* is done while scrolling, not in pages. With
Reduce Motion on, nothing slides or glides, in Text or in Original: the page changes at once.

**Highlight.** Yellow, green, blue, pink, orange or purple, in one of these styles. None of them changes
the text or moves a word.

| Style | Marks |
|---|---|
| Marker | the word with a marker, its sentence with a light tint |
| Box | the word with a frame |
| Underline | the word with a line under it |
| Colour | the word by its colour and a thin line under it, for on Sepia no colour is far from the text's own |
| Read so far | the sentence with a light tint, up to the word |
| Spotlight | the sentence, by dimming everything else (paused, with a light tint instead) |
| Sentence | the sentence with a light tint |
| Off | nothing; the page still follows the voice |

Emoji keep their own colours. In Chinese the word is one character. Where words aren't timed (a chapter read live, or not timed yet) and
in Original, the style marks the whole sentence, or the paragraph when only that is timed. In a dark box of
the book's own (Original in White) the lines, frames and coloured text are the bright shade of the colour.

**Chapter to chapter.** At the end of a chapter the voice goes on into the next one: its rendered
audio, or read live when it isn't rendered (sections left out of the audiobook, like front matter
and tables, are passed over). The page goes along: it opens the new chapter and follows the voice,
even if you had scrolled within the chapter that ended (if you were reading another chapter, or only
listening to one you played from a list, it stays there; *Back to playing* takes you to the voice). While the next chapter loads, the player shows it
as loading: **▶** then stops there, and pressed again it plays the chapter that ended from its
start. Near a chapter's end the player shows *Next: …*; the end of every chapter has a *Next*
button; **⌘]** / **⌘[** open the next / previous chapter.
To stop at the end of each chapter instead, turn off **⋯ › Continue to next chapter** (then *Play next: …*
shows over the page when the chapter ends; the *Next* button in the text only opens the chapter).

**Tune this passage.** In the Text view, drag across sentences or ⇧-click one to select whole
sentences (a plain click still plays, live in a chapter that isn't rendered, and clears the
selection). The toolbar then shows how many sentences are selected and
**Tune this passage**, which is also in the text's context menu: it makes the selection the book's
passage and switches to Tune, ready for *Generate*.

**Timing a chapter.** Renders don't time words by default (`studio.align_renders = false`), so the
first time you open a rendered chapter the Read page asks the service to time it: an *align* job
runs the forced aligner over that chapter's stored paragraph audio (nothing is re-narrated), on the
batch lane — Zotero still goes first. It goes before renders, so a running render pauses at its
next paragraph while it runs (*Paused while a chapter is timed; goes on by itself*). Until a chapter is
timed, a click plays from the start of its paragraph. A timing that you paused goes on when you open its
chapter again. When that stored audio is gone, the words can't be timed: Play and a click then play the
finished file from about there, and nothing is highlighted. Render the chapter again to read along.

**Reading live.** A chapter that isn't rendered plays too: click a sentence (or the title, or ▶)
and Drama 3 reads it now, the way OpenReader reads a paper in Zotero: the book's words with no
cues, no LLM and no job, with the usual sentence and paragraph pauses. The sentence being read is
highlighted and the page follows it. It reads with the book's voice (its last render or take, else
the default voice for its language; the player's voice menu picks another), a few sentences at a time, asking for the
next ones while one plays, so it goes on without gaps; the player's two buttons beside play step by
sentence. If the chapter's render finishes while you listen, live reading goes on to the chapter's end
as before, and the highlight stays on the sentence being read.
Live reading is Zotero-like work: it goes before renders, which pause while you listen
(*Rendering pauses while you listen.*) and pick up 60 s after you stop. If Drama 3 isn't loaded (or
a render's LLM is), the first sentence takes a moment more (*Loading the voice…*). What was read is
kept in the audio cache (`~/Library/Caches/lectern/audio/`, shared with OpenReader), so reading it
again is instant; it is not a render and adds nothing to the audiobook.

## The player

One player stays under every page of the Studio while something plays or loads. On the Read page it
is there before that too, and offers the chapter shown, from the paragraph you are reading. It tells
what is *playing*, whatever page you are on: the cover, the chapter or take, and the book (*Next: …*
near a chapter's end). Click the cover or the title to go to it: the Read page at the voice, or Tune
with the take (off while its book isn't listed: the Studio can't be reached and the book isn't
downloaded). A voice's sample plays here too; its title goes to the Voices page. While something else
plays, the Read page's toolbar has **Play this chapter**.

A chapter rendered again while it is in the player goes on in the new render, from the same sentence (one
that played without its text, from as far into it). If the Studio doesn't answer then, the old one stays,
at its place, and the next play asks again, as does the app once the Studio is back.

* **Previous / next chapter** move through the book that is playing and pass over left-out sections;
  a chapter that isn't rendered is read live. Previous starts the chapter again when you are more
  than 3 s into it, or nothing comes before it. A take has no previous or next.
* **15 s back and ahead** (read live: the sentence before or after; paused, it stays paused, and Play goes on from
  there).
* **The position bar:** click or drag it. A stream from another Mac moves when you let go. Drag to
  the end and the next chapter waits until you let go. A click on the time at the right shows the
  whole length instead of the time left. A chapter read live has no bar to drag: a line says what
  the voice is doing and how far into the chapter it is.
* **Speed:** 0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75 or 2×, for everything it plays, and remembered.
* **Voice** (a chapter read live): the book's voice, which the list names, or another Drama 3 voice. ▶ in its list plays a
  voice's sample; choose a voice there and the reading goes on where it was. If it was paused, it stays paused until you
  press ▶.
* **A/B** (when the take in the player is one of the two you compare): switches to the other at the
  same place in the text.
* **✕** stops and closes the player (on the Read page it goes back to offering that chapter).

A chapter started from a chapter list (Render, Rendering, the menu bar panel) goes on into the next
one as on the Read page, and leaves the book's reading status as it is. The Read page stays at the
chapter it showed; *Back to playing* there takes you to the voice. If you play a sample or a take on another
page, or press ✕ there, Read has kept the paragraph the voice was in, unless you had scrolled away from it,
gone to another chapter, or only listened to one from a list; *Play this chapter* goes on from there. The panel in the menu bar
has a row for what is playing or loading, with play / pause and next chapter; its title opens the
Studio there.

**The Playback menu** works from any page:

| Command | Key |
|---|---|
| Play / Pause (Cancel loading) | ⌘P, Space |
| Back / Ahead 15 seconds (Previous / Next sentence) | ⌥⌘← / ⌥⌘→ |
| Play previous / next chapter | ⌃⌘← / ⌃⌘→ |
| Slower / Faster | ⌥⌘↓ / ⌥⌘↑ |
| Switch A and B | ⌘B |
| Go to what's playing | ⌘L |
| Stop | ⌘. |

(*Go* › Previous / Next chapter, ⌘[ / ⌘], turn the Read page; they don't play.)

**Space** plays and pauses in the Studio window. It keeps its own meaning while you type in a text
field, in the Pages reader (next page), in the Render page's chapter list (ticks a chapter), on a
focused control that uses it, under a sheet, alert or popover, and with ⇧, ⌘, ⌥ or ⌃ held.

**⌘B** switches when one of the two compared takes is in the player, or when both are marked and you
are on that book's Tune page (not offline). It goes to the other side of the take playing, or to A
when neither is.

**Media keys, headphones and Control Centre** act on what is playing or loading: play and pause,
previous and next chapter (read live: sentence), 15 s back and ahead, and moving to a position (not
read live). Their clock stands still while a stream waits for the Studio. They don't start anything while
the player is empty.

**Offline** (another Mac without its Studio, or *Work Offline*) only downloaded chapters play.
Previous, next and going on pass over the others, and on the Read page of a chapter that isn't
downloaded, or was never rendered, the play button is off and the player says which, as do the contents,
a *Next* button that leads to one, and a click in its text. *Work Offline* stops live reading and
audio streamed from the Studio; a downloaded file plays on. When the Studio just stops answering, a
stream plays until it fails by itself, and a chapter read live as far as its sentences are already
here (a click on one of them plays it, a click further on says what it needs).

## Voices

**Voices** (sidebar, ⇧⌘V) is where you hear every voice, make new ones and keep those you like. The voices are listed by
the language of the speech they were made from and by pitch (*lower*, *middle*, *higher*), the open book's language first.
The pitch is measured from the voice's recording and says nothing else about it: listen.

* **Hearing a voice.** ▶, or a click on the voice's name, plays its sample in the player. *Samples in* (**English** / **中文**) sets the language for every row:
  the open book's to begin with, and with no book open the one you chose last. In its own language a voice plays the
  recording it was made from. In the other one it reads two short sentences; the Studio makes that sample the first time you
  ask, which takes a moment, and keeps it. For a voice that another model reads (the 8-bit narrator) it loads that model
  first, and Zotero would wait as long; an ⓘ beside the voice says so.
* **Comparing two.** Tick them and press **Play both**: one and then the other, saying the same two sentences. **Stop** ends it.
* **⋯** (or a right-click) has *Use for "…"* (the open book: its next render, its next take, and reading it live, where a paused
  chapter stays paused), *Use as the default for English* or *Mandarin*, *Rename…* and *Remove…*. A default reads the books
  in its language that have no voice yet. Lectern tells the language from a book's text, not from its tag; every text
  that isn't Chinese counts as English here, and without a default for Mandarin, Chinese books get the English one.
  *Settings › Voice and quality* has the same two, and there a default for Mandarin can be taken back.
* **Remove…** works for voices made on this Mac, not for those that come with Lectern or were added to `config/voices.toml` by
  hand. It is off while the voice is a default, or while a render or take that isn't finished, or a failed render, uses it; the
  menu says so, with the books' titles. The recording is
  set aside, not deleted. If Zotero reads with the voice, choose another one there first: with a voice that is gone it stops
  reading.
* **Find a voice** comes with more than 12 voices. It looks through the new voices as well, and shows only what it finds.

### New voices

**New voices…** makes 1 to 12 at a time. Choose the language (a Mandarin voice is made from Mandarin speech) and how:

* **Surprise me**: Drama 3 makes up a different voice each time.
* **Describe a voice**: say in plain words what it should sound like, for example *"Calm and clear, like a museum guide, in
  their thirties."* Qwen3-TTS VoiceDesign makes a voice from that, and Drama 3 reads it again.

A way whose model isn't installed on the Studio is off and says so; nothing is downloaded. New voices go before renders, which
wait at the next paragraph; Zotero still goes first. Each one is listed at the top of the page as soon as it is made, with its
pitch and pace:

* **Keep…** gives it a name and adds it to your voices; the page goes to it there and marks it *Just kept* for a moment. It can
  read at once, in Zotero too.
* **Discard** takes it off the list. In its place a line says so for 20 seconds, with **Undo**; it stays while the pointer is
  over the list, and goes with the page.
* One that said a word wrong, was too slow or too fast, or was clipped can't be kept. It is under *3 weren't usable*, with the
  reason.
* The sidebar says how many wait, *3 new*, until you have kept or discarded them.
* **Cancel** stops the job; the voices made so far stay.
* If making them breaks off, the page says how many were made and what to do. **Resume** makes the rest, **Dismiss** leaves it for good.

New voices from before the last batch, and those made with `lectern voices`, stand under your voices as *New voices made
earlier*, by language and pitch, the first 100 until you ask for more. **Discard all…** takes them off the list together, with
one **Undo** for all of them; their recordings stay on the Studio.

From another Mac you can listen, compare and choose voices and defaults. Making, keeping, discarding, renaming and removing
voices is done on the Studio; offline the page says **Needs the Studio**. `lectern voices` makes voices from a terminal
([voices/README.md](../voices/README.md)).

### Voices for Chinese books

The voices that come with Lectern were made from English speech. Drama 3 has no language setting: it goes by the voice's
recording and the text. So when a voice and a book differ in language, the voice menus say *This voice was made from English
speech. Chinese may sound accented.*, with **See Mandarin voices** when you have some. When you have none, Tune and the player
offer **Make Mandarin voices…**

That a voice made from Mandarin speech sounds less accented is a hypothesis; it hasn't been measured. To judge by ear, tick a
voice of each language, choose **中文** and press **Play both**.

## The Library

**Library** (sidebar, ⇧⌘L) shows your books as covers, like the Books app. By default (**Grid**) the page has
two shelves:

- **In the Studio**: the books Lectern has imported, sorted by the sort you chose.
- **In Apple Books**: books listed from Apple Books that you haven't opened in Lectern yet. Click the
  shelf's header to collapse it; Lectern remembers whether it is collapsed.

A shelf with nothing in it isn't shown, so a collection that only holds one kind of book shows one shelf. Shown alone
(*In Apple Books*, or a collection or search with only listed books), the *In Apple Books* shelf is always open.

Each cover has the title (two lines at most) and the author under it. Small badges sit on the cover: the
render state of a Studio book (*Rendering n %*, *#n* in the queue, *Attention*, *n/m* chapters rendered, *Tuning*,
*Done*; a book not started has none), your reading status as an icon, and for a listed book *In iCloud* or
*Protected*. A book with no cover image shows a generated one. From another Mac, a book also shows its
offline-download badge. Click a cover to select it, ⌘-click to add or remove one, and ⇧-click to select every
visible cover from the last one you clicked, in the order shown (a collapsed shelf adds nothing); a click on the
space between or below the covers clears the selection. Double-click opens a book; a listed one is imported first.
From the keyboard, once you've clicked the covers (or the space around them): the arrow keys move the selection (up
and down by a row), ⇧ plus an arrow extends it, ⌘A selects every cover shown, Return opens the selected book and
Escape clears the selection; the covers scroll to follow. The context menu has *Open*, *Add to Render Queue…*, *Set
Status*, *Tags*, *Show in Finder*, *Open in Books* and *Delete…* (which also cancels the book's queued
render; finished audiobooks in `~/Audiobooks` are kept) for that kind of book, and the same menu is on
Home's cards and the sidebar. While a book or several are selected, the action bar at the bottom acts on them;
its **Add to Render Queue** opens one sheet for all of them: what to render (*Still to do* or *Every chapter*), and
under each book the style it will be read in, with its own *Change…* (*Use it for every book in this list* gives them
all the same one). What you change there is for these renders. A style you chose for a book stays; a book you haven't
changed starts from this render's style next time. If the Studio stops answering on the way, the sheet says how many
books were added and keeps the others, to add once it is back.

**Collections.** Under *Library* the sidebar lists *All Books*, *To Read*, *Reading*, *Finished*, *In the Queue*
(rendering or queued), *Needs Attention*, *Done* (every included chapter rendered) and *In Apple Books*, each
with its count; *Downloaded* is added on another Mac. Under *Tags* there is one row per tag of yours. Choosing one
opens the Library on it; the page header names it and says how many books it holds (*3 of 12* while a search
narrows it). The search and the sort stay when you change collection, and a selected book that the new collection
hides leaves the selection. The sidebar's *All Books* row shows everything, ⇧⌘L returns to the collection you were
last on, and the app starts on *All Books*. The sidebar's *Books* section (the books being read or rendered) is
unchanged.

**Toolbar.** Search by title or author (it covers both shelves), a cover-size slider (grid only), **Sort**
(*Recently Added*, *Recently Opened*, *Title*, *Author*, *Render Status*), the **Grid / List** switch, and the
window's own **Import** button and **Export** menu. The view, the sort, the cover size and whether the Apple Books
shelf is collapsed are remembered between launches.

**List** is the table of every book: reading status, tags, render status (*Not started*, *Tuning*, *In queue #n*,
*Rendering n %*, *Needs attention (n chapters)*, *Partly rendered*, *Done*), chapters rendered of those included,
audio length (≈ estimated until rendered) and last activity. It has the same selection, menus and action bar, and a
**Group by Status** toggle in the toolbar that sections it as Reading, To read, No status, Finished and Abandoned.
Switching between Grid and List keeps the selection.

<p align="center"><img src="images/library.png" width="860" alt="The Library as a cover grid: the Studio's books with their render and reading badges, and below them a shelf of books listed from Apple Books"></p>

Your **reading status** (*To read*, *Reading*, *Finished*, *Abandoned*, or *No status*) and **tags** work on one book
or every selected one: *Set Status* and *Tags* (checkmarks, *New Tag…*, *Manage Tags…*) are in the action bar, the
context menu, the sidebar's and Home's menus, and in the toolbar of a book's page. Tags are trimmed, at most 40
characters, at most 20 per book, and the same tag in another case is the same tag; renaming a tag into one that
exists merges them. The sidebar's Books section leaves out Finished and Abandoned books (unless one is rendering or
queued).

### Books from Apple Books

Lectern lists every book in your Apple Books library — the folder iCloud syncs,
`~/Library/Mobile Documents/iCloud~com~apple~iBooks/Documents` — without importing it. A scan reads
each book's small metadata files (its package file and, when there is one, Apple Books'
`iTunesMetadata.plist`, whose title and author win); it never copies, packs or changes anything
there. It runs in the service's own thread right after start, every 5 minutes, when you change the
setting, and on *Scan now*; an unchanged book is not read again. The Library page picks up what a scan
found within a minute.

- **Opening a listed book imports it**: *Open*, a double-click, *Read*, *Tune* or *Render* show
  *Preparing…* for a second or two, then the book's page. Opening it again gives the same book.
- **In iCloud**: a book "Optimize Mac Storage" moved to iCloud (macOS keeps its name and marks it
  evicted, or on older systems leaves a `.icloud` placeholder) is listed without being read, so a scan
  never downloads anything. Opening it asks macOS to download it (*Downloading from iCloud…*), waits
  for a scan to see it, then imports it. A book listed as in iCloud that comes down some other way (you
  open it in Books, say) shows as available within about 10 seconds: between scans the service checks
  the books listed as in iCloud every 5 seconds (`discover_quick_check_s`; reading only what is already
  on this Mac) and scans at once when one has come down, and the Library page asks again every 5
  seconds while it lists a book in iCloud.
- **Protected** (DRM) books are listed but can't be opened. A book whose files can't be read says so.
- **No longer in Apple Books**: a book gone from the folder stays listed only if it has a status or
  tags, or was opened; else it drops out.
- **Remove** hides a listed book from the Library (Apple Books keeps it, and scans don't bring it
  back); *Settings › Library › Show again* brings every removed book back.
- **Auto-discovered** is a fixed chip, not a tag: listed books and the books Lectern imported from
  Apple Books carry it. A book you imported by hand doesn't get it, even when the same book is in Apple
  Books; its page says *Also in Apple Books*.
- **Reading on playback**: starting playback on the Read page moves a book with no status, or To
  read, to Reading. It is the only status Lectern sets by itself.
- **Settings › Library** has, under *Apple Books*: *Find books in Apple Books* (on by default), the
  *Folder* (*Choose…*), the *Last scan* (its time, how many books it found and *Scan now*; if it failed,
  why, for example when iCloud Drive is off or macOS doesn't allow the folder) and *Removed books* (how
  many, and *Show again*).

Logs of all this carry counts and ids only, never titles, authors or file names.

Output: `~/Audiobooks/<Author> – <Title>/` with one `.m4a` per chapter (AAC 128 kb/s mono, 44.1 kHz,
−18 LUFS; Apple's AAC encoder when ffmpeg has it — `results/AAC_QUALITY.md`) and a single `.m4b` with
chapter markers and the cover (opens in Apple Books; *Export → Open in Books*). The `.m4b` is
rebuilt after every chapter, so a long book can be listened to while it renders; until every
chapter is in, its comment tag says *Rendering: N of M chapters*. Each chapter file ends with the
chapter-end pause (2.5 s), so in the `.m4b` the next chapter doesn't start right away (see *Pauses*
below; books rendered before 2026-12-09 get it with `lectern studio repackage`).

### Using the Studio from another Mac

Install the same Lectern app on the other Mac (a MacBook, say) and open **Settings › Connection**. Pick
**Another Mac**, enter the Studio's address (for example `https://mac-studio.tailnet.ts.net`, the Tailscale Serve
name from [TAILSCALE.md](TAILSCALE.md)), paste the remote key printed by `lectern remote-key` on the Studio, and
press **Connect**. The key is kept in a private file on this Mac (`~/Library/Application Support/Lectern/remote.key`,
0600), never in the settings, logs or URLs; once it is saved the field says "Saved: paste a new one to replace it".
*Status* says what the app is connected to now, or why it isn't ("Lectern isn't running on the Studio. Start it
there." when the Studio's Mac answers and its service doesn't). While it is connected, **Connect** is grey until
something is changed; without a connection it tries again and keeps what is open. Your Tailscale login must be in the
Studio's `allowed_tailscale_logins`. A first launch on a Mac with no local service opens **Settings › Connection** by
itself, with *Another Mac* chosen. **This Mac**, then **Connect**, goes back to the local service.

What the app hides or locks when it is connected to another Mac, and why: the service belongs to the Studio, so
Start/Stop/Restart Service, Copy API Key and Open Log are gone (the panel's service-down card offers **Retry**
instead); in Settings › Library the audiobooks and Apple Books folders show the Studio's paths but are read-only
(their ⓘ says "Change it on the Studio."), because they name folders on the Studio's disk; Show in Finder, Open in
Books and the Export menu are gone, because the files are on the Studio.

- **Uploads.** *Import* sends the book file (an EPUB or PDF, at most 300 MB; an Apple Books package is zipped
  first) to the Studio, which imports it and deletes the upload.
- **iCloud books.** A book listed from Apple Books is the Studio's: when it is only in iCloud, the Studio's own Mac
  downloads it (the app asks the Studio, not this Mac's Apple Books folder), and the app waits for the next scans.
- **GPU graph.** The graph in the Rendering page comes from the Studio (its status carries `gpu_percent`); this Mac's
  GPU isn't measured.
- **Listening.** Chapters and takes stream from the Studio (Range requests with the remote key in the header, never in
  a URL), so playback starts without downloading the whole file and you can seek anywhere; the aim is to start within
  about 2 s, not yet measured over Tailscale. Read-along and live reading work as on the Studio. A chapter re-rendered
  or repackaged while you listen, started from the Read page or a chapter list, is loaded again and goes on at the same
  sentence, playing or paused as it was (also when the render finished just before you pressed play: the app checks the
  chapter's reading once the stream has started). When the chapter's text can't be had (its narrated paragraphs are
  gone, or the Studio is older) it stops instead, and a message says it changed on the Studio. A stream the Studio
  refuses says why (a remote key rotated on the Studio gets "paste it again" copy), and a lost connection says the
  Studio isn't answering.
- **When the Studio doesn't answer** the app says so by name and offers **Retry**.

### Offline library

From another Mac the app can keep books for offline use, so the Read page, the Library and the audio work with no
connection to the Studio.

- **What is stored, and where.** A downloaded book keeps its stored copy (chapters and metadata), the original pages
  with their styles and images, every section's cleaned-up text and its cover; each downloaded chapter adds its
  audio file and the reading that times it. Everything is in
  `~/Library/Application Support/Lectern/Offline/<server-key>/<book_id>/` (folders 0700, files 0600), one folder per
  Studio address, so another Studio never mixes in. Settings › **Downloads** shows the total.
- **Download for Offline.** The book menu (Library rows, Home, the sidebar) has **Download for Offline** for a book
  that is not stored, **Update Download** when chapters changed on the Studio, and **Remove Download**. It downloads
  the book itself; chapters are separate.
- **Per chapter.** The Chapters tab has an *Offline* column: a download button on each rendered chapter, a progress
  ring while it comes, its size once stored. **Download All Rendered** in the footer fetches every rendered chapter
  not stored yet. Downloads run one at a time, queue across launches, and go on when the Studio answers again (also
  after one request was lost while the app stayed online: it tries again after 5 s, waiting longer after each loss in
  a row, at most 5 min). A download that fails says why in the window's banner and in Settings › **Downloads**.
- **Word timings offline.** A chapter stored with paragraph timings gets its words timed: right after it downloads,
  and again whenever the Studio lists its book with the same render (words the Studio already has are taken without
  a new align). The aligns run one at a time, after the downloads. Until then the chapter highlights by paragraph.
- **Update available.** A book or chapter shows **Update available** when the Studio re-rendered a stored chapter
  (another render) or repackaged it (same render, another length). The old copy keeps playing until the new one
  replaces it. Offline nothing shows as stale: the Studio's renders are not known.
- **Work Offline** (the panel's ••• menu, Settings › Downloads): the app stops talking to the
  Studio, pauses downloads and shows only the downloaded books (the Library's **Downloaded** collection does the same
  while online).
  The app also goes offline by itself when the Studio does not answer, be it asleep or only its service stopped. Tune, Render and Rendering say **Needs the
  Studio**; Read, the original pages and the stored chapters' audio work. The Library's covers show no render state
  then (it would be the Studio's of before), so *In the Queue*, *Needs Attention* and *Done* leave the sidebar; if
  one of them was showing, the Library shows *All Books*.
- **Changes sync on reconnect.** A reading status or tag changed offline is queued and sent when the Studio answers,
  in order, with the time it was made. Last write wins: if the Studio's record was changed later, its record is
  kept and the app shows it.
- **The listening position stays per Mac.** Where you stopped is kept on this Mac only; it is not sent to the Studio
  or to your other Macs.
- **Remove all downloads…** (Settings › Downloads) deletes everything stored for this Studio, after asking. The
  Studio keeps its books.

### Browse on Studio

From another Mac you can look into the Studio's audiobooks folder and download what is there: a chapter's audio file
or the finished `.m4b`, to keep or to play in another app.

- **The switch is on the Studio.** *Let other Macs browse this folder* in Settings › Library on the Studio itself
  (`[studio] remote_browse`). It is off by default and only the Studio can change it; another Mac shows it read-only
  (its ⓘ says "Change it on the Studio."). Another Mac learns of a change when it next reads the Studio's settings
  (when it connects or reconnects, or opens Settings). While the switch is off the sheet says so, and where to turn it on.
- **Opening it.** On another Mac whose Studio has the switch on, a book's menu (Library, Home, the sidebar) has
  **Browse on Studio**. The sheet opens at the book's folder, or at the top of the audiobooks folder when the book has
  none or it is gone; the breadcrumbs, ⌘↑ and a double click on a folder move around. It only reads: nothing on the
  Studio changes.
- **Downloading.** **Download** takes the selected files (a double click on a file does too), **Download All** every
  file of the folder shown (not its subfolders). They come one at a time, with progress, into `~/Downloads/Lectern/`
  (folder 0700, files 0600); a name that is already there gets " 2", " 3", …, so nothing is ever replaced, and Finder
  shows the last file when they are done. A file re-rendered on the Studio while it comes is fetched again, whole.
  Closing the sheet (**Stop and Close** while a download runs) stops it; the files already saved stay.

### Remote access and error codes

The Studio's API (`/studio`) answers this Mac with the API token, and another Mac only through
Tailscale Serve, from a login in `[auth] allowed_tailscale_logins`, with the **remote key**
(`lectern remote-key`; see [TAILSCALE.md](TAILSCALE.md)). The API token is the Zotero key: it never
opens `/studio` from another Mac (there, `/v1` and `/admin` take either key). Importing a book by its
path (`POST /books` with `{path}`) and changing `output_dir`, `apple_books_dir` or `remote_browse`
(`PATCH /settings`) work only on the Studio itself; a settings form that sends them back unchanged is fine.

From another Mac:

- `POST /studio/books/upload`: the raw body is an EPUB or PDF (at most 300 MB) and `X-Filename` its
  percent-encoded name (only its last part is used). Answers the book, like `POST /books`. Refusals:
  400 `invalid_upload` (no name, hidden, control characters, over 255 bytes, other suffix), 413
  `upload_too_large` (also at once when `Content-Length` is over the limit), 422 `import_failed` (its message
  never names the file or a Studio path). The file is kept in `uploads/` (0700) only while it is imported; one
  left behind by a service that stopped mid-import is removed when the service starts.
- `POST /studio/discovered/{id}/download`: asks the Studio's iCloud (`brctl download`) to fetch a listed
  book that is in iCloud. `{"requested": true}`, or `{"requested": false}` when the book is already on
  the Studio, 404 for an unknown entry, 409 `download_refused` when macOS didn't start it.
- `GET /studio/books/{id}/source`: the stored copy of the book (`source.epub` as `application/epub+zip`, or `source.pdf`),
  Range-capable; 404 for an unknown book, 404 "This book's stored copy is missing." when the file is gone.
- `GET /studio/files?path=` and `GET /studio/files/content?path=` (Browse on Studio): list a folder of the audiobooks
  folder (`output_dir`), or serve one of its files (Range-capable). `path` is POSIX and relative (`""` is the root).
  The list is `{"path", "entries": [{name, kind: "folder"|"file", size (null for a folder), mtime}]}`, folders first,
  then by name; hidden names, an audiobook still being packaged (`*.tmp.m4b`, renamed into place when done),
  symlinks pointing outside the folder (or at a hidden name) and the Studio's own key and data folders are left out
  and cannot be fetched. 400 for a bad path (absolute, `~`, `..` or NUL), "That's a
  file." on a listing, "That's a folder." and "That isn't a file that can be downloaded." on `content`; 404 for a
  missing, hidden, private or unreadable path or one that resolves outside. From another Mac both need
  `remote_browse` (default off, `[studio] remote_browse`, changeable only on the Studio): otherwise 403
  `browse_off`. Read only; logs carry no path.
- `GET /studio/books/{id}/chapters/{section_id}/audio` and `GET /studio/takes/{id}/audio` answer `Range`
  requests (206 with `Content-Range`, `Accept-Ranges: bytes`; 416 past the end), locally and from a remote Mac.

A request is remote when it carries `Tailscale-User-Login` or `X-Forwarded-For`, or a `Host` other
than `127.0.0.1`, `localhost` or `[::1]` (any port). Refusals are `{"error": {message, type, param,
code}}`; the app maps `code` to its message:

| Status and code | Means |
|---|---|
| 403 `remote_not_configured` | remote access is off: the allowed-logins list is empty, the request did not come through Serve from your own (untagged) device, or the Studio has no remote key yet (the app shows the Studio's own message, which says which) |
| 403 `remote_key_required` | the request carried the API token (the Zotero key); the Studio needs the remote key |
| 403 `local_only` | only the Studio itself can do this (import by path, change its folders or `remote_browse`, make, keep, discard, rename or remove voices) |
| 403 `browse_off` | Browse on Studio is switched off on the Studio (`remote_browse`, changeable only there) |
| 403, no code | this Tailscale login is not in the allowed list |
| 401, no code | a missing or wrong key (`WWW-Authenticate: Bearer`) |

The SSE stream (`GET /events`) checks the caller again at each status tick (every 2 s) and ends once it would be
refused, so a rotated remote key also closes a stream opened with the old one.

`GET /status` and the SSE `status` events also say who is calling and how busy the GPU is: `caller`
(`"local"` or `"remote"`) and `gpu_percent` (0 to 100, from `ioreg`, read at most every 5 s and only
when a remote caller asks; always `null` for a local caller, whose app reads IOKit itself, and `null`
when `ioreg` gives no value). The cost of sampling is unmeasured; a hypothesis to test with
`bench/priority_test.py` with and without a remote app connected.

`job` in the same answer is the job to show as the current one: the running one, else the next that will run by
itself, else the first render (or calibration) that waits for Resume or for the queue, else `null`. A sample, a
timing or new voices that wait for Resume are never it. Asking for a chapter's timing (`POST
…/sections/{id}/align`) or for a repackage gives a paused job of that kind its Resume, and `aligning` in a
chapter's `reading` is false while its timing waits for one.

A job's summary (`GET /jobs`, `GET /queue`, the routes that change a job, and the SSE `job` events) says how a
render is read: `settings`, and `from_take`, the take its style was started from, as `{"id", "name"}` or `null`.
`name` is the take's own name, else "Take 4", and `null` when the take was deleted or can't be read. Jobs of
other kinds have `from_take: null`. Renaming or deleting a take sends a `job` event for each render started from it.

The log records each refusal as `remote=True|False`, the status and the code; never the login or a key.

### The library API

All under `/studio`, with the API token on this Mac or the remote key from another Mac (see above):

| Method and path | Does |
|---|---|
| `GET /library` | `{scanned_at, scan_error: {code, message} \| null, discover_enabled, entries, removed, tags, items}` |
| `PATCH /library/{key}` | `{status?: "to_read"\|"reading"\|"finished"\|"abandoned"\|null, tags?: [str], opened?: bool, changed_at?: number}` → `{...item, stale}` (`status` left out keeps it; `null` clears it) |
| `POST /library/batch` | `{keys (1–1000), status?, add_tags?, remove_tags?, changed_at?}` → `{items: [{...item, stale}]}` |
| `POST /library/tags/rename` | `{from, to}` → `{changed}` (merges into `to` where it exists) |
| `DELETE /library/tags/{name}` | → `{changed}` |
| `POST /discovery/scan` | scans now → `{scanned_at, entries, available, in_icloud, protected, unreadable, missing, removed, error}` (`{enabled: false}` when off) |
| `GET /discovered/{id}/cover` | the cover image, read from Apple Books (404 when none) |
| `POST /discovered/{id}/import` | imports the listed book → the book (as `POST /books`); 409 `in_icloud`, 422 `protected` / `unreadable` / `missing` |
| `DELETE /discovered/{id}` | Remove: hidden from the library → `{removed}` |
| `POST /discovered/unhide` | shows every removed entry again → `{shown}` |

An item is `{key, kind: "book"|"discovered", book_id, name, title, author, has_cover, cover_url,
status, tags, auto_discovered, link: "opened"|"matched"|null, availability:
"available"|"in_icloud"|"protected"|"unreadable"|"missing"|null, added_at, first_seen, last_opened_at,
render_status, updated_at}`. `key` is the book id (`b_…`), or the entry id (`d_…`) of a listed book not opened yet;
a listed book linked to a book appears once, as the book. Last write wins: `changed_at` (epoch seconds, when
the change was made, e.g. offline) is compared with the item's `updated_at` (when its status or tags last
changed, or null); a record changed strictly later is left alone and the answer carries `stale: true`
(otherwise `false`; without `changed_at` a change always applies, stamped now). `changed_at` must be a finite
number ≥ 0 (otherwise 400); a time later than the Studio's clock (milliseconds by mistake, a Mac whose clock runs
ahead) counts as made now, so the change still applies. `GET/PATCH /settings` also carry
`discover_apple_books` (bool), `apple_books_dir` (inside your home folder) and `discover_interval_s`
(60–86400).

### The voices API

All under `/studio`. Listing and hearing voices work from another Mac; the rows marked *this Mac* answer 403
`local_only` there. Nothing needs `lectern restart`: a kept voice reads at once, also for Zotero,
and so does one that `lectern voices add` put in the list. A recording's `Content-Type` is `audio/wav`, `audio/mpeg`,
`audio/flac` or `audio/mp4` (M4A), by its file.

| Method and path | Does |
|---|---|
| `GET /voices` | `{voices, candidates, defaults: {english, chinese}, languages, can_design: {drama, qwen}}` |
| `GET /voices/{id}/sample?language=english\|chinese&short=true` | the audio: the reference recording itself in the voice's own language, else its stored sample; 404 `sample_missing`. `short` (optional): the stored two sentences in the voice's own language too, so that two voices can be compared saying the same words |
| `POST /voices/{id}/sample` `{language, short?}` | makes that sample unless it is there → the voice. Two short sentences, on the same lane as Zotero's requests, one sample at a time. It never unloads a model that is read with: 409 `model_in_use` when the voice's own model has no room beside it |
| `POST /voices/make` `{language, method: "drama"\|"qwen", count, descriptions?}` | *this Mac*: queues a job that makes candidates → its summary (below); 409 `model_missing` when a model of that method, or Whisper, which checks every voice, isn't installed (one that is downloaded later is found without a restart) |
| `GET /voices/candidates/{id}/audio` | a candidate take |
| `POST /voices/candidates/{id}/keep` `{name}` | *this Mac*: makes it a voice → the voice; 409 `already_kept`, `candidate_not_usable` |
| `POST /voices/candidates/{id}/discard` | *this Mac*: marks it → the candidate (its file stays in the candidates folder) |
| `POST /voices/candidates/{id}/restore` | *this Mac*: undoes that → the candidate as it was; 409 `candidate_not_discarded` |
| `PATCH /voices/{id}` `{name}` | *this Mac*: 1–60 characters; `GET /v1/audio/voices` shows the name too |
| `DELETE /voices/{id}` | *this Mac*: only a voice made here (409 `voice_not_removable`), and not while a default or a render uses it: an unfinished one, or a failed one with chapters left to read that no later render has made (409 `voice_in_use`, with `used_by` in the error) |

Other refusals: 404 `voice_not_found`, `candidate_not_found`, `candidate_audio_missing` (it is gone); 400 `invalid_name`;
409 `voice_list_unreadable` (`config/voices.local.toml`) or `candidates_unreadable` (`candidates.json`) when that file can't be
read, for example after an edit by hand (it is left as it is); 503 `sample_failed`, `queue_full` or `insufficient_memory`: try
again.

A voice is `{id, name, language, band: "lower"|"middle"|"higher"|"unknown", f0_hz, made: "builtin"|"drama"|"qwen"|"hand",
description, default_for: [language], removable, used_by: ["render"|"default"], used_by_books: [title], samples: {english, chinese:
"ready"|"missing"}, short_sample: "ready"|"missing"}`; `short_sample` is about the two short sentences in the voice's own
language, where its sample is the whole recording it was made from. `used_by_books` names the books whose unfinished or failed
renders and takes need the voice. `made` is "hand" for a voice put into `config/voices.toml` by hand, and "builtin" with
`removable` for one written into `config/voices.local.toml` by hand. The pitch is measured once, in the background: until then `f0_hz` is null and the band `unknown`.
A candidate is `{id, language, method, seed, description, band, f0_hz, pace, pace_unit: "wpm"|"cpm", seconds, status:
"candidate"|"rejected"|"revoice_failed"|"kept"|"discarded", reason, made_at}`.

**Making voices** is a job of kind `voices`. `count` (1–12) is how many candidates in all. `drama`: Drama 3 picks a voice
for each seed and takes no description (400 `description_not_used`). `qwen`: 1–6 `descriptions` of at most 500 characters
(none: 400 `description_missing`), used in turn, so no more of them than voices (400 `too_few_voices`); Drama 3 reads each
of Qwen's voices again at 44.1 kHz. The first seeds that no take, voice or other job in that language has are chosen when
the job is made. The numbers of described voices are also written to `candidates.json` then (`reserved`), as
`lectern voices design` does before each one: a job and the command never make two voices under one number, and a number
isn't used again when its voice was never made. Its phase is `voices` (`{done, total}`), its `current` "Voice 3 of 12". `eta_s` comes
from the voices this job has made and is null before the first one.

* A render that waits behind it is `queued`. Its `phase` is "extract" from the start, so `started_at` (null) says that nothing
  of it has begun.
* It runs after takes and chapter timings and before renders: a render steps aside at a paragraph, with `pause_reason:
  "take"` as for a take and the `message` "Paused while new voices are made; goes on by itself". Holding the render queue doesn't hold it.
* A render that waits after a voice's sample has `pause_reason: "zotero"` with a `message` that says so; without a
  `message` it is Zotero.
* When Zotero asks for speech, the take under way stops before its next frame and is made again after the hold-off.
* Every take is checked with the Studio's Whisper, also when the check of rendered paragraphs is off. One that can't be a
  reference is listed with its `reason`: "said a word wrong", "too slow", "too fast", "clipped".
* The start and finish times of the render queue count the voices that are made first.
* Pause, cancel and a restart keep the finished candidates. Pause and Cancel don't wait for a model that loads or a take that
  Whisper hears, and Whisper's memory is freed as at the end. After a restart it goes on by itself. While it runs or waits
  to run, `lectern voices design` refuses: both would make the same Drama 3 seeds. Pause it to use the command first, and
  give the command another `--first-seed`, or it makes the seeds the job has left.

`GET/PATCH /settings` also carry `default_voice_chinese`: the voice for books whose text is Chinese and that have none
yet (`""`: the default voice). What a book is in is worked out from its text, not from its language tag, and sent as
`text_language` (`"english"` or `"chinese"`) with every book.

## Zotero always goes first

* Zotero/OpenReader requests jump ahead of any Studio work; a book paragraph that is being generated
  is abandoned within a fraction of a second and redone later.
* While you read in Zotero, the Studio waits; it resumes 60 s after your last sentence (*Wait before
  narrating* in Settings › Performance).
* A render only swaps Drama 3 out for the LLM after 5 min without Zotero use (*Wait before loading the
  LLM*, in the same place); after a voice's sample the shorter wait is enough. If you start reading while
  the LLM is loaded, the service unloads it and loads Drama 3 (≈ 20–30 s, like the first sentence after an
  idle unload); enrichment continues later.
* The LLM and Drama 3 BF16 are never in memory together (≈ 30 GB + ≈ 77 GB would not fit well in
  128 GB). The Studio only ever loads or unloads the LM Studio instance named `atts-enricher`
  (with a 15-minute TTL, so a crash cannot leave it behind); your own LM Studio chats are untouched.
* The Mac is kept awake (`caffeinate -i`) while a job runs. Jobs survive restarts: a render picks up
  at the paragraph where it stopped.

## Pauses and word timings

* **Sentence pause** (*Details*, default 0.6 s). Drama 3 reads long text in ~300-byte chunks, each
  a separate turn, and mlx-audio joins them with no pause: on the Yosemite takes the silence where a
  sentence started a new chunk had a median of 0.19 s (25 joins), against 0.68 s between sentences
  inside a chunk (41). The Studio now pads every join to the sentence pause (a cut at a comma gets
  40 % of it, a cut between words none); silence already there counts and is never shortened.
  Same passage and settings, measured at every sentence boundary with the word timings: joins went
  from median 0.32 s (6 joins, 3 under 0.3 s; Take 10) to 0.59–0.61 s (Take 24), while boundaries
  inside a chunk stayed at about 0.8 s (9 each). Raise it if breaks still feel short.
  *Paragraph pause* (default 0.75 s) is the gap between paragraphs.
* **Pauses around headings, section breaks and chapters** (fixed): 1.8 s after the chapter title,
  1.2 s before a heading inside the chapter and 1.2 s after it, 1.2 s at a *section break* (an
  ornament image or a rule, `<hr>`, between paragraphs: ingest skips them, the narration now pauses
  for them), and 2.5 s at the end of each chapter — kept in the chapter file, so the `.m4b` has it
  between chapters (ACX asks for 1–5 s at the end of a chapter file). Measured on *Ace* before this
  (render of 2026-12-08): each chapter file ended 0.05–0.08 s after its last word and its `.m4b` went
  from one chapter to the next in 0.10–0.20 s; the 83 section breaks inside its chapters measured
  0.84 s like the other 876 paragraph joins; the pause after the chapter's name heading measured 0.99 s
  ([design note](superpowers/specs/2026-12-09-chapter-pauses-design.md)). The Read page's live reading
  uses the same pauses after titles and headings and at a chapter's end (not yet at section breaks).
* **Repackaging a rendered book** — `lectern studio repackage BOOK [--wait]` (or
  `POST /studio/books/{id}/repackage`) rebuilds the book's rendered chapter files and its `.m4b`
  with the pauses above, from the narrated paragraphs the render stored: nothing is narrated again
  and the words don't change. Each chapter file is replaced in place (same name, same tags; written to
  a temporary file first), then the `.m4b` at the same path. A *repackage* job does it, one step per
  chapter: a chapter already laid out this way and encoded the current way (its package record names
  the encoding, e.g. `aac_at-128k`) is skipped, so running it again or resuming it only does what is
  left — and after a change of encoding it re-encodes every chapter from the lossless units; a chapter whose narrated paragraphs are gone is kept as it was (the job says
  which). It runs after any queued renders (and pauses for one that is queued meanwhile); after a
  restart it waits paused — `lectern studio resume` continues it. It packages `package_workers`
  chapters at once (default 6; `[studio]` in `config/local.toml`, read at the first render or
  repackage after the service starts: `lectern restart` after changing it) at low priority, and each chapter's
  package record keeps the loudness measured for it, so the next repackage of the same narrated
  paragraphs skips measuring it. Measured on a copy of a 17-chapter book (10 h 45 min), with a render
  running: 37 s with 6 workers, 2 min 7 s with one, against 11 min 20 s before 2026-12-09
  ([results/PACKAGE_SPEED.md](../results/PACKAGE_SPEED.md)). **Read-along stays exact:** each chapter file packaged since
  2026-12-09 has a record of the pause after every paragraph (`jobs/<render>/package/<sid>.json`), and
  the Read page times it with that; a chapter packaged before keeps the timings of its old layout
  until it is repackaged. Reopen a chapter on the Read page after repackaging it.
* **Word timings.** After each paragraph of a take is narrated, a small forced aligner
  (Qwen3-ForcedAligner 0.6B 8-bit, 1.3 GB, Apache-2.0, pinned revision; the installer leaves it out:
  [how to add it](https://scottyang.org/lectern/docs/install.html#optional)) times every word against the
  audio — about 0.5 s per minute of speech. The Studio highlights the word being spoken and plays from
  any word you click. Validation: on three takes, all 22 aligned sentence boundaries fell within
  120 ms of a silence. If alignment fails, the take is still made and highlights by sentence.
  Takes made before word timings existed, and Chinese takes made before 27 December 2026:
  `lectern studio align-takes` (reads their stored audio). Opening a take in Tune does not time it.
  It times the takes of `GET /studio/books/{id}/takes?untimed=true`, those with a narrated part that has no
  timing, one by one with `POST /studio/takes/{id}/align`, whose answer counts the parts left without (`untimed`).

## How the cues are made (and why the text cannot change)

The LLM receives numbered sentences and returns *edits* as JSON (sentence number, cue kind, cue, and
for pauses/emphasis the exact phrase). Python applies them as offsets over the unchanged book text and
drops any edit that would not land exactly (unknown sentence, phrase not found once, cue not allowed
at this expressiveness, overlapping cues, over the density cap). At expressiveness 0, or with every cue type
turned off, the LLM is not run. The book's own brackets are read as
text, never as cues. Every paragraph is also checked after narration with Whisper (word error rate);
a paragraph above 12 % is regenerated once.

**Chinese books.** Each Han character and each embedded Latin word counts as one unit in
the Studio's word counts and cue budget. Chinese sentences can touch without a space.
The LLM receives the original text, including its punctuation. A request that would exceed
the model context loses its read-only lead-in first, then splits into smaller requests.
Symbols are read in Chinese in a paragraph that is at least half Chinese, numbers left out of the count (`±3` as 正负3,
`37°C` as 37摄氏度, `10–20` as 10到20, 长×宽 as 长乘以宽). The hyphen of `-10～5` or `-3` is read as a minus before a unit such
as 度 or after a word such as 夜里, not in names like 歼-20～30. In both languages a plain hyphen is a range between two
numbers when one of them has a sign or a unit (`20%-30%`, `$5-$10`, `3-5米`), but not in a formula (`8%-3%=5%`); dates, page
numbers and telephone numbers stay as they are. Greek letters, units, abbreviations and exponents are given to the voice as they are written.
Whisper checks Mandarin by character, ignoring punctuation and spaces. Word timing is by
character too: the Studio highlights Chinese one character at a time (embedded Latin words
whole). Chinese chapters rendered before this version are timed when first opened.
The length of the audio is estimated at 183 characters a minute.
Which voice reads: [Voices for Chinese books](#voices-for-chinese-books).

If an earlier Chinese render paused during enrichment with a context-length error, use
**Resume** after updating the service. Lectern keeps the selected sections and voice,
replans enrichment for the new sentence boundaries and leaves existing audio alone.

Which cues Drama 3 honours on *this* Mac was measured, not assumed: `lectern studio calibrate` reads probe
sentences with every candidate cue and without, checks with Whisper that no cue is read aloud, and
measures pause length, loudness and duration against the no-cue takes. The passing cues are the
palette in `config/cues.toml`; the report is in `results/cues/`. Cue syntax and sources:
[DRAMA3-CUES.md](DRAMA3-CUES.md).

## Command line and automation

Everything the Studio does to many books or jobs at once can be done from a terminal, a script or an
AI agent. Books, sections, jobs and takes are named by id (`b_…`, `s03`, `j_…`, `t_…`); section
selections take ranges and lists (`s03-s07,s09`).

```
lectern studio books                             # the library: rendered / to do / needs attention per book
lectern studio import PATH… [-r]                 # EPUB/PDF files, .epub folders (Apple Books), folders of books
lectern studio sections BOOK                     # each section: state, words, included, still to do
lectern studio include|exclude BOOK s03-s07 …    # choose what a render covers
lectern studio render BOOK… [--sections s07,s08 [--todo] | --again] [--from-take T] [--voice V] [--expr N]
                         [--direction TEXT] [--wait [--timeout S]]  # one render per book: what is still to do
lectern studio jobs [--book B] [--status S,…] [--kind K,…] [--limit N]
lectern studio job JOB                           # chapters, recent events, ETA
lectern studio wait JOB… [--timeout S]           # until they finish (exit 1 if one fails, 124 on timeout)
lectern studio pause|resume|cancel [JOB…|--book B|--all]     # cancel asks first (--yes)
lectern studio queue [order JOB… | hold | release]           # the render queue: show, reorder, pause it
lectern studio takes BOOK [--export DIR [--favorites] [--ids T,…]]
lectern studio delete ID… [--yes]                # books and takes; asks first
lectern studio outputs BOOK                      # where the .m4b and the chapter files are
lectern studio transcripts BOOK --out FILE.jsonl [--sections …] [--force]
                                              # speech-check transcripts (book text, what Whisper heard), 0600
lectern studio reingest BOOK                    # read a book again from its stored copy (after a fix)
lectern studio repackage BOOK [--wait]          # rebuild its chapter files and .m4b with the current pauses
lectern studio sample BOOK --section s05 --paras 0:1 --expr 0,35,60,85 [--direction TEXT] [--voice V]
                                              # one take per value + results/audiobook-samples/<run>/index.html
lectern studio status | calibrate [--wait]
lectern studio align-takes [--book BOOK]         # word timings: takes from before they existed, Chinese takes before 27 Dec 2026
```

**What `render` covers.** What is still to do, by the Render page's rule (the *to do* count too): included, never
rendered, and not already in an unfinished render. `--again` renders finished sections again too, and `--sections`
exactly the ones you name, finished or not (with `--todo`, those of them still to do); new files replace the old ones.
With nothing to do it says so. Every book is checked before anything is queued, so a typo in a book or section id
queues nothing.

**In which style.** The book's own, as in the app: its newest render's, else its newest favorite take's, else the
default one. `--voice`, `--expr` and `--direction` change what they name in that style, and `--from-take T` starts from a
take's instead. The command prints the style it uses and where it is from.

**Scripts and agents.** Every command takes `--json` and then prints one JSON document (progress goes
to stderr); exit status 0 ok, 1 refused or failed, 2 usage, 124 `wait` timed out. `lectern mcp` serves
the same operations to an AI agent as an MCP server (stdin/stdout): register it with
`claude mcp add lectern -- lectern mcp`. Recipes, fields and the tools: [AGENTS.md](AGENTS.md).

**Transcripts** are for dataset work: one JSONL row per narrated paragraph of each chapter's newest
rendered file, with the book's words, what Drama 3 was given, what Whisper heard and the errors. They
contain the book's text, so they go only to the file you name, readable by you alone (0600).

## Settings

**⌘,** or a gear (under the sidebar, in the menu bar panel) opens the Settings window: categories on the left
(↑ ↓), the rows of the chosen one on the right, an explanation behind ⓘ. A change applies at once; there is nothing
to save. A typed name or number counts when you press ⏎ or leave its field, and when you quit (the app waits up to 2 s
for the answer). When the service refuses a change, the
row goes back to its old value and says why.

| Category | Rows |
|---|---|
| **Voice and quality** | *Default voice* (reads a book until you choose another for it), *Default voice for Mandarin* (the same for a book in Chinese; *Same as the default voice* when it has none of its own), *Check every paragraph with Whisper* (redoes a paragraph once if words are missing or wrong), *LLM for cues* (its LM Studio key) |
| **Library** | *Audiobooks folder*, *Let other Macs browse this folder* ([Browse on Studio](#browse-on-studio)); for [Apple Books](#books-from-apple-books): *Find books in Apple Books*, *Folder*, *Last scan*, *Removed books* |
| **Performance** | *Wait before narrating* and *Wait before loading the LLM* ([how long Zotero must be quiet](#zotero-always-goes-first)), *Unload Drama 3 when idle* (also in the menu bar panel) |
| **Connection** | *This Mac* (*Service address*) or *Another Mac* (*Studio address*, *Remote key*), and the *Status*. Nothing changes until you press *Connect* ([the Studio from another Mac](#using-the-studio-from-another-mac)) |
| **Downloads** (on another Mac only) | *Stored on this Mac*, *Work Offline*, *Remove all downloads…* ([Offline library](#offline-library)) |

When the service can't be reached or refuses requests, the first three show only why, and a button that helps (on this
Mac *Start Service* or *Restart Service*, which wait until it answers); Connection and Downloads still work. The menu bar
panel, Home and the Studio window have the same *Start Service*. When the service doesn't come up, each of them says why
beside that button, with *Open Log*, until it answers or you press the button again. On a Mac where the service was never
installed none of them offers it: they lead to *Connection settings…*, to use another Mac's.

## Where things live

| What | Where |
|---|---|
| Books, takes, jobs, enrichment cache | `~/Library/Application Support/lectern/studio/` (private, 0700) |
| Finished audiobooks | `~/Audiobooks/` (*Audiobooks folder* in Settings › Library) |
| Cue palette / calibration report | `config/cues.toml` / `results/cues/<run>/` |
| Sample comparisons | `results/audiobook-samples/<run>/index.html` (older runs in `_archive/`) |
| Voices you kept; new ones to keep or discard | `voices/designed/` and `config/voices.local.toml`; `voices/candidates/` (in Lectern's own folder, git-ignored) |
| Names given to voices; samples and measured pitch | `studio/voices/names.json`; `studio/voices/samples/` |
| Settings changed in the app | `studio/settings.json` (defaults: `[studio]` in `config/lectern.toml`); when Drama 3 is unloaded, in `config/local.toml` |
| Apple Books listing | `studio/discovery.json` (0600; `[studio]` `discover_apple_books`, `apple_books_dir`, `discover_interval_s`, `discover_quick_check_s`) |
| Reading status and tags | `studio/library.json` (0600) |
| Word-timing model | `~/.cache/huggingface/hub/models--mlx-community--Qwen3-ForcedAligner-0.6B-8bit` (`studio.aligner_*`) |

## Troubleshooting

* **"LM Studio is not reachable"** — open LM Studio and turn on its local server (port 1234); then
  *Resume* the job.
* **"Not enough free memory to load the LLM"** — close other large apps or unload other LM Studio
  models; the Studio needs ≈ 32 GB free for the LLM.
* **"This PDF has no text layer"** — scanned PDFs are not supported (no OCR).
* **"This EPUB is DRM-protected"** — only DRM-free books can be read.
* **Punctuation shows as "â€™" or "wasnât"** — a book imported before Lectern read undeclared chapter
  files as UTF-8 (some publishers' EPUBs name no encoding). Run `lectern studio reingest BOOK`: it reads
  the book again from its stored copy and keeps your chapter choices. A book with rendered chapters is
  left as it is (its audio follows the old text); import it again as a new copy instead.
* **"Some of this book's files are still in iCloud"** — the Apple Books copy isn't fully on this Mac;
  open the book in Books once so it downloads, then import it again.
* **A paragraph sounds wrong** — chapters with paragraphs that failed the Whisper check twice show
  under **Need attention** on the Render page (ⓘ lists them; the job report too); listen, and
  re-render the chapter there if needed (`lectern studio render BOOK --sections sNN`, in the book's own
  style).
* **A chapter says "File missing"** — its `.m4a` was deleted or moved out of the book's folder; put
  it back, or render the chapter again.
