# Apple Books Discovery, Reading Status and Tags — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Lectern lists every book in Scott's Apple Books iCloud folder without importing it, imports a listed book
when he opens it, and lets him give every library item a reading status and his own tags.

**Architecture:** A metadata-only scanner (`studio/discover.py`) keeps `studio/discovery.json` current from a
background thread of its own. A small store (`studio/library.json`, `studio/library.py`) holds status and tags keyed by
book id or entry id. New routes live in `studio/library_api.py`, which the existing `/studio` router includes, so they
inherit its token and this-Mac-only guards. The app replaces its book-only Library rows with library items, and imports
a listed item through one tested entry point.

**Tech Stack:** Python 3.12, FastAPI, pydantic v2, stdlib `plistlib`/`xml.etree`/`zipfile`, pytest. Swift 6.2, SwiftUI,
macOS 26, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-08-apple-books-discovery-design.md` (read it before starting; this plan argues
from it).

## Global Constraints

- **Work in `/Users/scottyang/Developer/tts/.worktrees/apple-books` on `feature/apple-books-discovery`.** Never commit to
  `master`. Push the branch to `origin` as you go.
- **Commits** are authored by the repository owner only: no `Co-Authored-By` lines or other AI attribution.
- **No changes to `src/lectern/runtime.py` or `src/lectern/studio/jobs.py`, and no new dependencies.**
  - `uv sync --extra dev --frozen --offline` only.
  - Never `pip`.
  - No model or package downloads.
- **The Apple Books folder is read-only to Lectern.** Never write, rename or delete anything in it, in code or by hand.
- **Never import in bulk.** A scan never packs or hashes a book.
- **Logs carry counts and ids only:** no titles, authors, file names or paths (CLAUDE.md invariant 4).
- **Permissions:** new files 0600 (`store.write_json` already does this), new directories 0700.
- **`/studio/*` stays local-only.** New routes are included into the existing router (Task 5), never mounted on the app
  directly.
- **Tests are hermetic.** No test may read the real `~/Library/Mobile Documents`, reach the live service on port 8000
  or run LM Studio's CLI. `tests/test_hermetic.py` and the conftest tripwires must stay green.
- **Do not restart the live service, run `lectern menubar` or open the app interactively.** Renders are running.
  - The only app runs allowed are `--demo --snapshot DIR`.
- **Contract on both sides:** every new `/studio` field has a pytest API test, a Swift model with lenient decoding plus
  a fixture-based decoding test, and a line in `docs/AUDIOBOOKS.md`.
- **Fixed copy (use verbatim):**
  - Status labels: "To read", "Reading", "Finished", "Abandoned", "No status".
  - Pseudo-tag: "Auto-discovered".
  - Source filter: "All", "Imported", "Apple Books".
  - Availability notes: "In iCloud", "No longer in Apple Books", "Protected".
  - Progress: "Preparing…", "Downloading from iCloud…".
  - Book page note for matched books: "Also in Apple Books".
- **Reading status values on the wire:** `to_read | reading | finished | abandoned`, or `null`.
- **Tag rules:**
  - trimmed;
  - unique case-insensitively (the first spelling wins);
  - ≤ 40 characters;
  - ≤ 20 per item;
  - a tag equal to "Auto-discovered" (case-insensitive) is refused.
- **Settings keys (`[studio]`) and defaults:**
  - `discover_apple_books = true`
  - `apple_books_dir = "~/Library/Mobile Documents/iCloud~com~apple~iBooks/Documents"`
  - `discover_interval_s = 300`
- **Done means both suites green:** `uv run pytest -q` and `swift test --package-path apps/Lectern`.

## Review Focus

1. **The Apple Books folder is missing or unreadable** (iCloud Drive off, privacy refusal).
   - The scan stores `scan_error` and keeps the previous index: no item is marked missing because of the failure.
   - `GET /library` still answers.
   - Tested in Task 3 (`test_a_missing_folder_is_an_error_not_an_empty_library`).
2. **A book caught mid-sync by iCloud** (container.xml present, OPF not yet) is `unreadable` on that scan and
   `available` on the next.
   - The incremental cache must never pin a failure.
   - Tested in Task 3 (`test_a_half_synced_book_recovers_on_the_next_scan`).
3. **A cover href that climbs out of the book** (`../../../x.jpg`) or names a missing file gives no cover.
   - Never a file outside the entry.
   - Tested in Task 3 (`test_a_cover_outside_the_book_is_ignored`) and Task 5 (`test_discovered_cover_is_read_from_apple_books`).
4. **Names and titles in Unicode.** macOS hands back decomposed (NFD) names; a title may carry odd spacing or case.
   - Matching normalizes with NFKC + casefold + collapsed whitespace.
   - A book whose OPF has no `dc:title` is listed under its file name, never dropped.
   - Tested in Task 3 (`test_titles_match_across_unicode_forms`, `test_a_book_without_a_title_uses_its_file_name`).
5. **Opening the same listed book twice in a row** (double click, or Read then Render) gives one book, the same id
   both times, and no error.
   - Tested in Task 5 (`test_importing_twice_gives_the_same_book`).

---

### Task 1: OPF helpers shared by ingest and the scanner

**Files:**
- Modify: `src/lectern/studio/ingest.py` (the inline OPF/encryption/cover code in `ingest_epub`, L297-370; `epub_package`, L252-269)
- Test: `tests/studio/test_ingest.py` (append)

**Interfaces:**
- Produces:
  - `class FolderPackage` in `ingest.py`: `FolderPackage(root: Path)` with `.read(name: str) -> bytes`.
    - It raises `KeyError` for a missing member, and for a name that resolves outside `root` or through a symlink, so
      `epub_package(FolderPackage(dir))` works on an unpacked EPUB.
  - `opf_metadata(opf) -> dict`: `{"title": str | None, "author": str | None, "language": str | None}`, each
    `_norm`-ed, with `None` when absent or blank. `opf` is the element `epub_package` returns.
  - `cover_member(opf, manifest: dict) -> str | None`: the zip-member path of the cover image.
    - First the manifest item with `cover-image` in its properties, else `<meta name="cover" content=ID>`.
    - The path is as `epub_package` resolves member paths.
  - `encrypted_spine(encryption_xml: bytes | None, spine_paths: list[str]) -> bool`: True if any `CipherReference@URI`
    names a spine document. Font obfuscation is never in the spine, so it stays False.

- [x] **Step 1: Write the failing tests**

```python
def test_folder_package_reads_an_unpacked_epub(tmp_path):
    folder = make_epub_folder(tmp_path, [("Chapter 1", ["One.", "Two."])], title="Snow", author="A. Writer")
    opf, manifest, spine = epub_package(FolderPackage(folder))
    assert opf_metadata(opf) == {"title": "Snow", "author": "A. Writer", "language": "en"}
    assert len(spine) == 1 and spine[0] in manifest            # spine holds manifest ids, as for a zip

def test_folder_package_refuses_paths_outside_the_book(tmp_path):
    folder = make_epub_folder(tmp_path, [("C", ["x."])])
    (tmp_path / "secret.txt").write_text("no")
    with pytest.raises(KeyError):
        FolderPackage(folder).read("../secret.txt")

def test_encrypted_spine_ignores_font_obfuscation():
    enc = b'''<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
      xmlns:enc="http://www.w3.org/2001/04/xmlenc#"><enc:EncryptedData><enc:CipherData>
      <enc:CipherReference URI="OEBPS/fonts/a.otf"/></enc:CipherData></enc:EncryptedData></encryption>'''
    assert encrypted_spine(enc, ["OEBPS/ch1.xhtml"]) is False
    assert encrypted_spine(enc.replace(b"fonts/a.otf", b"ch1.xhtml"), ["OEBPS/ch1.xhtml"]) is True
    assert encrypted_spine(None, ["OEBPS/ch1.xhtml"]) is False
```

- [x] **Step 2: Run them to see them fail**

Run: `uv run pytest -q tests/studio/test_ingest.py -k "folder_package or encrypted_spine"`
Expected: FAIL with `ImportError` (names not defined).

- [x] **Step 3: Implement the four helpers and make `ingest_epub` call them**

`ingest_epub` must behave exactly as before (same titles, fallbacks, cover, protected check); only the inline code
moves into the helpers. `FolderPackage.read` resolves `root / name` and refuses anything not under `root.resolve()`.

- [x] **Step 4: Run the ingest and store tests**

Run: `uv run pytest -q tests/studio/test_ingest.py tests/studio/test_store.py`
Expected: all pass (the existing tests prove the refactor kept behavior).

- [x] **Step 5: Commit**

```bash
git add src/lectern/studio/ingest.py tests/studio/test_ingest.py
git commit -m "ingest: OPF helpers that read an unpacked EPUB without packing it"
```

---

### Task 2: Reading status and tags store

**Files:**
- Create: `src/lectern/studio/library.py`
- Test: `tests/studio/test_library.py`

**Interfaces:**
- Consumes: `Store.read_json(rel, default=None)`, `Store.write_json(rel, obj)` (atomic, 0600).
- Produces (all in `library.py`):
  - **Constants:**
    - `STATUSES = ("to_read", "reading", "finished", "abandoned")`;
    - `AUTO_TAG = "Auto-discovered"`;
    - `MAX_TAG_LEN = 40`, `MAX_TAGS = 20`.
  - `class LibraryError(ValueError)`.
  - `clean_tags(tags: list[str]) -> list[str]`: trims and drops empties, dedupes case-insensitively (the first
    spelling wins) and validates; raises `LibraryError` with a plain message.
  - `class Library`: `Library(store)`, which keeps `studio/library.json` = `{"items": {key: record}}` under a
    `threading.Lock`. Every record is `{"status": str | None, "tags": [str], "updated_at": float | None,
    "last_opened_at": float | None}`. Its methods:
    - `record(key: str) -> dict`: an empty record when there is none.
    - `records() -> dict[str, dict]`: a copy.
    - `patch(key, *, status=KEEP, tags: list[str] | None = None, opened: bool = False, now: float | None = None) -> dict`.
      - `KEEP` is a module sentinel; `status=None` clears.
      - `opened=True` stamps `last_opened_at`.
    - `batch(keys: list[str], *, status=KEEP, add_tags=(), remove_tags=()) -> dict[str, dict]`.
    - `rename_tag(old: str, new: str) -> int`: items changed; merges when `new` already exists, case-insensitively.
    - `delete_tag(name: str) -> int`.
    - `merge(src: str, dst: str) -> dict`: `dst`'s status wins if set, tags are unioned (capped at `MAX_TAGS`, `dst`
      first), the later `last_opened_at` wins, and `src` is removed.
    - `drop(key: str) -> None`.
    - `tags() -> list[str]`: the union, sorted case-insensitively.
  - A record whose status is None, whose tags are empty and whose `last_opened_at` is None is not stored.

- [x] **Step 1: Write the failing tests**

```python
def test_status_and_tags_round_trip(store):
    lib = Library(store)
    r = lib.patch("b_1", status="reading", tags=["  Sci-fi ", "sci-fi", "Gift"])
    assert r["status"] == "reading" and r["tags"] == ["Sci-fi", "Gift"]
    assert Library(store).record("b_1")["tags"] == ["Sci-fi", "Gift"]          # persisted
    assert (store.root / "library.json").stat().st_mode & 0o777 == 0o600
    assert lib.patch("b_1", status=None)["status"] is None                       # None clears
    assert lib.patch("b_1")["tags"] == ["Sci-fi", "Gift"]                        # KEEP keeps

def test_tag_rules_are_enforced(store):
    lib = Library(store)
    for bad in (["x" * 41], [f"t{i}" for i in range(21)], ["auto-DISCOVERED"]):
        with pytest.raises(LibraryError):
            lib.patch("b_1", tags=bad)
    with pytest.raises(LibraryError):
        lib.patch("b_1", status="someday")

def test_renaming_a_tag_merges_and_deleting_removes_everywhere(store):
    lib = Library(store)
    lib.patch("b_1", tags=["Gift", "Later"]); lib.patch("d_2", tags=["later"])
    assert lib.rename_tag("Later", "gift") == 2
    assert lib.record("b_1")["tags"] == ["Gift"] and lib.record("d_2")["tags"] == ["gift"]
    assert lib.delete_tag("GIFT") == 2 and lib.tags() == []

def test_batch_and_merge(store):
    lib = Library(store)
    lib.batch(["b_1", "d_2"], status="to_read", add_tags=["Book club"])
    lib.patch("d_2", tags=["Book club", "Gift"], opened=True, now=50.0)
    merged = lib.merge("d_2", "b_1")
    assert merged == {"status": "to_read", "tags": ["Book club", "Gift"], "updated_at": merged["updated_at"],
                      "last_opened_at": 50.0}
    assert "d_2" not in lib.records()
    lib.batch(["b_1"], remove_tags=["gift"], status=None)
    assert lib.record("b_1")["tags"] == ["Book club"] and lib.record("b_1")["status"] is None

def test_empty_records_are_not_kept(store):
    lib = Library(store)
    lib.patch("b_1", tags=["A"]); lib.patch("b_1", tags=[])
    assert lib.records() == {}
```

The `store` fixture is `Store(tmp_path / "studio")`. Add it to `tests/studio/conftest.py` if no equivalent exists.

- [x] **Step 2: Run them to see them fail**

Run: `uv run pytest -q tests/studio/test_library.py`
Expected: FAIL (`ModuleNotFoundError: lectern.studio.library`).

- [x] **Step 3: Implement `library.py`**

Every method reads, changes and writes the file inside the lock (read-modify-write never happens outside it).

- [x] **Step 4: Run the tests**

Run: `uv run pytest -q tests/studio/test_library.py`
Expected: 5 passed.

- [x] **Step 5: Commit**

```bash
git add src/lectern/studio/library.py tests/studio/test_library.py tests/studio/conftest.py
git commit -m "Library: reading status and tags for books and listed Apple Books entries"
```

---

### Task 3: The scanner

**Files:**
- Create: `src/lectern/studio/discover.py` (functions only in this task; the runner is Task 4)
- Modify: `tests/studio/conftest.py` (fixture builders)
- Test: `tests/studio/test_discover.py`

**Interfaces:**
- Consumes: Task 1's `FolderPackage`, `epub_package`, `opf_metadata`, `cover_member`, `encrypted_spine`.
- Produces (in `discover.py`):
  - `AVAILABILITY = ("available", "in_icloud", "protected", "unreadable", "missing")`.
  - `real_name(name: str) -> str`: `".X.epub.icloud"` becomes `"X.epub"`; other names come back unchanged.
  - `entry_id(name: str) -> str`: `"d_" + sha256(NFC(real_name(name)).encode()).hexdigest()[:10]`.
  - `match_key(title: str | None, author: str | None) -> str | None`: NFKC, casefold, whitespace collapsed,
    `title + "\x1f" + author`; `None` when the title is missing.
  - `scan(folder: Path, previous: dict | None, *, books: list[dict], keep: set[str], now: float, read=_read) -> dict`
    returns the whole new index:
    - **Index shape:**
      ```
      {"scanned_at": now, "scan_error": None | {"code": str, "message": str},
       "entries": {id: {...}}}
      ```
    - **Each entry** has the spec's fields:
      - `name` (the real name);
      - `kind` (`epub_folder|epub|pdf`);
      - `title`, `author`, `opf_title`, `opf_author`, `language`;
      - `cover_path` (a member path inside the entry, or None);
      - `availability`;
      - `first_seen`, `last_seen`;
      - `book_id`, `link` (`opened|matched|None`), `removed` (bool).
    - **Plus** `stamp` (the incremental key) and `size`.
    - **`books`:** one dict per library book, `{"id", "source_name", "title", "author"}`.
    - **`keep`:** keys that have a Library record. A missing entry is kept if it has a `book_id`, is in `keep` or is
      `removed`; otherwise it is dropped.
    - **`read`:** the only function that reads file contents (`_read(path) -> bytes`). Tests pass a counting wrapper.
    - **Linking**, done for every entry on every scan:
      - an `opened` or `matched` link to a book that still exists is kept;
      - else `matched` to the book whose `source_name == name`;
      - else `matched` to the single book with the same `match_key`;
      - else no link.
    - **When the folder can't be listed** (`FileNotFoundError`, `NotADirectoryError`, `PermissionError`), the
      previous entries come back unchanged, with `scan_error` codes `not_found` or `not_allowed`.
      - `not_found` message: "Lectern can't find the Apple Books folder. Turn on iCloud Drive for Books on this Mac,
        or choose the folder in Settings."
      - `not_allowed` message: "macOS doesn't let Lectern read the Apple Books folder. Allow it in System Settings ›
        Privacy & Security › Files and Folders."
- **What a scan reads per top-level entry** (hidden names are skipped, except `.X.epub.icloud` and `.X.pdf.icloud`):
  - **`X.epub` folder:**
    - `container.xml` and the OPF through `FolderPackage`;
    - `iTunesMetadata.plist` (`itemName`, `artistName`) when present: Apple Books' names win for `title`/`author`,
      while `opf_title`/`opf_author` keep the OPF's;
    - `META-INF/encryption.xml`. A `META-INF/sinf.xml` file or an encrypted spine document means `protected`.
    - **Stamp:** `[opf mtime_ns, opf size, plist mtime_ns or 0]`, with the OPF's member path saved as `opf_member`
      so the next scan can stat it without reading container.xml.
  - **`X.epub` file:** the same through `zipfile`. Stamp: the file's `[mtime_ns, size]`.
  - **`X.pdf`:** the title is the file name without `.pdf`, with no reads. Stamp: `[mtime_ns, size]`.
  - **Placeholder:** `plistlib` `NSURLNameKey` and `NSURLFileSizeKey`; availability `in_icloud`; the title comes
    from the real name.
  - **An unchanged stamp** reuses the previous entry's parsed fields without reading anything.
  - **Any parse failure** gives `unreadable` with `stamp: None`, so the next scan parses again.
  - **Fallbacks:** a missing title uses the name without its extension; a missing author is `None`.
  - **A `cover_path` that doesn't resolve inside the entry** is stored as None.

- [x] **Step 1: Add fixture builders to `tests/studio/conftest.py`**

- `make_apple_books(tmp_path) -> Path` creates `tmp_path / "AppleBooks"` (0700) and returns it.
- `make_epub_folder` and `make_epub` gain `cover: bool = False`: write `OEBPS/cover.jpg` (any bytes) plus a manifest
  item with `properties="cover-image"`. They also gain `itunes: dict | None = None`, which writes
  `iTunesMetadata.plist` with `plistlib.dumps`.
- `make_placeholder(folder, real_name, size=1234)` writes `."<real_name>".icloud` as a binary plist
  `{"NSURLNameKey": real_name, "NSURLFileSizeKey": size}`.

- [x] **Step 2: Write the failing tests**

```python
def _scan(folder, previous=None, books=(), keep=(), now=100.0, read=None):
    kw = {"read": read} if read else {}
    return scan(folder, previous, books=list(books), keep=set(keep), now=now, **kw)

def test_lists_every_kind_of_entry(tmp_path):
    ab = make_apple_books(tmp_path)
    make_epub_folder(ab, [("C", ["x."])], name="Snow.epub", title="Snow (OPF)", author="A. Writer",
                     cover=True, itunes={"itemName": "Snow", "artistName": "Writer, A."})
    make_epub(ab, [("C", ["x."])], name="Zip.epub", title="Zip")
    (ab / "Paper.pdf").write_bytes(b"%PDF-1.4")
    make_placeholder(ab, "Cloud.epub")
    make_epub_folder(ab, [("C", ["x."])], name="Locked.epub", encrypted=True)
    (ab / ".DS_Store").write_bytes(b"x")
    idx = _scan(ab)
    by_name = {e["name"]: e for e in idx["entries"].values()}
    assert set(by_name) == {"Snow.epub", "Zip.epub", "Paper.pdf", "Cloud.epub", "Locked.epub"}
    snow = by_name["Snow.epub"]
    assert (snow["kind"], snow["title"], snow["author"], snow["opf_title"]) == ("epub_folder", "Snow", "Writer, A.", "Snow (OPF)")
    assert snow["cover_path"] and snow["availability"] == "available" and snow["first_seen"] == 100.0
    assert by_name["Zip.epub"]["kind"] == "epub" and by_name["Paper.pdf"]["title"] == "Paper"
    assert by_name["Cloud.epub"]["availability"] == "in_icloud"
    assert by_name["Locked.epub"]["availability"] == "protected"
    assert entry_id(".Cloud.epub.icloud") == entry_id("Cloud.epub")

def test_an_unchanged_scan_reads_nothing(tmp_path):
    ab = make_apple_books(tmp_path)
    for i in range(50):
        make_epub_folder(ab, [("C", ["x."])], name=f"B{i}.epub", title=f"B{i}")
    first = _scan(ab)
    reads = []
    second = _scan(ab, first, now=200.0, read=lambda p: reads.append(p) or p.read_bytes())
    assert reads == [] and len(second["entries"]) == 50
    assert all(e["last_seen"] == 200.0 and e["first_seen"] == 100.0 for e in second["entries"].values())

def test_missing_entries_are_kept_only_when_they_matter(tmp_path):
    ab = make_apple_books(tmp_path)
    a = make_epub_folder(ab, [("C", ["x."])], name="A.epub"); b = make_epub_folder(ab, [("C", ["x."])], name="B.epub")
    first = _scan(ab)
    shutil.rmtree(a); shutil.rmtree(b)
    second = _scan(ab, first, keep={entry_id("A.epub")})
    assert second["entries"][entry_id("A.epub")]["availability"] == "missing"
    assert entry_id("B.epub") not in second["entries"]

def test_links_by_source_name_then_by_title_and_author(tmp_path):
    ab = make_apple_books(tmp_path)
    make_epub_folder(ab, [("C", ["x."])], name="Snow.epub", title="Snow", author="A. Writer")
    make_epub_folder(ab, [("C", ["x."])], name="Other name.epub", title="Rain", author="B. Writer")
    make_epub_folder(ab, [("C", ["x."])], name="Twin.epub", title="Twin", author="C")
    books = [{"id": "b_1", "source_name": "Snow.epub", "title": "x", "author": "y"},
             {"id": "b_2", "source_name": "rain.epub", "title": "Rain", "author": "B. Writer"},
             {"id": "b_3", "source_name": None, "title": "Twin", "author": "C"},
             {"id": "b_4", "source_name": None, "title": "Twin", "author": "C"}]
    e = {x["name"]: x for x in _scan(ab, books=books)["entries"].values()}
    assert (e["Snow.epub"]["book_id"], e["Snow.epub"]["link"]) == ("b_1", "matched")
    assert (e["Other name.epub"]["book_id"], e["Other name.epub"]["link"]) == ("b_2", "matched")
    assert e["Twin.epub"]["book_id"] is None                       # two candidates: no guess

def test_a_missing_folder_is_an_error_not_an_empty_library(tmp_path):
    ab = make_apple_books(tmp_path)
    make_epub_folder(ab, [("C", ["x."])], name="A.epub")
    first = _scan(ab)
    shutil.rmtree(ab)
    second = _scan(ab, first, now=200.0)
    assert second["scan_error"]["code"] == "not_found"
    assert second["entries"] == first["entries"]

def test_a_half_synced_book_recovers_on_the_next_scan(tmp_path):
    ab = make_apple_books(tmp_path)
    book = make_epub_folder(ab, [("C", ["x."])], name="A.epub")
    opf = book / "OEBPS" / "content.opf"; saved = opf.read_bytes(); opf.unlink()
    first = _scan(ab)
    assert first["entries"][entry_id("A.epub")]["availability"] == "unreadable"
    opf.write_bytes(saved)
    assert _scan(ab, first)["entries"][entry_id("A.epub")]["availability"] == "available"

def test_a_cover_outside_the_book_is_ignored(tmp_path):
    ab = make_apple_books(tmp_path)
    book = make_epub_folder(ab, [("C", ["x."])], name="A.epub", cover=True)
    opf = book / "OEBPS" / "content.opf"
    opf.write_text(opf.read_text().replace('href="cover.jpg"', 'href="../../../outside.jpg"'))
    assert _scan(ab)["entries"][entry_id("A.epub")]["cover_path"] is None

def test_titles_match_across_unicode_forms(tmp_path):
    ab = make_apple_books(tmp_path)
    make_epub_folder(ab, [("C", ["x."])], name="Cafe.epub", title=unicodedata.normalize("NFD", "Café  Society"), author="Zoë")
    books = [{"id": "b_1", "source_name": None, "title": "café society", "author": unicodedata.normalize("NFC", "ZOË")}]
    assert _scan(ab, books=books)["entries"][entry_id("Cafe.epub")]["book_id"] == "b_1"

def test_a_book_without_a_title_uses_its_file_name(tmp_path):
    ab = make_apple_books(tmp_path)
    book = make_epub_folder(ab, [("C", ["x."])], name="Untitled Thing.epub")
    opf = book / "OEBPS" / "content.opf"
    opf.write_text(re.sub(r"<dc:title>.*?</dc:title>", "", opf.read_text()))
    e = _scan(ab)["entries"][entry_id("Untitled Thing.epub")]
    assert e["title"] == "Untitled Thing" and e["availability"] == "available"

def test_a_scan_changes_nothing_in_the_folder(tmp_path):
    ab = make_apple_books(tmp_path)
    make_epub_folder(ab, [("C", ["x."])], name="A.epub", cover=True); make_placeholder(ab, "B.epub")
    before = {p: (p.stat().st_mtime_ns, p.stat().st_size) for p in ab.rglob("*")}
    _scan(ab); _scan(ab, _scan(ab))
    assert {p: (p.stat().st_mtime_ns, p.stat().st_size) for p in ab.rglob("*")} == before
```

The cover test's replacement must match the attribute your `cover=True` fixture writes; adjust the literal to it.

- [x] **Step 3: Run them to see them fail**

Run: `uv run pytest -q tests/studio/test_discover.py`
Expected: FAIL (`ModuleNotFoundError: lectern.studio.discover`).

- [x] **Step 4: Implement `real_name`, `entry_id`, `match_key`, `scan` and `_read` in `discover.py`**

- [x] **Step 5: Run the tests**

Run: `uv run pytest -q tests/studio/test_discover.py`
Expected: 10 passed.

- [x] **Step 6: Commit**

```bash
git add src/lectern/studio/discover.py tests/studio/test_discover.py tests/studio/conftest.py
git commit -m "discover: list the Apple Books folder from metadata alone, incrementally"
```

---

### Task 4: The discovery runner, settings and wiring

**Files:**
- Modify: `src/lectern/studio/discover.py` (add `Discovery`)
- Modify: `src/lectern/config.py` (`STUDIO_DEFAULTS`, L27-50), `config/lectern.toml` (`[studio]`, after the
  `llm_parallel` line)
- Modify: `src/lectern/studio/pipelines.py`:
  - `StudioServices` fields: add `library: object = None` and `discovery: object = None` beside `aligner`;
  - `delete_book`: drop the library record and unlink the entry.
- Modify: `src/lectern/app.py`:
  - `_build_studio`: create `Library` and `Discovery` after the `JobManager`;
  - lifespan: `studio.discovery.start()` after `studio.manager.start()`, and `stop()` on shutdown.
- Modify: `src/lectern/studio/api.py`:
  - `SETTINGS_KEYS`, `SettingsBody` and `patch_settings` for the three keys;
  - wake the runner when one changes.
- Modify: `tests/conftest.py`: the `settings` fixture's local.toml `[studio]` gains `discover_apple_books = false` and
  `apple_books_dir = "<tmp_path>/AppleBooks"`.
- Test: `tests/studio/test_discover.py` (append), `tests/studio/test_api_studio.py` (append)

**Interfaces:**
- Consumes: `scan`, `entry_id` (Task 3); `Library.records()`, `Library.merge`, `Library.drop` (Task 2);
  `Store.books()`, `Store.book_meta(id)`.
- Produces: `class Discovery` in `discover.py`, built as `Discovery(store, settings, library)`, where `settings` is the
  `Settings` object and `settings.studio` the live dict. Its methods:
  - **Lifecycle:**
    - `start() -> None`: a daemon thread named `"studio-discovery"`, which scans once right away and then every
      `discover_interval_s`;
    - `stop(timeout: float = 5) -> None`;
    - `wake() -> None`: rescans now; a settings change calls it.
  - **Scanning:**
    - `enabled() -> bool`;
    - `folder() -> Path`: `apple_books_dir`, expanded;
    - `scan_now() -> dict` returns the counts `{"scanned_at", "entries", "available", "in_icloud", "protected",
      "unreadable", "missing", "removed", "error"}`. When disabled it returns `{"enabled": False}` and changes
      nothing.
  - **Reading the index:**
    - `index() -> dict`: a copy of `discovery.json`, or an empty index;
    - `entry(entry_id) -> dict`: raises KeyError;
    - `path_of(entry_id) -> Path`: `folder() / entry["name"]`;
    - `cover(entry_id) -> tuple[bytes, str] | None`: bytes plus a mime type guessed from the extension. It reads from
      the folder or the zip, and only from inside the entry.
  - **Changing the index:**
    - `set_link(entry_id, book_id, link) -> None`;
    - `unlink_book(book_id) -> None`: clears `book_id`/`link` on any entry pointing at it;
    - `hide(entry_id) -> None`: `removed = True`;
    - `unhide_all() -> int`.
  - One `threading.Lock` covers every index read-modify-write and a whole scan, so a scan and an import never
    interleave.
  - On an exception in the thread, log `"discovery scan failed: %s"` with the exception's *type name* only, and keep
    going.
  - Logs only counts, e.g. `"discovery: %d entries (%d new, %d missing) in %.2fs"`.

- [ ] **Step 1: Write the failing tests**

In `tests/studio/test_discover.py`:

```python
def _discovery(tmp_path, enabled=True):
    from types import SimpleNamespace
    store = Store(tmp_path / "studio")
    ab = make_apple_books(tmp_path)
    settings = SimpleNamespace(studio={"discover_apple_books": enabled, "apple_books_dir": str(ab),
                                       "discover_interval_s": 300})
    return Discovery(store, settings, Library(store)), store, ab

def test_scan_now_writes_a_private_index_and_counts(tmp_path):
    d, store, ab = _discovery(tmp_path)
    make_epub_folder(ab, [("C", ["x."])], name="A.epub"); make_placeholder(ab, "B.epub")
    counts = d.scan_now()
    assert (counts["entries"], counts["available"], counts["in_icloud"]) == (2, 1, 1)
    assert (store.root / "discovery.json").stat().st_mode & 0o777 == 0o600

def test_disabled_discovery_scans_nothing(tmp_path):
    d, store, ab = _discovery(tmp_path, enabled=False)
    make_epub_folder(ab, [("C", ["x."])], name="A.epub")
    assert d.scan_now() == {"enabled": False} and not (store.root / "discovery.json").exists()

def test_the_thread_scans_after_start_without_blocking_it(tmp_path):
    d, store, ab = _discovery(tmp_path)
    make_epub_folder(ab, [("C", ["x."])], name="A.epub")
    t0 = time.monotonic(); d.start()
    assert time.monotonic() - t0 < 0.5
    deadline = time.monotonic() + 5
    while not d.index().get("entries") and time.monotonic() < deadline:
        time.sleep(0.05)
    d.stop()
    assert len(d.index()["entries"]) == 1
```

In `tests/studio/test_api_studio.py`:

```python
def test_discovery_settings_round_trip_and_stay_under_home(api):
    c, tmp_path = api
    r = c.patch("/studio/settings", json={"discover_apple_books": False, "discover_interval_s": 600})
    assert r.status_code == 200 and r.json()["discover_apple_books"] is False and r.json()["discover_interval_s"] == 600
    assert c.patch("/studio/settings", json={"apple_books_dir": "/etc"}).status_code == 400
    assert c.patch("/studio/settings", json={"discover_interval_s": 5}).status_code == 400

def test_tests_never_scan_the_real_apple_books_folder(api):
    c, tmp_path = api
    assert "Mobile Documents" not in c.get("/studio/settings").json()["apple_books_dir"]
```

- [ ] **Step 2: Run them to see them fail**

Run: `uv run pytest -q tests/studio/test_discover.py tests/studio/test_api_studio.py -k "discover or scan or apple_books"`
Expected: FAIL (`Discovery` is undefined; the settings keys are refused with 400).

- [ ] **Step 3: Implement `Discovery`, the defaults, the wiring and the settings**

- **Settings validation:**
  - `apple_books_dir` must resolve under `Path.home()`, as `output_dir` does (400 otherwise).
  - `discover_interval_s` uses `Field(ge=60, le=86400)`.
  - `discover_apple_books` is a bool.
- **Wiring:**
  - `scan()`'s `books` argument comes from `store.books()` plus `store.book_meta(id).get("source_name")`;
  - `keep` is `set(library.records())`.
  - `StudioServices.delete_book` ends with `if self.library: self.library.drop(book_id)` and
    `if self.discovery: self.discovery.unlink_book(book_id)`.

- [ ] **Step 4: Run the tests, then the whole suite**

Run: `uv run pytest -q tests/studio/test_discover.py tests/studio/test_api_studio.py -k "discover or scan or apple_books"`
Expected: PASS.
Run: `uv run pytest -q`
Expected: all pass, including `tests/test_hermetic.py`.

- [ ] **Step 5: Commit**

```bash
git add -A src/lectern tests config/lectern.toml
git commit -m "Discovery runner: scans Apple Books in its own thread; settings to turn it off or move it"
```

---

### Task 5: The library API

**Files:**
- Create: `src/lectern/studio/library_api.py`
- Modify: `src/lectern/studio/api.py`: one line at the end of `build_router`, `router.include_router(build_library_router(services, api_error, book_json))`.
- Test: `tests/studio/test_api_library.py` (uses the `api` fixture; import it from `test_api_studio` or move it to
  `tests/studio/conftest.py`)

**Interfaces:**
- Consumes:
  - `Library` (Task 2) and `Discovery` (Task 4), reached as `services.library` and `services.discovery`;
  - `Store.import_book(path) -> Book` (idempotent), `book_json(book) -> dict` from `build_router`;
  - `api_error(status, message, *, code=None, param=None)`.
- Produces: `build_library_router(services, api_error, book_json) -> APIRouter`. It has no prefix, so the parent adds
  `/studio`, the token check and the this-Mac-only check. Routes, with errors as `{"error": {"message", "code", ...}}`:

| Route | Body / answer |
|---|---|
| `GET /library` | `{"scanned_at", "scan_error", "discover_enabled", "entries", "removed", "tags", "items"}`: `entries` is the count of non-removed index entries; `removed` the count of hidden ones; `tags` from `Library.tags()` |
| `PATCH /library/{key}` | `{"status"?: str \| null, "tags"?: [str], "opened"?: bool}`; `status` omitted keeps it, `null` clears it (use `model_fields_set`). Returns the item. Unknown key → 404 |
| `POST /library/batch` | `{"keys": [str] (1–1000), "status"?: str \| null, "add_tags"?: [str], "remove_tags"?: [str]}` → `{"items": [...]}` |
| `POST /library/tags/rename` | `{"from": str, "to": str}` → `{"changed": int}` |
| `DELETE /library/tags/{name}` | → `{"changed": int}` |
| `POST /discovery/scan` | runs `Discovery.scan_now` in a worker thread → the counts |
| `GET /discovered/{id}/cover` | image bytes, `Cache-Control: max-age=3600`; 404 when none |
| `POST /discovered/{id}/import` | the book JSON (as `POST /books`) |
| `DELETE /discovered/{id}` | `{"removed": id}` |
| `POST /discovered/unhide` | `{"shown": int}` |

- **Errors:**
  - `LibraryError` → 400 with `code="invalid_library_change"`.
  - The import's refusals:
    - `in_icloud` → 409 with `code="in_icloud"` and "This book is still in iCloud. Download it first.";
    - `protected` → 422 with `code="protected"` and "Apple Books protects this book, so Lectern can't read it.";
    - `unreadable` → 422 with `code="unreadable"` and "Lectern couldn't read this book's files.";
    - `missing` → 422 with `code="missing"` and "This book is no longer in Apple Books.";
    - an `IngestError` or `OSError` during the import → 422 with `code="unreadable"` and the same message.
- **Item fields** (one list; entries linked to a book appear only as that book):
  - `key`;
  - `kind` (`book|discovered`);
  - `book_id`, `name` (discovered only), `title`, `author`;
  - `has_cover`, `cover_url` (`/studio/books/{id}/cover` or `/studio/discovered/{id}/cover`);
  - `status`, `tags`;
  - `auto_discovered`: true for discovered items and for books an entry links to with `link == "opened"`;
  - `link`: `opened|matched|None`, for books;
  - `availability`: for discovered items, and for books the linked entry's, else None;
  - `added_at` (books), `first_seen` (discovered), `last_opened_at`;
  - `render_status`: the book's `meta.status`, None for discovered.
- **When discovery is disabled,** unopened discovered items are left out of `items`.
- **Import steps:**
  1. Note the existing book ids.
  2. Run `asyncio.to_thread(store.import_book, discovery.path_of(id))`.
  3. Call `discovery.set_link(id, book.id, link)` and `library.merge(id, book.id)`. `link` is the entry's current
     link if it already points at `book.id` (a second open is not a hand import), else `"matched"` if `book.id`
     existed before, else `"opened"`.
  4. Return `book_json(book)`.

- [ ] **Step 1: Write the failing tests**

```python
@pytest.fixture
def lib_api(api, monkeypatch):
    c, tmp_path = api
    ab = make_apple_books(tmp_path)
    c.app.state.studio.settings.studio.update({"discover_apple_books": True, "apple_books_dir": str(ab)})
    return c, tmp_path, ab

def test_listed_books_and_imported_books_come_back_as_one_library(lib_api):
    c, tmp_path, ab = lib_api
    make_epub_folder(ab, [("C", [P1])], name="Snow.epub", title="Snow", cover=True)
    hand = c.post("/studio/books", json={"path": str(make_epub_folder(tmp_path, [("C", [P2])], name="Mine.epub", title="Mine"))}).json()
    assert c.post("/studio/discovery/scan").json()["entries"] == 1
    lib = c.get("/studio/library").json()
    items = {i["title"]: i for i in lib["items"]}
    assert items["Snow"]["kind"] == "discovered" and items["Snow"]["auto_discovered"] is True
    assert items["Snow"]["availability"] == "available" and items["Snow"]["render_status"] is None
    assert items["Mine"]["kind"] == "book" and items["Mine"]["key"] == hand["id"] and items["Mine"]["auto_discovered"] is False
    assert lib["discover_enabled"] is True and lib["entries"] == 1 and lib["removed"] == 0

def test_opening_a_listed_book_imports_it_and_carries_its_status(lib_api):
    c, tmp_path, ab = lib_api
    make_epub_folder(ab, [("C", [P1])], name="Snow.epub", title="Snow")
    c.post("/studio/discovery/scan")
    key = next(i["key"] for i in c.get("/studio/library").json()["items"])
    assert c.patch(f"/studio/library/{key}", json={"status": "to_read", "tags": ["Winter"]}).json()["status"] == "to_read"
    book = c.post(f"/studio/discovered/{key}/import").json()
    item = next(i for i in c.get("/studio/library").json()["items"] if i["title"] == "Snow")
    assert item["key"] == book["id"] and item["kind"] == "book" and item["auto_discovered"] is True
    assert (item["status"], item["tags"], item["link"]) == ("to_read", ["Winter"], "opened")

def test_importing_twice_gives_the_same_book(lib_api):
    c, tmp_path, ab = lib_api
    make_epub_folder(ab, [("C", [P1])], name="Snow.epub", title="Snow")
    c.post("/studio/discovery/scan")
    key = next(i["key"] for i in c.get("/studio/library").json()["items"])
    a = c.post(f"/studio/discovered/{key}/import"); b = c.post(f"/studio/discovered/{key}/import")
    assert a.status_code == b.status_code == 200 and a.json()["id"] == b.json()["id"]
    assert len(c.get("/studio/books").json()["books"]) == 1
    item = c.get("/studio/library").json()["items"][0]
    assert (item["link"], item["auto_discovered"]) == ("opened", True)   # a second open is not a hand import

def test_a_hand_imported_book_found_in_apple_books_stays_imported(lib_api):
    c, tmp_path, ab = lib_api
    folder = make_epub_folder(ab, [("C", [P1])], name="Snow.epub", title="Snow")
    book = c.post("/studio/books", json={"path": str(folder)}).json()
    c.post("/studio/discovery/scan")
    items = c.get("/studio/library").json()["items"]
    assert len(items) == 1 and items[0]["key"] == book["id"]
    assert (items[0]["link"], items[0]["auto_discovered"]) == ("matched", False)

def test_imports_that_cannot_happen_say_why(lib_api):
    c, tmp_path, ab = lib_api
    make_placeholder(ab, "Cloud.epub"); make_epub_folder(ab, [("C", [P1])], name="Locked.epub", encrypted=True)
    c.post("/studio/discovery/scan")
    keys = {i["name"]: i["key"] for i in c.get("/studio/library").json()["items"]}
    r = c.post(f"/studio/discovered/{keys['Cloud.epub']}/import")
    assert r.status_code == 409 and r.json()["error"]["code"] == "in_icloud"
    r = c.post(f"/studio/discovered/{keys['Locked.epub']}/import")
    assert r.status_code == 422 and r.json()["error"]["code"] == "protected"
    assert c.post("/studio/discovered/d_0000000000/import").status_code == 404

def test_batch_rename_delete_and_hide(lib_api):
    c, tmp_path, ab = lib_api
    for n in ("A", "B"):
        make_epub_folder(ab, [("C", [P1])], name=f"{n}.epub", title=n)
    c.post("/studio/discovery/scan")
    keys = [i["key"] for i in c.get("/studio/library").json()["items"]]
    r = c.post("/studio/library/batch", json={"keys": keys, "status": "reading", "add_tags": ["Later"]})
    assert all(i["status"] == "reading" and i["tags"] == ["Later"] for i in r.json()["items"])
    assert c.post("/studio/library/tags/rename", json={"from": "later", "to": "Soon"}).json()["changed"] == 2
    assert c.delete("/studio/library/tags/Soon").json()["changed"] == 2
    assert c.patch(f"/studio/library/{keys[0]}", json={"tags": ["x" * 41]}).status_code == 400
    assert c.delete(f"/studio/discovered/{keys[0]}").status_code == 200
    c.post("/studio/discovery/scan")
    lib = c.get("/studio/library").json()
    assert [i["key"] for i in lib["items"]] == [keys[1]] and lib["removed"] == 1
    assert c.post("/studio/discovered/unhide").json()["shown"] == 1

def test_discovered_cover_is_read_from_apple_books(lib_api):
    c, tmp_path, ab = lib_api
    make_epub_folder(ab, [("C", [P1])], name="Snow.epub", title="Snow", cover=True)
    make_epub_folder(ab, [("C", [P1])], name="Bare.epub", title="Bare")
    c.post("/studio/discovery/scan")
    keys = {i["title"]: i["key"] for i in c.get("/studio/library").json()["items"]}
    r = c.get(f"/studio/discovered/{keys['Snow']}/cover")
    assert r.status_code == 200 and r.headers["content-type"].startswith("image/")
    assert c.get(f"/studio/discovered/{keys['Bare']}/cover").status_code == 404

def test_deleting_a_book_forgets_its_status_and_lists_its_entry_again(lib_api):
    c, tmp_path, ab = lib_api
    make_epub_folder(ab, [("C", [P1])], name="Snow.epub", title="Snow")
    c.post("/studio/discovery/scan")
    key = c.get("/studio/library").json()["items"][0]["key"]
    book = c.post(f"/studio/discovered/{key}/import").json()
    c.patch(f"/studio/library/{book['id']}", json={"status": "finished"})
    assert c.delete(f"/studio/books/{book['id']}").status_code == 200
    item = c.get("/studio/library").json()["items"][0]
    assert (item["key"], item["kind"], item["status"]) == (key, "discovered", None)

def test_library_routes_are_local_only_and_need_the_token(lib_api):
    c, tmp_path, ab = lib_api
    assert c.get("/studio/library", headers={"Authorization": ""}).status_code == 401
    assert c.get("/studio/library", headers={"tailscale-user-login": "a@b"}).status_code == 403

def test_a_scan_and_an_import_leave_apple_books_untouched(lib_api):
    c, tmp_path, ab = lib_api
    make_epub_folder(ab, [("C", [P1])], name="Snow.epub", title="Snow", cover=True)
    before = {p: (p.stat().st_mtime_ns, p.stat().st_size) for p in ab.rglob("*")}
    c.post("/studio/discovery/scan")
    c.post(f"/studio/discovered/{c.get('/studio/library').json()['items'][0]['key']}/import")
    assert {p: (p.stat().st_mtime_ns, p.stat().st_size) for p in ab.rglob("*")} == before
```

- [ ] **Step 2: Run them to see them fail**

Run: `uv run pytest -q tests/studio/test_api_library.py`
Expected: FAIL (404 on `/studio/library`).

- [ ] **Step 3: Implement `library_api.py` and include it from `build_router`**

- [ ] **Step 4: Run the new tests, then the whole suite**

Run: `uv run pytest -q tests/studio/test_api_library.py`
Expected: 10 passed.
Run: `uv run pytest -q`
Expected: all pass.

- [ ] **Step 5: Commit and push**

```bash
git add src/lectern/studio/library_api.py src/lectern/studio/api.py tests/studio/test_api_library.py tests/studio/conftest.py
git commit -m "Library API: one list of books and Apple Books entries; status, tags, import on open"
git push -u origin feature/apple-books-discovery
```

---

### Task 6: Swift models and client

**Files:**
- Modify: `apps/Lectern/Sources/LecternKit/Models.swift`:
  - new types beside `Book`;
  - `StudioPrefs` (L1423-1439) gains three fields and a lenient `init(from:)`.
- Modify: `apps/Lectern/Sources/LecternKit/APIClient.swift`: methods after `coverData(bookID:)`, and bodies at the end.
- Create fixtures:
  - `apps/Lectern/Tests/LecternKitTests/Fixtures/library.json`, a copy of a real `GET /studio/library` answer from
    Task 5's first test: one discovered item, one matched book, one opened book;
  - `library-minimal.json`, which has only `items: [{"key": "d_1", "kind": "discovered", "title": "T"}]`;
  - an old `prefs` fixture without the new keys.
- Test: `apps/Lectern/Tests/LecternKitTests/LibraryItemTests.swift`, `APIClientTests.swift` (append)

**Interfaces:**
- Produces (LecternKit, `public`; fields follow `StudioJSON`'s snake-case conversion, e.g. `book_id` → `bookId`):
  - `enum ReadingStatus: String, LenientStringEnum, CaseIterable` with cases `toRead = "to_read"`, `reading`,
    `finished`, `abandoned`, `unknown` (the fallback). It has a `title` (the fixed copy).
  - `enum Availability: String, LenientStringEnum` with cases `available`, `inIcloud = "in_icloud"`, `protected`,
    `unreadable`, `missing`, `unknown`. It has `note: String?` ("In iCloud", "Protected", "No longer in Apple Books";
    None for available).
  - `struct LibraryItem: Codable, Sendable, Equatable, Identifiable` with fields:
    - `key`, `kind: String`, `bookId: String?`, `name: String?`;
    - `title`, `author: String?`;
    - `hasCover: Bool`, `coverUrl: String?`;
    - `status: ReadingStatus?`, `tags: [String]`;
    - `autoDiscovered: Bool`, `link: String?`, `availability: Availability?`;
    - `addedAt: Double?`, `firstSeen: Double?`, `lastOpenedAt: Double?`;
    - `renderStatus: BookStatus?`;
    - `id` is `key`, and `isListed` means `kind == "discovered"`.
    - Every field decodes leniently with defaults, Book-style.
  - `struct LibraryInfo: Codable, Sendable, Equatable` with fields `scannedAt: Double?`,
    `scanError: ScanError?` (`code`, `message`), `discoverEnabled: Bool`, `entries: Int`, `removed: Int`,
    `tags: [String]` and `items: [LibraryItem]` (a `lenientList`).
  - `StudioPrefs` adds `discoverAppleBooks: Bool` (default true), `appleBooksDir: String` (the default path) and
    `discoverIntervalS: Double` (default 300).
  - `APIClient` methods:
    - `library() -> LibraryInfo`;
    - `setStatus(_ key: String, _ status: ReadingStatus?) -> LibraryItem`, which always encodes `status`, null
      included;
    - `setTags(_ key: String, _ tags: [String]) -> LibraryItem`;
    - `markOpened(_ key: String) -> LibraryItem`;
    - `batchLibrary(keys: [String], status: ReadingStatus??, addTags: [String], removeTags: [String]) -> [LibraryItem]`.
      For `status`, `.none` leaves it out, `.some(nil)` sends null and `.some(x)` sets it.
    - `renameTag(from: String, to: String) -> Int`, `deleteTag(_ name: String) -> Int`;
    - `scanAppleBooks()` (discards the body);
    - `importDiscovered(_ key: String) -> Book` (timeout 300);
    - `removeDiscovered(_ key: String)`, `unhideDiscovered() -> Int`;
    - `discoveredCoverData(_ key: String) -> Data`.

- [ ] **Step 1: Write the failing tests**

```swift
@Suite("Library items") struct LibraryItemTests {
    @Test func decodesTheServiceAnswer() throws {
        let info = try decodeFixture(LibraryInfo.self, "library")
        #expect(info.items.count == 3 && info.discoverEnabled)
        let listed = try #require(info.items.first { $0.isListed })
        #expect(listed.autoDiscovered && listed.bookId == nil && listed.availability == .available)
    }
    @Test func oldOrThinAnswersStillDecode() throws {
        let info = try decodeFixture(LibraryInfo.self, "library-minimal")
        #expect(info.items.first?.tags == [] && info.items.first?.status == nil && info.removed == 0)
        let prefs = try decodeFixture(StudioPrefs.self, "prefs")   // the existing prefs fixture, without the new keys
        #expect(prefs.discoverAppleBooks && prefs.discoverIntervalS == 300)
    }
    @Test func unknownStatusFallsBack() throws {
        let item = try StudioJSON.decode(LibraryItem.self, from: Data(#"{"key":"b_1","kind":"book","title":"T","status":"someday"}"#.utf8))
        #expect(item.status == .unknown)
    }
}
```

In `APIClientTests.swift`, write one test per encoding rule. Each checks the request `StubServer` recorded:

- `setStatus("b_1", nil)` sends `{"status":null}`;
- `batchLibrary(keys:["a"], status: .none, addTags:["x"], removeTags:[])` sends no `status` key;
- `importDiscovered` on a stubbed 409 throws `APIClientError.http(status: 409, …)`.

If no prefs fixture exists, create `prefs.json` from a current `GET /studio/settings` shape without the three new keys.

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --package-path apps/Lectern --filter "Library items|APIClient"`
Expected: FAIL to compile (types missing).

- [ ] **Step 3: Implement the models and client methods**

- [ ] **Step 4: Run the app suite**

Run: `swift test --package-path apps/Lectern`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add apps/Lectern
git commit -m "App: library items, reading status, Apple Books settings and client calls"
```

---

### Task 7: Library logic — filters, sort, groups, sidebar, playback rule

**Files:**
- Modify: `apps/Lectern/Sources/LecternKit/Studio/LibraryModel.swift`
- Modify: `apps/Lectern/Tests/LecternKitTests/LibraryModelTests.swift`: adapt the existing tests to the new
  signature, keeping their assertions, and add the tests below.

**Interfaces:**
- Consumes: `LibraryItem`, `ReadingStatus` (Task 6); the existing `LibraryStatus.of(...)`, `LibraryFilter`,
  `JobSummary`, `RenderQueue`, `Take`.
- Produces:
  - `enum ReadingFilter: String, CaseIterable` with cases `all`, `toRead`, `reading`, `finished`, `abandoned`,
    `noStatus`; titles "All", "To read", "Reading", "Finished", "Abandoned", "No status".
  - `enum SourceFilter: String, CaseIterable` with cases `all`, `imported`, `appleBooks`; titles "All", "Imported",
    "Apple Books".
    - "Imported" means `!autoDiscovered`; "Apple Books" means `autoDiscovered`.
  - `LibrarySort` gains `author` and `opened` beside `recent`, `title` and `status`.
    - `recent` = recently added: `addedAt ?? firstSeen`, newest first, with the existing activity rule for books.
    - `opened` = `lastOpenedAt` newest first; items never opened go last, by title.
  - `struct LibraryQuery: Equatable` with fields `search = ""`, `reading: ReadingFilter = .all`,
    `tags: Set<String> = []`, `source: SourceFilter = .all`, `render: LibraryFilter = .all`,
    `sort: LibrarySort = .recent` and `grouped = false`.
    - Selecting tags means an item must carry **all** of them (case-insensitive).
    - The pseudo-tag `LibraryModel.autoDiscoveredTag` ("Auto-discovered") matches `autoDiscovered`.
  - `LibraryRow` becomes `{ item: LibraryItem; book: Book?; status: LibraryStatus?; lastActivity: Double; id: item.key }`.
    `status` is the render status, books only.
  - `LibraryModel` gets:
    - `rows(items: [LibraryItem], books: [Book], jobs: [JobSummary], queue: RenderQueue?, takes: [String: [Take]], query: LibraryQuery) -> [LibraryRow]`.
      A render filter other than `.all` leaves listed items out. Search covers title and author, diacritic- and
      case-insensitive, as today.
    - `groups(_ rows: [LibraryRow]) -> [(status: ReadingStatus?, rows: [LibraryRow])]`, in the order Reading, To read,
      No status, Finished, Abandoned. Empty groups are left out.
    - `sidebarBooks(books: [Book], items: [LibraryItem], busyBookIDs: Set<String>) -> [Book]` keeps `books`' order
      and leaves out books whose item status is finished or abandoned, unless they are in `busyBookIDs`.
    - `statusOnPlay(_ current: ReadingStatus?) -> ReadingStatus?` returns `.reading` for nil or `.toRead`, and nil
      (no change) otherwise.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func filtersByStatusTagsAndSource() {
    let items = [item("d_1", "Snow", status: .toRead, tags: ["Winter"], auto: true),
                 item("b_1", "Rain", status: .finished, tags: ["winter", "Gift"], auto: false, book: true),
                 item("b_2", "Sun", status: nil, tags: [], auto: true, book: true)]
    func keys(_ q: LibraryQuery) -> [String] { LibraryModel.rows(items: items, books: [], jobs: [], queue: nil, takes: [:], query: q).map(\.id).sorted() }
    #expect(keys(LibraryQuery(reading: .toRead)) == ["d_1"])
    #expect(keys(LibraryQuery(reading: .noStatus)) == ["b_2"])
    #expect(keys(LibraryQuery(tags: ["Winter"])) == ["b_1", "d_1"])
    #expect(keys(LibraryQuery(tags: ["Winter", "gift"])) == ["b_1"])
    #expect(keys(LibraryQuery(tags: [LibraryModel.autoDiscoveredTag])) == ["b_2", "d_1"])
    #expect(keys(LibraryQuery(source: .imported)) == ["b_1"])
    #expect(keys(LibraryQuery(render: .done)).allSatisfy { $0.hasPrefix("b_") })
}
@Test func sortsByAuthorAndRecentlyOpened() { /* three items; assert exact key order for .author and .opened, never-opened last */ }
@Test func groupsByStatusInReadingOrder() { /* assert group order [.reading, .toRead, nil, .finished, .abandoned] minus empties */ }
@Test func sidebarHidesFinishedAndAbandonedUnlessBusy() {
    let books = [book("b_1", "A"), book("b_2", "B"), book("b_3", "C")]
    let items = [item("b_1", "A", status: .finished, book: true), item("b_2", "B", status: .abandoned, book: true)]
    #expect(LibraryModel.sidebarBooks(books: books, items: items, busyBookIDs: ["b_2"]).map(\.id) == ["b_2", "b_3"])
}
@Test func playbackMovesOnlyUnstartedBooksToReading() {
    #expect(LibraryModel.statusOnPlay(nil) == .reading)
    #expect(LibraryModel.statusOnPlay(.toRead) == .reading)
    #expect(LibraryModel.statusOnPlay(.finished) == nil && LibraryModel.statusOnPlay(.reading) == nil)
}
```

Write the two commented tests in full, with exact expected orders, using an `item(...)` helper that you add beside
the existing `book(...)` helper.

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --package-path apps/Lectern --filter Library`
Expected: FAIL to compile.

