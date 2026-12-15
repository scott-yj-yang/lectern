# Notice iCloud downloads within seconds: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** a book listed as in iCloud that finishes downloading by any route shows as available in the Library within
about 10 s.

**Architecture:**
- **Service:** the discovery thread re-checks only the in-iCloud entries every 5 s, with the scan's own guarded
  `_parse`, and runs a full scan at once when one landed.
- **App:** the Library page re-fetches every 5 s while it lists an in-iCloud book.

**Tech Stack:** Python 3.12 (pytest), Swift 6 / SwiftUI (Swift Testing).

**Spec:** `docs/superpowers/specs/2026-12-15-icloud-quick-check-design.md`

## Global Constraints

- Never read a file that is still in iCloud (dataless), and never read a `.X.epub.icloud` placeholder in the quick check.
- No write to `discovery.json` and no log line unless a full scan runs. Logs carry counts and exception types only.
- No new dependency. No `/studio` contract change.
- `discover_quick_check_s` defaults to 5, and is clamped to at least 0.5.
- The app's pace: `(maxAge: 5, every: 5)` while any item is `.inIcloud`; otherwise `(maxAge: 60, every: 30)`.

## Review Focus

1. A book that stays in iCloud forever (5 of the owner's do): the quick check returns False every time, so there is
   no scan or write every 5 s. → Task 1 test `test_a_book_still_in_icloud_does_not_count_as_landed`.
2. A placeholder still in the folder is not read. → the same test uses a placeholder with a `read` that records.
3. A partial download (the container is downloaded, the OPF still dataless) has not landed. → Task 1
   `test_a_partly_downloaded_folder_has_not_landed`.
4. A hidden (removed) in-iCloud entry is ignored, and a folder that can't be listed returns False without raising.
   → Task 1 `test_removed_entries_and_an_unlistable_folder_do_not_count`.
5. `stop()` and `wake()` still end the wait at once during the quick steps. → the existing runner tests, plus Task 1
   `test_the_thread_scans_soon_after_a_download_lands` stops cleanly.

---

### Task 1: Service quick check

**Files:**
- Modify: `src/lectern/studio/discover.py` (new `downloads_landed`; `Discovery.quick_interval`,
  `Discovery.check_downloads`, `Discovery._run`)
- Modify: `src/lectern/config.py` (the default `discover_quick_check_s = 5`) and `config/lectern.toml` (a commented
  line next to `discover_interval_s`, if that key appears there)
- Test: `tests/studio/test_discover.py`

**Interfaces:**
- Produces:
  - `downloads_landed(folder: Path, index: dict, read=_read) -> bool`
  - `Discovery.quick_interval() -> float`
  - `Discovery.check_downloads() -> bool`

- [ ] **Step 1: Write the failing tests** (with the existing `_evict` and `make_*` helpers):
  - `test_a_downloaded_book_counts_as_landed`:
    - evict `Paper.pdf` and an epub folder's OPF, then `idx = _scan(ab)`;
    - expect `downloads_landed(ab, idx) is False`;
    - clear the eviction set and expect `True`.
  - `test_a_book_still_in_icloud_does_not_count_as_landed`:
    - use a placeholder `Cloud.epub` and an evicted PDF, with a recording `read`;
    - expect `downloads_landed(ab, idx, read=rec) is False`;
    - expect the placeholder's path not to be in what was read.
  - `test_a_partly_downloaded_folder_has_not_landed`:
    - evict the OPF only, scan, and expect False;
    - clear it and expect True.
  - `test_removed_entries_and_an_unlistable_folder_do_not_count`:
    - set an in-iCloud entry's `removed` to True, then clear the eviction, and expect False;
    - `downloads_landed(tmp_path / "nope", idx)` is False.
  - `test_the_thread_scans_soon_after_a_download_lands`:
    - set up `_discovery` with `discover_interval_s: 300` and `discover_quick_check_s: 0.5`, and evict a PDF;
    - `start()`, then wait until the index shows the entry `in_icloud`;
    - clear the eviction;
    - within 3 s the index shows it `available`;
    - `stop()` returns within 1 s.
- [ ] **Step 2: Run them and watch them fail**: `uv run --offline pytest -q tests/studio/test_discover.py` fails with
  an ImportError (or a NameError) for `downloads_landed`.
- [ ] **Step 3: Implement.**
  - `downloads_landed`:
    - list the folder with `_listing(folder)` and return False on OSError;
    - for each `(name, kind, path)` whose `entry_id(name)` is in the index as `in_icloud` and not removed, and whose
      kind is not `"placeholder"`: if `_parse(path, name, kind, read)["availability"] != "in_icloud"`, return True;
    - otherwise return False.
  - `quick_interval`: `max(0.5, float(studio.get("discover_quick_check_s", 5) or 5))`.
  - `check_downloads`: under `self._lock`, `downloads_landed(self.folder(), self._load())`.
  - `_run`:
    - after each scan, wait until `interval()` has passed, in steps of `min(quick_interval(), time left)`;
    - a set `_wake` ends the wait (clear it);
    - after each step, if `enabled()` and `check_downloads()`, end the wait;
    - an exception in the check is logged as `discovery download check failed: <type>` and the wait goes on.
- [ ] **Step 4: Run them and watch them pass**: `uv run --offline pytest -q tests/studio/test_discover.py`, then the
  whole suite with `uv run --offline pytest -q`.
- [ ] **Step 5: Commit** "Discovery: notice a book downloaded from iCloud within seconds".

### Task 2: App refresh pace and docs

**Files:**
- Modify: `apps/Lectern/Sources/LecternKit/Models.swift` (an extension on `LibraryInfo`)
- Modify: `apps/Lectern/Sources/LecternKit/Studio/LibraryView.swift:85-91` (the refresh loop)
- Modify: `docs/AUDIOBOOKS.md` (the Apple Books rescan sentence)
- Test: `apps/Lectern/Tests/LecternKitTests/LibraryGridModelTests.swift` (or the suite that already tests `LibraryInfo`)

**Interfaces:**
- Produces: `public static func refreshPace(_ info: LibraryInfo?) -> (maxAge: Double, every: Double)` on `LibraryInfo`.

- [ ] **Step 1: Write the failing test** `aBookInICloudMakesTheLibraryRefreshOften`:
  - `refreshPace(nil)` gives `(60, 30)`;
  - all items available gives `(60, 30)`;
  - one item `.inIcloud` gives `(5, 5)`.
- [ ] **Step 2: Watch it fail**: `swift test --package-path apps/Lectern --filter aBookInICloud` fails to compile
  because `refreshPace` doesn't exist.
- [ ] **Step 3: Implement** `refreshPace`, and have `LibraryView`'s loop use `refreshLibraryIfStale(maxAge: pace.maxAge)`
  and `Task.sleep(for: .seconds(pace.every))`, with the pace read each turn from `state.libraryInfo`.
- [ ] **Step 4: Watch it pass**, then run the whole app suite with `swift test --package-path apps/Lectern`. Expect
  0 `lectern-test-*` files in `~/Library/Preferences`.
- [ ] **Step 5: Docs.** `docs/AUDIOBOOKS.md`: a book downloaded from iCloud by any route (Books included) shows as
  available within seconds; new books still appear at the next scan.
- [ ] **Step 6: Commit** "Library: refresh every few seconds while a listed book is in iCloud".
