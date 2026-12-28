# Comfortable Reading Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Read page is one calm column, with the font, colours, way of advancing and highlight the reader chose.

**Architecture:** `ReaderPlace` gains the choices; `ReaderLook` turns them into colours, fonts and measures for the three views (SwiftUI Scroll, NSView Pages, WebKit Original). One pure function decides how each word or sentence looks for a highlight style; the three views only draw it. Layout inputs (font, size, spacing, width, columns) are kept apart from paint inputs (theme, highlight), so a new colour never lays a chapter out again.

**Tech Stack:** Swift 6.2, SwiftUI, AppKit/TextKit 1, WebKit (macOS 26), Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-27-ui-overhaul-design.md`, *Look and rules for every screen* and *Phase 5*

**Paths:** `Studio/…`, `Remote/…`, `Panel/…`, `Controls/…` and bare `.swift` names are under `apps/Lectern/Sources/LecternKit/`; tests are in `apps/Lectern/Tests/LecternKitTests/`; service files are under `src/lectern/`.

## Global Constraints

- The book's words never change; every style only draws over unchanged text. No style reflows the text (no bold).
- Text contrast is at least 4.5:1 for every theme and highlight pair (ink, secondary, link, marked, coloured and dimmed text), checked by a test that computes it.
- Defaults are today's look: a stored place without the new fields looks and behaves as before (Light → White, Dark → Night, Pages → pages that change at once).
- A font that isn't installed isn't listed, and a stored one that is gone falls back to the default.
- Chapters of 22,600 words stay light: the lazy stack stays; a highlight tick redraws only the paragraph that changed; a theme or highlight change doesn't run Pages' layout.
- Anything clickable is at least 28 pt. Never colour alone. Motion respects Reduce Motion.
- The passage picker and Tune share `ReaderLook`, `ChapterTextColumn` and `CueTextRenderer`: Tune looks as before.
- `HighlightPalette ==` and `CueTextRenderer ==` are written by hand: every new field must be compared.
- Logs never contain text, titles or paths. Tests use `withTestDefaults`. Only `--demo --snapshot DIR`, never interactive.
- Commit messages: no `Co-Authored-By`, no AI attribution. Never commit to `master`.

## Review Focus

1. A chapter timed only by sentence or paragraph, or read live: every style still shows where the voice is. Task 2.
2. Changing the font, size, width or columns while playing keeps the place, and following goes on. Tasks 1, 3.
3. The voice crosses a page break mid-sentence, or the reader turned pages by hand: the page turns with the word only while following. Task 3.
4. Window at its minimum size, two columns asked for, 30 pt text: one column, nothing cut off. Tasks 3, 4.
5. The toolbar is hidden while a popover is open, VoiceOver runs, Reduce Motion is on, or focus is inside it: it must be visible in all of these. Task 4.

---

### Task 1: Themes and fonts

**Files:** Create `Studio/Reader/ReaderAppearance.swift` (themes, fonts, spacing, width), `Studio/Reader/ReaderLook.swift` (moved out of `ReaderView.swift`); modify `ReaderModel.swift`, `ReaderTextView.swift`, `ReaderPagesView.swift`, `ReaderPaging.swift` (measure), `ReaderPage.swift` (CSS), `ReaderOriginalView.swift`, the player bar's colours. Tests: `ReaderAppearanceTests.swift`, `ReaderTests.swift`, `ReaderPageTests.swift`.

**Interfaces — produces:**
```swift
public enum ReaderTheme: String, CaseIterable, Identifiable, Codable, Sendable {
    case white = "White", paper = "Paper", sepia = "Sepia", grey = "Grey", night = "Night", black = "Black"
    // decodes "Light" as .white and "Dark" as .night; matching(dark:) gives .white / .night; isDark: grey, night, black
}
public enum ReaderFont: String, … { case iowan, newYork, charter, georgia, palatino, athelas, avenirNext, seravek, sanFrancisco
    var title: String; var family: String?   // nil: a system design (New York: .serif, San Francisco: .default)
    static func available(_ installed: Set<String>) -> [ReaderFont] }
