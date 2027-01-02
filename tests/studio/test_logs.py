"""The logs say what kind of error it was and where, never what it said: its text can be a piece of a book or a path with
a title in it (invariant 4). The app still gets the text, on the job."""

from __future__ import annotations

import ast
import asyncio
import io
import logging
import re
import sys
import threading
from pathlib import Path

import pytest
from conftest import FakeEngine

import lectern
from lectern.runtime import ModelUnavailable, Runtime
from lectern.server import configure_logging
from lectern.studio.jobs import Step
from lectern.studio.llm import LLMError
from lectern.studio.packaging import PackagePool

from .test_jobs import manager, wait_for

SAID = "the snow came down on us"


@pytest.fixture
def logged(tmp_path, monkeypatch):
    """What both handlers wrote: lectern.log, and standard error (launchd's error log)."""
    root = logging.getLogger()
    handlers, level = root.handlers[:], root.level
    monkeypatch.setattr(threading, "excepthook", threading.excepthook)   # put back what the service replaces
    stderr = io.StringIO()
    monkeypatch.setattr(sys, "stderr", stderr)
    configure_logging(tmp_path / "logs")

    def read() -> tuple[str, str]:
        return (tmp_path / "logs" / "lectern.log").read_text(), stderr.getvalue()
    yield read
    for handler in root.handlers:
        handler.close()
    root.handlers[:] = handlers
    root.setLevel(level)


def _quotes_the_book():
    """An error with the text in it, raised while another one with the text is dealt with."""
    try:
        raise ValueError(SAID)
    except ValueError as exc:
        raise RuntimeError(f"{SAID}, again") from exc


def _says_where(text: str, kind: str = "RuntimeError") -> bool:
    return re.search(rf"{kind} at [\w./]+\.py:\d+", text) is not None


@pytest.mark.parametrize("error, kind, status", [
    (None, "RuntimeError", "failed"), (LLMError("unreachable", SAID), "LLMError", "paused"),
    (ModelUnavailable(SAID), "ModelUnavailable", "paused")])
def test_a_failed_job_logs_the_step_and_the_place_and_tells_the_app_the_rest(tmp_path, logged, error, kind, status):
    class Failing:
        def phases(self, ctx):
            return {"narrate": 1}

        def steps(self, ctx):
            def run(c):
                if error is not None:
                    raise error
                _quotes_the_book()
            yield Step("narrate", "narrate:s01.p001#0", run)

    m = manager(tmp_path, {"render": Failing()})
    try:
        job = m.submit("render", "b_1", {"settings": {}})
        assert wait_for(lambda: m.job(job.id).status == status and m._active is None)
        assert SAID in job.message and SAID in job.events[-1]["text"]
    finally:
        m.stop()
    file, err = logged()
    assert SAID not in file + err
    for text in (file, err):
        line = next(line for line in text.splitlines() if kind in line)
        assert job.id in line and "narrate" in line and "narrate:s01.p001#0" in line and _says_where(line, kind)
    if error is None:
        assert "from ValueError" in file


def test_a_model_that_fails_to_load_logs_no_message(settings, monkeypatch, logged):
    monkeypatch.setattr(FakeEngine, "load", lambda self: _quotes_the_book())
    rt = Runtime(settings)
    rt.add_memory_yield_hook(lambda missing_gb: _quotes_the_book())
    rt.start()
    try:
        with pytest.raises(RuntimeError, match=SAID):
            rt.load("drama3-bf16").future.result(10)
        with pytest.raises(ValueError, match=SAID):
            rt.submit("refused", lambda: (_ for _ in ()).throw(ValueError(SAID))).future.result(10)
    finally:
        rt.stop(5)
    file, err = logged()
    assert SAID not in file + err
    for label in ("load:drama3-bf16", "refused", "memory-yield hook"):
        assert _says_where(next(line for line in err.splitlines() if label in line), r"\w+Error"), label


def test_what_fails_outside_a_job_logs_no_message(logged):
    """The packaging pool, a thread that dies, and the libraries' own traces: a request's (uvicorn), a task's (asyncio,
    which prints the error a second time under its first line)."""
    pool = PackagePool(1)
    pool.rebuild("book.m4b", _quotes_the_book)
    pool.rebuild_now("book.m4b", lambda: None)
    thread = threading.Thread(target=_quotes_the_book, name="worker")
    thread.start()
    thread.join()

    async def serve():
        try:
            _quotes_the_book()
        except RuntimeError as exc:
            logging.getLogger("uvicorn.error").error("Exception in ASGI application\n", exc_info=exc)
            asyncio.get_running_loop().call_exception_handler(
                {"message": "Task exception was never retrieved", "exception": exc, "future": exc})
    asyncio.run(serve())
    file, err = logged()
    for text in (file, err):
        assert SAID not in text and "Traceback" not in text
        for said in ("rebuild", "worker", "Exception in ASGI application", "Task exception was never retrieved"):
            assert said in text, said
        assert len(re.findall(r"RuntimeError at [\w./]+\.py:\d+", text)) == 4


def test_no_line_of_the_service_logs_an_error_itself():
    """Only its kind: `type(exc).__name__`, or `safe_error(exc)`, which adds the places. `exception()` and `exc_info` print
    it all where another program set the logging up."""
    bad = []
    for path in Path(lectern.__file__).parent.rglob("*.py"):
        tree = ast.parse(path.read_text())
        caught = {h.name for h in ast.walk(tree) if isinstance(h, ast.ExceptHandler) and h.name}
        for call in ast.walk(tree):
            if not (isinstance(call, ast.Call) and isinstance(call.func, ast.Attribute)
                    and isinstance(call.func.value, ast.Name) and call.func.value.id == "log"):
                continue
            shown = [n for arg in call.args for n in ast.walk(arg) if isinstance(n, ast.Name) and n.id in caught]
            hidden = [n for arg in call.args for c in ast.walk(arg) if isinstance(c, ast.Call) and isinstance(c.func, ast.Name)
                      and c.func.id in ("type", "safe_error") for n in ast.walk(c) if isinstance(n, ast.Name) and n.id in caught]
            if call.func.attr == "exception" or any(k.arg == "exc_info" for k in call.keywords) or len(shown) != len(hidden):
                bad.append(f"{path.name}:{call.lineno}")
    assert bad == []