- [ ] **Step 3: Implement it, then update `LibraryView` and `AppState` call sites so the package builds**

- **`AppState`:**
  - `librarySearch`, `libraryFilter` and `librarySort` become `libraryQuery: LibraryQuery`;
  - add `libraryInfo: LibraryInfo?`;
  - `librarySelection` holds item keys.
- **The view:** passes `state.libraryInfo?.items ?? []`. It only compiles here; Task 9 does the UI.

- [ ] **Step 4: Run the app suite**

Run: `swift test --package-path apps/Lectern`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add apps/Lectern
git commit -m "Library logic: reading status, tags and source filters, groups, sidebar and playback rule"
```

---

### Task 8: Opening a listed book (`ensureImported`)

**Files:**
- Create: `apps/Lectern/Sources/LecternKit/Studio/DiscoveredImporter.swift`
- Modify: `apps/Lectern/Sources/LecternKit/AppState.swift`:
  - `loadStudioData()` and `refreshBooks()` also load `libraryInfo`;
  - add `ensureImported`, `markPlaybackStarted` and `importSteps`;
  - `open(bookID:tab:)` calls `markOpened`.
- Modify: the reader's play entry points, `ReaderState.swift` `playReader(_:at:follow:)` and, if `ReaderLive.swift`
  exists on this branch, `playLive(_:from:follow:)`. Add one line in each, where `readerItem = item` is set:
  `Task { await markPlaybackStarted(bookID: …) }`.
- Test: `apps/Lectern/Tests/LecternKitTests/DiscoveredImporterTests.swift`

**Interfaces:**
- Consumes: `APIClient.importDiscovered`, `library()`, `scanAppleBooks()`, `setStatus`, `markOpened` (Task 6);
  `LibraryModel.statusOnPlay` (Task 7).
- Produces:
  - `enum ImportStep: Equatable, Sendable` with cases `preparing`, `downloading` and `failed(String)`.
  - `struct ImportFailure: Error, Equatable { let message: String }`.
  - `struct DiscoveredImporter: Sendable`, whose injected closures are:
    - `importEntry: @Sendable (String) async throws -> Book`;
    - `requestDownload: @Sendable (String) throws -> Void` (the entry name);
    - `refresh: @Sendable () async throws -> [LibraryItem]` (scan, then `library().items`);
    - `sleep: @Sendable (Double) async throws -> Void`.

    It also has `interval = 2.0` and `timeout = 300.0`, and the method
    `run(_ item: LibraryItem, progress: @Sendable (ImportStep) async -> Void) async -> Result<Book, ImportFailure>`.
    - **Available:** report `preparing`, then import.
    - **A 409 from the import:** report `downloading`, call `requestDownload(item.name)`, then refresh every
      `interval` until the item is `available`. Then report `preparing` and import.
    - **The timeout:** fails with "The book didn't finish downloading from iCloud. Try again in a moment."
    - **Any other `APIClientError.http`:** fails with the service's message.
  - **`AppState` additions:**
    - `importSteps: [String: ImportStep]`;
    - `ensureImported(_ item: LibraryItem) async -> String?`, which returns `item.bookId` at once when set, else runs
      the importer, then calls `replace(book)` and `loadCover`, refreshes `libraryInfo` and returns the id;
    - `markPlaybackStarted(bookID:) async`, which applies `statusOnPlay` through `setStatus`.
  - **The iCloud download** goes through `FileManager.default.startDownloadingUbiquitousItem(at:)` on
    `URL(fileURLWithPath: expand(prefs.appleBooksDir)).appending(path: name)`, falling back to `/usr/bin/brctl download
    <path>` if that throws. Note in the PR that this path could not be exercised live, because there are no
    placeholders on this Mac today.

- [ ] **Step 1: Write the failing tests**

```swift
@Suite("Opening a listed book") struct DiscoveredImporterTests {
    @Test func importsAnAvailableBook() async { /* importEntry returns a Book; expect .success, steps == [.preparing] */ }
    @Test func downloadsFromICloudThenImports() async {
        /* first importEntry throws .http(409,"…"), refresh returns in_icloud once then available;
           expect requestDownload called once with item.name, steps == [.downloading, .preparing], .success */
    }
    @Test func givesUpAfterTheTimeout() async {
        /* refresh always in_icloud, interval 1, timeout 3, sleep no-op;
           expect .failure("The book didn't finish downloading from iCloud. Try again in a moment.") */
    }
    @Test func showsTheServicesReason() async {
        /* importEntry throws .http(422, "Apple Books protects this book, so Lectern can't read it.");
           expect that exact message, and requestDownload never called */
    }
}
```

Write each body in full. A test actor records the steps and calls.

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --package-path apps/Lectern --filter "Opening a listed book"`
Expected: FAIL to compile.

