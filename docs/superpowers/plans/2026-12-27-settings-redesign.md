# Settings Redesign Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Settings is a window with categories, a few short rows in each, and changes that apply at once.

**Architecture:** `SettingsCategory` lists the categories for this connection; one small view per category. `SettingsEditor` (pure) turns an edited value into a patch with only the changed key, bound to the connection it was read from. `AppState.changePref` sends it and reports success or an inline error for that row. The service is not changed.

**Tech Stack:** Swift 6.2, SwiftUI (macOS 26), Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-27-ui-overhaul-design.md`, *Look and rules for every screen* and *Phase 4*

**Paths:** `Studio/…`, `Remote/…`, `Panel/…`, `Controls/…` and bare `.swift` names are under `apps/Lectern/Sources/LecternKit/`; tests are in `apps/Lectern/Tests/LecternKitTests/`; service files are under `src/lectern/`.

## Global Constraints

- Anything clickable is at least 28 pt high and its whole shape is clickable. Never colour alone. Every control has an accessibility label.
- One line per row; the explanation is in an ⓘ popover (`InfoButton`). At most a handful of rows per category. Sentence case, plain verbs.
- Changes apply at once: no Save or Revert. A change is only ever sent to the connection it was made on. From another Mac the keys in `StudioPrefs.localOnlyKeys` are never sent and their rows are read-only.
- Connection keeps an explicit **Connect**; the remote key is never shown, logged, or put in an error.
- Previews and snapshots never read this Mac's connection settings or its remote key.
- Tests use `withTestDefaults`. The app is never run interactively: only `--demo --snapshot DIR`.
- Commit messages: no `Co-Authored-By`, no AI attribution. Never commit to `master`.

## Review Focus

1. The service refuses a value (a folder outside home, a voice just removed): that row shows why and goes back to the old value; other rows are untouched. Task 1.
2. The connection is switched while a change is on its way: nothing is written to the new service, and no old value appears in the form. Task 1.
3. A stepper held down sends one request at the end, not twenty, and closing the window right after still saves. Task 1.
4. An empty folder or LLM name is never sent (the service would accept it). Task 1.
5. The service is stopped or older than 0.2: every category still opens; Connection works; the others say what to do. Task 2.

---

### Task 1: One changed setting at a time

**Files:** Create `Studio/Settings/SettingsEditor.swift`; modify `AppState.swift` (`updatePrefs` → `changePref`), `APIClient.swift` (`patchPrefs`); delete `Studio/SettingsDraft.swift` once nothing uses it (Task 2). Tests: `SettingsEditorTests.swift`, `RemoteModeTests.swift`.

**Interfaces — produces:**
```swift
public enum PrefKey: String, CaseIterable, Sendable {
    case batchHoldoffS = "batch_holdoff_s", enrichHoldoffS = "enrich_holdoff_s", outputDir = "output_dir",
         asrCheck = "asr_check", llmModel = "llm_model", defaultVoice = "default_voice",
         discoverAppleBooks = "discover_apple_books", appleBooksDir = "apple_books_dir",
         discoverIntervalS = "discover_interval_s", remoteBrowse = "remote_browse"
}
public enum PrefChange: Equatable, Sendable {      // the key with its new value
    case batchHoldoffS(Double), enrichHoldoffS(Double), outputDir(String), asrCheck(Bool), llmModel(String),
         defaultVoice(String), discoverAppleBooks(Bool), appleBooksDir(String), discoverIntervalS(Double), remoteBrowse(Bool)
    var key: PrefKey { get }
    var problem: String? { get }                   // "Choose a folder." / "Type the model's name." for blank text, else nil
    func applied(to: StudioPrefs) -> StudioPrefs
}
@MainActor @Observable public final class SettingsEditor {
    public init(state: AppState)
    public private(set) var errors: [PrefKey: String]
    public private(set) var saving: Set<PrefKey>
    public var shown: StudioPrefs? { get }         // the service's settings with the changes on their way on top
    public func change(_ change: PrefChange, after delay: Duration = .zero)   // steppers and sliders pass 0.6 s
    public func flush() async                      // sends what is waiting now (window closing)
}
extension AppState { func changePref(_ change: PrefChange, generation: Int) async -> String? }  // nil: saved or dropped; else the message
```

**Behaviour to pin with tests (each first, seen failing), with `StubServer`:**
- A change sends a PATCH with exactly one key; the answer becomes `state.prefs`.
- Refused: `errors[key]` holds the service's message, `shown` has the old value again, no app-wide alert appears; the next successful change of that key clears it.
- Five changes of one key within the delay send one request with the last value; `flush()` sends it at once; changes to different keys don't delay each other; answers arriving out of order don't bring an old value back.
- The connection changes: waiting changes are dropped, `errors` cleared, nothing sent to the new service.
- Remote: a `localOnlyKeys` change is refused in the app without a request.
- Blank `outputDir`, `appleBooksDir`, `llmModel`: `problem` is shown, nothing sent.
- Turning Apple Books on or off, or changing its folder, refreshes the library as `updatePrefs` does today.
- Carry over what `RemoteModeTests` pins today (`theStudiosFoldersAreNeverSavedOnThisMac`, `aRemoteSaveLeavesTheStudiosFoldersOut`) onto the new path.

- [ ] Tests, see them fail, implement, `swift test --package-path apps/Lectern`, commit: `Settings: each change is saved on its own, with its error next to it`.

---

### Task 2: The window

**Files:** Create `Studio/Settings/SettingsCategory.swift`, `SettingsWindow.swift`, `VoiceQualitySettings.swift`, `LibrarySettings.swift`, `PerformanceSettings.swift`, `ConnectionSettingsView.swift`, `DownloadsSettings.swift`, `SettingsRow.swift`; delete `Studio/SettingsView.swift`, `SettingsDraft.swift`; modify `Lectern/LecternApp.swift`, `Panel/PanelView.swift`, `Panel/MemoryCard.swift`, the sidebar footer's gear, `Sources/Lectern/Snapshot.swift`, `PreviewData`. Tests: `SettingsCategoryTests.swift`.

**Interfaces — produces:**
- `enum SettingsCategory: String, CaseIterable, Identifiable { case voice, library, performance, connection, downloads; var title: String; var symbol: String; static func shown(remote: Bool) -> [SettingsCategory] }`; `AppState.settingsCategory: SettingsCategory` (what the window shows; set it, then open the window).
- `SettingsRow(title:info:error:content:)`: label left, control right, ⓘ, and the error under it in red with an icon.

**Layout:** 720 × 500, not resizable narrower. Left 190 pt: the categories as 34 pt rows with icon and name, the selected one filled; ↑ ↓ move. Right: the category's name (20 pt semibold), then groups of rows with quiet group titles; scrolls if needed. No sentence under a row: it goes behind ⓘ.

**Rows (title — control — ⓘ text says what today's text says):**
- **Voice and quality** (`waveform`): *Default voice* — `MenuField` with the voices; *Check every paragraph with Whisper* — switch; *LLM for cues* — text field, sends on ⏎ or when it loses focus.
- **Library** (`books.vertical`): group *Audiobooks*: *Audiobooks folder* — path in the middle, **Choose…**, and **Show** (Finder) on the Studio; *Let other Macs browse this folder* — switch. Group *Apple Books*: *Find books in Apple Books* — switch; *Folder* — path, **Choose…**; *Last scan* — "21:40, 212 books" with **Scan now**, its error under it; *Removed books* — count with **Show again**. The rows under the switch are disabled when it is off.
- **Performance** (`gauge.with.dots.needle.50percent`): group *Zotero goes first*: *Wait before narrating* and *Wait before loading the LLM* — `StepField`, minutes, 0…60 min and 0…60 min, step 15 s; group *Memory*: *Unload the model when idle* — `MenuField` with `IdleChoice.all` (plus the current odd value), "Kept loaded" when pinned; the panel's control and this one read the same `status.policy`.
- **Connection** (`network`): *Lectern runs on* — two `ChoiceCard`s This Mac / Another Mac; the address and key fields for the chosen one; a status line (Connected, version / Not answering / the reason); **Connect**. The API key file row is behind ⓘ, not a row.
- **Downloads** (`arrow.down.circle`, another Mac only): *Stored on this Mac* — size; *Work offline* — switch; **Remove all downloads…** with today's confirmation.

**Behaviour:** the window opens on `state.settingsCategory`; the first launch without a service opens Connection; the sidebar's status popover opens Connection; the panel's gear opens the last category used. Switching to another Mac shows Downloads; switching back while Downloads is open goes to Connection. No settings from the service: Voice and quality, Library and Performance show one line saying why and a button that helps (Open Connection, or Start the service on the Studio).

- [ ] Failing tests: `shown(remote:)`, the fallback when a category disappears, `scanLine` and the rows' disabled rules moved into small functions. Implement. Snapshots `settings-{voice,library,performance,connection}-{light,dark}`, `settings-remote-{library,connection,downloads}-…`, `settings-error-…`, `settings-offline-…`; look at every one: nothing cut off, no row taller than two lines, longest path truncated in the middle. Full `swift test`. Commit: `Settings: categories, one line per row, changes apply at once`.

---

### Task 3: Docs and screenshots

- [ ] `docs/AUDIOBOOKS.md`, `README.md`, `docs/REMOTE*.md` and other places that name a settings row (`grep -rn "Settings" docs README.md PROJECT.md`): new names and places. `PROJECT.md`: `Studio/Settings/`.
- [ ] Regenerate `results/app/`, archive superseded shots in `results/app/_archive/`, run `scripts/readme-images.sh`.
- [ ] Commit: `Docs: the new Settings window`.
