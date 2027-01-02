"""Hermetic fixtures: a temporary config whose models are fake directories and
whose engine produces synthetic audio, so API tests need no GPU or weights."""

from __future__ import annotations

import hashlib
import os
import shutil
import subprocess
from pathlib import Path

import ffmpeg_replay
import numpy as np
import pytest

from lectern import runtime as runtime_mod
from lectern.config import PROJECT_ROOT, load_settings
from lectern.engines import Engine

TOKEN = "test-token-123"
REMOTE_KEY = "remote-key-456"
TS_HOST = "studio.example.ts.net"
LOCAL_URL = "http://127.0.0.1:8000"


def remote_headers(key: str | None = REMOTE_KEY, *, via: str = "serve",
                   login: str = "owner@example.com") -> dict[str, str]:
    """A request from another Mac. via="serve": as Tailscale Serve sends it (the login, X-Forwarded-For and the
    ts.net Host); "forwarded": only X-Forwarded-For; "host": only the ts.net Host. key=None: an empty Authorization."""
    if via not in ("serve", "forwarded", "host"):
        raise ValueError(f"unknown via {via!r}")
    headers = {"Authorization": f"Bearer {key}" if key is not None else ""}
    if via == "serve":
        headers["Tailscale-User-Login"] = login
    if via in ("serve", "forwarded"):
        headers["X-Forwarded-For"] = "100.64.0.7"
    if via in ("serve", "host"):
        headers["Host"] = TS_HOST
    return headers


def lectern_logs(caplog) -> str:
    """The messages our own loggers wrote (httpx logs request URLs at INFO; those are not ours)."""
    return "\n".join(r.getMessage() for r in caplog.records if r.name.startswith("lectern"))


class FakeEngine(Engine):
    calls: list = []

    def load(self) -> None:
        self.sample_rate = 24000 if self.spec.engine == "qwen" else 44100
        self.model = object()

    design_calls: list = []

    def design(self, text, seed, instruct=None, language="english", should_stop=None):
        FakeEngine.design_calls.append({"model": self.spec.key, "text": text, "seed": seed, "instruct": instruct,
                                        "language": language})
        return self.synthesize(text, None)

    clone_calls: list = []

    def clone(self, text, ref_audio, ref_text, seed, should_stop=None):
        FakeEngine.clone_calls.append({"model": self.spec.key, "text": text, "ref_audio": ref_audio,
                                       "ref_text": ref_text, "seed": seed})
        return self.synthesize(text, None)

    unit_calls: list = []

    def synthesize_unit(self, text, voice, *, pinned=None, previous=None, should_stop=lambda: False,
                        sentence_pause_s=0.0):
        from lectern.runtime import Preempted
        from lectern.studio.synth import Turn, UnitAudio

        if should_stop():
            raise Preempted("interactive request waiting")
        FakeEngine.unit_calls.append({"text": text, "pinned": pinned.text if pinned else None,
                                      "previous": previous.text if previous else None,
                                      "sentence_pause_s": sentence_pause_s})
        audio = self.synthesize(text, voice)
        turn = Turn(text, np.zeros((10, 4), dtype=np.int32))
        return UnitAudio(audio=audio, sample_rate=self.sample_rate, first=turn, last=turn, chunks=1,
                         chunk_starts=[0.0])

    piece_calls: list = []

    def synthesize_pieces(self, pieces, voice, *, sentence_pause_s=0.0):
        """Like Drama3Engine.synthesize_pieces: each piece its own audio, joined with the sentence
        pause, and every piece's (start, end) in the result."""
        from lectern.studio.synth import UnitAudio, has_words

        FakeEngine.piece_calls.append({"pieces": list(pieces), "voice": voice.id, "sentence_pause_s": sentence_pause_s})
        out, spans, t = [], [], 0
        for piece in pieces:
            if not has_words(piece):
                spans.append((t / self.sample_rate, t / self.sample_rate))
                continue
            if out:
                gap = np.zeros(int(self.sample_rate * sentence_pause_s), dtype=np.float32)
                out.append(gap)
                t += len(gap)
            audio = self.synthesize(piece, voice)
            spans.append((t / self.sample_rate, (t + len(audio)) / self.sample_rate))
            out.append(audio)
            t += len(audio)
        audio = np.concatenate(out) if out else np.zeros(0, dtype=np.float32)
        return UnitAudio(audio=audio, sample_rate=self.sample_rate, first=None, last=None, chunks=len(out),
                         chunk_starts=[s for s, _ in spans], piece_spans=spans)

    def synthesize(self, text, voice):
        FakeEngine.calls.append((voice.id if voice else "design", text))
        if text.startswith("SILENT"):
            return np.zeros(self.sample_rate * 2, dtype=np.float32)
        seconds = 0.4 + 0.065 * len(text)
        t = np.arange(int(self.sample_rate * seconds)) / self.sample_rate
        tone = 0.3 * np.sin(2 * np.pi * 180 * t) * (0.6 + 0.4 * np.sin(2 * np.pi * 3 * t))
        pad = np.zeros(int(self.sample_rate * 0.6), dtype=np.float32)  # leading/trailing silence to trim
        return np.concatenate([pad, tone.astype(np.float32), pad])