- [ ] **Step 3: Implement `DiscoveredImporter` and the `AppState` additions**

- [ ] **Step 4: Run the app suite**

Run: `swift test --package-path apps/Lectern`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add apps/Lectern
git commit -m "App: open a listed Apple Books book through one import path; playback marks Reading"
```

---

### Task 9: Library page, book page, sidebar and Settings UI

**Files:**
- Modify: `apps/Lectern/Sources/LecternKit/Studio/LibraryView.swift`:
  - header: search, plus Status, Tags (multi-select menu with checkmarks), Source, Show (render) and Sort pickers,
    and a "Group by Status" toggle;
  - table: cover, title, author, status, tag chips, availability note and render status;
  - grouped sections when the toggle is on.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/BookActions.swift`.
  - Listed items get Open, Read, Tune and Render, each running `ensureImported` and then `open(bookID:tab:)`.
  - Every item gets Set Status ▸ and Tags ▸ (checkmarks, New Tag…, Manage Tags…).
  - Remove hides a listed item through `removeDiscovered`; for books it is the existing delete flow.
- Create: `apps/Lectern/Sources/LecternKit/Studio/LibraryTagging.swift`, with these views:
  - `ReadingStatusMenu(keys: [String])`;
  - `TagsMenu(keys: [String])`;
  - `NewTagSheet` (a text field; it applies to the selected keys);
  - `ManageTagsSheet` (rename and delete across items).
