# Library cover grid: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or
> superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Studio's Library page shows the owner's books as a two-shelf cover grid like the Books app: Studio
books first, Apple Books titles in a collapsible shelf below. Sidebar collections replace the filter menus. The
table stays as a List view.

**Architecture:** All decisions live in pure, testable types in `LecternKit/Studio/LibraryGridModel.swift`:
- which collection maps to which query;
- how rows split into shelves;
- what a cover's badges show;
- how range selection works;
- the settings that are remembered.

The views are thin:
- `LibraryGrid.swift`: the shelves and cover cards;
- `LibraryView.swift`: toolbar and chrome;
- `LibrarySidebar.swift`: the collections.

There is no service change.

**Tech stack:** SwiftUI on macOS 26, Swift Testing, `LecternKit`.

**Spec:** `docs/superpowers/specs/2026-12-14-library-grid-design.md`

## Global constraints

- **No change to the service** or the `/studio` contract.
- **Logic goes in `LecternKit` types with Swift Testing tests;** views hold no logic that a test can't reach.
- **UserDefaults access is injected** (`UserDefaults?`, like `ReaderModel`). Tests use `withTestDefaults`, and no
  `lectern-test-*` file may appear in `~/Library/Preferences`.
- **Defaults keys:**
  - `library.view` with values `"grid"` / `"list"`, default `"grid"`;
  - `library.sort` with `LibrarySort.rawValue`, default `.recent`;
  - `library.coverWidth` as a Double clamped to 110…220, default 150;
  - `library.appleShelfCollapsed` as a Bool, default false.
- **Collections, in order, with these titles:**
  1. "All Books"
  2. "To Read"
  3. "Reading"
  4. "Finished"
  5. "In the Queue"
  6. "Needs Attention"
  7. "Done"
  8. "In Apple Books"
  9. "Downloaded" (remote only)
  10. then one per tag.
- **Shelf titles:** "In the Studio" and "In Apple Books".
- **Cover aspect** is 2:3. Each card shows the title (≤ 2 lines) and the author (1 line).
- **Offline** (remote and unreachable): only stored books show, as the table does today.
- **Commits** are the owner's only, with no AI attribution lines. Run the whole Swift suite before each commit:
  `swift test --package-path apps/Lectern`.
- **Copy** is in sentence case except for collection and shelf names, which are given above. There are no
  all-caps labels.

## Review focus

1. **Range selection across shelves.** ⇧-click from a Studio book to an Apple Books title selects every visible
   card between them, in display order. A collapsed shelf contributes nothing.
2. **A collection with one kind of item.** "In Apple Books" shows only that shelf. "Done" shows only the Studio
   shelf. Neither shows an empty shelf header.
3. **Search, plus a collection, plus offline.** Search narrows the selected collection. Offline, every collection
   counts only stored books.
4. **Switching views keeps the selection,** and a selected item that a new collection hides is dropped from the
   selection, so bulk actions never hit hidden books.
5. **A missing or corrupt defaults value** falls back to the default (for example `library.coverWidth = 9999`
   becomes 220, and an unknown `library.view` becomes grid).

---

### Task 1: The grid model

**Files:**
- Create: `apps/Lectern/Sources/LecternKit/Studio/LibraryGridModel.swift`
- Test: `apps/Lectern/Tests/LecternKitTests/LibraryGridModelTests.swift`

**Interfaces:**
- Consumes: `LibraryQuery`, `LibraryRow`, `LibraryStatus`, `ReadingFilter`, `LibraryFilter`, `SourceFilter`,
  `LibrarySort` (`LibraryModel.swift`); `LibraryItem.availability`; `ReadingStatus`.
