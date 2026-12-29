"""/studio/library, /studio/discovery and /studio/discovered: one list of imported books and listed Apple Books
entries, reading status and tags, and importing a listed book when it is opened."""

from __future__ import annotations

from pathlib import Path

import pytest

from .conftest import make_apple_books, make_epub_folder, make_placeholder
from .test_api_studio import P1, P2, api  # noqa: F401  (the app fixture)


@pytest.fixture
def lib_api(api):  # noqa: F811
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
    assert items["Snow"]["has_cover"] is True and items["Snow"]["cover_url"] == f"/studio/discovered/{items['Snow']['key']}/cover"
    assert items["Mine"]["kind"] == "book" and items["Mine"]["key"] == hand["id"] and items["Mine"]["auto_discovered"] is False
    assert items["Mine"]["render_status"] == "new" and items["Mine"]["added_at"] > 0
    assert lib["discover_enabled"] is True and lib["entries"] == 1 and lib["removed"] == 0
    assert lib["scan_error"] is None and lib["scanned_at"] > 0 and lib["tags"] == []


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
    assert items[0]["availability"] == "available"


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


def test_a_book_still_downloading_answers_in_icloud(lib_api):
    c, tmp_path, ab = lib_api
    folder = make_epub_folder(ab, [("C", [P1])], name="Half.epub", title="Half")
    (folder / "OEBPS" / ".ch2.xhtml.icloud").write_bytes(b"bplist00")   # one file iCloud hasn't brought down yet
    c.post("/studio/discovery/scan")
    key = c.get("/studio/library").json()["items"][0]["key"]
    r = c.post(f"/studio/discovered/{key}/import")
    assert r.status_code == 409 and r.json()["error"]["code"] == "in_icloud"


def test_batch_rename_delete_and_hide(lib_api):
    c, tmp_path, ab = lib_api
    for n in ("A", "B"):
        make_epub_folder(ab, [("C", [P1])], name=f"{n}.epub", title=n)
    c.post("/studio/discovery/scan")
    keys = [i["key"] for i in c.get("/studio/library").json()["items"]]
    r = c.post("/studio/library/batch", json={"keys": keys, "status": "reading", "add_tags": ["Later"]})
    assert all(i["status"] == "reading" and i["tags"] == ["Later"] for i in r.json()["items"])
    assert c.get("/studio/library").json()["tags"] == ["Later"]
    assert c.post("/studio/library/tags/rename", json={"from": "later", "to": "Soon"}).json()["changed"] == 2
    assert c.delete("/studio/library/tags/Soon").json()["changed"] == 2
    assert c.patch(f"/studio/library/{keys[0]}", json={"tags": ["x" * 41]}).status_code == 400
    assert c.patch("/studio/library/b_nope", json={"status": "reading"}).status_code == 404
    assert c.delete(f"/studio/discovered/{keys[0]}").status_code == 200
    c.post("/studio/discovery/scan")
    lib = c.get("/studio/library").json()
    assert [i["key"] for i in lib["items"]] == [keys[1]] and lib["removed"] == 1
    assert c.post("/studio/discovered/unhide").json()["shown"] == 1


def test_status_left_out_is_kept_and_null_clears_it(lib_api):
    c, tmp_path, ab = lib_api
    make_epub_folder(ab, [("C", [P1])], name="A.epub", title="A")
    c.post("/studio/discovery/scan")
    key = c.get("/studio/library").json()["items"][0]["key"]
    c.patch(f"/studio/library/{key}", json={"status": "finished"})
    assert c.patch(f"/studio/library/{key}", json={"tags": ["T"]}).json()["status"] == "finished"
    assert c.patch(f"/studio/library/{key}", json={"status": None}).json()["status"] is None
    assert c.patch(f"/studio/library/{key}", json={"opened": True}).json()["last_opened_at"] > 0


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


def test_disabled_discovery_lists_only_books(lib_api):
    c, tmp_path, ab = lib_api
    make_epub_folder(ab, [("C", [P1])], name="Snow.epub", title="Snow")
    c.post("/studio/discovery/scan")
    c.app.state.studio.settings.studio["discover_apple_books"] = False
    lib = c.get("/studio/library").json()
    assert lib["discover_enabled"] is False and lib["items"] == []
    assert c.post("/studio/discovery/scan").json() == {"enabled": False}