- Modify: `apps/Lectern/Sources/LecternKit/Studio/StudioWindow.swift`: when `page == .book`, a `ToolbarItem` with the
  book's `ReadingStatusMenu` and `TagsMenu`, plus "Also in Apple Books" in the subtitle when `link == "matched"`.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/LibrarySidebar.swift`: the Books section iterates
  `LibraryModel.sidebarBooks(...)`, with busy = book ids of running or queued render jobs.
- Modify: `apps/Lectern/Sources/LecternKit/Studio/SettingsView.swift`: a new `Section("Apple Books")` containing:
  - the toggle "Find books in Apple Books";
  - the folder with a Choose… button (the existing `chooseFolder`);
  - "Scan Now", with "Last scan HH:mm · N books";
  - the scan error's message in red, when there is one;
  - "Removed books: N", with a "Show Again" button (`unhideDiscovered`).
- Modify: the `--demo` data (find where demo `Book`s are built: `grep -rn "demo" apps/Lectern/Sources`). Add a
  `LibraryInfo` with four listed items (one In iCloud, one Protected), statuses on several books, and tags.
- Rows of listed items show "Preparing…" or "Downloading from iCloud…" from `state.importSteps[key]`. A failure shows
  the message through the existing `AlertBanner`.

- [ ] **Step 1: Build and snapshot**