- Produces:
  - `public enum LibraryCollection: Hashable, Identifiable, Sendable`, with cases `all, toRead, reading, finished,
    inQueue, needsAttention, done, appleBooks, downloaded, tag(String)`. It has:
    - `title: String`
    - `systemImage: String`
    - `func query(base: LibraryQuery) -> LibraryQuery`, which keeps `base.search` and `base.sort` and sets the
      filters:
      - `inQueue` → `render: .active`;
      - `needsAttention` → `.attention`;
      - `done` → `.done`;
      - `appleBooks` → `source: .appleBooks`;
      - `downloaded` → `downloaded: true`;
      - `tag(t)` → `tags: [t]`;
      - the reading cases → `reading:`.
    - `static func list(tags: [String], remote: Bool) -> [LibraryCollection]`, in the order given in Global
      Constraints.
  - `public struct LibraryShelves: Equatable`, with `studio: [LibraryRow]` and `appleBooks: [LibraryRow]`;
    `static func split(_ rows: [LibraryRow]) -> LibraryShelves` (a listed item goes to `appleBooks`, keeping the
    order); and `var ordered: [LibraryRow]`, the Studio shelf then the Apple Books shelf.
  - `public struct CoverBadges: Equatable`, built by `static func of(_ row: LibraryRow, download: DownloadBadge?) ->
    CoverBadges`, with:
    - `render: String?` (the text, e.g. "41%", "#2", "3/17"; nil for not started);
    - `renderSymbol: String?`;
    - `reading: ReadingStatus?` (nil for no status or `.unknown`);
    - `availability: String?` (`Availability.title` for listed items, e.g. "In iCloud", "Protected", "No longer in
      Apple Books"; nil when available or unknown);
    - `download: DownloadBadge?`;
    - `accessibilityLabel: String`.
  - `public enum LibraryGridSelection`, with `static func click(_ key: String, modifiers: ClickModifiers, current:
    Set<String>, anchor: String?, order: [String]) -> (selection: Set<String>, anchor: String?)`, and
    `public struct ClickModifiers: OptionSet` with `.command` and `.shift`.
  - `public struct LibraryViewSettings: Equatable`, with:
    - `mode: LibraryViewMode` (`.grid` / `.list`);
    - `sort: LibrarySort`;
    - `coverWidth: Double`;
    - `appleShelfCollapsed: Bool`;
    - `static func load(_ defaults: UserDefaults?) -> LibraryViewSettings`;
    - `func save(_ defaults: UserDefaults?)`.

- [ ] **Step 1: Write the failing tests** in `LibraryGridModelTests.swift` (Swift Testing, using `PreviewData` rows or
  small hand-built `LibraryRow`s, the way `LibraryModelTests` builds them):
  - `collectionsInOrder`: `list(tags: ["Travel"], remote: false)` gives the 8 fixed collections, then
    `.tag("Travel")`; with `remote: true`, `.downloaded` comes before the tags.
  - `collectionQueryKeepsSearchAndSort`: `.done.query(base: LibraryQuery(search: "muir", sort: .title))` has
    `search == "muir"`, `sort == .title` and `render == .done`.
  - `shelvesSplitAndOrder`: listed items go to `appleBooks`, in their order; `ordered` is studio + appleBooks.
  - `emptyShelvesAreEmpty`: rows that are all listed give `studio.isEmpty`.
  - `badgesForEachStatus`:
    - rendering 0.41 gives render "41%";
    - in queue at position 2 gives "#2";
    - partly rendered 5 of 17 gives "5/17";
    - not started gives nil;
    - a listed item in iCloud gives availability "In iCloud".
    - `accessibilityLabel` contains the title, the author and the render text.
  - `clickSelection`:
    - a plain click selects only that key and sets the anchor;
    - ⌘ toggles;
    - ⇧ selects the range between the anchor and the key in `order`, in either direction;
    - ⇧ with no anchor acts like a plain click.
  - `settingsRoundTripAndClamp`, inside `withTestDefaults`:
    - `save` then `load` round-trips;
    - `coverWidth` 9999 loads as 220 and 10 loads as 110;
    - an unknown `library.view` string loads as `.grid`;
    - a nil defaults gives the defaults.

- [ ] **Step 2: Run them and watch them fail.** Run `swift test --package-path apps/Lectern --filter
  LibraryGridModelTests`. Expected: build errors for the missing types.

- [ ] **Step 3: Implement the types above** in `LibraryGridModel.swift`. The render text and symbol come from
  `LibraryStatus` (reuse its `shortTitle` and `title` where they fit; percentages are rounded). `DownloadBadge` is
  the existing offline type behind `AppState.downloadBadges`.

- [ ] **Step 4: Run the filtered tests and watch them pass,** then run the whole Swift suite.

- [ ] **Step 5: Commit** with the message "Library grid: collections, shelves, cover badges, selection and settings
  model".

### Task 2: The cover grid view

**Files:**
- Create: `apps/Lectern/Sources/LecternKit/Studio/LibraryGrid.swift`
- Modify: `apps/Lectern/Sources/LecternKit/Components.swift`, only if `BookCover` needs a 2:3 aspect parameter.
- Test: extend `LibraryGridModelTests.swift` if any new logic is needed; there are no view tests.

**Interfaces:**
- Consumes: everything Task 1 produces; `AppState.covers`, `loadCover(bookID:)` and the listed-item cover loader
  (`AppState.swift` around line 650); `state.librarySelection`; `state.openItem(_:)`;
  `BookActionsMenu(bookIDs:)`; and the table's context menu for listed items in `LibraryView.swift` (reuse it: move
  the menu into a shared view rather than duplicate it).
- Produces:
  - `struct LibraryGrid: View`, `init(shelves: LibraryShelves, settings: Binding<LibraryViewSettings>)`. It shows
    a `ScrollView` with a `LazyVGrid` (`.adaptive(minimum: coverWidth)`) per non-empty shelf. The Apple Books shelf
    has a header with its count and a collapse chevron, bound to `settings.appleShelfCollapsed`.
  - `struct CoverCard: View`, showing:
    - the cover at 2:3 and `coverWidth` wide;
    - badges in the corners: render at bottom-trailing, reading at top-leading, availability or download at
      top-trailing;
    - the title (2 lines) and the author (1 line);
    - a selection ring when selected;
    - `.accessibilityLabel(badges.accessibilityLabel)`.

