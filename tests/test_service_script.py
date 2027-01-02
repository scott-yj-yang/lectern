"""scripts/test-service.sh: what it answers for all its processes together."""

from __future__ import annotations

import os
import shutil
import subprocess
import sys

import pytest

from lectern.config import PROJECT_ROOT


@pytest.fixture
def script(tmp_path):
    """The script in a project of its own, two test files with one test each, and what stands in for `uv` there."""
    (tmp_path / "scripts").mkdir()
    shutil.copy(PROJECT_ROOT / "scripts" / "test-service.sh", tmp_path / "scripts")
    (tmp_path / "pytest.ini").touch()
    (tmp_path / "tests").mkdir()
    for name in ("one", "two"):
        (tmp_path / "tests" / f"test_{name}.py").write_text(f"import os\ndef test_{name}(): assert not os.getenv('BROKEN')\n")
    uv = tmp_path / "bin" / "uv"
    uv.parent.mkdir()
    uv.write_text(f'#!/bin/sh\nwhile [ "$1" != pytest ]; do shift; done\nexec "{sys.executable}" -m "$@"\n')
    uv.chmod(0o755)

    def run(*args, command=("scripts/test-service.sh",), **env):
        return subprocess.run([*command, *args], cwd=tmp_path, capture_output=True, text=True,
                              env={**os.environ, "PATH": f"{uv.parent}:{os.environ['PATH']}", "LECTERN_TEST_JOBS": "2", **env})
    return run


def test_no_test_selected_is_not_a_pass(script):
    r = script("-k", "no_such_test_at_all")
    assert r.returncode == 5 and "no test was selected" in r.stderr
    assert script("-k", "test_one").returncode == 0          # a process without a test is fine, as long as one has some


@pytest.mark.parametrize("jobs", ["0", "-1", "two", "1.5"])
def test_a_number_of_processes_it_cannot_start_is_said(script, jobs):
    r = script(LECTERN_TEST_JOBS=jobs)
    assert r.returncode == 4 and r.stderr == f"LECTERN_TEST_JOBS is {jobs}: it takes a whole number, 1 or more\n"


@pytest.mark.parametrize("jobs", ["", "1", "9"])
def test_any_other_number_of_processes_runs_every_test(script, jobs):
    r = script(LECTERN_TEST_JOBS=jobs, BROKEN="1")
    assert r.returncode == 1 and "test_one" in r.stdout and "test_two" in r.stdout


def test_last_failed_after_it_leaves_no_failure_out(script):
    pytest_itself = (sys.executable, "-m", "pytest")
    assert script("tests/test_one.py", command=pytest_itself, BROKEN="1").returncode == 1        # which keeps a list
    assert script(BROKEN="1").returncode == 1
    assert "2 failed" in script("--lf", command=pytest_itself, BROKEN="1").stdout
