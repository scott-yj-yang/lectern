"""Real ffmpeg, but only once for the same question.

Nearly all the time of the service tests went into starting ffmpeg and ffprobe: about 1,900 times a run, 50 ms of
processor time each, most of them the same few paragraphs of fake narration encoded, probed and decoded again. A
command that was already run on the same audio gets the answer ffmpeg gave then (its output, and the file it wrote,
byte for byte). Answers are kept for a week in pytest's cache (`.pytest_cache/d/ffmpeg`), so later runs have them
too; `pytest --cache-clear` forgets them, `-p no:cacheprovider` keeps none.

"The same" means the installed program, every argument, and the contents of every file the command reads (those an
ffmpeg listing names, too) or of what is piped to it; only the names of the files don't count. Failures, and answers
that name a file, are never remembered, and whatever this module doesn't recognize goes to ffmpeg. Tests about
ffmpeg itself (how it is started, stopped, streamed to) carry `@pytest.mark.real_ffmpeg` and always run it.
"""

from __future__ import annotations

import contextlib
import hashlib
import io
import os
import re
import shutil
import subprocess
import threading
import time
import zlib
from pathlib import Path
from typing import NamedTuple

_Popen = subprocess.Popen          # the real one: conftest replaces subprocess.Popen while a test runs
_STREAMS = {"stdin", "stdout", "stderr", "text", "encoding", "errors", "universal_newlines"}


class Answer(NamedTuple):
    stdout: bytes
    stderr: bytes
    written: bytes | None          # the output file, for a command that writes one


class Replay:
    """The answers ffmpeg and ffprobe gave so far, also in earlier runs when there is a `folder` to keep them in;
    `runs` counts the processes really started."""

    KEEP_S = 7 * 24 * 3600

    def __init__(self, folder: Path | None = None) -> None:
        self.folder = folder
        self.runs = 0
        self._answers: dict[str, Answer] = {}
        self._lock = threading.Lock()
        for old in folder.iterdir() if folder else []:
            with contextlib.suppress(OSError):      # another run may be tidying up, too
                if time.time() - old.stat().st_mtime > self.KEEP_S:
                    old.unlink()

    def _known(self, question: str) -> Answer | None:
        if question not in self._answers and self.folder:
            try:
                head, body = zlib.decompress((self.folder / question).read_bytes()).split(b"\n", 1)
                out, err, wrote = map(int, head.split())
            except (OSError, ValueError, zlib.error):           # never asked, or the file is damaged
                return None
            self._answers[question] = Answer(body[:out], body[out:out + err], body[out + err:] if wrote else None)
        return self._answers.get(question)

    def _remember(self, question: str, answer: Answer) -> None:
        self._answers[question] = answer
        if self.folder:
            head = b"%d %d %d\n" % (len(answer.stdout), len(answer.stderr), answer.written is not None)
            part = self.folder / f"{question}.{os.getpid()}.{threading.get_ident()}"
            part.write_bytes(zlib.compress(head + b"".join(x or b"" for x in answer), 1))
            part.replace(self.folder / question)

    def ask(self, args: list, cmd: list[str], data: bytes | None, stdin=None) -> tuple[int, bytes, bytes]:
        """(exit status, stdout, stderr) of `args`; `cmd` is the same without `nice`."""
        target = output_file(cmd)
        question = _question(cmd, data)
        known = self._known(question) if question else None
        if known and _write(target, known.written, overwrite="-y" in cmd):
            return 0, known.stdout, known.stderr
        with self._lock:
            self.runs += 1
        with _Popen(args, stdin=stdin if data is None else subprocess.PIPE, stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE) as proc:
            out, err = proc.communicate(data)
        names_a_file = any(a.encode() in out + err for a in cmd[1:] if "/" in a)
        if (question and proc.returncode == 0 and not names_a_file
                and _question(cmd, data) == question):   # else a file was replaced meanwhile: which one was read?
            self._remember(question, Answer(out, err, target.read_bytes() if target else None))
        return proc.returncode, out, err


current: Replay | None = None      # set by conftest for each test; None: every command goes to ffmpeg


def ffmpeg_command(args) -> list[str] | None:
    """`args` as strings and without a leading `nice -n N`, when it runs ffmpeg or ffprobe."""
    if isinstance(args, (str, bytes, os.PathLike)):
        return None
    cmd = [os.fsdecode(a) for a in args]
    if cmd[:2] == ["nice", "-n"]:
        cmd = cmd[3:]
    return cmd if len(cmd) > 1 and Path(cmd[0]).name in ("ffmpeg", "ffprobe") else None


def output_file(cmd: list[str]) -> Path | None:
    """The file an ffmpeg command writes: its last argument, unless that is an option or a pipe."""
    last = cmd[-1]
    return None if Path(cmd[0]).name == "ffprobe" or last.startswith(("-", "pipe:")) else Path(last)


