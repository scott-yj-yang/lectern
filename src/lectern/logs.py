"""What the logs say of an error: its kind and the places in the code it came through, never its text or a traceback. The text
can be a piece of a book, or a path with a title in it (invariant 4); the app gets it, on the job or in the answer."""

from __future__ import annotations

import logging
import re
import threading
import traceback

PLACES = 8     # of one error, the innermost first
ERRORS = 4     # of a chain of errors, each raised while the one before it was dealt with


def _place(frame, line: int) -> str:
    """`studio/jobs.py:647`; a library's `uvicorn/server.py:70`. Never a folder of this Mac."""
    path = re.split(r"/(?:site-packages|src/lectern|lib/python[\d.]+)/", frame.f_code.co_filename)[-1]
    return f"{path if not path.startswith('/') else path.rsplit('/', 1)[-1]}:{line}"


def safe_error(exc: BaseException | None) -> str:
    """`RuntimeError at studio/synth.py:88 < runtime.py:232, from ValueError at normalize.py:40`."""
    said, seen = [], set()
    while exc is not None and id(exc) not in seen and len(said) < ERRORS:
        seen.add(id(exc))
        places = [_place(frame, line) for frame, line in traceback.walk_tb(exc.__traceback__)][::-1][:PLACES]
        said.append(type(exc).__name__ + (" at " + " < ".join(places) if places else ""))
        exc = exc.__cause__ or (None if exc.__suppress_context__ else exc.__context__)
    return ", from ".join(said)


class Formatter(logging.Formatter):
    """For every logger, so also for what the libraries log: uvicorn a request's error, asyncio a task's."""

    def formatException(self, ei) -> str:
        return safe_error(ei[1])

    def formatMessage(self, record) -> str:
        if record.exc_info:
            record.message = record.message.partition("\n")[0]   # asyncio prints the error again, below its first line
        return super().formatMessage(record)


def log_dead_threads(log: logging.Logger) -> None:
    """A thread that an error ends is logged, instead of its traceback on standard error."""
    def ended(args) -> None:
        if args.exc_type is not SystemExit:
            log.error("thread %s ended: %s", args.thread.name if args.thread else "?", safe_error(args.exc_value))
    threading.excepthook = ended
