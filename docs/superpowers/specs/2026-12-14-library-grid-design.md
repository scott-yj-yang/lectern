# Library as a cover grid (like the Books app): design

**Date:** 2026-12-14. **Status:** approved by the owner ("go with B and start"). **Backlog entry:** `docs/BACKLOG.md`
("Library: a cover grid like the Books app"). This doc replaces that entry.

## Why

The owner finds it hard to find a book in the Studio's Library. Today it is a table: a 24-pt cover per row and seven
columns. Above the table sit a search field, four filter menus, Sort, Group by Status and an action bar. The owner
asked for it to look and work more like the Books app on macOS.

What the data shows: the owner's library has **55 entries, but only 12 are books in the Studio**. The other 43 are
Apple Books titles that were never imported. About four rows in five are books that can't be played or rendered
yet, and their tiny covers bury the books the owner is looking for.

## Goals

- Recognize a book by its cover at a glance, and find any of the owner's 12 Studio books without scrolling.
- Keep the Apple Books titles reachable (to import one), but out of the way.
- Fewer controls above the books.
- Nothing the table does today is lost: bulk status, tags, adding to the queue, opening, showing in Finder,
  removing and deleting all stay.

**Non-goals:**
- Changing the service or the `/studio` contract (the app already has all the data).
- Changing the Home or Rendering pages.
- A Books-style "store".
- Type-to-select in the grid (search covers it; see "Builder's calls").

**Anti-goals:**
- A grid that is slower than the table.
- Losing the bulk actions.
- Hiding the render state that makes this a Studio, not a reader.

## Approaches considered

