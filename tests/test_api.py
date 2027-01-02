"""The API as Zotero OpenReader's OpenAI-compatible provider uses it
(src/core/providers/openai-compatible.ts, OpenReader 1.17.x)."""

from __future__ import annotations

from conftest import FakeEngine, remote_headers

OPENREADER_BODY = {"model": "lectern", "voice": "drama3-narrator", "input": "Hippocampal place cells.", "response_format": "mp3"}


def test_health_needs_no_token(client):
    r = client.get("/health", headers={"Authorization": ""})
    assert r.status_code == 200 and r.json()["status"] == "ok"


def test_models_openai_shape(client):
    r = client.get("/v1/models")
    assert r.status_code == 200
    data = r.json()["data"]
    assert data[0]["id"] == "lectern"                    # then the pre-rename id: tests/test_legacy.py
    assert all(m["object"] == "model" and m["owned_by"] == "lectern" for m in data)


def test_voices_shape_parsed_by_openreader(client):
    # parseVoiceList reads { voices: [{ id, name }] }; name becomes the menu label
    voices = client.get("/v1/audio/voices").json()["voices"]
    ids = [v["id"] for v in voices]
    assert ids == ["drama3-narrator", "drama3-2008", "drama3-2009", "drama3-2005", "drama3-narrator-int8"]  # config order
    assert all(isinstance(v["name"], str) and v["name"] for v in voices)


def test_speech_returns_mp3_bytes(client):
    r = client.post("/v1/audio/speech", json=OPENREADER_BODY)
    assert r.status_code == 200, r.text
    assert r.headers["content-type"] == "audio/mpeg"  # OpenReader rejects text/*, json, html, xml
    assert r.content[:2] == b"\xff\xfb" or r.content[:3] == b"ID3" or r.content[0] == 0xFF
    assert r.headers["x-atts-cache"] == "miss"


def test_wav_format(client):
    r = client.post("/v1/audio/speech", json={**OPENREADER_BODY, "response_format": "wav"})
    assert r.status_code == 200 and r.headers["content-type"] == "audio/wav" and r.content[:4] == b"RIFF"


def test_other_formats(client):
    for fmt, ctype in (("flac", "audio/flac"), ("opus", "audio/ogg"), ("aac", "audio/aac"), ("pcm", "audio/pcm")):
        r = client.post("/v1/audio/speech", json={**OPENREADER_BODY, "response_format": fmt, "input": f"Format {fmt}."})
        assert r.status_code == 200, (fmt, r.text)
        assert r.headers["content-type"] == ctype and len(r.content) > 100


def test_voice_routes_to_engine(client):
    for vid in ("drama3-narrator", "drama3-narrator-int8"):
        r = client.post("/v1/audio/speech", json={**OPENREADER_BODY, "voice": vid, "input": f"Routing to {vid}."})
        assert r.status_code == 200 and r.headers["x-atts-voice"] == vid
    assert [c[0] for c in FakeEngine.calls] == ["drama3-narrator", "drama3-narrator-int8"]


def test_cache_hit_skips_synthesis(client):
    body = {**OPENREADER_BODY, "input": "Cached sentence about cerebellar learning."}
    first = client.post("/v1/audio/speech", json=body)
    n = len(FakeEngine.calls)
    second = client.post("/v1/audio/speech", json=body)
    assert second.headers["x-atts-cache"] == "hit" and second.content == first.content
    assert len(FakeEngine.calls) == n


def test_empty_model_means_virtual_model(client):
    r = client.post("/v1/audio/speech", json={**OPENREADER_BODY, "model": ""})
    assert r.status_code == 200


def test_unknown_model_is_400_with_reason(client):
    r = client.post("/v1/audio/speech", json={**OPENREADER_BODY, "model": "tts-1"})
    assert r.status_code == 400 and "lectern" in r.json()["error"]["message"]


def test_unknown_voice_lists_voices(client):
    # OpenReader quotes error.message, so the user sees the valid voice ids
    r = client.post("/v1/audio/speech", json={**OPENREADER_BODY, "voice": "alloy"})
    assert r.status_code == 400
    err = r.json()["error"]
    assert err["param"] == "voice" and "drama3-narrator" in err["message"]


def test_unsupported_parameter_rejected_explicitly(client):
    r = client.post("/v1/audio/speech", json={**OPENREADER_BODY, "temperature": 0.3})
    assert r.status_code == 400 and r.json()["error"]["param"] == "temperature"


