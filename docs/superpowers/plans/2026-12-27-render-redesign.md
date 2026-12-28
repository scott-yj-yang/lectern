# Sidebar, Render Page and Queue Settings Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rendering a book takes one look and one button; every book in the queue shows the voice, style and settings it is read with; the sidebar never overlaps itself.

**Architecture:** The second set of shared controls replaces pop-ups, steppers and radio rows. Style choices move from app-wide values to one value per book. The Render page keeps its chapter list and gains a single "How it will sound" card whose editor opens in a sheet. The queue draws a settings strip from the settings the job summary already carries, plus a new `from_take`.

**Tech Stack:** Swift 6.2, SwiftUI, Swift Testing; Python 3.12, FastAPI, pytest.

**Spec:** `docs/superpowers/specs/2026-12-27-ui-overhaul-design.md`, *Look and rules for every screen* and *Phase 3*

**Paths:** `Studio/…`, `Remote/…`, `Panel/…`, `Controls/…` and bare `.swift` names are under `apps/Lectern/Sources/LecternKit/`; tests are in `apps/Lectern/Tests/LecternKitTests/`; service files are under `src/lectern/`.

## Global Constraints

- Anything clickable is at least 28 pt high and the whole shape is clickable. Selected, hovered, pressed, focused and disabled look different; never colour alone. Labels and values for VoiceOver; Reduce Motion respected.
- Copy: sentence case, plain verbs, no explanations of how it works inside; help goes in a tooltip or ⓘ popover.
- The chapter list stays on the Render page. Filter chips, All/None/Invert, a range field, a Words column, a column header and a footer do not come back. Search only above 12 sections.
- Expressiveness: stored 0–100, default 35; Monotone 0–20, Natural 21–60, Slightly lively 61–100. Never offer Theatrical or tone cues. 0 is a plain read.
- Reordering never interrupts the running render. Pause Queue persists; takes still run.
- `/studio` changes on both sides: pytest API test, lenient Swift decoding with a fixture, a line in `docs/AUDIOBOOKS.md`.
- Tests use `withTestDefaults`. The app is never run interactively: only `--demo --snapshot DIR`.
- Commit messages: no `Co-Authored-By`, no AI attribution. Never commit to `master`.

## Review Focus

1. A direction typed for one book never shows up on another book, in Tune or Render. Task 3.
2. A book whose last render used a voice that no longer exists: the card says so and the button asks for a voice instead of failing in the queue. Tasks 3, 4.
3. A 600 pt high window with many collections, tags and books: the last book is reachable and nothing shows through the footer. Task 2.
4. A calibration job (only a voice) and a job made by an older client (no advanced settings) in the queue: no made-up style. Task 5.
5. Live events replace a row's job: the strip must survive them. Task 5.

---

### Task 1: Shared controls, second set

**Files:** Create `Controls/ChoiceCard.swift`, `Controls/MenuField.swift`, `Controls/StepField.swift`, `Controls/TogglePill.swift`, `Controls/SwitchRow.swift`, `Controls/InfoButton.swift`; extend the `controls-*` gallery in `Snapshot.swift`; tests in `ControlsTests.swift`.

**Interfaces — produces:**
- `ChoiceCard(title:detail:symbol:isSelected:action:)`: rounded card, tick in the corner when selected, `minHeight` 56.
- `MenuField<Value>(_ label:, selection: Binding<Value>, items: [MenuFieldItem<Value>], placeholder:)`, `struct MenuFieldItem<Value: Hashable> { value, title, detail: String?, section: String?, symbol: String?, isEnabled }`. 32 pt field; popover list with sections, tick, detail line; search above 8 items; ↑ ↓ ⏎ esc; type to search. An optional trailing accessory per row (used for ▶ samples in the voices phase).
- `enum MenuFieldModel { static func rows(_ items:, query: String) -> [MenuFieldSection<Value>] }`: matches title and detail, ignores case and diacritics, keeps section order, drops empty sections.
- `StepField(_ label:, value: Binding<Double>, in: ClosedRange<Double>, step: Double, format: StepFormat)`, `enum StepFormat { case seconds /* "0.75 s" */, minutes /* "5 min", "1 min 30 s" */, points, plain }` with `text(_:)` and `parse(_:) -> Double?` (accepts "0.75", "0,75 s", "90 s", "1 min 30 s"; clamps; nil for nonsense, which restores the old value). Holding a button repeats.
- `TogglePill(title:symbol:isOn:help:)`: a tick when on; `SwitchRow(title:detail:info:isOn:)`: the whole row toggles; `InfoButton(text:)`: ⓘ popover, 28 pt target.