| | What | Trade-off |
|---|---|---|
| A | One grid for everything; Apple Books titles dimmed with a badge | Closest to Books' "All", but you scroll past 43 dimmed covers to reach 12 books |
| **B (chosen)** | **Two shelves on one page: "In the Studio" (the owner's books, big covers) above a collapsible "In Apple Books" shelf; search covers both** | Your books first, everything visible, nothing to hunt for |
| C | Studio books only in the grid; Apple Books titles in their own sidebar group | The cleanest grid, but importing a new book is one more click away |

**The owner picked B.**

## The design

### 1. Grid is the default view; List is today's table

- A Grid/List switch sits in the toolbar. List is the existing table, unchanged; it suits bulk work and render
  details.
- Grid shows the two shelves:
  - **In the Studio:** imported books, sorted by the current sort.
  - **In Apple Books:** listed items not yet imported. The shelf header shows the count and can be collapsed, and
    the app remembers whether it was. When it is the only shelf showing, it is always open: collapsed, the page
    would be a header and nothing else.
  - A shelf with nothing in it isn't shown.
  - When a collection (below) only has items for one shelf, only that shelf shows.

### 2. A cover card per book

- **The cover**, at a 2:3 aspect ratio. A book without a cover image keeps today's generated `BookCover`.
- **Under the cover:** the title (up to 2 lines), then the author (1 line).
- **On the cover**, small badges in the corners:
  - **Render state** (Studio books), from `LibraryStatus`:
    - rendering with its %, paused;
    - queued with its position;
    - needs attention;
    - partly rendered as n/m;
    - done;
    - tuning.
    - "Not started" gets no badge.
  - **Reading status:** an icon for To read, Reading, Finished or Abandoned; nothing when there is no status.
  - **Apple Books titles** show their availability when it isn't plain "in Apple Books": In iCloud, or Protected.
  - **When the app is remote,** the offline-download badge (`downloadBadges`) is shown too.
- **Selecting:** a click selects, ⌘-click toggles, ⇧-click selects a range in display order. The selection is the
  same `librarySelection` the table uses, so switching views keeps it.
- **Keyboard,** like List view and Finder's icon view, once a click has put the covers in focus:
  - the arrow keys move the selection between covers as they are laid out: left and right through the display
    order, up and down by one row (the column count is the grid's current one; each shelf starts a row);
  - ⇧ plus an arrow key extends the selection from the anchor, as ⇧-click does;
  - ⌘A selects every cover shown (only while the covers have focus and no text is being edited in their window, so
    the search field keeps ⌘A for its own text); Return opens the selected book when exactly one is selected; Escape clears the
    selection;
  - the row moved to scrolls into view.

  The moves are `LibraryGridSelection` functions over the visible order and the column count; the view only maps
  keys to them. (The backlog entry this spec replaced asked for a grid that works from the keyboard; the first
  version of this spec left it out.)
- **Opening:** a double-click opens the book; an Apple Books title is imported first, as today.
- **A right-click menu** has the same actions the table offers for that kind of item.
- **VoiceOver:** each card reads "title, author, render state, reading status".

### 3. Sidebar collections replace the filter menus

Under **Library**, the sidebar lists collections, each with a count. In order:
1. All Books
2. To Read
3. Reading
4. Finished
5. In the Queue (rendering or queued)
6. Needs Attention
7. Done
8. In Apple Books
9. Downloaded, shown only when the app is remote

Offline (remote, not reachable), the covers show no render state, so In the Queue, Needs Attention and Done leave the
sidebar; if one of them was showing, the Library shows All Books.

Then the owner's **tags**, one row each, under a "Tags" heading.

Selecting a collection opens the Library page filtered to it. "Library" itself is All Books. The sidebar's existing
**Books** section (the books being read or rendered) stays as it is.

The filter row (Reading, Tags, Source, Show and Group by Status) leaves the page. Group by Status stays in List view
only, as a toolbar toggle.

### 4. Less chrome

- **The toolbar holds:**
  - search (title or author, as today; it covers both shelves);
  - the Grid/List switch;
  - the Sort menu (the existing `LibrarySort`);
  - a cover-size slider (grid only);
  - Import.
- **The action bar** appears only when something is selected.
- **The header line** says what's showing: the collection's name and its count.

### 5. Remembered between launches

The app remembers:
- the view (Grid or List);
- the sort;
- the cover size;
- whether the Apple Books shelf is collapsed.

These are stored in the app's own defaults, injected the same way `ReaderModel` and `ConnectionSettings` do it, so
tests use `withTestDefaults`. The selected collection is not remembered: the Library opens on All Books.

## Constraints

- **Logic in testable types in `LecternKit`**, with Swift Testing tests: collections → query, shelves, badges,
  range selection, settings load and save. The views stay thin.
- **No service change.** No new `/studio` field.
- **Offline (remote, not reachable):** the grid shows the stored books only, as the table does today, and the
  collections made of render states leave the sidebar (section 3).
- **Screenshots:** regenerate with `--demo --snapshot`, archive the superseded `studio-library-*` images in
  `results/app/_archive/`, then run `scripts/readme-images.sh`. Window snapshots can't draw the sidebar: collections
  are checked by model tests and a snapshot of the filtered page.
- **Performance:** a lazy stack of rows (`LazyVStack`, each row as many covers as the grid's columns), with covers
  loaded as cards appear (today's `loadCover` path). It started as `LazyVGrid`s, one per shelf. In one snapshot run, an arrow
  key didn't scroll to a cover such a nested grid hadn't drawn yet, while the stack's rows can be scrolled to.
  Hypothesis: the nested lazy grids hadn't made the undrawn cover's id known to the scroll view. Not isolated further. Hypothesis: 55 items
  is far below any problem. The demo data gets enough Apple Books titles to fill both shelves; anything slow shows up
  there.

## Builder's calls

These were left to the builder and decided here:
- **No type-to-select in the grid,** because search already finds a book by its first letters.
- **The collection isn't remembered,** because opening on All Books is predictable.
- **Cover size runs from 110 to 220 pt wide;** the default is 150.
- **The sidebar's existing Books section stays unchanged.**
