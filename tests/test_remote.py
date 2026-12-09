import pytest
from starlette.datastructures import Headers
from lectern.remote import KeyFile, is_remote, write_key

@pytest.mark.parametrize("headers,remote", [
    ({"host": "127.0.0.1:8000"}, False), ({"host": "127.0.0.1"}, False), ({"host": "LOCALHOST:8000"}, False),
    ({"host": "[::1]:8000"}, False), ({"host": "[::1]"}, False),
    ({"host": "studio.tail1234.ts.net"}, True), ({"host": "100.101.102.103:8000"}, True),
    ({"host": "localhost."}, True), ({"host": "127.0.0.1.nip.io"}, True), ({"host": "::1"}, True), ({}, True),
    ({"host": "127.0.0.1:8000", "x-forwarded-for": "100.64.0.7"}, True),
    ({"host": "127.0.0.1:8000", "tailscale-user-login": "owner@example.com"}, True),
])
def test_remote_detection(headers, remote):
    assert is_remote(Headers(headers=headers)) is remote

@pytest.mark.parametrize("host", [
    "[::1]junk", "[::1]:8000junk", "[::1]8000", "127.0.0.1:junk", "127.0.0.1:8000x", "127.0.0.1:", "localhost:80:80",
    "localhost:¹²³", "localhost@evil.example", "127.0.0.1 8000", "[::1",
])
def test_only_a_numeric_port_may_follow_a_loopback_host(host):
    assert is_remote(Headers(headers={"host": host})) is True

def test_key_file_follows_a_rotation_within_the_same_second(tmp_path):
    path = tmp_path / "keys" / "remote.token"
    keys = KeyFile(path)
    assert keys.value() is None and not keys.matches("anything")
    first = write_key(path)
    assert keys.value() == first and keys.matches(first) and len(first) >= 43
    second = write_key(path)                          # same second, new inode: read again
    assert second != first and keys.value() == second and not keys.matches(first)
    assert path.stat().st_mode & 0o777 == 0o600 and path.parent.stat().st_mode & 0o777 == 0o700
    path.unlink()
    assert keys.value() is None

@pytest.fixture
def key_cli(settings, tmp_path, monkeypatch):
    from lectern import cli
    settings.auth["remote_token_file"] = str(tmp_path / "keys" / "remote.token")
    monkeypatch.setattr(cli, "_settings", lambda: settings)
    monkeypatch.setattr(cli, "tailscale_address", lambda: "https://studio.example.ts.net")
    return cli, settings.remote_token_file

def test_remote_key_is_created_once_and_printed_with_the_address(key_cli, capsys):
    cli, path = key_cli
    assert cli.main(["remote-key"]) == 0
    out, key = capsys.readouterr().out, path.read_text().strip()
    assert key in out and "https://studio.example.ts.net" in out and path.stat().st_mode & 0o777 == 0o600
    assert cli.main(["remote-key"]) == 0
    again = capsys.readouterr().out
    assert key not in again and "--show" in again and path.read_text().strip() == key

def test_rotate_replaces_and_show_prints(key_cli, capsys):
    cli, path = key_cli
    cli.main(["remote-key"]); old = path.read_text().strip(); capsys.readouterr()
    assert cli.main(["remote-key", "--rotate"]) == 0
    new = path.read_text().strip()
    assert new != old and new in capsys.readouterr().out
    assert cli.main(["remote-key", "--show"]) == 0 and capsys.readouterr().out == new   # piped: no newline

def test_show_without_a_key_says_how_to_make_one(key_cli, capsys):
    cli, _ = key_cli
    assert cli.main(["remote-key", "--show"]) == 1 and "lectern remote-key" in capsys.readouterr().out

def test_tailscale_address_reads_the_magicdns_name():
    from lectern import cli
    class R: stdout = '{"Self": {"DNSName": "mac-studio.tail1234.ts.net."}}'
    assert cli.tailscale_address(run=lambda *a, **k: R()) == "https://mac-studio.tail1234.ts.net"
    assert cli.tailscale_address(run=lambda *a, **k: (_ for _ in ()).throw(OSError())) is None

def test_a_non_ascii_key_is_refused_not_an_error(tmp_path):
    keys = KeyFile(tmp_path / "remote.token"); write_key(tmp_path / "remote.token")
    assert keys.matches("clé-ключ") is False

def test_no_lan_bind_while_a_remote_key_exists(settings, monkeypatch):
    from lectern.server import bind_refusal
    monkeypatch.setenv("LECTERN_ALLOW_NONLOCAL", "1")
    assert "remote key" in bind_refusal("0.0.0.0", settings)
    assert bind_refusal("127.0.0.1", settings) is None
    settings.remote_token_file.unlink()
    assert bind_refusal("0.0.0.0", settings) is None                 # the old opt-in still works without a key
    monkeypatch.delenv("LECTERN_ALLOW_NONLOCAL")
    assert "Tailscale Serve" in bind_refusal("0.0.0.0", settings)
