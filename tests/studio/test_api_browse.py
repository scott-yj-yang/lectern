import logging
import os
from pathlib import Path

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
    assert "“Let other Macs browse this folder” in Settings › Library" in r.json()["error"]["message"]   # the switch's name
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


# ---- fix round 1 ---------------------------------------------------------------------------

def _root(c):
    return c.get("/studio/settings").json()["output_dir"]


def test_hidden_names_are_not_reachable_by_path_or_by_symlink(shelf):
    from pathlib import Path
    c, name = shelf
    root = Path(_root(c))
    book = root / name
    (root / ".hidden").mkdir()
    (root / ".hidden" / "x.txt").write_text("h")
    os.symlink(book / ".DS_Store", book / "viaLink.txt")
    os.symlink(root / ".hidden", book / "viaDir")
    assert c.get("/studio/files/content", params={"path": f"{name}/.DS_Store"}).status_code == 404
    assert c.get("/studio/files", params={"path": ".hidden"}).status_code == 404
    names = [e["name"] for e in c.get("/studio/files", params={"path": name}).json()["entries"]]
    assert "viaLink.txt" not in names and "viaDir" not in names
    assert c.get("/studio/files/content", params={"path": f"{name}/viaLink.txt"}).status_code == 404
    assert c.get("/studio/files/content", params={"path": f"{name}/viaDir/x.txt"}).status_code == 404


def test_unreadable_folders_and_odd_files_give_fixed_answers_and_log_nothing(shelf, caplog):
    from pathlib import Path
    c, name = shelf
    root = Path(_root(c))
    locked = root / "Locked Title"
    locked.mkdir()
    os.mkfifo(root / name / "pipe")
    caplog.set_level(logging.DEBUG)
    locked.chmod(0)
    try:
        r = c.get("/studio/files", params={"path": "Locked Title"})
        assert 400 <= r.status_code < 500 and "Locked" not in r.text
        r = c.get("/studio/files/content", params={"path": "Locked Title/a.m4a"})
        assert 400 <= r.status_code < 500
    finally:
        locked.chmod(0o755)
    names = [e["name"] for e in c.get("/studio/files", params={"path": name}).json()["entries"]]
    assert "pipe" not in names
    assert 400 <= c.get("/studio/files/content", params={"path": f"{name}/pipe"}).status_code < 500
    ours = lectern_logs(caplog)
    assert "Locked" not in ours and "Yosemite" not in ours


def test_the_studios_own_folders_are_not_browsable_even_under_the_root(shelf, settings, tmp_path):
    from pathlib import Path
    c, name = shelf
    keys = tmp_path / "keys"
    keys.mkdir()
    settings.auth["token_file"] = str(keys / "api.token")
    (keys / "api.token").write_text("secret")
    (keys / "remote.token").write_text("secret")
    data = Path(settings.studio["data_dir"]).expanduser()
    data.mkdir(parents=True, exist_ok=True)
    (data / "d.txt").write_text("secret")
    settings.studio["output_dir"] = str(tmp_path)      # the owner pointed the folder above everything
    names = [e["name"] for e in c.get("/studio/files").json()["entries"]]
    assert "Audiobooks" in names and "keys" not in names and "studio" not in names
    for rel in ("keys/api.token", "keys/remote.token", "studio/d.txt", "keys", "studio"):
        for route in ("/studio/files/content", "/studio/files"):
            assert c.get(route, params={"path": rel}).status_code in (400, 404), (route, rel)
    assert c.get("/studio/files/content", params={"path": "keys/api.token"}).status_code == 404
    assert c.get("/studio/files", params={"path": "keys"}).status_code == 404


def test_a_remote_browse_that_is_not_true_is_off(shelf, settings):
    c, _ = shelf
    settings.studio["remote_browse"] = "false"
    r = c.get("/studio/files", headers=remote_headers())
    assert (r.status_code, r.json()["error"]["code"]) == (403, "browse_off")


def test_the_download_name_is_the_requested_one(shelf):
    c, name = shelf
    r = c.get("/studio/files/content", params={"path": f"{name}/inside.m4a"})
    assert r.status_code == 200 and 'filename="inside.m4a"' in r.headers["content-disposition"]


def test_browse_error_codes(shelf):
    from pathlib import Path
    c, name = shelf
    root = Path(_root(c))
    outside = root.parent / "outside"
    outside.mkdir()
    (outside / "secret.txt").write_text("no")
    os.symlink(outside, root / name / "linkdir")
    for bad in ("..", "/etc/hosts", "a\x00b"):
        assert c.get("/studio/files", params={"path": bad}).status_code == 400
    assert c.get("/studio/files/content", params={"path": f"{name}/escape"}).status_code == 404
    assert c.get("/studio/files/content", params={"path": f"{name}/linkdir/secret.txt"}).status_code == 404
    names = [e["name"] for e in c.get("/studio/files", params={"path": name}).json()["entries"]]
    assert "linkdir" not in names and "escape" not in names
    r = c.get("/studio/files", params={"path": f"{name}/01 – Snow.m4a"})
    assert r.status_code == 400 and r.json()["error"]["message"] == "That's a file."
    r = c.get("/studio/files/content", params={"path": name})
    assert r.status_code == 400 and r.json()["error"]["message"] == "That's a folder."