- [ ] **Step 1: Build the views.**
  - A click uses `LibraryGridSelection.click` with `NSEvent.modifierFlags` mapped to `ClickModifiers`.
  - The `order` is `shelves.ordered`, minus the Apple Books shelf when it's collapsed.
  - A double-click calls `state.openItem`.
  - Covers load in `.task` on appear, through the existing loaders.

- [ ] **Step 2: Hook it in temporarily.** Wire it behind `settings.mode == .grid` in `LibraryView` so it can be seen,
  in the smallest way: Task 3 replaces the chrome.

- [ ] **Step 3: Check it in a snapshot.** Build, then run `apps/Lectern/.build/debug/Lectern --demo --snapshot <scratch
  dir>`. The library shot must show both shelves with readable covers. Look at the PNG.

- [ ] **Step 4: Commit** with the message "Library grid: shelves and cover cards". Run the whole Swift suite first.

### Task 3: Library page chrome and remembered settings

**Files:**
- Modify: `apps/Lectern/Sources/LecternKit/Studio/LibraryView.swift`, `apps/Lectern/Sources/LecternKit/AppState.swift`
- Test: `apps/Lectern/Tests/LecternKitTests/LibraryGridModelTests.swift` (add to it)

**Interfaces:**
- Consumes: Task 1's types and Task 2's `LibraryGrid`.
- Produces:
  - `AppState.libraryCollection: LibraryCollection` (default `.all`) and `AppState.libraryView:
    LibraryViewSettings`, loaded once from the app's defaults. `libraryQuery` becomes
    `libraryCollection.query(base:)`, with the search and the sort from the toolbar.
  - `AppState.selectCollection(_:)`, which sets the collection, opens the Library page and drops selected keys that
    the collection hides (Review focus 4).

- [ ] **Step 1: Write the failing tests:**
  - `selectCollectionDropsHiddenSelection`;
  - `settingsChangesPersist`: changing `libraryView` saves to the injected defaults (`withTestDefaults`);
  - `offlineCollectionsCountStoredOnly`: with `isOffline` and a stored set, every collection's rows are a subset of
    the stored books.

- [ ] **Step 2: Watch them fail,** then implement.
  - Remove the filter bar.
  - Toolbar: `.searchable` for the title or author, a Grid/List picker, the Sort menu, a cover-size slider (grid
    only), Group by Status (list only), and Import.
  - The action bar shows only when the selection isn't empty.
  - The header shows the collection's title and count.
  - The empty and no-match states stay, with "Show All Books" resetting the collection to `.all`.

- [ ] **Step 3: Check it.** Run the whole Swift suite, then a demo snapshot: the grid and the list both render.

- [ ] **Step 4: Commit** with the message "Library: toolbar search, grid/list, sort and cover size; filters move to
  collections".

### Task 4: Sidebar collections

**Files:**
- Modify: `apps/Lectern/Sources/LecternKit/Studio/LibrarySidebar.swift`, and `StudioWindow.swift` if it routes
  `SidebarItem`.
- Test: `LibraryGridModelTests.swift` (counts)

**Interfaces:**
- Consumes: `LibraryCollection.list`, `AppState.selectCollection`, and `LibraryModel.tagCounts`.
- Produces:
  - `SidebarItem.collection(LibraryCollection)`; "Library" maps to `.collection(.all)`.
  - `static func LibraryCollection.counts(rows: [LibraryRow], query base: LibraryQuery) -> [LibraryCollection:
    Int]`, in the model.

- [ ] **Step 1: Write the failing test** `collectionCountsMatchFilters`: each count equals the number of rows
  `LibraryModel.rows` returns for that collection's query.

- [ ] **Step 2: Implement it.** Under the Library row, a "Library" section shows the collections with counts and
  icons, then a "Tags" section with one row per tag. Selecting one calls `selectCollection`. The existing Books
  section is unchanged. The page's selection binding maps `.library` to the selected collection.

- [ ] **Step 3: Run the suite, then commit** with the message "Sidebar: library collections and tags".

### Task 5: Docs, demo data and screenshots

**Files:**
- Modify:
  - `apps/Lectern/Sources/LecternKit/PreviewData.swift`: enough listed Apple Books titles, with covers, to fill a row
    of the second shelf;
  - `apps/Lectern/Sources/Lectern/Snapshot.swift`: grid, list, the "In Apple Books" collection, and a selection;
  - `docs/AUDIOBOOKS.md`: the Library section;
  - `README.md`, if it describes the Library;
  - `PROJECT.md`: the new files;
  - `docs/BACKLOG.md`: remove the Library entry, which is now the spec, and update "Paused work", since the remote
    client merged in #20;
  - `results/app/`.

- [ ] **Step 1: Update the demo data and snapshots.** Regenerate, then:
  - move the superseded `studio-library*.png` into `results/app/_archive/pre-library-grid/`;
  - copy the new set in;
  - run `scripts/readme-images.sh`;
  - look at every new PNG.
- [ ] **Step 2: Update the docs** listed above.
- [ ] **Step 3: Run both suites:** `uv run --offline pytest -q` and `swift test --package-path apps/Lectern`. Check
  `~/Library/Preferences` for test files.
- [ ] **Step 4: Commit** with the message "Library grid: docs, demo data and screenshots".