def test_streaming_rejected(client):
    r = client.post("/v1/audio/speech", json={**OPENREADER_BODY, "stream_format": "sse"})
    assert r.status_code == 400


def test_instructions_rejected_for_drama3(client):
    # Drama 3 takes inline cues ([whispers]); an OpenAI-style "instructions" field is refused, not ignored
    bad = client.post("/v1/audio/speech", json={**OPENREADER_BODY, "instructions": "Whisper."})
    assert bad.status_code == 400 and bad.json()["error"]["param"] == "instructions"


def test_speed_changes_duration(client):
    import io

    from mlx_audio.audio_io import read

    body = {**OPENREADER_BODY, "response_format": "wav", "input": "Speed test for the time stretch path."}
    normal = read(io.BytesIO(client.post("/v1/audio/speech", json=body).content))[0]
    fast = read(io.BytesIO(client.post("/v1/audio/speech", json={**body, "speed": 2.0}).content))[0]
    assert 0.4 < len(fast) / len(normal) < 0.6


def test_input_limits(client):
    assert client.post("/v1/audio/speech", json={**OPENREADER_BODY, "input": "   "}).status_code == 400
    assert client.post("/v1/audio/speech", json={**OPENREADER_BODY, "input": "a" * 4097}).status_code == 400


def test_auth_required(client):
    r = client.post("/v1/audio/speech", json=OPENREADER_BODY, headers={"Authorization": "Bearer wrong"})
    assert r.status_code == 401 and r.json()["error"]["type"] == "authentication_error"
    assert client.get("/v1/models", headers={"Authorization": ""}).status_code == 401


def test_tailscale_identity_allowlist(client):
    other = client.get("/v1/models", headers={"Tailscale-User-Login": "someone@else.com"})
    assert other.status_code == 403
    owner = client.get("/v1/models", headers={"Tailscale-User-Login": "owner@example.com"})
    assert owner.status_code == 200


def test_implausible_audio_retried_and_not_cached(client):
    body = {**OPENREADER_BODY, "input": "SILENT output that is implausible for this much text, which should trigger a retry."}
    r = client.post("/v1/audio/speech", json=body)
    assert r.status_code == 200
    assert sum(1 for c in FakeEngine.calls if c[1].startswith("SILENT")) == 2
    assert client.post("/v1/audio/speech", json=body).headers["x-atts-cache"] == "miss"


def test_normalization_default_on_and_header_override(client):
    body = {**OPENREADER_BODY, "input": "The effect was 5 μm wide (p < 0.05)."}
    client.post("/v1/audio/speech", json=body, headers={"X-ATTS-Normalize": "off"})
    client.post("/v1/audio/speech", json=body)  # default: on (enabled after the A/B test)
    texts = [c[1] for c in FakeEngine.calls[-2:]]
    assert texts[0] == body["input"]
    assert "micrometers" in texts[1] and "less than" in texts[1]


def test_admin_status(client):
    st = client.get("/admin/status").json()
    assert st["worker_alive"] and "memory" in st and "cache" in st


def test_the_api_description_needs_the_key_like_the_rest(client):
    assert client.get("/openapi.json", headers={"Authorization": ""}).status_code == 401
    assert client.get("/openapi.json", headers={"Authorization": "Bearer wrong"}).status_code == 401
    described = client.get("/openapi.json")
    assert described.status_code == 200 and "/v1/audio/speech" in described.json()["paths"]


def test_health_reports_readiness(client):
    body = client.get("/health").json()
    # nothing is preloaded any more: the model loads on the first request
    assert body["status"] == "ok" and body["ready"] is True and body["loaded"] == []


def test_admin_load_and_unload(client):
    assert client.post("/admin/load", json={"model": "drama3-int8"}).json() == {"loaded": "drama3-int8"}
    assert "drama3-int8" in client.get("/admin/status").json()["loaded_models"]
    assert client.post("/admin/load", json={"model": "nope"}).status_code == 400
    assert "drama3-int8" in client.post("/admin/unload", json={"model": "drama3-int8"}).json()["unloaded"]


def test_no_cache_header_bypasses_cache(client):
    body = {**OPENREADER_BODY, "input": "Bypass the cache for benchmarking."}
    for _ in range(2):
        r = client.post("/v1/audio/speech", json=body, headers={"X-ATTS-No-Cache": "1"})
        assert r.headers["x-atts-cache"] == "miss"
    assert client.post("/v1/audio/speech", json=body).headers["x-atts-cache"] == "miss"


