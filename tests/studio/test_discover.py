"""The Apple Books scanner: a metadata-only listing of the folder, incremental, read-only."""

from __future__ import annotations

import os
import re
import shutil
import time
import unicodedata
from pathlib import Path

from lectern.studio.discover import Discovery, downloads_landed, entry_id, match_key, real_name, scan
from lectern.studio.library import Library
from lectern.studio.store import Store

from .conftest import make_apple_books, make_epub, make_epub_folder, make_placeholder


def _scan(folder, previous=None, books=(), keep=(), now=100.0, read=None):
    kw = {"read": read} if read else {}
    return scan(folder, previous, books=list(books), keep=set(keep), now=now, **kw)


def test_names_ids_and_match_keys():
    assert real_name(".Cloud.epub.icloud") == "Cloud.epub" and real_name("Paper.pdf") == "Paper.pdf"
    assert entry_id(unicodedata.normalize("NFD", "Café.epub")) == entry_id("Café.epub")
    assert re.fullmatch(r"d_[0-9a-f]{10}", entry_id("A.epub"))
    assert match_key("  The Title ", "X") == match_key("the title", "x")
    assert match_key(None, "X") is None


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
    assert by_name["Zip.epub"]["availability"] == "available"
    assert by_name["Cloud.epub"]["availability"] == "in_icloud" and by_name["Cloud.epub"]["size"] == 1234
    assert by_name["Locked.epub"]["availability"] == "protected"
    assert entry_id(".Cloud.epub.icloud") == entry_id("Cloud.epub")
    assert idx["scan_error"] is None and idx["scanned_at"] == 100.0


def test_an_unchanged_scan_reads_nothing(tmp_path):
    ab = make_apple_books(tmp_path)
    for i in range(50):
        make_epub_folder(ab, [("C", ["x."])], name=f"B{i}.epub", title=f"B{i}")
    first = _scan(ab)
    reads = []
    second = _scan(ab, first, now=200.0, read=lambda p: reads.append(p) or p.read_bytes())
    assert reads == [] and len(second["entries"]) == 50
    assert all(e["last_seen"] == 200.0 and e["first_seen"] == 100.0 for e in second["entries"].values())


def test_a_changed_book_is_read_again(tmp_path):
    ab = make_apple_books(tmp_path)
    book = make_epub_folder(ab, [("C", ["x."])], name="A.epub", title="Old")
    first = _scan(ab)
    opf = book / "OEBPS" / "content.opf"
    opf.write_text(opf.read_text().replace("<dc:title>Old</dc:title>", "<dc:title>New title</dc:title>"))
    assert _scan(ab, first)["entries"][entry_id("A.epub")]["title"] == "New title"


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


def test_a_link_to_a_deleted_book_is_cleared(tmp_path):
    ab = make_apple_books(tmp_path)
    make_epub_folder(ab, [("C", ["x."])], name="Snow.epub", title="Snow")
    first = _scan(ab)
    first["entries"][entry_id("Snow.epub")].update(book_id="b_gone", link="opened")
    again = _scan(ab, first)["entries"][entry_id("Snow.epub")]
    assert (again["book_id"], again["link"]) == (None, None)
    kept = _scan(ab, first, books=[{"id": "b_gone", "source_name": None, "title": "?", "author": None}])
    assert kept["entries"][entry_id("Snow.epub")]["link"] == "opened"


def test_a_missing_folder_is_an_error_not_an_empty_library(tmp_path):
    ab = make_apple_books(tmp_path)
    make_epub_folder(ab, [("C", ["x."])], name="A.epub")
    first = _scan(ab)
    shutil.rmtree(ab)
    second = _scan(ab, first, now=200.0)
    assert second["scan_error"]["code"] == "not_found"
    assert second["entries"] == first["entries"]


def test_a_folder_macos_refuses_is_not_allowed(tmp_path, monkeypatch):
    import os
    ab = make_apple_books(tmp_path)
    def refuse(path):
        raise PermissionError(1, "Operation not permitted")
    monkeypatch.setattr(os, "scandir", refuse)
    idx = _scan(ab)
    assert idx["scan_error"]["code"] == "not_allowed" and "Privacy" in idx["scan_error"]["message"]
    assert idx["entries"] == {}


def test_a_half_synced_book_recovers_on_the_next_scan(tmp_path):
    ab = make_apple_books(tmp_path)
    book = make_epub_folder(ab, [("C", ["x."])], name="A.epub")
    opf = book / "OEBPS" / "content.opf"; saved = opf.read_bytes(); opf.unlink()
    first = _scan(ab)
    assert first["entries"][entry_id("A.epub")]["availability"] == "unreadable"
    opf.write_bytes(saved)
    assert _scan(ab, first)["entries"][entry_id("A.epub")]["availability"] == "available"


