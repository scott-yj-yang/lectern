from __future__ import annotations

import stat

from academic_tts.studio.store import Store

from .conftest import make_epub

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
