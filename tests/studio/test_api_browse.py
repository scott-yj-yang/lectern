import logging
import os

import pytest
from conftest import lectern_logs, remote_headers

from .test_api_studio import api  # noqa: F401


@pytest.fixture
def shelf(api):  # noqa: F811
    c, tmp_path = api
    root = tmp_path / "Audiobooks"
    book = root / "John Muir – The Yosemite"
    book.mkdir(parents=True)
    (book / "01 – Snow.m4a").write_bytes(b"a" * 100)
    (book / "The Yosemite.m4b").write_bytes(b"b" * 50)
    (book / ".DS_Store").write_bytes(b"x")
    (tmp_path / "secret.txt").write_text("no")
    os.symlink(tmp_path / "secret.txt", book / "escape")
    os.symlink(book / "01 – Snow.m4a", book / "inside.m4a")
    return c, book.name


def test_browse_lists_the_audiobooks_folder(shelf):
    c, name = shelf
    top = c.get("/studio/files").json()
    assert top["path"] == "" and [(e["name"], e["kind"]) for e in top["entries"]] == [(name, "folder")]
    assert top["entries"][0]["size"] is None
    inner = c.get("/studio/files", params={"path": name}).json()
    assert inner["path"] == name
    assert [e["name"] for e in inner["entries"]] == ["01 – Snow.m4a", "inside.m4a", "The Yosemite.m4b"]
    assert inner["entries"][0]["size"] == 100 and inner["entries"][0]["mtime"] > 0
    assert {e["kind"] for e in inner["entries"]} == {"file"}


def test_browse_is_off_for_remote_callers_until_turned_on_here(shelf):
    c, name = shelf
    r = c.get("/studio/files", headers=remote_headers())
    assert (r.status_code, r.json()["error"]["code"]) == (403, "browse_off")
    r = c.get("/studio/files/content", params={"path": f"{name}/01 – Snow.m4a"}, headers=remote_headers())
    assert (r.status_code, r.json()["error"]["code"]) == (403, "browse_off")
    assert c.get("/studio/settings").json()["remote_browse"] is False
    r = c.patch("/studio/settings", json={"remote_browse": True}, headers=remote_headers())
    assert (r.status_code, r.json()["error"]["code"]) == (403, "local_only")
    r = c.patch("/studio/settings", json={"batch_holdoff_s": 5}, headers=remote_headers())   # remote_browse absent
    assert r.status_code == 200 and r.json()["remote_browse"] is False
    current = c.get("/studio/settings").json()
    assert c.patch("/studio/settings", json=current, headers=remote_headers()).status_code == 200   # same value
    assert c.patch("/studio/settings", json={"remote_browse": True}).json()["remote_browse"] is True
    assert c.get("/studio/files", headers=remote_headers()).status_code == 200


@pytest.mark.parametrize("bad", ["..", "../secret.txt", "/etc/hosts", "~/x", "a/../../secret.txt", "{name}/escape",
                                 "{name}/../../secret.txt", "{name}/nope.m4a", "a\x00b"])
def test_browse_paths_stay_inside_the_audiobooks_folder(shelf, bad):
    c, name = shelf
    for route in ("/studio/files", "/studio/files/content"):
        assert c.get(route, params={"path": bad.format(name=name)}).status_code in (400, 404)


def test_browse_content_serves_ranges_and_logs_no_path(shelf, caplog):
    c, name = shelf
    caplog.set_level(logging.DEBUG)
    c.patch("/studio/settings", json={"remote_browse": True})
    r = c.get("/studio/files/content", params={"path": f"{name}/01 – Snow.m4a"},
              headers={**remote_headers(), "Range": "bytes=0-9"})
    assert r.status_code == 206 and r.content == b"a" * 10
    assert c.get("/studio/files/content", params={"path": name}).status_code == 400
    ours = lectern_logs(caplog)
    assert "Yosemite" not in ours and "Snow" not in ours