class _NoLMStudioPopen(ffmpeg_replay.ReplayPopen):
    """subprocess.Popen that refuses LM Studio's CLI (tests/test_hermetic.py says why), and runs ffmpeg only once
    for the same command on the same audio (tests/ffmpeg_replay.py)."""

    def __init__(self, args, *a, **kw):
        argv = [args] if isinstance(args, (str, bytes, Path)) else list(args)
        exe = Path(str(argv[0]).split()[0]) if argv else Path()
        if exe.name == "lms" or ".lmstudio" in exe.parts:
            raise PermissionError(f"tests must not run LM Studio's CLI ({exe}): the live service shares it")
        if exe.name == "ioreg":
            raise PermissionError("tests must not read the GPU (inject a runner)")
        if exe.name == "brctl":
            raise PermissionError("tests must not ask iCloud to download")
        super().__init__(args, *a, **kw)


@pytest.fixture(autouse=True)
def _no_real_lm_studio(monkeypatch):
    monkeypatch.setattr(subprocess, "Popen", _NoLMStudioPopen)


def pytest_collection_modifyitems(items):
    for item in items:
        if item.get_closest_marker("real_ffmpeg"):
            item.add_marker("slow")


@pytest.fixture(scope="session")
def _ffmpeg_answers(request):
    cache = getattr(request.config, "cache", None)
    return ffmpeg_replay.Replay(cache.mkdir("ffmpeg") if cache else None)


@pytest.fixture(autouse=True)
def _ffmpeg_once(request, monkeypatch, _ffmpeg_answers):
    """Tests marked `real_ffmpeg` (they are about ffmpeg itself) always run it."""
    real = request.node.get_closest_marker("real_ffmpeg")
    monkeypatch.setattr(ffmpeg_replay, "current", None if real else _ffmpeg_answers)


_PITCHES: dict[tuple, float | None] = {}   # (rate, recording) -> its pitch, for the whole run


@pytest.fixture
def pitch_once(monkeypatch):
    """The real pitch of a recording, worked out once a run. It takes 0.1 s of processor time for 30 s of audio, and the
    voices tests ask some 400 times, mostly about the same dozen recordings: each test's new Studio measures the
    built-in voices again, in the background, while the test runs."""
    from lectern import voicelab
    from lectern.studio import voices

    real = voicelab.median_f0

    def median_f0(audio, sr):
        key = sr, audio.dtype.str, audio.shape, hashlib.sha256(np.ascontiguousarray(audio)).digest()
        if key not in _PITCHES:
            _PITCHES[key] = real(audio, sr)
        return _PITCHES[key]
    monkeypatch.setattr(voicelab, "median_f0", median_f0)
    monkeypatch.setattr(voices, "median_f0", median_f0)


APPLE_BOOKS_FOLDER = "iCloud~com~apple~iBooks"


