"""Stopping the service with apps connected: their event streams have no end of their own, and must not hold it open
until its shutdown limit (a restart then kept it away, from Zotero too, for half a minute)."""

from __future__ import annotations

import threading
import time

import httpx
import pytest
from conftest import TOKEN, remote_headers

from .test_pipelines import FakeChecker, FakeLLM


@pytest.fixture
def running(settings):
    """The service as launchd runs it, on a free port of this Mac, with stand-ins for the models."""
    from lectern.app import create_app
    from lectern.server import build_server

    app = create_app(settings, studio_overrides={"llm": FakeLLM(), "checker": FakeChecker(), "aligner": None, "keep_awake": False})
    server = build_server(app, "127.0.0.1", 0)
    thread = threading.Thread(target=server.run, daemon=True)
    thread.start()
    deadline = time.monotonic() + 20
    while not server.started and thread.is_alive() and time.monotonic() < deadline:
        time.sleep(0.02)
    assert server.started
    yield server, thread, f"http://127.0.0.1:{server.servers[0].sockets[0].getsockname()[1]}"
    server.should_exit = True
    thread.join(40)


def test_open_event_streams_do_not_hold_up_a_stop(running):
    server, thread, url = running
    assert server.config.timeout_graceful_shutdown == 30   # audio on its way to Zotero still gets its time
    with httpx.Client(base_url=url, timeout=40) as c:
        with (c.stream("GET", "/studio/events", headers={"Authorization": f"Bearer {TOKEN}"}) as here,
              c.stream("GET", "/studio/events", headers=remote_headers()) as other_mac):
            streams = [here.iter_lines(), other_mac.iter_lines()]
            assert [next(lines) for lines in streams] == ["event: status"] * 2
            server.should_exit = True                      # what SIGTERM sets
            t0 = time.monotonic()
            for lines in streams:
                list(lines)                                # each ends, and properly: no broken connection
            thread.join(10)
            assert not thread.is_alive() and time.monotonic() - t0 < 10
