from __future__ import annotations

import os
import stat
import zipfile

import pytest

from lectern.studio.ingest import IngestError
from lectern.studio.store import Store

from .conftest import make_epub, make_epub_folder

LOREM = " ".join(["The river ran clear and cold beneath the granite walls."] * 8)


def test_import_book_idempotent(tmp_path):
    store = Store(tmp_path / "studio")
    src = make_epub(tmp_path, [("Chapter 1<br/>Rivers", [LOREM])])
    book = store.import_book(src)
    again = store.import_book(src)
    assert again.id == book.id and len(store.books()) == 1
    assert (store.book_dir(book.id) / "source.epub").exists()
    assert store.book(book.id).sections[0].title == "Rivers"
    mode = stat.S_IMODE((store.book_dir(book.id) / "book.json").stat().st_mode)
    assert mode == 0o600


def test_write_json_atomic_and_delete(tmp_path):
    store = Store(tmp_path / "studio")
    store.write_json("jobs/j1/state.json", {"a": 1})
    assert store.read_json("jobs/j1/state.json") == {"a": 1}
    assert store.read_json("missing.json", default={}) == {}
    book = store.import_book(make_epub(tmp_path, [("Chapter 1", [LOREM])]))
    store.delete_book(book.id)
    assert store.books() == []


def test_concurrent_writes_are_safe(tmp_path):
    """I3: the job thread, API threads and the GPU worker can save the same state file at once."""
    import json
    import threading

    store = Store(tmp_path / "studio")
    errors = []

    def writer(n):
        for i in range(100):
            try:
                store.write_json("jobs/j1/state.json", {"writer": n, "i": i, "pad": "x" * 2000})
            except Exception as exc:  # noqa: BLE001
                errors.append(exc)

    threads = [threading.Thread(target=writer, args=(n,)) for n in range(4)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert errors == []
    assert json.loads(store.path("jobs/j1/state.json").read_text())["pad"] == "x" * 2000
    assert not [p for p in store.path("jobs/j1").iterdir() if p.name != "state.json"]


def test_import_an_unpacked_epub_folder(tmp_path):
    """Apple Books keeps the EPUBs in its library as folders: one imports like the file would."""
    store = Store(tmp_path / "studio")
    folder = make_epub_folder(tmp_path, [("Chapter 1<br/>Rivers", [LOREM])], title="Meditations")
    book = store.import_book(folder)
    assert book.title == "Meditations" and book.sections[0].title == "Rivers"
    source = store.book_dir(book.id) / "source.epub"
    with zipfile.ZipFile(source) as z:
        first = z.infolist()[0]
        assert first.filename == "mimetype" and first.compress_type == zipfile.ZIP_STORED
        assert z.read("mimetype") == b"application/epub+zip"
        assert "OEBPS/content.opf" in z.namelist()
    assert stat.S_IMODE(source.stat().st_mode) == 0o600
    assert store.book_meta(book.id)["source_name"] == "Folder Book.epub"
    assert not [p for p in (tmp_path / "studio").iterdir() if p.name not in ("books", "enrich", "takes", "jobs")]


def test_the_same_folder_is_the_same_book(tmp_path):
    """Finder litter and new timestamps don't make a second copy of the book."""
    store = Store(tmp_path / "studio")
    folder = make_epub_folder(tmp_path, [("Chapter 1", [LOREM])])
    book = store.import_book(folder)
    (folder / ".DS_Store").write_bytes(b"finder")
    for p in folder.rglob("*"):
        os.utime(p, (1_700_000_000, 1_700_000_000))
    assert store.import_book(folder).id == book.id and len(store.books()) == 1


def test_a_symlink_inside_the_folder_is_not_followed(tmp_path):
    store = Store(tmp_path / "studio")
    folder = make_epub_folder(tmp_path, [("Chapter 1", [LOREM])])
    secret = tmp_path / "secret.txt"
    secret.write_text("private")
    (folder / "OEBPS" / "secret.txt").symlink_to(secret)
    book = store.import_book(folder)
    with zipfile.ZipFile(store.book_dir(book.id) / "source.epub") as z:
        assert "OEBPS/secret.txt" not in z.namelist()


def test_a_folder_that_is_not_an_epub_is_refused(tmp_path):
    store = Store(tmp_path / "studio")
    folder = tmp_path / "Notes.epub"
    (folder / "OEBPS").mkdir(parents=True)
    with pytest.raises(IngestError, match="EPUB"):
        store.import_book(folder)


def test_a_folder_still_in_icloud_says_so(tmp_path):
    """iCloud can leave placeholders (`.name.icloud`) instead of a book's files until they're downloaded."""
    store = Store(tmp_path / "studio")
    folder = make_epub_folder(tmp_path, [("Chapter 1", [LOREM])])
    (folder / "OEBPS" / "ch1.xhtml").rename(folder / "OEBPS" / ".ch1.xhtml.icloud")
    with pytest.raises(IngestError, match="iCloud"):
        store.import_book(folder)


def test_reingest_repairs_the_text_and_keeps_your_choices(tmp_path):
    store = Store(tmp_path / "studio")
    good = "She wasn\u2019t sure."
    book = store.import_book(make_epub(tmp_path, [("Chapter 1<br/>Snow", [good]), ("Chapter 2<br/>Rain", [LOREM])]))
    data = store.read_json(f"books/{book.id}/book.json")           # as an import before the fix stored it
    data["sections"][0]["paragraphs"][0]["text"] = good.encode().decode("latin-1")
    data["sections"][1]["include"], data["sections"][1]["reason"] = False, "excluded by you"
    data["meta"]["status"] = "tuning"
    store.write_json(f"books/{book.id}/book.json", data)
    fixed = store.reingest_book(book.id)
    assert fixed.id == book.id and fixed.sections[0].paragraphs[0].text == good
    again = store.book(book.id)
    assert again.sections[0].paragraphs[0].text == good
    assert (again.sections[1].include, again.sections[1].reason) == (False, "excluded by you")
    assert store.book_meta(book.id)["status"] == "tuning"