@pytest.fixture(autouse=True)
def _no_real_apple_books(monkeypatch):
    """Discovery lists Apple Books' iCloud folder: tests use temporary folders, never the real library."""
    real_scandir, real_listdir = os.scandir, os.listdir

    def guard(path):
        if isinstance(path, (str, bytes, os.PathLike)) and APPLE_BOOKS_FOLDER in os.fsdecode(path):
            raise PermissionError(f"tests must not list the real Apple Books folder ({APPLE_BOOKS_FOLDER})")

    def scandir(path="."):
        guard(path)
        return real_scandir(path)

    def listdir(path="."):
        guard(path)
        return real_listdir(path)

    monkeypatch.setattr(os, "scandir", scandir)
    monkeypatch.setattr(os, "listdir", listdir)


@pytest.fixture(autouse=True)
def _no_live_service(monkeypatch):
    """`lectern.cli.api` (the CLI and the MCP server) and `lectern voices` never reach the service running on this Mac:
    nothing listens on port 9. Tests replace `cli.api` with a fake, or give `voices_cli.run` one."""
    from lectern import cli, voices_cli

    monkeypatch.setattr(cli, "_base", lambda: "http://127.0.0.1:9")
    init = voices_cli.HttpService.__init__

    def nowhere(self, settings):
        init(self, settings)
        self.base = "http://127.0.0.1:9"
    monkeypatch.setattr(voices_cli.HttpService, "__init__", nowhere)


@pytest.fixture
def settings(tmp_path: Path, monkeypatch):
    cfg = tmp_path / "config"
    shutil.copytree(PROJECT_ROOT / "config", cfg, ignore=shutil.ignore_patterns("local.toml", "voices.local.toml"))
    models = tmp_path / "models"
    lines = []
    for line in (cfg / "models.toml").read_text().splitlines():
        if line.startswith("[models."):
            key = line.strip()[8:-1]
            (models / key).mkdir(parents=True)
            (models / key / "config.json").write_text("{}")
            lines += [line, f'path = "{models / key}"']
        elif line.startswith(("repo =", "revision =", "path =")):
            continue
        else:
            lines.append(line)
    (cfg / "models.toml").write_text("\n".join(lines))
    (tmp_path / "token").write_text(TOKEN)
    (tmp_path / "remote.token").write_text(REMOTE_KEY)
    (tmp_path / "remote.token").chmod(0o600)
    local = (
        f'[auth]\ntoken_file = "{tmp_path / "token"}"\nremote_token_file = "{tmp_path / "remote.token"}"\nallowed_tailscale_logins = ["owner@example.com"]\n'
        f'[cache]\ndir = "{tmp_path / "cache"}"\n'
        f'[studio]\ndata_dir = "{tmp_path / "studio"}"\noutput_dir = "{tmp_path / "Audiobooks"}"\n'
        # never the live LM Studio: nothing listens on port 9, and there is no CLI at this path
        f'llm_base_url = "http://127.0.0.1:9"\nllm_lms_path = "{tmp_path / "no-lms"}"\n'
        # never the real Apple Books folder: discovery off, and pointed at a temporary folder
        f'discover_apple_books = false\napple_books_dir = "{tmp_path / "AppleBooks"}"\n'
        # never this tree's voices/: takes and kept voices in temporary folders
        f'voice_candidates_dir = "{tmp_path / "voices/candidates"}"\ndesigned_voices_dir = "{tmp_path / "voices/designed"}"\n'
    )
    (cfg / "local.toml").write_text(local)
    monkeypatch.setattr(runtime_mod, "make_engine", lambda spec, path: FakeEngine(spec, path))
    # API tests must not depend on how much memory this Mac has free right now
    monkeypatch.setattr(runtime_mod, "memory_pressure_level", lambda: "normal")
    monkeypatch.setattr(runtime_mod.psutil, "virtual_memory", lambda: type("VM", (), {"available": 10**12, "total": 10**12})())
    FakeEngine.calls = []
    FakeEngine.unit_calls = []
    FakeEngine.piece_calls = []
    FakeEngine.design_calls = []
    FakeEngine.clone_calls = []
    return load_settings(cfg)


@pytest.fixture
def client(settings):
    from fastapi.testclient import TestClient

    from lectern.app import create_app

    with TestClient(create_app(settings), base_url=LOCAL_URL) as c:   # a loopback Host: TestClient's own is remote
        c.headers.update({"Authorization": f"Bearer {TOKEN}"})
        yield c
