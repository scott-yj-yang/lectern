"""Reading status and tags for library items (books and listed Apple Books entries)."""

from __future__ import annotations

import pytest

from lectern.studio.library import Library, LibraryError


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


def test_an_older_change_never_overwrites_a_newer_one(store):
    lib = Library(store)
    assert lib.patch("b_1", status="reading", changed_at=2000.0)["updated_at"] == 2000.0
    stale = lib.patch("b_1", status="finished", changed_at=1000.0)
    assert stale["stale"] is True and lib.record("b_1")["status"] == "reading"
    assert lib.patch("b_1", tags=["X"], changed_at=3000.0).get("stale") is not True
    assert lib.record("b_1") == {"status": "reading", "tags": ["X"], "updated_at": 3000.0, "last_opened_at": None}


@pytest.mark.parametrize("bad", [1.7e12, 5000.0, 1e300])   # milliseconds, a clock ahead, out of range
def test_a_change_time_later_than_the_studios_clock_is_clamped_and_still_applies(store, bad):
    lib = Library(store)
    assert lib.patch("b_1", status="reading", changed_at=bad, now=1000.0)["updated_at"] == 1000.0
    assert lib.batch(["b_2"], status="reading", changed_at=bad, now=1000.0)["b_2"]["updated_at"] == 1000.0
    later = lib.patch("b_1", status="finished", changed_at=1500.0, now=2000.0)   # a real offline change after it
    assert later.get("stale") is not True and lib.record("b_1")["status"] == "finished"


def test_a_batch_compares_each_key_on_its_own(store):
    lib = Library(store)
    lib.patch("b_new", status="reading", changed_at=2000.0)
    out = lib.batch(["b_new", "b_old"], status="finished", changed_at=1500.0)
    assert out["b_new"]["stale"] is True and out["b_new"]["status"] == "reading"
    assert out["b_old"].get("stale") is not True and out["b_old"]["status"] == "finished"
    assert out["b_old"]["updated_at"] == 1500.0
