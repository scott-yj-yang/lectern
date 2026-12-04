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
