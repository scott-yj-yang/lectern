"""scripts/test-app.sh: `swift test`'s own answer, and a look at the main thread when the tests take too long."""

from __future__ import annotations

import os
import shutil
import subprocess

import pytest

from lectern.config import PROJECT_ROOT

# What `sample` writes, shortened: the heaviest branch first at every step.
SAMPLED = """\
Call graph:
    1700 Thread_1: Main Thread   DispatchQueue_<multiple>
    + 1700 start  (in dyld) + 1
    +   1690 aTestThatWaits()  (in LecternKitTests) + 2
    +   ! 1690 a_font_that_never_comes  (in CoreText) + 3
    +   10 another  (in AppKit) + 4
    1700 Thread_2
    + 1700 start_wqthread  (in libsystem_pthread.dylib) + 5
"""


@pytest.fixture
def script(tmp_path):
    """The script in a project of its own. Its `swift test` says its options, does what `TESTS` says, and ends with 3."""
    (tmp_path / "scripts").mkdir()
    shutil.copy(PROJECT_ROOT / "scripts" / "test-app.sh", tmp_path / "scripts")
    (tmp_path / "sampled.txt").write_text(SAMPLED)
    for name, text in {
        "swift": 'if [ "$1" = build ]; then exit "$BUILD"; fi\necho "$@"\necho $$ > pid\neval "$TESTS"\nexit 3',
        "pgrep": 'echo >> asked\n[ "$*" = "-P $(cat pid) swiftpm-testing" ] && echo 4711',
        "sample": '[ "$1" = 4711 ] || exit 1\nwhile [ "$1" != -file ]; do shift; done\ncp sampled.txt "$2"',
    }.items():
        file = tmp_path / "bin" / name
        file.parent.mkdir(exist_ok=True)
        file.write_text(f"#!/bin/sh\n{text}\n")
        file.chmod(0o755)

    def run(*args, **env):
        return subprocess.run(["scripts/test-app.sh", *args], cwd=tmp_path, capture_output=True, text=True, timeout=60, env={
            **os.environ, "PATH": f"{tmp_path / 'bin'}:{os.environ['PATH']}", "BUILD": "0", "TESTS": ":", **env})
    return run


def test_it_ends_as_swift_test_does(script):
    r = script("--filter", "Reader")
    assert r.returncode == 3 and r.stdout == "test --skip-build --package-path apps/Lectern --filter Reader\n"
    assert script(BUILD="1").returncode == 1


def test_it_says_what_holds_slow_tests_up(script):
    until_the_second_look = "touch asked; for i in $(seq 900); do [ $(wc -l < asked) -ge 2 ] && break; sleep 0.05; done"
    r = script(TESTS=until_the_second_look, LECTERN_LOOK_AFTER="0.2 0.2 60")       # the first is printed by then
    assert r.returncode == 3
    looked = r.stdout.split("The tests still run.")[1].splitlines()[1:]
    assert looked[:4] == ["1700 Thread_1: Main Thread   DispatchQueue_<multiple>", "1700 start  (in dyld) + 1",
                          "1690 aTestThatWaits()  (in LecternKitTests) + 2", "1690 a_font_that_never_comes  (in CoreText) + 3"]
    assert "another" not in r.stdout and "start_wqthread" not in r.stdout