def test_english_text_keeps_its_place_in_the_audio_cache(client, settings):
    """Built from literals, as on 2026-12-28: audio already cached for English text is still found."""
    from lectern.cache import cache_key

    text = "Rates rose by 12 ± 3 Hz at 37 °C (p < 0.05)."
    spoken = "Rates rose by 12 plus or minus 3 Hz at 37 degrees Celsius (p less than 0.05)."
    assert client.post("/v1/audio/speech", json={**OPENREADER_BODY, "input": text}).status_code == 200
    voice = settings.voices["drama3-narrator"]
    key = cache_key(1, voice.fingerprint(settings.model_for(voice)), spoken, 1, 1.0, "mp3", "128k", True, 0.97)
    assert [f.stem for f in settings.cache_dir.glob("*/*.bin")] == [key]


def test_design_voice_returns_wav(client):
    r = client.post("/admin/design-voice", json={"text": "A calm reading of a short scientific passage.", "seed": 7})
    assert r.status_code == 200 and r.content[:4] == b"RIFF" and float(r.headers["x-atts-audio-seconds"]) > 0
    assert client.post("/admin/design-voice", json={"text": "too short", "seed": 1}).status_code == 400


QWEN = "qwen3-voicedesign"
DESIGN_TEXT = "A calm reading of a short scientific passage."


def test_design_voice_with_a_description(client):
    body = {"text": DESIGN_TEXT, "seed": 7, "model": QWEN, "instruct": "A warm, mid-pitched voice in its thirties"}
    r = client.post("/admin/design-voice", json=body)
    assert r.status_code == 200 and r.content[:4] == b"RIFF" and r.headers["x-atts-sample-rate"] == "24000"
    assert FakeEngine.design_calls[-1] == {"model": QWEN, "text": DESIGN_TEXT, "seed": 7,
                                           "instruct": "A warm, mid-pitched voice in its thirties",
                                           "language": "english"}
    assert client.post("/admin/design-voice", json={**body, "instruct": None}).status_code == 400
    assert client.post("/admin/design-voice", json={**body, "instruct": "x" * 501}).status_code == 400
    drama = {"text": DESIGN_TEXT, "seed": 7, "instruct": "A calm voice"}            # Drama 3 takes no description
    assert client.post("/admin/design-voice", json=drama).status_code == 400
    assert client.post("/admin/design-voice", json={**body, "model": "nope"}).status_code == 400


def test_design_voice_in_mandarin(client):
    text = "清晨，山谷里起了薄雾。老人推开木门，看见远处湖面闪着微光。"
    for body in ({"model": QWEN, "instruct": "A calm voice"}, {"model": "drama3-bf16"}):
        r = client.post("/admin/design-voice", json={**body, "text": text, "seed": 7, "language": "chinese"})
        assert r.status_code == 200, r.text
        assert (FakeEngine.design_calls[-1]["model"], FakeEngine.design_calls[-1]["language"]) == (body["model"], "chinese")
    assert client.post("/admin/design-voice", json={"text": text, "seed": 7, "language": "klingon"}).status_code == 400


def test_a_design_take_that_waits_too_long_says_timeout(client, monkeypatch):
    """Batch work waits out OpenReader's hold-off; past DESIGN_TIMEOUT_S the caller gets a 504 it can retry (the CLI
    does, once), not a bare 500."""
    import time

    import lectern.app as app_mod

    monkeypatch.setattr(app_mod, "DESIGN_TIMEOUT_S", 0.05)
    quick = FakeEngine.design
    monkeypatch.setattr(FakeEngine, "design", lambda self, *a, **k: time.sleep(0.3) or quick(self, *a, **k))
    r = client.post("/admin/design-voice", json={"text": DESIGN_TEXT, "seed": 7})
    assert r.status_code == 504 and r.json()["error"]["code"] == "timeout"


def _candidate_dir(settings, tmp_path):
    folder = tmp_path / "candidates"
    folder.mkdir()
    settings.studio["voice_candidates_dir"] = str(folder)
    (folder / "q0001-src.wav").write_bytes(b"RIFF")   # the fake engine never reads it
    return folder


REVOICE = {"model": "drama3-bf16", "candidate": "q0001-src.wav", "ref_text": DESIGN_TEXT, "text": DESIGN_TEXT,
           "seed": 5}


def test_revoice_clones_a_candidate(client, settings, tmp_path):
    folder = _candidate_dir(settings, tmp_path)
    r = client.post("/admin/revoice", json=REVOICE)
    assert r.status_code == 200 and r.content[:4] == b"RIFF" and r.headers["x-atts-sample-rate"] == "44100"
    call = FakeEngine.clone_calls[-1]
    assert (call["ref_audio"], call["ref_text"], call["seed"]) == (folder / "q0001-src.wav", DESIGN_TEXT, 5)
    assert client.post("/admin/revoice", json={**REVOICE, "model": QWEN}).status_code == 400   # Drama 3 re-voices