def test_library_routes_need_the_token_and_an_allowed_login(lib_api):
    c, tmp_path, ab = lib_api
    assert c.get("/studio/library", headers={"Authorization": ""}).status_code == 401
    assert c.get("/studio/library", headers={"tailscale-user-login": "a@b"}).status_code == 403


def test_a_scan_and_an_import_leave_apple_books_untouched(lib_api):
    c, tmp_path, ab = lib_api
    make_epub_folder(ab, [("C", [P1])], name="Snow.epub", title="Snow", cover=True)
    before = {p: (p.stat().st_mtime_ns, p.stat().st_size) for p in ab.rglob("*")}
    c.post("/studio/discovery/scan")
    c.post(f"/studio/discovered/{c.get('/studio/library').json()['items'][0]['key']}/import")
    c.get(f"/studio/discovered/{c.get('/studio/library').json()['items'][0]['key']}/cover")
    assert {p: (p.stat().st_mtime_ns, p.stat().st_size) for p in ab.rglob("*")} == before


def test_a_failed_scan_answers_plainly_and_logs_no_path(lib_api, monkeypatch, caplog):
    c, tmp_path, ab = lib_api
    def boom():
        raise PermissionError(13, "Permission denied", str(ab / "Secret Title.epub"))
    monkeypatch.setattr(c.app.state.studio.discovery, "scan_now", boom)
    r = c.post("/studio/discovery/scan")
    assert r.status_code == 500 and "Secret" not in r.text and r.json()["error"]["code"] == "scan_failed"
    assert "Settings" not in r.json()["error"]["message"]   # the app says it in that very row
    assert "Secret Title" not in caplog.text


def test_an_evicted_book_answers_in_icloud_when_opened(lib_api, monkeypatch):
    import lectern.studio.ingest as ingest_mod
    c, tmp_path, ab = lib_api
    folder = make_epub_folder(ab, [("C", [P1])], name="Snow.epub", title="Snow")
    c.post("/studio/discovery/scan")                     # listed as available
    key = c.get("/studio/library").json()["items"][0]["key"]
    chapter = folder / "OEBPS" / "ch1.xhtml"
    monkeypatch.setattr(ingest_mod, "is_dataless", lambda p: Path(p).resolve() == chapter.resolve())
    r = c.post(f"/studio/discovered/{key}/import")       # evicted since the scan: one file is dataless
    assert r.status_code == 409 and r.json()["error"]["code"] == "in_icloud"
    monkeypatch.setattr(ingest_mod, "is_dataless", lambda p: Path(p).resolve() == folder.resolve())
    assert c.post(f"/studio/discovered/{key}/import").status_code == 409


def test_a_batch_reads_the_listing_once_whatever_its_size(lib_api, monkeypatch):
    c, tmp_path, ab = lib_api
    for n in range(6):
        make_epub_folder(ab, [("C", [P1])], name=f"B{n}.epub", title=f"B{n}")
    c.post("/studio/discovery/scan")
    keys = [i["key"] for i in c.get("/studio/library").json()["items"]]
    discovery = c.app.state.studio.discovery
    calls = []
    real = discovery.index
    monkeypatch.setattr(discovery, "index", lambda: calls.append(1) or real())
    r = c.post("/studio/library/batch", json={"keys": keys, "status": "reading"})
    assert r.status_code == 200 and len(r.json()["items"]) == 6
    assert len(calls) <= 2      # one to resolve the keys, one for the answer: not one per key


def test_a_listed_book_imported_by_hand_keeps_its_status_and_tags(lib_api):
    c, tmp_path, ab = lib_api
    folder = make_epub_folder(ab, [("C", [P1])], name="Snow.epub", title="Snow")
    c.post("/studio/discovery/scan")
    key = c.get("/studio/library").json()["items"][0]["key"]
    c.patch(f"/studio/library/{key}", json={"status": "to_read", "tags": ["Winter"]})
    book = c.post("/studio/books", json={"path": str(folder)}).json()     # the same book, by hand
    c.post("/studio/discovery/scan")                                       # the scan links the entry to it
    items = c.get("/studio/library").json()["items"]
    assert [(i["key"], i["status"], i["tags"], i["link"]) for i in items] == [(book["id"], "to_read", ["Winter"], "matched")]
    assert key not in c.app.state.studio.library.records()


