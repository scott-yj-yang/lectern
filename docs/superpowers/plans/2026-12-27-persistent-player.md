# Persistent Player Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One accessible player stays under every page of the Studio window, always describes what is playing, and can be driven by mouse, keyboard, media keys and VoiceOver.

**Architecture:** `NowPlaying` is a value computed from `AudioPlayer.item` by `AppState`; every control goes through a few `AppState` actions. `PlaybackBar` is mounted once by `StudioWindow`; the bars inside Read, Tune and Render go. A chapter started from any list takes the Read page's path, so going on to the next chapter works everywhere.

**Tech Stack:** Swift 6.2, SwiftUI, AppKit, AVFoundation, MediaPlayer (macOS 26), Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-27-ui-overhaul-design.md`, *Look and rules for every screen* and *Phase 2*

**Paths:** `Studio/…`, `Remote/…`, `Panel/…`, `Controls/…` and bare `.swift` names are under `apps/Lectern/Sources/LecternKit/`; `Tests/…` and `Sources/…` are under `apps/Lectern/`.

## Global Constraints

- Anything clickable is at least 28 pt high; in the player at least 32, its play button 40. The whole shape is clickable.
- Selected, hovered, pressed, focused and disabled look different; never colour alone.
- Every control has an accessibility label, and a value where it has one. Motion respects Reduce Motion.
- Copy: sentence case, plain verbs. Titles of existing menus and buttons keep their style.
- Logs never contain titles, text or paths.
- `currentTime` changes at 10 Hz: read it only in small leaf views, never in `StudioWindow` or a page's body.
- Tests use `withTestDefaults`, never a bare `UserDefaults(suiteName:)`. Pure logic lives in small testable types.
- The app is never run interactively: only `--demo --snapshot DIR`.
- Commit messages: no `Co-Authored-By`, no AI attribution. Never commit to `master`.

## Review Focus

1. Another book is playing while the Read page shows a chapter: the bar shows the playing chapter, and the page still offers to play its own. Tasks 2, 3.
2. Two chapters clicked quickly: the last one clicked plays, whichever loads first. Task 2.
3. The playing book is deleted, the service changes, or Work Offline starts: no bar left showing something that can't play. Task 2.
4. Space in a search field, a sheet's text field or the Pages reader doesn't toggle playback. Task 4.
5. A chapter rendered long ago whose narrated paragraphs are gone still plays from a list, without its text. Task 2.

---

### Task 1: Shared controls, first set

**Files:**
- Create: `Sources/LecternKit/Controls/ChoiceBar.swift`, `Sources/LecternKit/Controls/ActionStyles.swift`
- Modify: `Studio/StudioWindow.swift` (step tabs), `Sources/Lectern/Snapshot.swift` (a `controls-{light,dark}.png` gallery of every control in every state)
- Test: `Tests/LecternKitTests/ControlsTests.swift`

**Interfaces — produces:**
- `struct ChoiceItem<Value: Hashable>: Identifiable { var value: Value; var title: String; var symbol: String?; var help: String?; var isEnabled: Bool }`
- `struct ChoiceBar<Value: Hashable>: View { init(_ label: String, selection: Binding<Value>, items: [ChoiceItem<Value>], size: ChoiceBarSize = .regular) }`, `enum ChoiceBarSize { case compact /* 28 */, regular /* 32 */ }`
- `enum ChoiceStep { static func next<V: Hashable>(from: V, in: [ChoiceItem<V>], by: Int) -> V? }`: the enabled item before or after, nil at the ends
- `ButtonStyle`s: `PrimaryActionStyle` (blue, filled, 34 pt), `SecondaryActionStyle` (quiet fill, 28 pt), `IconActionStyle(size: CGFloat = 32)` (round hover, for symbol-only buttons)

- [ ] **Step 1:** Failing tests for `ChoiceStep.next` (skips disabled, nil at both ends, nil for an unknown value).
- [ ] **Step 2:** Implement. The selected segment is a raised filled pill with semibold text; hover tints; ← → move the selection when focused; the bar is one accessibility container, each segment a button with `.isSelected`. The selection slides with `matchedGeometryEffect`, not under Reduce Motion.
- [ ] **Step 3:** Replace the window toolbar's `Picker("Step")` with a `ChoiceBar` (Chapters `list.bullet`, Read `book`, Tune `slider.horizontal.3`, Render `waveform`), same help text and ⌘1–4.
- [ ] **Step 4:** `swift test --package-path apps/Lectern`; take the snapshots and look at `controls-*` and the toolbar in `studio-tune-*`. In the toolbar the selected segment must be visible in the snapshot now (it is ours, not glass).
- [ ] **Step 5:** Commit: `Studio: a clearer choice bar for the book's steps, and shared button styles`.

---

### Task 2: What is playing, and what you can do with it