def test_a_downloaded_placeholder_is_read_as_a_book(tmp_path):
    ab = make_apple_books(tmp_path)
    ph = make_placeholder(ab, "Cloud.epub")
    first = _scan(ab)
    ph.unlink()
    make_epub_folder(ab, [("C", ["x."])], name="Cloud.epub", title="Cloud")
    e = _scan(ab, first, now=200.0)["entries"][entry_id("Cloud.epub")]
    assert (e["availability"], e["kind"], e["title"], e["first_seen"]) == ("available", "epub_folder", "Cloud", 100.0)


def test_one_book_that_cannot_be_stat_ed_does_not_stop_the_scan(tmp_path):
    ab = make_apple_books(tmp_path)
    locked = make_epub_folder(ab, [("C", ["x."])], name="A.epub")
    make_epub_folder(ab, [("C", ["x."])], name="B.epub")
    first = _scan(ab)
    os.chmod(locked / "OEBPS", 0)
    try:
        second = _scan(ab, first, now=200.0)
    finally:
        os.chmod(locked / "OEBPS", 0o755)
    assert second["scan_error"] is None
    assert second["entries"][entry_id("A.epub")]["availability"] == "unreadable"
    assert second["entries"][entry_id("B.epub")]["availability"] == "available"
    assert _scan(ab, second)["entries"][entry_id("A.epub")]["availability"] == "available"   # and it recovers


def _evict(monkeypatch, paths):
    """iCloud's "Optimize Mac Storage" on current macOS leaves an evicted file where it was, flagged dataless (no
    `.icloud` placeholder); a test can't set the flag, so it says which paths have it."""
    import lectern.studio.ingest as ingest_mod
    monkeypatch.setattr(ingest_mod, "is_dataless", lambda p: Path(p).resolve() in {q.resolve() for q in paths})


def test_an_evicted_file_is_in_icloud_until_downloaded(tmp_path, monkeypatch):
    ab = make_apple_books(tmp_path)
    (ab / "Paper.pdf").write_bytes(b"%PDF-1.4")
    evicted = {ab / "Paper.pdf"}
    _evict(monkeypatch, evicted)
    first = _scan(ab)
    assert first["entries"][entry_id("Paper.pdf")]["availability"] == "in_icloud"
    evicted.clear()                      # downloaded: same mtime and size, only the flag changed
    second = _scan(ab, first)
    assert second["entries"][entry_id("Paper.pdf")]["availability"] == "available"
    evicted.add(ab / "Paper.pdf")        # evicted again later
    assert _scan(ab, second)["entries"][entry_id("Paper.pdf")]["availability"] == "in_icloud"


def test_an_evicted_book_folder_is_not_read(tmp_path, monkeypatch):
    ab = make_apple_books(tmp_path)
    book = make_epub_folder(ab, [("C", ["x."])], name="A.epub", title="A")
    opf = book / "OEBPS" / "content.opf"
    evicted = {opf}
    _evict(monkeypatch, evicted)
    reads = []
    first = _scan(ab, read=lambda p: reads.append(Path(p).resolve()) or p.read_bytes())
    assert first["entries"][entry_id("A.epub")]["availability"] == "in_icloud"
    assert opf.resolve() not in reads    # reading it would make iCloud download it, inside the scan
    evicted.clear()
    assert _scan(ab, first)["entries"][entry_id("A.epub")]["availability"] == "available"


def test_a_downloaded_book_counts_as_landed(tmp_path, monkeypatch):
    ab = make_apple_books(tmp_path)
    (ab / "Paper.pdf").write_bytes(b"%PDF-1.4")
    opf = make_epub_folder(ab, [("C", ["x."])], name="A.epub", title="A") / "OEBPS" / "content.opf"
    evicted = {ab / "Paper.pdf", opf}
    _evict(monkeypatch, evicted)
    idx = _scan(ab)
    assert downloads_landed(ab, idx) is False
    evicted.discard(ab / "Paper.pdf")     # the PDF came down
    assert downloads_landed(ab, idx) is True
    evicted.add(ab / "Paper.pdf"); evicted.discard(opf)   # or the book folder did
    assert downloads_landed(ab, idx) is True


def test_a_book_still_in_icloud_does_not_count_as_landed(tmp_path, monkeypatch):
    ab = make_apple_books(tmp_path)
    placeholder = make_placeholder(ab, "Cloud.epub")
    (ab / "Paper.pdf").write_bytes(b"%PDF-1.4")
    _evict(monkeypatch, {ab / "Paper.pdf"})
    idx = _scan(ab)
    reads = []
    assert downloads_landed(ab, idx, read=lambda p: reads.append(Path(p).resolve()) or Path(p).read_bytes()) is False
    assert placeholder.resolve() not in reads and (ab / "Paper.pdf").resolve() not in reads