def test_revoice_refuses_remote_callers_and_paths(client, settings, tmp_path):
    _candidate_dir(settings, tmp_path)
    for path, body in (("/admin/revoice", REVOICE), ("/admin/design-voice", {"text": DESIGN_TEXT, "seed": 1})):
        r = client.post(path, json=body, headers=remote_headers())
        assert r.status_code == 403 and r.json()["error"]["code"] == "local_only", path
    for bad in ("../x.wav", "a/b.wav", "X.WAV", "x.mp3", ".wav", "/etc/x.wav"):
        assert client.post("/admin/revoice", json={**REVOICE, "candidate": bad}).status_code == 400, bad
    assert client.post("/admin/revoice", json={**REVOICE, "candidate": "missing.wav"}).status_code == 404
    assert not FakeEngine.clone_calls


def _runtime(client):
    return client.app.state.runtime


def _worker_idle(client):
    """Everything queued on the GPU worker so far (an unload or a load that the test's last step asked for) is done."""
    _runtime(client).submit("test:marker", lambda: None).future.result(5)


def test_idle_unload_after_timeout(client):
    client.post("/v1/audio/speech", json={**OPENREADER_BODY, "input": "Load the model for the idle test."})
    rt = _runtime(client)
    assert "drama3-bf16" in rt.engines
    client.post("/admin/policy", json={"idle_unload_s": 1})
    rt.last_used["drama3-bf16"] -= 5          # pretend the last request was 5 s ago
    rt.idle_sweep()
    _worker_idle(client)
    assert "drama3-bf16" not in rt.engines
    assert "idle" in client.get("/admin/status").json()["last_unload"]["reason"]


def test_never_unload_when_idle_is_zero(client):
    client.post("/v1/audio/speech", json={**OPENREADER_BODY, "input": "Keep me loaded."})
    client.post("/admin/policy", json={"idle_unload_s": 0})
    rt = _runtime(client)
    rt.last_used["drama3-bf16"] -= 10_000
    rt.idle_sweep()
    _worker_idle(client)
    assert "drama3-bf16" in rt.engines


def test_memory_pressure_releases_idle_model(client, monkeypatch):
    from lectern import runtime as runtime_mod
    client.post("/v1/audio/speech", json={**OPENREADER_BODY, "input": "Pressure test sentence."})
    client.post("/admin/policy", json={"idle_unload_s": 0})        # even "never" yields to pressure
    rt = _runtime(client)
    monkeypatch.setattr(runtime_mod, "memory_pressure_level", lambda: "warn")
    rt.last_used["drama3-bf16"] -= 300                               # idle 5 min under "warn": kept
    rt.idle_sweep()
    _worker_idle(client)
    assert "drama3-bf16" in rt.engines
    monkeypatch.setattr(runtime_mod, "memory_pressure_level", lambda: "critical")
    rt.idle_sweep()                                                  # same 5 min under "critical": released
    _worker_idle(client)
    assert "drama3-bf16" not in rt.engines
    assert "pressure" in client.get("/admin/status").json()["last_unload"]["reason"]


def test_unloaded_model_is_not_reloaded_automatically(client):
    client.post("/v1/audio/speech", json={**OPENREADER_BODY, "input": "Load then unload by hand."})
    client.post("/admin/unload", json={})
    rt = _runtime(client)
    rt.idle_sweep()
    _worker_idle(client)
    assert rt.engines == {}
    # ...until the next request, which loads it again
    r = client.post("/v1/audio/speech", json={**OPENREADER_BODY, "input": "Load again on demand."})
    assert r.status_code == 200 and "drama3-bf16" in rt.engines


def test_policy_endpoint_validates(client):
    assert client.post("/admin/policy", json={"model": "nope", "idle_unload_s": 60}).status_code == 400
    assert client.post("/admin/policy", json={"idle_unload_s": -1}).status_code == 400
    r = client.post("/admin/policy", json={"model": "drama3-int8", "idle_unload_s": 600}).json()
    assert r["policy"] == [{"model": "drama3-int8", "idle_unload_s": 600.0, "pinned": False}]
    st = client.get("/admin/status").json()
    assert st["policy"]["drama3-int8"]["idle_unload_s"] == 600.0
