# Studio overhaul: player, voices, render, settings, reading, Chinese timing

Status: approved to build without a review stop (the owner asked on 2026-12-27 for exploration, plans, sequential
implementation, and merging each PR once tests and standards pass). Every call marked *(my call)* is for the owner to
check afterwards.

## What the owner asked for

1. The player must stay when moving between pages, and be redesigned to be more accessible.
2. A page of its own for voices: hear a sample of each voice, make new ones in the app.
   2.1. Voices that are predominantly one language: Chinese read with an English seed sounds odd.
3. The Render page is overwhelming: make it intuitive. The queue shows the style and settings used for each book.
   3.1. Sidebar items overlap the "drop here" box. 3.2. Settings are verbose and flat: menus and categories.
   3.3. The selector buttons (macOS native) should be more intuitive and easier to hit.
4. Word timing for Mandarin (it only works for English).
5. The Read page: two menu columns distract. Choice of font, colours, how to advance (scroll or turn pages), and the
   style of the highlight on the word being read.

## Phases

One branch, one plan, one PR each, merged in this order. Each leaves the app working.

| # | Phase | Branch | Items |
|---|---|---|---|
| 1 | Chinese word timing | `fix/chinese-word-timing` | 4 |
| 2 | Shared controls and the persistent player | `feature/persistent-player` | 1, 3.3 |
| 3 | Sidebar, Render page, queue settings | `feature/render-redesign` | 3, 3.1 |
| 4 | Settings | `feature/settings-redesign` | 3.2 |
| 5 | Reading | `feature/reader-comfort` | 5 |
| 6 | Voices page and Mandarin voices | `feature/voices-page` | 2, 2.1 |

**Not in scope:** paper reading; the Zotero first-sentence delay during design takes; an iOS app; word-level highlight
in the *Original* view (it stays sentence-level).

## Look and rules for every screen

- Quiet, native-feeling surfaces; one accent (`Tint.blue`); the book's cover and text carry the colour.
- **One decision per place.** Lead with the answer (what happens, when it is done); everything rare sits behind one
  *Details* or *Change…*.
- **Targets:** anything clickable is at least 28 pt high (32 in the player; its play button 40), the whole row or pill
  is clickable, not just its text or circle; hover, pressed, focused, disabled and selected look different.
- **Never colour alone:** a selected choice also has a tick, weight or fill; a state also has a symbol and a word.
- Every control has an accessibility label, a value where it has one, and works from the keyboard. Animations respect
  Reduce Motion.
- Copy: sentence case, plain verbs, no explanations of how it works inside. Help goes in a tooltip or an ⓘ popover.

## Phase 1: Chinese word timing

**Cause (measured 2026-12-27 on this Mac's stored units).** The aligner times each Chinese character. `word_spans`
splits the text at spaces, so a sentence is one "word", nothing pairs up, and `[]` is stored. Of 682 Chinese units
aligned, 39 of about 126,000 characters were timed; English units are timed at about 99.9%. `[]` also counts as done, so
the chapter reports `"words"` and is never tried again.

- **Mapping walks the text.** For each item the aligner returns, consume its characters in the text in order, skipping
  characters the aligner drops. This works whichever tokenizer it used. A spaced word keeps the punctuation attached to
  it, as today; a Han character's span is the character alone.
- When an item can't be found where expected, resynchronise and drop only what doesn't match (as difflib does today).
- **Needs timing** is one function used everywhere. A unit with letters or digits needs timing when `word_times` is
  missing, or when an older mapper wrote it and it covers under half of the text's characters. Units record the mapper
  (`timing_rev`), so an existing Chinese chapter is timed again once, when it is opened in the Read page, without a new
  render, and never in a loop.
- `_language_name` knows `zho`, `chi`, `cmn`, `zh_CN`, `yue`. Text that is mostly Han is aligned as Chinese whatever the
  book's tag says (EPUB tags are often wrong).
- An aligner that can't handle a language (Japanese and Korean need packages that aren't installed) leaves the unit
  untimed; it is not an error 500, and the job doesn't loop.
- No contract change: `words` are already offset ranges. The app must draw a one-character highlight without covering
  its neighbours (padding of 2.5–3 pt becomes 0.5 for Han).
- **Check on real audio:** align stored Chinese units, report the share timed, the time per character and whether
  sentence ends fall in real silences in the audio (compared with the same times moved by 1.5 s, to show chance).
  Results in `results/CHINESE_TIMING.md`.