def _question(cmd: list[str], data: bytes | None) -> str | None:
    """A digest of the command and everything it reads; None when a file it reads can't be read, and when it names a
    file where none is expected (an ffprobe with options after the file, an output that isn't the last argument)."""
    reads = {i for i in range(1, len(cmd)) if cmd[i - 1] == "-i" and not cmd[i].startswith("pipe:")}
    if Path(cmd[0]).name == "ffprobe" and not cmd[-1].startswith("-"):
        reads.add(len(cmd) - 1)
    target = output_file(cmd)
    try:
        program = Path(shutil.which(cmd[0]) or cmd[0]).resolve(strict=True)
        installed = program.stat()
        parts = [_THIS_MODULE, f"program {program} {installed.st_size} {installed.st_mtime_ns}"]
        for i, arg in enumerate(cmd[1:], 1):
            if i in reads:
                parts.append(f"file {Path(arg).suffix} {_contents(Path(arg))}")
            elif target and i == len(cmd) - 1:
                parts.append(f"writes {target.suffix}")
            elif "/" in arg or os.path.exists(arg):
                return None
            else:
                parts.append(f"arg {arg}")
    except OSError:
        return None
    parts.append(f"piped {_digest(data)}" if data is not None else "nothing piped")
    return _digest("\0".join(parts).encode())


def _contents(path: Path) -> str:
    """A digest of the file; for an ffmpeg listing, of the files it names instead of their paths."""
    data = path.read_bytes()
    if data.startswith(b"file '"):
        named = re.findall(r"^file '(.*)'$", data.decode(), re.M)
        if len(named) != len(data.decode().splitlines()):
            raise OSError("not a plain listing")
        data = "\n".join(_contents(Path(n.replace("'\\''", "'"))) for n in named).encode()
    return _digest(data)


def _digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


_THIS_MODULE = _digest(Path(__file__).read_bytes())      # changing it forgets the answers kept so far


def _write(target: Path | None, data: bytes | None, *, overwrite: bool) -> bool:
    """Puts back the file a command wrote; False when ffmpeg itself has to say why it can't."""
    if target is None:
        return True
    if target.exists() and not overwrite:
        return False
    try:
        target.write_bytes(data)
    except OSError:
        return False
    return True


class _Piped(io.BytesIO):
    """What a test pipes to ffmpeg: ffmpeg answers once it is closed."""

    def __init__(self, whole) -> None:
        super().__init__()
        self._whole = whole

    def close(self) -> None:
        if not self.closed:
            data = self.getvalue()
            super().close()
            self._whole(data)


def _text(kw: dict) -> bool:
    return any(kw.get(k) for k in ("text", "encoding", "errors", "universal_newlines"))


class ReplayPopen(_Popen):
    """subprocess.Popen whose ffmpeg and ffprobe commands are answered by `current`. Such a process has its whole
    output at once, as soon as its input is complete."""

    _cmd: list[str] | None = None

    def __init__(self, args, *a, **kw):
        plain = (not a and kw.keys() <= _STREAMS and kw.get("stdout") in (subprocess.PIPE, subprocess.DEVNULL)
                 and kw.get("stderr") not in (None, subprocess.STDOUT)
                 and kw.get("stdin") in (None, subprocess.DEVNULL, subprocess.PIPE)   # a file's audio isn't seen here
                 and not (_text(kw) and kw.get("stdin") == subprocess.PIPE))
        cmd = ffmpeg_command(args) if current and plain else None
        if cmd is None:
            super().__init__(args, *a, **kw)
            return
        self.args, self.returncode = args, None
        self.stdin = self.stdout = self.stderr = None
        self._cmd, self._replay, self._kw = cmd, current, kw
        if kw.get("stdin") == subprocess.PIPE:
            self.stdin = _Piped(self._answer)
        else:
            self._answer(None)

    def _answer(self, data: bytes | None) -> None:
        if self.returncode is not None:      # killed while its input was still open
            return
        code, out, err = self._replay.ask(self.args, self._cmd, data, self._kw.get("stdin"))
        self.stdout = self._stream(self._kw["stdout"], out)
        self.stderr = self._stream(self._kw["stderr"], err)
        self.returncode = code

    def _stream(self, where, data: bytes):
        if where == subprocess.PIPE:
            stream = io.BytesIO(data)
            return io.TextIOWrapper(stream, self._kw.get("encoding"), self._kw.get("errors")) if _text(self._kw) else stream
        if where != subprocess.DEVNULL:
            os.write(where if isinstance(where, int) else where.fileno(), data)
        return None

    def communicate(self, input=None, timeout=None):
        if self._cmd is None:
            return super().communicate(input, timeout)
        if self.stdin and not self.stdin.closed:
            if input:
                self.stdin.write(input)
            self.stdin.close()
        return tuple(s.read() if s else None for s in (self.stdout, self.stderr))

    def poll(self):
        return super().poll() if self._cmd is None else self.returncode

    def wait(self, timeout=None):
        if self._cmd is None:
            return super().wait(timeout)
        if self.returncode is None:
            raise RuntimeError("ffmpeg still waits for the end of its input")
        return self.returncode

    def send_signal(self, sig):
        if self._cmd is None:
            super().send_signal(sig)
        elif self.returncode is None:
            self.returncode = -sig