- [ ] Failing tests for `MenuFieldModel.rows` and `StepFormat` (every example above, clamping, nonsense). Implement. Gallery snapshots looked at in light and dark. Full `swift test`. Commit: `Studio: cards, menus, steppers and pills that are easier to hit`.

---

### Task 2: A sidebar that never overlaps

**Files:** Modify `Studio/LibrarySidebar.swift`, `Studio/StudioWindow.swift`, `Studio/BookImport.swift` if needed, `Snapshot.swift`; create `Studio/SidebarFooter.swift`; tests in `LibraryModelTests.swift` or `SidebarFooterTests.swift`.

**Interfaces — produces:** `enum ServiceSummary { static func line(status: ServiceStatus?, serviceUp: Bool, offline: Bool, remote: Bool) -> (text: String, level: Level) }`, `enum Level { case ready, busy, warning, off }` with a symbol each.

- [ ] The sidebar is `VStack(spacing: 0) { List; Divider(); SidebarFooter }`: no `safeAreaInset`. The footer is one 44 pt row: **Import book…** (`plus`, whole width that is left), a status button (dot plus symbol; popover with Drama 3, LLM and Zotero lines and memory), and a gear that opens Settings.
- [ ] The dashed box in the sidebar goes. Dropping an EPUB or PDF anywhere in the Studio window imports it; while a file is dragged over the window, an overlay says "Drop to import" with the dashed frame. While importing, the footer row shows a spinner and "Importing…". Home's own drop box stays only when the library is empty.
- [ ] Tests: `ServiceSummary.line` for ready, rendering, reading in Zotero, LLM loaded, service down, offline, another Mac. The drop accepts only what `BookImport.books(in:)` accepts.
- [ ] Snapshots: `sidebar-*` (1100 pt) and a new `sidebar-short-*` at 600 pt with the demo library scrolled to the end; both looked at. Commit: `Studio: the sidebar's footer is one row and can't cover the books`.

---

### Task 3: A style per book

**Files:** Create `Studio/BookStyle.swift`; modify `AppState.swift` (`draft`, `renderDraft`, `renderStyle`, `renderFromTake`, `useForWholeBook`, `adoptSettings`, `renderSettings(bookID:)`, `startRender`), `InspectorView.swift`, `RenderView.swift`, `LibraryView.swift` (Add to Queue), `RenderPlan.swift`; tests in `BookStyleTests.swift`, `RenderPlanTests.swift`.

**Interfaces — produces:**
```swift
public struct BookStyle: Equatable, Sendable {
    public enum Source: Equatable, Sendable { case lastRender(jobID: String), take(id: String), custom, standard }
    public var source: Source
    public var settings: StyleSettings
    /// Newest render's settings, else the newest starred take's, else the default voice and expressiveness 35.
    public static func initial(bookID: String, jobs: [JobSummary], takes: [Take], prefs: StudioPrefs?) -> BookStyle
}
extension AppState {
    public func bookStyle(_ bookID: String) -> BookStyle
    public func setBookStyle(_ style: BookStyle, bookID: String)
    public func tuneDraft(_ bookID: String) -> StyleSettings          // Tune's next take, per book
    public func setTuneDraft(_ settings: StyleSettings, bookID: String)
}
extension StyleSettings { public func usesLLM(palette: Palette?) -> Bool }  // false at expressiveness 0 or with no cue type the level allows
```
- Kept in memory for the session *(as today)*; a changed style survives moving between books and pages. `renderDraft`, `renderStyle`, `renderFromTake` and the shared `draft` are removed, not kept beside the new state.
- "Render the book with this take" sets `.take(id)`. A chosen take that is deleted falls back to `initial`.
- The estimate "LLM adds cues" and the time estimate use `usesLLM`, matching the service (`studio/enrich.py:266-275`: no LLM at expressiveness 0 or with every cue type off).

- [ ] Failing tests first: `initial` in each of its three cases and ties; two books keep different directions; `usesLLM` for level 0, all kinds off, only pauses at Monotone; `startRender` sends the book's settings and `from_take` only for `.take`. Implement, full `swift test`, commit: `Studio: each book keeps its own style`.

---

### Task 4: The Render page and the style editor