## Phase 2: shared controls and the persistent player

### Controls (`LecternKit/Controls/`)

Used by every later phase, replacing native segmented pickers, pop-ups and steppers in the Studio window:

- `ChoiceBar`: a segmented choice with icon and label, a filled selected pill, whole-segment hit area, ← → keys.
- `ChoiceCard`: a large option with a title, a line of detail and a tick (radio rows, the paging and highlight choices).
- `MenuField`: a full-width field showing the current value; opens a popover list with a tick, a detail line per row,
  and a search field above 8 items (voices, takes).
- `StepField`: − value +, big buttons, typing allowed, clamped, units shown.
- `TogglePill` for sets of on/off options (cue types), `SwitchRow` where the whole row toggles.
- Button styles `PrimaryAction`, `SecondaryAction`, `IconAction`.

Phase 2 uses them for the window's step tabs and the player. Later phases adopt them in their own screens. Menus that are
real menus (⋯, Export, right-click) stay native *(my call)*.

### Player

- **One bar, mounted by `StudioWindow` under every page.** It appears once something is loaded, and on the Read page
  also before that ("Play this chapter"). The bars inside Read, Tune and Render go.
- **Now playing** is a value computed from `player.item`: cover, title, subtitle, book, chapter or take, live state,
  whether there is a previous or next chapter, whether it can seek. It describes what is *playing*, never the page.
- **Layout (76 pt):**

  ```
  [cover] Title                     ⏮  ↺15  ( ▶ )  15↻  ⏭          1×  A/B or voice  ⤢  ✕
          Book · Ch. 6        1:02 ━━━━━━━●──────────── 22:10
  ```
  Clicking the cover or title goes to what is playing (Read at the voice, or Tune for a take). ✕ stops and hides the bar.
- **Context controls** only when they apply: A/B for a take that has a counterpart, voice and sentence step for live
  reading, the waveform for takes.
- **Previous/next chapter** move the *playing* book, skipping chapters that are left out. A chapter that isn't rendered
  is read live, exactly as when a chapter ends and playback goes on; offline, only stored chapters count. Previous
  restarts the chapter when more than 3 s in.
- **Space** plays and pauses everywhere except in a text field, a focused chapter tick or the Pages reader, where it
  keeps its meaning. A *Playback* menu: Play/Pause ⌘P, back/forward 15 s ⌥⌘←/→, previous/next chapter ⌃⌘←/→, faster and
  slower ⌥⌘↑/↓, Go to What's Playing ⌘L *(my call on the keys)*.
- **Media keys, headphones and Control Centre** through `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`.
- The chosen speed is remembered. Speeds: 0.75–2×, one list for every kind of audio.
- The menu bar panel gets the same now-playing row while something is loaded.
- **Starting a chapter from any list** goes through the same path as the Read page: auto-advance and "Go to What's
  Playing" work. Starting anything stops live reading first. Deleting the playing book stops it.

## Phase 3: sidebar, Render page, queue

### Sidebar (3.1)

`VStack { List; Divider; footer }`, so rows can never slide under the footer. The footer is one row: **Import book…**
and a status dot whose popover lists the models and Zotero, plus a gear for Settings. The dashed box appears only while
a file is being dragged over the window. A 600 pt high snapshot guards the overlap.

### Render page