Run: `swift build --package-path apps/Lectern && apps/Lectern/.build/debug/Lectern --demo --snapshot /private/tmp/lectern-snap`
Expected: builds. In the PNGs:
- the Library shows the listed items with notes, tag chips and statuses;
- the grouped view has its section headers;
- the Settings PNG shows the Apple Books group.

Look at each PNG and fix what reads wrong.

- [ ] **Step 2: Run the app suite**

Run: `swift test --package-path apps/Lectern`
Expected: all pass.

- [ ] **Step 3: Commit**

```bash
git add apps/Lectern
git commit -m "App: Library filters, tags and status; book page status; Apple Books settings"
```

---

### Task 10: Docs, screenshots, final checks

**Files:**
- Modify: `docs/AUDIOBOOKS.md`: a section "Books from Apple Books". It covers:
  - what is listed;
  - opening a listed book imports it;
  - In iCloud, Protected and Remove;
  - statuses and tags;
  - the Auto-discovered rule;
  - the playback rule;
  - the Settings group;
  - every new `/studio` route and field.
- Modify: `README.md`: one feature line.
- Modify: `PROJECT.md`:
  - code: `discover.py`, `library.py`, `library_api.py`;
  - state: `studio/discovery.json`, `studio/library.json`.
- Modify: the spec: a section "Decisions made in the build" listing:
  - tag filters match all selected tags;
  - `last_opened_at` is stamped when the app opens a book (`PATCH … {"opened": true}`);
  - the iCloud download mechanism;
  - status is not carried across renames;
  - the Home page is unchanged.
