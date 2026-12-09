# Apple Books discovery, reading status and tags — design

Date: 2026-12-08. Approach chosen by Scott (B: list, import on open). Details below are Claude's calls
unless marked as Scott's; Scott can revise any of them.

## Intent

Scott keeps his books in Apple Books, which syncs them through iCloud. He wants Lectern to find those
books on its own, so any of them is one click from reading along or rendering, without dragging
files in. The library may grow large, so Lectern must stay light: a thin listing, not a copy.

He also wants to sort his reading. Discovered books are tagged as auto-discovered, and every book
carries a reading status (to read, reading, finished, abandoned) and his own tags, so he can find,
filter and manage them apart from the books he imported by hand.

## What exists (measured on this Mac, 2026-12-08)

- **Apple Books' iCloud library:** `~/Library/Mobile Documents/iCloud~com~apple~iBooks/Documents/`.
  - 50 top-level entries: 47 EPUBs stored as folders (`Title.epub/`), 2 PDFs and a `.DS_Store`. 413 MB in all.
  - Names are titles, not ids.
  - No `.icloud` placeholders today. With "Optimize Mac Storage" a book becomes `.Title.epub.icloud`, a small
    binary plist (`NSURLNameKey`, `NSURLFileSizeKey`) until it is downloaded.
- **Book metadata:** every EPUB folder has `META-INF/container.xml` and an OPF with `unique-identifier`.
  - 27 of 47 also have `iTunesMetadata.plist`.
  - 2 have `encryption.xml`, for Adobe font obfuscation of `.otf` files only: readable.
  - None have FairPlay (`sinf.xml`).
- **Lectern import:** Lectern already imports EPUB folders (`ingest.pack_epub_folder` packs them
  deterministically; `Store.import_book`).
  - Book ids are the sha256 of the packed file.
  - Each book's `meta.status` (new, tuning, rendering, done) describes *rendering*, not reading.
  - Nothing records reading status or tags.
- **The app:**
  - The Library page (`LibraryView`, `LibraryModel`) has search, a render-status filter and sort.
  - The sidebar's Books section lists every book.

## Goals

1. Lectern lists every book in the Apple Books folder, kept up to date without user action.
2. Opening a listed book imports it on the spot and opens it. Nothing is imported before that.
3. Discovered books carry an "Auto-discovered" tag (Scott's word) that cannot be lost.
4. Every library item has at most one reading status (To read, Reading, Finished, Abandoned) and any
   number of user tags. Items can be changed one at a time or several at once.
5. The Library filters, sorts and groups by status, tag and source, and scales to hundreds of books.

## Non-goals

- Syncing status or tags back to Apple Books, or reading Apple Books' own collections and progress.
  Those live in Apple Books' private database under `~/Library/Containers/com.apple.iBooksX`, which
  macOS guards as another app's data.
- Watching the folder with FSEvents. A periodic scan is enough.
- CLI/MCP commands for this. They are a follow-up once the `feature/agent-cli` branch has merged.

## Anti-goals (a failure even if it works)

- Writing, renaming or deleting anything in the Apple Books folder. Lectern only reads it.
- Copying or importing books in bulk. A scan never packs or hashes a book.
- A scan that blocks the service's start, or slows the Zotero lane or a render.
- Titles, authors or file paths in logs (CLAUDE.md invariant 4): counts and ids only.

## Approaches

- **A. Auto-import everything.** Each book would be ready at once, with chapters, cover and word counts.
  The cost is copying the whole library (413 MB today, growing) and processing it once. Every book
  would become a full Lectern book whether or not Scott ever opens it.
- **B. List, import on open** (chosen by Scott). A scan reads only each book's small metadata files.
  Opening a book imports it in a second or two. The library can grow without Lectern growing with it.
  The cost is code that handles two kinds of library item: listed and imported.

## Design

### 1. Discovery (service, new `src/lectern/studio/discover.py`)

- **Settings** (`[studio]`, editable in the app):
  - `discover_apple_books = true`;
  - `apple_books_dir = "~/Library/Mobile Documents/iCloud~com~apple~iBooks/Documents"`;
  - `discover_interval_s = 300`.
- **When it scans:** in a background thread of its own, after startup (never blocking it), every
  `discover_interval_s`, and on demand. It never shares the job worker's thread and touches no model.
- **What a scan reads,** for each top-level entry (hidden files skipped, except `.X.icloud` placeholders):
  - **EPUB folder or `.epub` file:** the OPF (`dc:title`, `dc:creator`, `dc:language`, the cover's manifest
    href). The title shown is `iTunesMetadata.plist`'s itemName/artistName when present (Apple Books' own
    names), else the OPF's. The OPF title and author are kept for matching. Also `META-INF/encryption.xml` and
    `sinf.xml`: a book whose *content documents* are encrypted is `protected`; font obfuscation is not.
  - **`.pdf`:** title from the file name, with no parsing.
  - **`.X.epub.icloud` / `.X.pdf.icloud`:** name and size from the plist; availability `in_icloud`.
  - **Anything unreadable:** availability `unreadable`, with no detail that contains text.
