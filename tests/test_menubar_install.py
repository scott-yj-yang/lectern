"""The menu bar launch agent starts the SwiftUI app; `atts menubar --python` keeps the
old PyObjC menu as a fallback."""

from __future__ import annotations

from academic_tts import cli


def test_app_template_launches_swiftui_binary():
    text = cli.render_menubar_plist(python=False)
    assert "Academic TTS.app/Contents/MacOS/AcademicTTS" in text
    assert "academic_tts.menubar" not in text and "@HOME@" not in text and "@PROJECT@" not in text
    assert "<key>SuccessfulExit</key>" in text   # quitting keeps it closed until next login


def test_python_template_is_the_fallback():
    text = cli.render_menubar_plist(python=True)
    assert "academic_tts.menubar" in text and "AcademicTTS.app" not in text


def test_login_launch_is_marked():
    """launchd starts the app at login with --login (menu bar only); opening it yourself shows the Studio."""
    text = cli.render_menubar_plist(python=False)
    assert "<string>--login</string>" in text


def test_running_copies_match_the_app_binary_only(monkeypatch, tmp_path):
    """Reinstalling quits copies of the app that launchd doesn't own (opened by hand); nothing else."""
    exe = tmp_path / "Academic TTS.app/Contents/MacOS/AcademicTTS"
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
    exe = tmp_path / "AcademicTTS"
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