**Files:**
- Create: `Studio/NowPlaying.swift` (the value and `extension AppState` with the actions)
- Modify: `AppState.swift` (`playChapter`, `play(take:)`, `switchAB`, `deleteBook`, take deletion), `Remote/AudioSource.swift` (`play(_:)`), `Studio/ReaderState.swift` (`playReader`, `toggleReader`), `AudioPlayer.swift` (speed), `Studio/ReaderModel.swift` (`ReaderNavigation`, memory of the speed)
- Test: `Tests/LecternKitTests/NowPlayingTests.swift`, `PlaybackRoutingTests.swift`, `ReaderTests.swift`

**Interfaces — produces:**
```swift
public struct NowPlaying: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case chapter(sectionID: String), live(sectionID: String), take(id: String) }
    public var kind: Kind
    public var bookID: String?          // a take's own book
    public var title: String            // chapter's short title, or the take's name
    public var subtitle: String         // "The Yosemite" / "The Yosemite, take 4"
    public var isLoading: Bool          // asked for, not loaded yet
    public var canSeek: Bool            // not live, not loading
    public var previous: String?        // section the previous / next buttons play
    public var next: String?
}
extension AppState {
    public var nowPlaying: NowPlaying? { get }          // nil: nothing loaded or loading
    public func togglePlayback() async                  // pause / resume; a failed live piece is asked for again
    public func skip(by seconds: Double)                // live: the sentence before / after
    public func playNeighbor(_ offset: Int) async       // -1 / +1 in the playing book
    public func returnToPlaying() async                 // Read at the voice, or Tune with the take
    public func stopPlayback()                          // stopLive() + player.stop(), nothing left to show
}
extension AudioPlayer { public static let rates: [Float] = [0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2] }
```
- `ReaderNavigation.previousToPlay(before:in:)` and `nextToPlay(after:in:rendered:)`: included sections with text; for a rendered chapter from a list or the Read page they may go on to a chapter read live, exactly as `nextToContinue` does today, except offline, where only stored chapters count.

**Behaviour to pin with tests (write each first, see it fail):**
- `nowPlaying` for a chapter, a live chapter and a take of a book that is *not* the selected one: right title, subtitle, book and neighbours. A section or book that no longer exists: `nowPlaying` still has the player's own `title` and no neighbours.
- `playChapter(bookID:sectionID:title:)` sets `readerItem` and `readerRender` (so it goes on into the next chapter at the end), and follows the voice; it does **not** change the book's reading status. When its reading can't be loaded, it plays the file as today and still goes on at the end.
- Two `playChapter` calls in a row, the first slower: the second plays; the first never replaces it. Same for `play(take:)`.
- `isLoading` is true between the click and the load, with the right title.
- Starting a take or a chapter while a live chapter is read stops the live session (`live == nil`, its requests cancelled).
- `playNeighbor(-1)` more than 3 s into a chapter restarts it; within 3 s it plays the previous one; nothing before it: restarts. Left-out sections are skipped.
- `returnToPlaying()` from Home with another book selected: selects the playing book, page `.book`, tab `.read`, the playing section, following. For a take: tab `.tune`, that take shown.
- Deleting the playing book, or the playing take, stops playback. `switchAB` and `toggleABSide` use the playing take's book, not the selected one.
- The speed is remembered across launches (`reader.rate` in `ReaderMemory`), and a stored value that isn't in `rates` falls back to 1.

- [ ] Steps: write the tests, see them fail, implement, run `swift test --package-path apps/Lectern`, commit: `Studio: one model of what is playing; chapters started from a list go on like the Read page's`.

---

### Task 3: The bar

