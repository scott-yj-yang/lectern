"""Tests share this Mac with the live service and its LM Studio: none may load or unload a real model.

On 2026-12-08 two runs of this suite unloaded the LLM under a live render: the `client` fixture built
the app with the real LM Studio client, and JobManager.start's crash cleanup ran the real
`lms unload atts-enricher` (LM Studio's server log: unloadModel from lms-cli at 21:49:22 and
21:51:04, inside the two runs; the render paused with "Model unloaded.").
"""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest


def test_running_lm_studios_cli_is_refused():
    with pytest.raises(PermissionError, match="LM Studio"):
        subprocess.run([str(Path.home() / ".lmstudio/bin/lms"), "ps"], capture_output=True)


def test_the_app_under_test_never_reaches_the_real_lm_studio(client):
    llm = client.app.state.studio.llm
    assert llm.base_url != "http://127.0.0.1:1234"
    assert not llm.lms_path.exists()
    assert llm.unload() is False   # unreachable server, no CLI: nothing of the live service is touched


def test_the_cli_never_reaches_the_live_service():
    """`lectern studio …` and `lectern mcp` talk to the service through `cli.api`; in tests it points at a
    closed port, so a test that forgets its fake gets "unreachable" instead of driving live renders."""
    from lectern import cli

    assert cli._base() == "http://127.0.0.1:9"
    code, body = cli.api("GET", "/studio/jobs", timeout=2)
    assert code == 0 and "error" in body


def test_listing_an_apple_books_folder_is_refused(tmp_path):
    """Discovery lists Apple Books' iCloud folder; tests must use their own temporary folders, never the real
    library (the tripwire matches the folder's name, so this checks it on a stand-in under tmp_path)."""
    import os
    stand_in = tmp_path / "Mobile Documents" / "iCloud~com~apple~iBooks" / "Documents"
    stand_in.mkdir(parents=True)
    with pytest.raises(PermissionError, match="Apple Books"):
        os.scandir(stand_in)
    with pytest.raises(PermissionError, match="Apple Books"):
        os.listdir(stand_in)


def test_tests_never_touch_the_real_key_files(settings, tmp_path):
    for path in (settings.token_file, settings.remote_token_file):
        assert path.is_relative_to(tmp_path)


def test_reading_the_gpu_is_refused():
    with pytest.raises(PermissionError, match="GPU"):
        subprocess.run(["/usr/sbin/ioreg", "-r", "-d", "1", "-c", "IOAccelerator"], capture_output=True)


def test_asking_icloud_to_download_is_refused():
    with pytest.raises(PermissionError, match="iCloud"):
        subprocess.run(["/usr/bin/brctl", "download", "/nonexistent"], capture_output=True)
