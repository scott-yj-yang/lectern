# Notice iCloud downloads within seconds: design

Status: approved by the owner on 2026-12-15 ("yes" to the design below). A small change.

## Why

The owner opened a book in Apple Books that Lectern listed as *In iCloud*. The book downloaded, but Lectern kept
showing *In iCloud*.

Measured: the book's files finished downloading at 09:17:30. The service's last scan had run at 09:17:15 and
correctly saw them still in iCloud (`studio/discovery.json`, file ctimes, `lectern.log`). The next scan was due at
09:22.

Two waits add up:
- the service rescans the Apple Books folder every `discover_interval_s` (300 s);
- the Library page re-fetches `/studio/library` only when its copy is older than 60 s, checking every 30 s.

Opening an iCloud book from inside Lectern is already fast: `DiscoveredImporter` asks for a scan every 2 s. The slow
case is a download that starts outside Lectern.

## Goal

A book listed as in iCloud that finishes downloading by any route shows as available in the Library within about
10 seconds.

**Non-goals:**
- New books added to Apple Books still appear at the next full scan.
- No change to the import path.

**Anti-goals:**
- Starting an iCloud download by checking (reading an evicted file downloads it).
- Writing the index or a log line every few seconds.
- A new dependency.

## Approaches

1. **Chosen: a quick check of the in-iCloud entries only.** Between full scans, every `discover_quick_check_s`
   (5 s), the discovery thread lists the folder and re-checks each entry the index lists as in iCloud. It uses the
   scan's own `_parse`, whose reads are guarded, so a file still in iCloud is never read. When one would now be
   listed differently, it runs `scan_now()` at once.
   - Cost: one `readdir` and one `lstat` or two per in-iCloud entry. A full scan took 0.03–0.05 s for 58 entries
     (`lectern.log`, 2026-12-15).
   - Nothing is written or logged unless a full scan runs.
2. **Rejected: an FSEvents folder watcher.** It needs a new package (a download), and that FSEvents reports iCloud
   materializing a file is unverified.
3. **Rejected: a shorter full-scan interval.** It rewrites `discovery.json` and logs a line every few seconds,
   forever: 5 of the owner's 7 in-iCloud entries stay in iCloud.

## Design

- **Service (`src/lectern/studio/discover.py`):**
  - `downloads_landed(folder, index, read=_read) -> bool`: True when an entry the index lists as `in_icloud` (and
    not removed) is now present under a non-placeholder name and `_parse` would list it as anything but
    `in_icloud`. A placeholder still listed is still in iCloud: it is not read.
  - `Discovery._run` waits for the next full scan in steps of `quick_interval()`. After each step, if discovery is
    enabled and `downloads_landed` on the stored index, it scans at once. The index is read without the lock: the
    file is replaced atomically and the check writes nothing. `wake()` and `stop()` still end the wait at once.
  - `quick_interval()` = `max(0.5, discover_quick_check_s)`, default 5 (`config.py`). It is not exposed in
    `/studio/settings`: no contract change.
  - A failed check is logged by exception type only and never ends discovery.
- **App (`LecternKit`):**
  - `LibraryInfo.refreshPace` gives the Library page's loop its timing:
    - `(maxAge: 5, every: 5)` while any listed item (`isListed`) is `.inIcloud`. An imported book whose Apple Books
      copy went back to iCloud doesn't count: it is already here;
    - else today's `(maxAge: 60, every: 30)`.

    `LibraryView` uses it.
  - `refreshLibrary` doesn't rewrite the stored offline library (about 25 KB) when the answer equals the last one it
    saved, and doesn't reassign `libraryInfo` when unchanged. It still marks the copy fresh.
  - Over a remote connection the same applies: a 25 KB fetch every 5 s (measured locally: 24,815 bytes, 15 ms).
- **Docs:** `docs/AUDIOBOOKS.md` says a book downloaded from iCloud anywhere shows as available within seconds.

## Left to the builder

The exact test names. Whether the quick check reuses `_listing` as is (it should: placeholders and real files
already resolve to one entry id).