- **Incremental:** an entry whose OPF/file `(mtime_ns, size)` is unchanged since the last scan is not
  re-parsed. An unchanged scan of 1,000 entries should take well under a few seconds; a test gives a
  bound on file reads.
- **Identity:** entry id `d_` + the first 10 hex of the sha256 of the entry's relative name, normalized so
  `.X.epub.icloud` and `X.epub` give the same id. A rename shows up as a new entry plus a missing one.
  Carrying status across renames by OPF identifier is left to the builder (nice to have).
- **Index:** `studio/discovery.json` (0600) holds:
  - `scanned_at` and `scan_error`;
  - `entries` per id: `name`, `kind` (`epub_folder|epub|pdf`), `title`, `author`, `opf_title`,
    `opf_author`, `language`, `cover_href`, `availability` (`available|in_icloud|protected|unreadable|missing`),
    `first_seen`, `last_seen`, `book_id`, `link` (`opened` when Lectern imported it from this entry, `matched`
    when it was already in the library) and `removed`.
- **Covers are not copied.** The cover endpoint reads the image straight from the Apple Books folder.
- **Missing entries:** an entry not found by a scan becomes `missing`. It is kept while it has a `book_id`,
  a status or tags (shown as "No longer in Apple Books"); otherwise it is dropped.
- **Already-imported books** (no packing or hashing, in keeping with the anti-goal): an entry is linked to a
  library book (`link: matched`) when the book's `meta.source_name` equals the entry's name. Folder imports
  record the folder's name there. Failing that, it is linked when the normalized OPF title and author match
  exactly one book. An entry that matches nothing stays listed. If it is the same book after all, opening
  it resolves that: the import packs it, finds the existing book id (`import_book` is idempotent), returns
  that book and links the entry.
- **Permissions:** if listing the folder fails (e.g. PermissionError under macOS privacy rules), the scan
  stores `scan_error` and the app shows it in Settings with what to do. Imports of folders from Apple
  Books have worked through the service before; the builder verifies this live after deploy.

### 2. Import on open

- One app entry point, `ensureImported(item) -> bookID`, used by every way of opening a listed book:
  click, Read, Render, Tune.
- `POST /studio/discovered/{id}/import` calls `Store.import_book` on the entry's path and returns the
  book (the existing book JSON).
  - It is idempotent: the same content gives the same book id.
  - It sets `book_id` on the entry and moves the entry's status and tags to the book (see 3).