- Screenshots:
  - run `--demo --snapshot` into `results/app/`;
  - move superseded PNGs to `results/app/_archive/pre-apple-books/` (move, never delete);
  - run `scripts/readme-images.sh`.

- [ ] **Step 1: Write the docs and regenerate the screenshots**

- [ ] **Step 2: Run both suites and the rename check**

Run: `uv run pytest -q && swift test --package-path apps/Lectern && uv run python scripts/rename_to_lectern.py --check`
Expected: all pass; the rename check finds nothing.

- [ ] **Step 3: Check the logs rule**

Run: `grep -nE "log(ger)?\.(info|warning|error|debug)" src/lectern/studio/discover.py src/lectern/studio/library.py src/lectern/studio/library_api.py`
Expected: every call formats counts, ids or exception type names only.

- [ ] **Step 4: Commit, push, open the PR**

```bash
git add -A docs README.md PROJECT.md results
git commit -m "Docs and screenshots for Apple Books discovery, reading status and tags"
git push
gh pr create --base master --title "Apple Books discovery, reading status and tags" --body-file <a file you write>
```

- **PR body:**
  - what changed, and the test counts;
  - what could not be verified offline:
    - a live scan of the real folder after deploy;
    - an import from it;
    - the iCloud download path;
    - the scan timing on the real library;
  - the end line "🤖 Generated with [Claude Code](https://claude.com/claude-code)".
- Do not merge.