def test_browse_disk_work_runs_off_the_event_loop(shelf, monkeypatch):
    import threading
    c, name = shelf
    seen = []
    from lectern.studio import api as api_mod
    real_list, real_loc = api_mod.list_folder, api_mod.locate_file
    import asyncio

    def on_a_thread(real):
        def run(*a):
            with pytest.raises(RuntimeError):   # an event loop running here would mean the work blocks it
                asyncio.get_running_loop()
            seen.append(threading.current_thread())
            return real(*a)
        return run
    monkeypatch.setattr(api_mod, "list_folder", on_a_thread(real_list))
    monkeypatch.setattr(api_mod, "locate_file", on_a_thread(real_loc))
    c.get("/studio/files")
    c.get("/studio/files/content", params={"path": f"{name}/01 – Snow.m4a"})
    assert len(seen) == 2 and all(t is not threading.main_thread() for t in seen)


def _case_sensitive(path):
    probe = path / "case_probe"
    probe.write_text("x")
    try:
        return not (path / "CASE_PROBE").exists()
    finally:
        probe.unlink()


def test_case_variants_do_not_get_past_the_deny_list(shelf, settings, tmp_path):
    from pathlib import Path
    c, name = shelf
    if _case_sensitive(tmp_path):
        pytest.skip("this volume is case-sensitive: case variants are different names")
    keys = tmp_path / "keys"
    keys.mkdir()
    settings.auth["token_file"] = str(keys / "api.token")
    (keys / "api.token").write_text("secret")
    data = Path(settings.studio["data_dir"]).expanduser()
    data.mkdir(parents=True, exist_ok=True)
    (data / "d.txt").write_text("secret")
    settings.studio["output_dir"] = str(tmp_path)
    for rel in ("KEYS/api.token", "keys/API.TOKEN", "Studio/d.txt"):
        assert c.get("/studio/files/content", params={"path": rel}).status_code == 404, rel
    for rel in ("KEYS", "STUDIO"):
        assert c.get("/studio/files", params={"path": rel}).status_code == 404, rel


def test_the_configured_token_files_are_denied_wherever_the_root_is(shelf, settings, tmp_path):
    c, name = shelf
    settings.token_file.write_text("secret")
    settings.remote_token_file.write_text("secret")
    settings.studio["output_dir"] = str(tmp_path)   # the key files sit directly in the root (their folder contains it)
    names = [e["name"] for e in c.get("/studio/files").json()["entries"]]
    assert settings.token_file.name not in names and settings.remote_token_file.name not in names
    for f in (settings.token_file, settings.remote_token_file):
        assert c.get("/studio/files/content", params={"path": f.name}).status_code == 404


def test_an_unreadable_file_is_refused_before_the_response_starts(shelf, caplog):
    from pathlib import Path
    if os.geteuid() == 0:
        pytest.skip("root can read anything")
    c, name = shelf
    f = Path(_root(c)) / name / "Locked Chapter.m4a"
    f.write_bytes(b"z")
    caplog.set_level(logging.DEBUG)
    f.chmod(0)
    try:
        r = c.get("/studio/files/content", params={"path": f"{name}/Locked Chapter.m4a"})
        assert r.status_code == 404 and r.json()["error"]["message"] == "No such file in the audiobooks folder."
    finally:
        f.chmod(0o644)
    ours = lectern_logs(caplog)
    assert "Locked" not in ours and "Yosemite" not in ours


def test_a_symlink_loop_in_the_configured_folder_is_a_fixed_error(shelf, settings, tmp_path, caplog):
    c, name = shelf
    loop = tmp_path / "loopy"
    os.symlink(loop, loop)
    settings.studio["output_dir"] = str(loop / "x")
    caplog.set_level(logging.DEBUG)
    r = c.get("/studio/files")
    assert r.status_code == 500 and "loopy" not in r.text and "loopy" not in lectern_logs(caplog)


def test_an_audiobook_being_packaged_is_neither_listed_nor_served(shelf):
    c, name = shelf
    root = c.get("/studio/settings").json()["output_dir"]
    (Path(root) / name / "The Yosemite.tmp.m4b").write_bytes(b"c" * 20)     # build_m4b's partial beside the book
    (Path(root) / name / "Partial.TMP.M4B").write_bytes(b"c" * 20)
    os.symlink(Path(root) / name / "The Yosemite.tmp.m4b", Path(root) / name / "link.m4b")
    names = [e["name"] for e in c.get("/studio/files", params={"path": name}).json()["entries"]]
    assert names == ["01 – Snow.m4a", "inside.m4a", "The Yosemite.m4b"]
    for rel in ("The Yosemite.tmp.m4b", "the yosemite.TMP.m4b", "Partial.TMP.M4B", "link.m4b"):
        r = c.get("/studio/files/content", params={"path": f"{name}/{rel}"})
        assert r.status_code == 404 and r.json()["error"]["message"] == "No such file in the audiobooks folder."
    assert c.get("/studio/files/content", params={"path": f"{name}/The Yosemite.m4b"}).status_code == 200