def test_the_studio_asks_icloud_for_a_listed_book(lib_api):
    from conftest import remote_headers
    c, tmp_path, ab = lib_api
    make_placeholder(ab, "Cloud.epub")
    c.post("/studio/discovery/scan")
    key = next(i["key"] for i in c.get("/studio/library").json()["items"])
    asked = []
    c.app.state.studio.discovery.downloader = lambda path: asked.append(path) or True
    r = c.post(f"/studio/discovered/{key}/download", headers=remote_headers())
    assert r.json() == {"requested": True} and asked == [ab / "Cloud.epub"]
    c.app.state.studio.discovery.downloader = lambda path: False
    r = c.post(f"/studio/discovered/{key}/download")
    assert (r.status_code, r.json()["error"]["code"]) == (409, "download_refused")
    assert c.post("/studio/discovered/d_nope/download").status_code == 404


def test_a_book_already_here_needs_no_download(lib_api):
    c, tmp_path, ab = lib_api
    make_epub_folder(ab, [("C", [P1])], name="Snow.epub", title="Snow")
    c.post("/studio/discovery/scan")
    key = next(i["key"] for i in c.get("/studio/library").json()["items"])
    c.app.state.studio.discovery.downloader = lambda path: pytest.fail("asked iCloud for a local book")
    assert c.post(f"/studio/discovered/{key}/download").json() == {"requested": False}


def test_library_changes_compare_their_times(lib_api):
    c, tmp_path, ab = lib_api
    book = c.post("/studio/books", json={"path": str(make_epub_folder(tmp_path, [("C", [P1])], name="M.epub", title="M"))}).json()
    key = book["id"]
    assert c.patch(f"/studio/library/{key}", json={"status": "reading", "changed_at": 2000}).json()["stale"] is False
    r = c.patch(f"/studio/library/{key}", json={"status": "finished", "changed_at": 1000}).json()
    assert (r["stale"], r["status"], r["updated_at"]) == (True, "reading", 2000)
    now = c.patch(f"/studio/library/{key}", json={"tags": ["Later"]}).json()
    assert now["stale"] is False and now["updated_at"] > 2000                # no changed_at: as today
    items = c.post("/studio/library/batch", json={"keys": [key], "status": "abandoned", "changed_at": 1500}).json()["items"]
    assert items[0]["stale"] is True and items[0]["status"] == "reading"
    assert next(i for i in c.get("/studio/library").json()["items"] if i["key"] == key)["updated_at"] == now["updated_at"]


@pytest.mark.parametrize("raw", ["1e999", "-1e999", "NaN", "Infinity"])
def test_a_change_time_that_is_not_a_number_is_refused_and_the_library_still_lists(lib_api, raw):
    c, tmp_path, ab = lib_api
    key = c.post("/studio/books", json={"path": str(make_epub_folder(tmp_path, [("C", [P1])], name="M.epub"))}).json()["id"]
    json_ = {"Content-Type": "application/json"}
    r = c.patch(f"/studio/library/{key}", content=f'{{"status": "reading", "changed_at": {raw}}}', headers=json_)
    assert r.status_code == 400 and r.json()["error"]["param"] == "changed_at"
    r = c.post("/studio/library/batch", content=f'{{"keys": ["{key}"], "status": "reading", "changed_at": {raw}}}',
               headers=json_)
    assert r.status_code == 400
    assert c.get("/studio/library").status_code == 200


@pytest.mark.parametrize("ahead", [lambda now: now * 1000, lambda now: now + 86400])   # milliseconds; a clock ahead
def test_a_change_time_later_than_now_still_applies_and_is_stored_as_now(lib_api, ahead):
    import time
    c, tmp_path, ab = lib_api
    key = c.post("/studio/books", json={"path": str(make_epub_folder(tmp_path, [("C", [P1])], name="M.epub"))}).json()["id"]
    before = time.time()
    r = c.patch(f"/studio/library/{key}", json={"status": "reading", "changed_at": ahead(before)})
    assert r.status_code == 200 and r.json()["stale"] is False and r.json()["status"] == "reading"
    assert before <= r.json()["updated_at"] <= time.time()
    item = c.post("/studio/library/batch", json={"keys": [key], "add_tags": ["X"], "changed_at": ahead(before)}).json()["items"][0]
    assert item["tags"] == ["X"] and before <= item["updated_at"] <= time.time()
    later = c.patch(f"/studio/library/{key}", json={"status": "finished", "changed_at": time.time()}).json()
    assert later["stale"] is False and later["status"] == "finished"   # a later offline change isn't dropped
    assert c.get("/studio/library").status_code == 200
