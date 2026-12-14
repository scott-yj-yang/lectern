"""The menu bar launch agent starts the SwiftUI app; `lectern menubar --python` keeps the
old PyObjC menu as a fallback."""

from __future__ import annotations

import pytest

from lectern import cli
from lectern.config import PROJECT_ROOT


def test_app_template_launches_swiftui_binary():
    text = cli.render_menubar_plist(python=False)
    assert "Lectern.app/Contents/MacOS/Lectern" in text
    assert "<string>lectern.menubar</string>" not in text and "@HOME@" not in text and "@PROJECT@" not in text
    assert "<key>SuccessfulExit</key>" in text   # quitting keeps it closed until next login


def test_python_template_is_the_fallback():
    text = cli.render_menubar_plist(python=True)
    assert "<string>lectern.menubar</string>" in text and "Lectern.app" not in text


def test_login_launch_is_marked():
    """launchd starts the app at login with --login (menu bar only); opening it yourself shows the Studio."""
    text = cli.render_menubar_plist(python=False)
    assert "<string>--login</string>" in text


def test_running_copies_match_the_app_binary_only(monkeypatch, tmp_path):
    """Reinstalling quits copies of the app that launchd doesn't own (opened by hand); nothing else."""
    exe = tmp_path / "Lectern.app/Contents/MacOS/Lectern"
    listing = "\n".join([
        f"  101 {exe} --login",
        f"  102 {exe}",
        f"  103 {exe}Helper",
        f"  104 /usr/bin/grep {exe}",
        f"  105 /bin/zsh -c {exe} --dump-status-item /tmp/x",
    ])

    class R:
        stdout = listing

    monkeypatch.setattr(cli.subprocess, "run", lambda *a, **k: R())
    assert cli._running_app_copies(exe) == [101, 102]


def test_quit_app_copies_terminates_then_waits(monkeypatch, tmp_path):
    exe = tmp_path / "Lectern"
    alive = {101, 102}
    sent = []

    def fake_kill(pid, sig):
        sent.append((pid, sig))
        if sig != 0:
            alive.discard(pid)
        elif pid not in alive:
            raise ProcessLookupError(pid)

    monkeypatch.setattr(cli, "_running_app_copies", lambda binary: sorted(alive))
    monkeypatch.setattr(cli.os, "kill", fake_kill)
    assert cli._quit_app_copies(exe, timeout=1) == 2
    assert {(101, cli.signal.SIGTERM), (102, cli.signal.SIGTERM)} <= set(sent)
    assert not alive


def test_client_install_builds_the_app_and_never_touches_the_service(monkeypatch, tmp_path):
    calls = []
    monkeypatch.setattr(cli, "MENU_PLIST", tmp_path / "menubar.plist")
    monkeypatch.setattr(cli, "build_app", lambda: True)
    monkeypatch.setattr(cli, "_quit_app_copies", lambda *a, **k: 0)
    monkeypatch.setattr(cli, "ensure_launcher", lambda: pytest.fail("client install made the service launcher"))
    monkeypatch.setattr(cli, "install_service", lambda *a, **k: pytest.fail("client install installed the service"))

    def fake_launchctl(*a, **k):                   # `print` answers 1 ("not loaded"), or _wait_unloaded spins 60 s
        calls.append(a)
        return type("R", (), {"returncode": 1 if a and a[0] == "print" else 0, "stderr": "", "stdout": ""})()

    monkeypatch.setattr(cli, "launchctl", fake_launchctl)
    monkeypatch.setattr(cli, "_wait_unloaded", lambda *a, **k: None)
    assert cli.main(["menubar", "--client"]) == 0
    assert (tmp_path / "menubar.plist").exists()
    assert any(a and a[0] == "bootstrap" for a in calls)
    assert not any(cli.LABEL in " ".join(a) or str(cli.PLIST) in " ".join(a) for a in calls)


def test_client_install_without_swift_fails_instead_of_falling_back(monkeypatch, tmp_path, capsys):
    monkeypatch.setattr(cli, "MENU_PLIST", tmp_path / "menubar.plist")
    monkeypatch.setattr(cli, "build_app", lambda: False)
    monkeypatch.setattr(cli, "ensure_launcher", lambda: pytest.fail("client install made the service launcher"))
    monkeypatch.setattr(cli, "_quit_app_copies", lambda *a, **k: pytest.fail("quit the running app"))
    monkeypatch.setattr(cli, "launchctl", lambda *a, **k: pytest.fail("bootstrapped without an app"))
    assert cli.main(["menubar", "--client"]) == 1
    assert not (tmp_path / "menubar.plist").exists() and "xcode-select --install" in capsys.readouterr().out


def test_package_app_zips_the_app(tmp_path):
    import os
    import subprocess
    import zipfile
    app = tmp_path / "Lectern.app" / "Contents"
    app.mkdir(parents=True)
    (app / "Info.plist").write_text("<plist/>")
    out = tmp_path / "dist"
    r = subprocess.run([str(PROJECT_ROOT / "scripts/package-app.sh"), str(tmp_path / "Lectern.app")],
                       env={**os.environ, "LECTERN_DIST": str(out)}, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    assert "Lectern.app/Contents/Info.plist" in zipfile.ZipFile(out / "Lectern-app.zip").namelist()


def test_package_app_without_an_app_says_to_build_first(tmp_path):
    import os
    import subprocess
    r = subprocess.run([str(PROJECT_ROOT / "scripts/package-app.sh"), str(tmp_path / "Lectern.app")],
                       env={**os.environ, "LECTERN_DIST": str(tmp_path / "dist")}, capture_output=True, text=True)
    assert r.returncode == 1 and "run scripts/build-app.sh first" in (r.stdout + r.stderr)
    assert not (tmp_path / "dist").exists()