**Files:**
- Create: `Studio/PlaybackBar.swift`, `Studio/PlaybackScrubber.swift`
- Delete: `Studio/PlayerBar.swift`, `Studio/ReaderPlayerBar.swift` (move `ABControl` and `WaveformScrubber`'s drawing to the new files)
- Modify: `StudioWindow.swift`, `TuneView.swift`, `RenderView.swift`, `ReaderView.swift`, `Panel/PanelView.swift` (a now-playing row), `PreviewData*.swift`, `Sources/Lectern/Snapshot.swift`
- Test: `Tests/LecternKitTests/PlaybackBarTests.swift`

**Interfaces:**
- Consumes: Task 1's styles, Task 2's `nowPlaying` and actions.
- Produces: `enum PlaybackBarModel { static func content(nowPlaying: NowPlaying?, page: StudioPage, tab: StudioTab, document: ReaderDocument?) -> Content }` with `enum Content: Equatable { case hidden; case ready(sectionID: String, canPlay: Bool, note: String?); case playing(NowPlaying) }`.

**Rules:**
- Something loaded or loading: `.playing`, on every page. Nothing: `.ready` on the Read page (its chapter, the "not rendered yet" note or the reading problem as today), `.hidden` elsewhere.
- Mounted once, under the detail column, over no content (a bottom safe-area inset, opaque). Tune's inspector must end above it. It appears and goes with a short slide, not under Reduce Motion.
- Layout, 76 pt: left (min 180, max 280) cover 40×54, title, subtitle, one button to `returnToPlaying` with help "Go to what's playing"; centre transport over the scrubber; right the speed menu, the context control, ✕ "Stop and close the player".
- Transport: previous chapter `backward.end.fill`, back 15 `gobackward.15`, play/pause 40 pt, ahead 15 `goforward.15`, next chapter `forward.end.fill`. Live: the 15 s buttons step a sentence (`backward.frame.fill` / `forward.frame.fill`). While loading, the play button shows a spinner and stays clickable to cancel.
- Scrubber: 6 pt track, 14 pt thumb always visible, 24 pt hit height, a time bubble while dragging; seeking happens on release for streams and continuously for files; elapsed on the left, time left on the right (click toggles total). Takes show their waveform behind the track. Live shows progress only and its status line (all texts of today's `liveLine` stay).
- Context control: take with a counterpart → the A/B switch (⌘B moves to the Playback menu in Task 4); live → the voice menu.
- "Next: …" in the last 20 s stays, as the subtitle.
- On the Read page the bar takes the page's theme colours (`ReaderLook`); elsewhere `.bar`. Text contrast at least 4.5:1.
- Under 760 pt of width: the subtitle goes, then the cover, then ±15.
- Tune: the take's header row gets a **Play / Pause** button for the take shown (it no longer hijacks the bar). Read: when another chapter or take is playing, the reader toolbar shows **Play this chapter**.
- Menu bar panel: while something is loaded, a row with title, play/pause and next; clicking the title opens the Studio at what is playing.

- [ ] Steps: failing tests for `PlaybackBarModel.content` (every branch, including Review Focus 1) and for which controls show at 700, 760 and 1000 pt (`PlaybackBarModel.parts(width:)`); implement; remove the old bars; snapshots `player-chapter`, `player-live`, `player-take-ab`, `player-loading`, `player-ready`, `player-narrow`, and Home, Library, Rendering and Tune with something playing; look at every one in light and dark; full test run; commit: `Studio: the player stays under every page, with bigger controls and what is playing`.

---

### Task 4: Keyboard, media keys, Control Centre

**Files:**
- Create: `Studio/PlaybackCommands.swift`, `Studio/SpaceBar.swift`, `Remote/SystemPlayback.swift` (next to `AudioPlayer.swift` if that reads better)
- Modify: `Sources/Lectern/LecternApp.swift`, `StudioCommands.swift`, `ReaderPagesView.swift` only if needed
- Test: `Tests/LecternKitTests/PlaybackKeysTests.swift`

**Interfaces:**
- `PlaybackCommands: Commands`, a *Playback* menu: Play / Pause ⌘P; Back / Ahead 15 Seconds ⌥⌘← ⌥⌘→ ("Previous / Next Sentence" while live); Previous / Next Chapter ⌃⌘← ⌃⌘→; Slower / Faster ⌥⌘↓ ⌥⌘↑; Switch A and B ⌘B; Go to What's Playing ⌘L; Stop ⌘. — each disabled when it can't do anything.
- `enum SpaceBar { static func plays(responderIsText: Bool, responderHandlesSpace: Bool, hasSheet: Bool, somethingToPlay: Bool, modifiers: NSEvent.ModifierFlags) -> Bool }`, used by a local key monitor for the Studio window only. A focused button, the Pages reader and the chapter ticks handle Space themselves.
- `@MainActor protocol NowPlayingCenter { func show(_ info: SystemNowPlaying?) }`, `struct SystemNowPlaying: Equatable { title, book, duration, elapsed, rate, isPlaying }`; `SystemPlayback` turns `AppState` changes into it (on change of item, playing, rate, seek; never at 10 Hz) and maps the remote commands play, pause, toggle, next, previous, skip ±15 and change position to the actions of Task 2. Not started in demo, preview or test runs.

- [ ] Steps: failing tests (every `SpaceBar` branch; `SystemNowPlaying` made from a chapter, a take, a live chapter; no update when only `currentTime` moves; commands call the right action through a fake centre); implement; full test run; commit: `Studio: a Playback menu, Space to play and pause, media keys and Control Centre`.

---

### Task 5: Docs and screenshots

- [ ] `docs/AUDIOBOOKS.md`, `README.md`, `PROJECT.md`: the player, the Playback menu with its keys, where the code lives.
- [ ] Regenerate `results/app/`, move superseded shots to `results/app/_archive/`, run `scripts/readme-images.sh`.
- [ ] Commit: `Docs: the persistent player`.