def test_a_partly_downloaded_folder_has_not_landed(tmp_path, monkeypatch):
    ab = make_apple_books(tmp_path)
    book = make_epub_folder(ab, [("C", ["x."])], name="A.epub", title="A")
    container, opf = book / "META-INF" / "container.xml", book / "OEBPS" / "content.opf"
    evicted = {container, opf}
    _evict(monkeypatch, evicted)
    idx = _scan(ab)
    evicted.discard(container)            # the container came down, the OPF hasn't yet
    assert downloads_landed(ab, idx) is False
    evicted.clear()
    assert downloads_landed(ab, idx) is True


def test_removed_entries_and_an_unlistable_folder_do_not_count(tmp_path, monkeypatch):
    ab = make_apple_books(tmp_path)
    (ab / "Paper.pdf").write_bytes(b"%PDF-1.4")
    evicted = {ab / "Paper.pdf"}
    _evict(monkeypatch, evicted)
    idx = _scan(ab)
    entry = idx["entries"][entry_id("Paper.pdf")]
    entry["removed"] = True
    evicted.clear()
    assert downloads_landed(ab, idx) is False
    entry["removed"] = False
    assert downloads_landed(tmp_path / "nope", idx) is False
    assert downloads_landed(ab, idx) is True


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
    make_epub(ab, [("C", ["x."])], name="Z.epub", cover=True); (ab / "P.pdf").write_bytes(b"%PDF-1.4")
    before = {p: (p.stat().st_mtime_ns, p.stat().st_size) for p in ab.rglob("*")}
    _scan(ab); _scan(ab, _scan(ab))
    assert {p: (p.stat().st_mtime_ns, p.stat().st_size) for p in ab.rglob("*")} == before


# ---- the runner ------------------------------------------------------------------------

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
    assert counts["error"] is None and counts["removed"] == 0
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


def test_the_thread_scans_soon_after_a_download_lands(tmp_path, monkeypatch):
    d, store, ab = _discovery(tmp_path)
    d.settings.studio["discover_quick_check_s"] = 0.5      # the full rescan stays 300 s away
    (ab / "Paper.pdf").write_bytes(b"%PDF-1.4")
    evicted = {ab / "Paper.pdf"}
    _evict(monkeypatch, evicted)
    eid = entry_id("Paper.pdf")

    def wait_for(value, seconds):
        deadline = time.monotonic() + seconds
        while (got := (d.index().get("entries", {}).get(eid) or {}).get("availability")) != value \
                and time.monotonic() < deadline:
            time.sleep(0.05)
        return got

    d.start()
    try:
        assert wait_for("in_icloud", 5) == "in_icloud"
        evicted.clear()
        assert wait_for("available", 3) == "available"
    finally:
        t0 = time.monotonic()
        d.stop()
        assert time.monotonic() - t0 < 1


def test_the_quick_check_interval_has_a_default_and_a_floor(tmp_path):
    d, store, ab = _discovery(tmp_path)
    assert d.quick_interval() == 5.0
    d.settings.studio["discover_quick_check_s"] = 0.01
    assert d.quick_interval() == 0.5


def test_links_hiding_and_covers(tmp_path):
    d, store, ab = _discovery(tmp_path)
    make_epub_folder(ab, [("C", ["x."])], name="A.epub", cover=True)
    make_epub(ab, [("C", ["x."])], name="Z.epub", cover=True)
    d.scan_now()
    a, z = entry_id("A.epub"), entry_id("Z.epub")
    assert d.path_of(a) == ab / "A.epub"
    data, mime = d.cover(a)
    assert mime == "image/jpeg" and data.startswith(b"\xff\xd8")
    assert d.cover(z)[1] == "image/jpeg"
    d.set_link(a, "b_1", "opened")
    assert (d.entry(a)["book_id"], d.entry(a)["link"]) == ("b_1", "opened")
    d.unlink_book("b_1")
    assert d.entry(a)["book_id"] is None
    d.hide(a); d.hide(z)
    assert d.scan_now()["removed"] == 2 and d.entry(a)["removed"] is True
    assert d.unhide_all() == 2 and not d.entry(a)["removed"]


def test_request_icloud_download_only_asks_brctl(tmp_path):
    from lectern.studio.discover import request_icloud_download
    seen = []

    class R:
        returncode = 0
    assert request_icloud_download(tmp_path / "Cloud.epub", run=lambda argv, **k: seen.append(argv) or R()) is True
    assert seen == [["/usr/bin/brctl", "download", str(tmp_path / "Cloud.epub")]]