- **Left:** three `ChoiceCard`s side by side (Still to do / Need attention / Choose chapters), then the chapter list.
  The list stays (the owner's earlier decision). A row is: tick, number, title, length, one state symbol with a word.
  Style and date move to a tooltip and the row's ⓘ.
- **Right, one card "How it will sound":** voice, level, direction in two lines, a ▶ sample when there is one, and
  **Change…**, which opens the style editor in a sheet (From a take: cards; Custom: the shared controls).
- **Bottom of the right column:** "3 chapters, about 1 h of audio. Ready about 6:05 PM.", warnings, and one button.
  Output folder, pauses and cue types are under *Details*.
- **The style belongs to the book.** It is kept per book, not shared across books as today. The first value for a book:
  the style of its newest render, else its starred take, else the default *(my call)*.
- `StyleControls` (Tune, Render, Add to Queue) is redesigned once with the shared controls. Levels stay Monotone /
  Natural / Slightly lively on a 0–100 scale, default 35.

### Queue

- **Settings strip** on the Now Rendering card and on each waiting book: voice, level, direction, pauses, titles read,
  cue types, and the take it came from. One line of pills, wrapping; the full direction in a popover. On waiting rows the
  strip is one compact line, expandable.
- The job summary gains `from_take` (id and name). Everything else is already sent.
- `src/lectern/studio/jobs.py` changed (live events are sent after the queue's lock is released and read the take's
  file): `bench/priority_test.py` is **still owed** (CLAUDE.md invariant 1). It needs the live service with no book
  rendering; the result goes into `results/PRIORITY.md`.

## Phase 4: Settings

- A Settings window with categories on the left and at most a handful of rows each: **Voice and quality**, **Library**,
  **Performance**, **Connection**, and **Downloads** (another Mac only). It opens on a given category from code.
- One line per row; the explanation is in an ⓘ popover. `SwitchRow`, `MenuField`, `StepField` from phase 2.
- **Changes apply at once,** with an inline error and the old value back when the service refuses; no Save/Revert bar
  *(my call)*. A change is only ever sent to the connection it was made on (`SettingsDraft`'s rule stays). Connection
  keeps its explicit **Connect**.
- "Unload the model when idle" moves here from the panel as well (both places stay in step).

## Phase 5: reading

- **One column.** Entering Read hides the library sidebar and leaving brings it back; the toolbar button still shows it.
  Contents is a drawer over the page, closed until asked for, and closes after choosing. Both can be kept open
  *(Keep contents open)*.
- **One slim toolbar:** contents, ‹ chapter ›, Text/Original, **Aa**, ⋯. It fades while reading and returns when the
  pointer moves *(my call; off under Reduce Motion)*.
- **Aa popover,** with a live preview, remembered for new books:
  - **Theme:** White, Paper, Sepia, Grey, Night, Black. The page, toolbar and player take the theme.
  - **Font:** Iowan Old Style, New York, Charter, Georgia, Palatino, Athelas, Avenir Next, Seravek, San Francisco; for
    Chinese text Songti, Kaiti, PingFang, Hiragino Sans GB, chosen separately. A font that isn't installed isn't listed.
  - Size, line spacing, column width.
  - **Advance:** Scroll with the voice / Scroll a screen at a time / Pages that slide / Pages that change at once.
    Pages: one or two columns.
  - **Highlight:** Marker, Box, Underline, Colour, Read so far (karaoke), Spotlight (the rest dims), Sentence only, Off.
    A colour for it: yellow, green, blue, pink, orange, purple.
- Every style works in Scroll and Pages, by word or character, and falls back to the sentence where only sentences are
  timed. Original uses the same style and colour on sentences.
- Text contrast is at least 4.5:1 for every theme and highlight pair, checked by a test. This fixes the spoken word
  nearly vanishing in Pages + Dark (1.01:1).
- Pages turn when the *word* leaves the page, not when the sentence ends.

## Phase 6: voices page and Mandarin voices

- **Sidebar item "Voices".** Voices grouped by language, then lower / middle / higher. Each has ▶, its name, language,
  how it was made, and ⋯ (rename, use as default, use for this book, remove).
- **Sample language:** English / 中文. A voice's own reference plays at once; other samples are made on request, stored
  under the Studio's folder and kept.
- **New voices:** language, method (Drama 3's own voices, or a description with Qwen), how many. Runs as a job in the
  queue with progress and cancel. Results are candidates: play, **Keep** (with a name) or discard. Kept voices are usable
  at once, with no restart.
- **Mandarin:** a Mandarin passage and transcript, Qwen with `chinese`, pace counted in characters, Whisper in Chinese.
  Drama 3 takes its language only from the reference and the text, so a Mandarin reference is the only lever.
  **Hypothesis, not a finding:** it removes the odd accent. The test is the owner's ear on the same passage read by an
  English-reference and a Mandarin-reference voice; the page puts them side by side.
- A default voice per language. Choosing a voice for a Chinese book lists Mandarin voices first and says when the chosen
  one speaks another language.
- Listing and samples work from another Mac; making, keeping, renaming and removing are local only *(my call)*.
- A voice can't be removed while an unfinished render or a default uses it.
- The normaliser no longer puts English words into Chinese text.

## Rules that bind every phase

The repository's invariants (CLAUDE.md): Zotero first; one big model at a time; the book's words never change; private
logs and files; pinned and offline models; resumable jobs; `/studio` changes on both sides with tests; docs and
screenshots move with the code; commits by the owner alone.
