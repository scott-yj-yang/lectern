"""LM Studio client: loads/unloads only its own instance, reads the JSON answer from
`content` or (measured quirk) `reasoning_content`, and turns failures into LLMError."""

from __future__ import annotations

import json
import subprocess

import httpx
import pytest

from lectern.studio.llm import LLMError, LMStudio


def _models(loaded: list[str]) -> dict:
    return {"models": [
        {"type": "llm", "key": "qwen3.8-27b-mlx", "loaded_instances": [{"id": i} for i in loaded]},
        {"type": "llm", "key": "poolside/laguna-s-2.1", "loaded_instances": []},
    ]}


def make(loaded=None, chat=None, available=200.0, fail=False):
    loaded = list(loaded or [])
    runs = []

    def handler(request: httpx.Request) -> httpx.Response:
        if fail:
            raise httpx.ConnectError("connection refused")
        if request.url.path == "/api/v1/models":
            return httpx.Response(200, json=_models(loaded))
        if request.url.path == "/v1/chat/completions":
            return httpx.Response(200, json=chat)
        return httpx.Response(404)

    def run(cmd, **kw):
        runs.append(cmd)
        if cmd[1] == "load":
            loaded.append(cmd[cmd.index("--identifier") + 1])
        if cmd[1] == "unload":
            loaded.remove(cmd[2])
        return subprocess.CompletedProcess(cmd, 0, "", "")

    client = LMStudio("http://127.0.0.1:1234", "qwen3.8-27b-mlx", "atts-enricher", 16384, 900,
                      transport=httpx.MockTransport(handler), run=run, available_gb=lambda: available)
    return client, runs, loaded


def test_chat_json_reads_reasoning_content():
    answer = {"choices": [{"message": {"content": "", "reasoning_content": json.dumps({"edits": []})}}],
              "usage": {"completion_tokens": 12}}
    client, _, _ = make(chat=answer)
    data, usage = client.chat_json("sys", "user", {"type": "object"})
    assert data == {"edits": []} and usage["completion_tokens"] == 12


def test_chat_json_bad_output():
    client, _, _ = make(chat={"choices": [{"message": {"content": "not json"}}], "usage": {}})
    with pytest.raises(LLMError) as err:
        client.chat_json("sys", "user", {"type": "object"})
    assert err.value.reason == "bad_output"


def test_load_runs_lms_with_identifier_and_ttl():
    client, runs, loaded = make()
    client.load()
    assert runs[0][1:] == ["load", "qwen3.8-27b-mlx", "--identifier", "atts-enricher", "--ttl", "900", "-c", "16384", "-y"]
    assert client.is_loaded()
    client.load()  # already loaded: no second lms call
    assert len(runs) == 1


def test_load_refuses_without_memory():
    client, runs, _ = make(available=20.0)
    with pytest.raises(LLMError) as err:
        client.load()
    assert err.value.reason == "memory" and runs == []


def test_unload_only_own_identifier():
    client, runs, loaded = make(loaded=["user-chat"])
    assert client.unload() is False
    assert runs == [] and loaded == ["user-chat"]
    client.load()
    assert client.unload() is True
    assert runs[-1][1:] == ["unload", "atts-enricher"] and loaded == ["user-chat"]


def test_unavailable_server_raises_llmerror():
    client, _, _ = make(fail=True)
    assert client.reachable() is False
    with pytest.raises(LLMError) as err:
        client.load()
    assert err.value.reason == "unreachable"


def test_missing_model_key():
    client, _, _ = make()
    client.model_key = "not-downloaded"
    with pytest.raises(LLMError) as err:
        client.load()
    assert err.value.reason == "missing_model"
    assert "Settings › Voice and quality › LLM for cues" in str(err.value)   # as the window calls it: a paused render shows this


def test_unload_still_runs_when_status_check_times_out():
    """LM Studio can be slow to answer while it generates; the unload must not be skipped."""
    client, runs, loaded = make(loaded=["atts-enricher"], fail=True)
    assert client.unload() is True
    assert runs[-1][1:] == ["unload", "atts-enricher"]
