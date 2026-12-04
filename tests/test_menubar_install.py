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