public enum ChineseFont: String, … { case automatic, songti /* Songti SC */, kaiti /* Kaiti SC */, pingfang /* PingFang SC */, hiragino /* Hiragino Sans GB */ ; same members }
public enum ReaderSpacing: String, … { case tight /* 0.28 */, normal /* 0.42 */, loose /* 0.62 */ }     // × size
public enum ReaderWidth: String, … { case narrow /* 560 */, normal /* 680 */, wide /* 840 */ }           // points
// ReaderPlace gains: font, chineseFont, spacing, width (in init, decoder, ReaderMemory.place() and save())
struct ReaderLook: Equatable { theme; font; chineseFont; size; spacing; width; func nsFont(_ size: CGFloat, bold: Bool) -> NSFont; var layoutKey: LayoutKey }
```
- One font builder: the Latin face first, the Chinese face through a cascade list, so one font draws mixed text; SwiftUI takes it with `Font(nsFont as CTFont)`; Original gets a CSS `font-family` list **only when the reader picked a font** (the default there stays the book's own fonts).
- Theme colours in one table used by the app and the CSS: page / chrome / ink / secondary / link. White FFFFFF F7F6F3 1D1D1F 6E6E73 0A6BD6; Paper FAF8F3 F1EEE6 2A2723 6B655B 8A5A1C; Sepia F5EAD3 ECDFC5 4A3826 756044 85561A; Grey 3A3A3C 444447 E6E6E8 B4B4B9 8CC4FF; Night 1C1C1E 242426 D8D8DA 98989D 6CB4FF; Black 000000 101012 CFCFD2 8E8E93 6CB4FF. If the contrast test fails for one, change that colour, not the test.

- [ ] Failing tests: the contrast of ink, secondary and link on page and chrome for every theme (≥ 4.5); old stored JSON ("Light", "Dark", no new fields) decodes to today's look; a new book starts with the last look, including the new fields; `available` leaves out missing families; `nsFont` for every listed font gives that family, and "月" in it is drawn by the chosen Chinese family (ask CoreText for the run's font); Original's CSS has a `font-family` only when a font was picked; `layoutKey` is equal for two looks that differ only in theme.
- [ ] Implement. Pages compares `layoutKey` for layout and repaints for the rest. The measure lives in one place.
- [ ] Snapshots `read-theme-<name>` and `read-font-<name>` (small windows), and one Chinese chapter (new demo data, invented text) in Songti and Kaiti. Look at them.
- [ ] Full `swift test`. Commit: `Reader: six themes, nine fonts, Chinese fonts, spacing and width`.

---

### Task 2: Highlight styles

**Files:** Create `Studio/Reader/HighlightStyle.swift`; modify `HighlightShape.swift`, `EnrichedTextView.swift` (`HighlightPalette`, `CueTextRenderer`), `ReaderPagesView.swift` (`draw`), `ReaderPage.swift`, `ReaderPageScript.swift`, `ReaderModel.swift`. Tests: `HighlightStyleTests.swift`, `TextRenderingTests.swift`, `ReaderPageTests.swift`.

**Interfaces — produces:**
```swift
public enum HighlightStyle: String, … { case marker, box, underline, colour, readSoFar, spotlight, sentence, off }
public enum HighlightTint: String, … { case yellow, green, blue, pink, orange, purple; var bright: UInt32; var deep: UInt32 }
struct PieceLook: Equatable { var wash = false; var shape: Shape? /* .fill, .outline, .underline */; var ink: Ink = .normal /* .onMarker, .tint, .dimmed */ }
extension HighlightStyle { func look(word: Int?, sentence: Int?, inPlayingParagraph: Bool, highlight: TextHighlight, playing: Bool) -> PieceLook }
```
| Style | Word timed | Only the sentence timed (or paragraph) |
|---|---|---|
| marker | sentence washed; word filled, ink on marker | sentence washed |
| box | word outlined 1.5 pt | sentence outlined line by line |
| underline | word underlined 2 pt, below the descenders | sentence underlined |
| colour | word in the tint | sentence in the tint |
| readSoFar | the sentence's words up to this one washed | sentence washed |
| spotlight | everything but the sentence dimmed, other paragraphs too | the same with what is timed |
| sentence | sentence washed | sentence washed |
| off | nothing | nothing |

- Marker ink is black on every `bright` tint. `deep` is used on light themes for outline, underline and coloured text, `bright` on dark ones. Wash is `bright` at 0.2 to 0.3. Dimmed ink is the greyest ink that still has 4.5:1.
- Nothing is dimmed while nothing plays. Hover and selection look as today and stay visible in every style.
- Pages: ink changes use temporary attributes of the layout manager, so the spoken word in Night is dark on the marker (today 1.01:1).
- Original: the same style and tint on sentences, through the CSS and a class on `body` for spotlight.
- `ReaderPlace` gains `highlight` and `tint` (yellow by default); Tune keeps `marker` and yellow.
- Known fault to fix here: in Pages with the dark theme the spoken word is drawn in the page's light ink on yellow (`HighlightPalette.wordInk` is used in Scroll, not in `ReaderPagesView`). A test pins that Pages draws the word in the style's own ink. A Latin word that touches Han ("用Python写") must not cover the neighbouring characters.

- [ ] Failing tests: `look(…)` for every cell of the table; contrast ≥ 4.5 for marked, washed, coloured and dimmed text over all themes × tints; outline and underline ≥ 3:1; each palette has its own name; the renderer is unequal when only the style differs; Pages paints dark ink on the marker in Night (draw offscreen and sample); the CSS per style.
- [ ] Implement. Snapshots: `read-highlight-<style>` in White and Night, Scroll and Pages, English and Chinese. Look at them.
- [ ] Full `swift test`. Commit: `Reader: eight highlight styles in six colours, readable on every theme`.

---

### Task 3: How the page advances

**Files:** Modify `ReaderPaging.swift`, `ReaderPagesView.swift`, `ReaderTextView.swift`, `EnrichedTextView.swift` (`TextFollow`), `ReaderModel.swift`. Tests: `PaginationTests.swift`, `AdvanceModeTests.swift`.

**Interfaces — produces:**
- `enum AdvanceMode: String, … { case scrollWithVoice, scrollByScreen, pagesSlide, pagesAtOnce }`; `ReaderPlace.advance` replaces `layout` (an old `layout` decodes as `scrollWithVoice` or `pagesAtOnce`; `layout` stays as a computed value).
- `ReaderPlace.columns: ReaderColumns { case one, two }`, default two; `PageGeometry(viewport:textSize:measure:columns:)`: two only when each page is at least `minPageWidth`.
- `enum ScreenAdvance { static func offset(spoken: CGRect, visible: CGRect, contentHeight: CGFloat) -> CGFloat? }`: nil while the spoken line is fully visible; else the offset that puts its line 24 pt under the top, clamped to the content.
- `PageFollow` takes the spoken word's first character when a word is timed, else the sentence's.

**Behaviour:** *Scroll a screen at a time* keeps the text still until the voice leaves the window, then moves it once (0.35 s, none under Reduce Motion). *Pages that slide* push sideways in 0.28 s, in the direction of the turn, for keys, swipes, clicks and the voice; at once under Reduce Motion, and a second turn during a slide isn't lost. In both scroll modes ↑ ↓, Page Up and Page Down work without a click first; Space stays play/pause there and page-turn in Pages. Changing the mode keeps the place.

- [ ] Failing tests: decoding; `PageGeometry` for 1000×600 at 13, 17 and 30 pt with one and two columns; `ScreenAdvance` (visible, below, above, last screen, a line taller than the window); a sentence across a page break turns when its first word on the next page is spoken, not before; not following: never turns. Implement. Snapshots with one and two columns. Full `swift test`.
- [ ] Commit: `Reader: scroll with the voice or a screen at a time, pages that slide or change at once`.

---

### Task 4: One column, one slim toolbar, the Aa popover

**Files:** Create `Studio/Reader/ReaderToolbar.swift`, `ReaderAppearancePopover.swift`, `ReaderContentsDrawer.swift`, `ReaderChrome.swift`; modify `ReaderView.swift`, `StudioWindow.swift`, `StudioCommands.swift`, `AppState.swift`, `ReaderModel.swift`. Tests: `ReaderChromeTests.swift`.

**Interfaces — produces:**
- `struct SidebarMemory { mutating func entered(reading: Bool, current: NavigationSplitViewVisibility, keepOpen: Bool) -> NavigationSplitViewVisibility }`: hides on entering Read, gives back what was there on leaving, and respects a sidebar opened by hand while reading.
- `enum ReaderChrome { static func showsToolbar(playing:idle:pointerInside:popoverOpen:drawerOpen:focusInside:reduceMotion:voiceOver:) -> Bool }`: hidden only while playing, 2.5 s after the pointer last moved, and none of the others.

**Rules:**
- Entering Read hides the library sidebar. Contents is a drawer, 300 pt, sliding over the page from the left with a shadow; it closes on a choice, a click outside, esc or its button. *Keep contents open* and *Keep library open* are in ⋯; with the first the contents are a column as today.
- Toolbar, 44 pt, on the page's colour: contents (`list.bullet`), ‹ chapter title ›, Text / Original as a `ChoiceBar` (only when the book has original pages), **Aa**, ⋯ (Continue to next chapter, Keep contents open, Keep library open, Fade the toolbar while playing). It fades without moving the text. *Play this chapter* and *Tune this passage* appear in it when they apply, and then it doesn't fade.
- **Aa**, 340 pt wide, scrolls if the window is short: a live two-line preview with a spoken word in it; **Theme**: six labelled swatches; **Font**: a `MenuField` whose rows are set in their own face, and *Chinese font* below it when the book has Chinese text; **Size** A− value A+; **Line spacing** and **Width**: `ChoiceBar`s of three; **Advance**: four `ChoiceCard`s with a drawing, and *Columns* One / Two under the pages ones; **Highlight**: eight tiles showing the style on a word, and six colour dots with names; *Use for all books* and *Back to the usual look* at the bottom.
- In Original: size, theme, font and highlight apply; Advance is disabled with a line saying why.
- Commands: Contents ⌘T, Bigger ⌘+, Smaller ⌘−, in a *Reading* group of the Go menu, enabled on Read.

- [ ] Failing tests: `SidebarMemory` (enter, leave, opened by hand, keep open, Read → Home → Read), `ReaderChrome` (every reason to stay visible), *Use for all books* writes every stored place, *Back to the usual look*. Implement. Snapshots: `read` (closed drawer), `read-contents`, `read-aa-{light,dark}`, `read-minimum` (1000×600), Pages and Original. Look at each. Full `swift test`.
- [ ] Commit: `Reader: one column, a contents drawer, a toolbar that steps back, and the Aa menu`.

---

### Task 5: Docs and screenshots

- [ ] `docs/AUDIOBOOKS.md` (reading), `README.md`, `PROJECT.md` (`Studio/Reader/`).
- [ ] Regenerate `results/app/`, archive superseded shots, `scripts/readme-images.sh`. Commit: `Docs: reading your way`.