**Files:** Modify `Studio/RenderView.swift`, `Studio/ChapterPicker.swift`, `Studio/InspectorView.swift` (`StyleControls`), `Studio/LibraryView.swift` (Add to Queue uses the same pieces); create `Studio/StyleCard.swift`, `Studio/StyleEditor.swift`, `Studio/ExpressivenessControl.swift`; `Snapshot.swift`; tests in `RenderScopeTests.swift`, `StyleCardTests.swift`.

- [ ] **Scope:** the options are `ChoiceCard`s in a row (Still to do / Need attention / Choose chapters), each with its count and length. They wrap under 640 pt.
- [ ] **Chapter rows:** tick (whole row toggles), number, title, length, one state symbol with its word. Style and date go to the row's tooltip and ⓘ; ▶ appears on hover and focus, and is always there for VoiceOver.
- [ ] **Style card** "How it will sound": voice, level ("Natural, 35"), direction in two lines, where it came from ("From your last render" / "From take 4, Warm, slower" / "Custom"), ▶ when the source take has audio, and **Change…**. A voice that is gone: a warning line and the main button reads "Choose a voice".
- [ ] **Style editor** (sheet, 560 pt wide): `ChoiceBar` *From a take / Custom*. From a take: cards, starred first, with ▶. Custom: `StyleControls`. Buttons: Cancel, Use This Style.
- [ ] **`StyleControls`** with the shared controls: `MenuField` for the voice; `ExpressivenessControl`: three cards Monotone / Natural / Slightly lively (choosing one sets 10, 35, 75) over a fine slider with its number; direction with a placeholder; *Details* with `StepField`s for the pauses, a `SwitchRow` for chapter titles and `TogglePill`s for cue types. The same component serves Tune's inspector.
- [ ] **Bottom right:** one sentence, "3 chapters, about 1 h of audio. Ready about 6:05 PM.", then only the warnings that apply, then the button (`PrimaryActionStyle`): Render Now / Add to Queue. Output folder and time split under *Details*.
- [ ] Tests: the summary sentence (one chapter, many, queue held, nothing chosen); the card's source line; the card for a missing voice; preset values. Snapshots `studio-render`, `-attention`, `-choose`, `-custom` (now the editor sheet), `inspector`, `library-add-to-queue`, looked at in light and dark at 1000 and 1240 pt. Full `swift test`. Commit: `Render page: choose, hear how it will sound, press one button`.

---

### Task 5: Every queued book shows its settings

**Files:** Modify `src/lectern/studio/jobs.py` (`to_summary`), `docs/AUDIOBOOKS.md`; `Models.swift` (`JobSummary.fromTake`), `Studio/RenderingView.swift`; create `Studio/StyleStrip.swift`; fixtures `queue.json`, `job.json`; tests `tests/studio/test_api_studio.py`, `RenderQueueContractTests.swift`, `StyleStripTests.swift`.

**Interfaces — produces:**
- Service: job summaries of renders carry `"from_take": {"id": str, "name": str | null} | null` (the name as the take is called now, null when it is gone).
- `struct StylePart: Equatable { kind: Kind; text: String; help: String }`, `enum StyleStripModel { static func parts(_ job: JobSummary, voiceName: (String) -> String, compact: Bool) -> [StylePart] }`. Kinds: voice, level, direction, pauses, titles, cues, take. Compact: voice, level, direction. Calibration jobs and jobs without settings: `[]`.

- [ ] Failing pytest: a render started from a take reports it in `/studio/queue`, `/studio/jobs` and the live event; one started without reports null; a deleted take gives the id with a null name. Implement.
- [ ] Failing Swift tests: decoding with and without `from_take`; `parts` for a full job, an older client's job, a calibration; the strip is unchanged after `RenderQueue.updating(with:)`. Implement.
- [ ] Now Rendering: the strip under the title, pills with a symbol and text; the direction in quotes, cut at 60 characters, full text in a popover. Waiting rows: one compact line under the title, and a chevron that opens the full strip in the row. The Render page's progress view shows the full strip too. Voice moves out of the subtitle line so nothing is said twice.
- [ ] Snapshots `studio-rendering*`, `studio-render-progress`; both suites; commit: `Rendering: every book in the queue shows its voice, style and settings`.

---

### Task 6: Docs and screenshots

- [ ] `docs/AUDIOBOOKS.md`, `README.md`, `PROJECT.md`; regenerate `results/app/`, archive superseded shots, `scripts/readme-images.sh`. Commit: `Docs: the new Render page, queue settings and sidebar`.