- An `in_icloud` entry answers 409 with `reason: "in_icloud"`. The app asks macOS to download it
  (`FileManager.startDownloadingUbiquitousItem(at:)`, or `brctl download`: builder's call), shows
  "Downloading from iCloud…", rescans that entry until it is `available`, then imports.
- `protected`, `unreadable` and `missing` entries answer 422 with a plain reason. The app shows it; there is
  no import.

### 3. Reading status and tags

- **Store:** `studio/library.json` (0600): `items[key] = {status, tags, updated_at}`. `key` is a book id
  (`b_…`) or a listed entry id (`d_…`).
  - On import, the `d_` record merges into the book's: the book's status wins if set, and the tags are
    unioned.
  - Deleting a book drops its record. Its discovered entry, if any, stays listed with the `d_` record
    restored from the merge if the builder keeps it; simplest is the entry stays listed without status.
- **Status:** `to_read | reading | finished | abandoned`, or none ("No status"). One per item.
- **Tags:** user strings, trimmed, unique case-insensitively, ≤ 40 characters, ≤ 20 per item. The tag list
  is the union over items. Renaming and deleting a tag applies across all items.
- **"Auto-discovered":** true for listed entries and for books Lectern imported from an entry
  (`link: opened`). Books Scott imported by hand stay "Imported" even when matched to an Apple Books entry;
  their page notes "Also in Apple Books". The link kind is stored, so this rule can change later without
  losing information. The tag is shown as a fixed chip, is filterable, and is never stored as a tag or
  removable. The Source filter's "Imported" means imported by hand; "Apple Books" means auto-discovered.
- **Automatic change, the only one:** when playback starts in the Read tab for an item with no status or
  To read, its status becomes Reading.

### 4. API (all under `/studio`, local-only, token as today)

| Method and path | Does |
|---|---|
| `GET /library` | `{scanned_at, scan_error, discover_enabled, items: [...]}`: imported books and listed entries in one list (removed entries left out) |
| `PATCH /library/{key}` | `{status?: str\|null, tags?: [str]}` |
| `POST /library/batch` | `{keys, status?, add_tags?, remove_tags?}` |
| `POST /library/tags/rename` | `{from, to}` (merges if `to` exists) |
| `DELETE /library/tags/{name}` | removes the tag everywhere |
| `POST /discovery/scan` | scans now; returns counts when done |
| `GET /discovered/{id}/cover` | the cover image, read from Apple Books |
| `POST /discovered/{id}/import` | imports and returns the book |
| `DELETE /discovered/{id}` | Remove: hidden from the library, and scans don't bring it back |
| `POST /discovered/unhide` | shows all removed entries again |

- Items from `GET /library` carry:
  - `key`, `kind` (`book|discovered`), `book_id`, `title`, `author`, `has_cover`, `cover_url`;
  - `status`, `tags`, `auto_discovered` (bool), `availability`;
  - `added_at` (books) or `first_seen` (entries), `last_opened_at` if known, and `render_status` (books:
    the existing `meta.status`).
- The settings keys go through the existing settings endpoint.
- Contract on both sides: pytest API tests, plus Swift models with lenient decoding and JSON fixtures.

### 5. App

- **Library page:**
  - **Filters:** status (All · To read · Reading · Finished · Abandoned · No status), tags (multi-select,
    including Auto-discovered), and source (All · Imported · Apple Books).
  - **Sort:** title, author, recently added, recently opened.
  - **Group by status:** a toggle.
  - **Rows:** cover, title, author, status, tag chips, an availability note ("In iCloud", "No longer in
    Apple Books", "Protected"), and the render status for imported books.
  - **Changing several at once:** multi-select, with toolbar and context menu commands: Set Status ▸, Tags ▸
    (checkmarks, New Tag…, Manage Tags…), and Remove (listed: hide; imported: the existing delete flow).
  - **Opening a listed book:** shows "Preparing…", then the book's page.
- **Book page:** a status picker and a tag editor in the header.
- **Sidebar:** the Books section lists imported books (by hand or opened from Apple Books) except Finished
  and Abandoned, plus any book rendering or queued. Listed books that have never been opened appear only on
  the Library page, so a large Apple Books library never fills the sidebar. Today's books all stay. No
  status is seeded: the playback rule is the only automatic change.
- **Settings, an "Apple Books" group:**
  - the discovery toggle and folder (Choose…);
  - Scan Now, with the last scan time and count;
  - the scan error, if any;
  - "Removed books: N — Show Again".
- **Logic lives in tested `LecternKit` types:** filtering, sorting, grouping, batch edits, `ensureImported`
  state.

### 6. Privacy and safety

- The Apple Books folder is read-only to Lectern. A test asserts that a scan and an import leave the
  folder's files, sizes and mtimes unchanged.
- Logs carry counts and ids only, with no titles, authors or paths.
- New files are 0600. The endpoints are local-only like the rest of `/studio`.

## Constraints for the build

- No changes to `runtime.py` or `studio/jobs.py`, and no new dependencies.
- Hermetic tests:
  - tmp folders built with `tests/studio/conftest.py`'s `make_epub_folder`;
  - a fake placeholder plist, a PDF, a content-encrypted EPUB, and `iTunesMetadata.plist`.
- Branches in flight: `feature/live-reading` (Reader*), `feature/agent-cli` (cli.py, docs/AGENTS.md) and
  `docs/site` (site/).
  - Stay out of their files.
  - The one expected overlap is the hook that marks Reading when playback starts. Keep it to a single
    call into a `LibraryModel` function from the reader's play entry point, and resolve it at merge.

## Left to the builder

- Exact layouts, chip styles and sort names.
- The scan thread's details.
- Which iCloud download mechanism to use.
- Whether to carry status across renames.
- Whether the Home page shows Reading books.

## Decisions made in the build (2026-12-09)

Calls the spec left open, and the few places the build went past it. Each can be revised.

- **Tag filters match all selected tags** (AND), case-insensitively; *Auto-discovered* is one of the choices.
- **`last_opened_at`** is stamped when the app opens a book (`PATCH /studio/library/{key}` with `{"opened": true}`),
  quietly, from `open(bookID:tab:)`. It feeds the *Recently Opened* sort.
- **Evicted books are "dataless", not placeholders (measured 2026-12-09, read-only, counts only):** of the 49 entries
  on this Mac, 2 PDFs are flagged `SF_DATALESS` (the name stays; reading the file would make macOS download it) and
  there are no `.X.icloud` placeholders. So a scan checks `lstat` flags first: an evicted file, folder, or package
  file is listed *In iCloud* without being read, and a stamp records the flag, so a download (same mtime and size)
  is noticed. The `.icloud` placeholder path stays for older systems. The same scan, run read-only on the real folder:
  47 EPUB folders available, 2 PDFs in iCloud, 0 protected; first scan 0.065 s (170 small file reads), unchanged
  rescan 0.005 s (no reads).
- **iCloud download:** `FileManager.startDownloadingUbiquitousItem(at:)`, falling back to `/usr/bin/brctl download`;
  the app then scans every 2 s for up to 5 minutes. Not exercised live (it would download a book on this Mac).
  A folder that still holds `.icloud` files inside it (half downloaded) also answers 409 `in_icloud`
  (`ingest.InICloudError`), so the same download-and-wait path covers it.
- **Status is not carried across renames:** a renamed book in Apple Books is a new entry plus a missing one.
- **The Home page is unchanged** (no Reading shelf).
- **A placeholder whose plist can't be read** is still listed as *In iCloud* (its file name says so), with no size.
  A folder that can't be listed for another reason gives `scan_error.code = "unreadable"`; the previous entries stay.
- **Linking** compares names in NFC and titles/authors with NFKC + casefold + collapsed spaces; a book whose author
  is "Unknown author" matches an entry without one. A change sent to a `d_` key whose entry became a book applies to
  the book.
- **The scan is cheap to repeat:** an entry is re-read only when its package file's (or file's) mtime/size, or its
  `iTunesMetadata.plist`'s mtime, changes; a failed read leaves no stamp, so the next scan tries again. The book list
  the scan links against is read from each `book.json` and cached by mtime. `GET /library` never waits for a scan.
- **Settings:** a discovery setting wakes the scanner only when its value changes (the app sends every setting back
  on each save). `apple_books_dir` must be inside the home folder, like `output_dir`.
- **App copy beyond the fixed list:** the reading filter is labelled *Reading* (its column's name, so it isn't confused
  with the render *Status* column); sorts are *Recently Added*, *Recently Opened*, *Title*, *Author*, *Render Status*;
  an unopened listed book's status cell says *In Apple Books*; an unreadable one says *Can't be read*; a book opened
  from Apple Books says *From Apple Books* in its page's subtitle (matched ones: *Also in Apple Books*).
- **Sidebar:** the Library badge counts books plus listed books.
- **Keeping the app's list current:** the Library page fetches `/studio/library` again when its copy is over a
  minute old (checked every 30 s while the page shows), so books the service's own scans find appear without a
  relaunch. A scan that links a listed entry to a book (the same book, imported by hand) moves the entry's status and
  tags to the book, as opening it does.
- **Tests:** a conftest tripwire refuses to list any folder named `iCloud~com~apple~iBooks`, so no test can read the
  real library.
