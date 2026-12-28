"""Voice design plumbing: the git-ignored local voice list, the Qwen VoiceDesign model, and the engines' design and
clone methods (spec 2026-12-15-voice-design-design.md)."""

from __future__ import annotations

import tomllib
from pathlib import Path
from types import SimpleNamespace

import numpy as np
import pytest

import lectern.engines as engines_mod
from lectern.config import PROJECT_ROOT, ModelSpec, VoiceSpec, load_settings
from lectern.engines import Drama3Engine, QwenEngine

KEY = "qwen3-voicedesign"


def _local_voice(cfg: Path, tmp_path: Path, vid: str = "drama3-d3001", ref_audio: str = "voices/designed/d3001.wav"):
    text = tmp_path / f"{vid}.txt"
    text.write_text("A passage, read in this voice.")
    (cfg / "voices.local.toml").write_text(
        f'[voices.{vid}]\nmodel = "drama3-bf16"\nlabel = "Drama 3 · d3001 (female)"\n'
        f'ref_audio = "{ref_audio}"\nref_text_file = "{text}"\n')


def test_a_local_voice_list_adds_voices(settings, tmp_path):
    _local_voice(settings.config_dir, tmp_path)
    s = load_settings(settings.config_dir)
    v = s.voices["drama3-d3001"]
    assert v.ref_audio == PROJECT_ROOT / "voices/designed/d3001.wav"
    assert v.ref_text == "A passage, read in this voice." and v.model == "drama3-bf16"
    assert set(settings.voices) < set(s.voices)


def test_a_voice_in_both_lists_is_an_error(settings, tmp_path):
    _local_voice(settings.config_dir, tmp_path, vid="drama3-2008")
    with pytest.raises(ValueError, match="drama3-2008"):
        load_settings(settings.config_dir)


def test_voices_load_on_their_own(settings, tmp_path):
    from lectern.config import load_voices

    _local_voice(settings.config_dir, tmp_path)
    overrides = {"drama3-d3001": {"gain_db": 2.0}}                   # local.toml's [voices.<id>]
    voices = load_voices(settings.config_dir, settings.models, overrides)
    assert set(voices) == {*settings.voices, "drama3-d3001"} and voices["drama3-d3001"].gain_db == 2.0
    assert {vid: v for vid, v in voices.items() if vid in settings.voices} == settings.voices


def test_no_local_voice_list_is_fine(settings):
    assert not (settings.config_dir / "voices.local.toml").exists()
    assert "drama3-narrator" in settings.voices


def test_the_test_config_never_carries_a_local_voice_list(settings):
    tracked = tomllib.loads((PROJECT_ROOT / "config" / "voices.toml").read_text())["voices"]
    assert set(settings.voices) == set(tracked)


@pytest.mark.parametrize("vid, today", [
    ("drama3-narrator", "cbe83a471f6422278f540e8fbbc86d7daa7485b7fa0a80fd36f9237f63b8136b"),
    ("drama3-2008", "54a5c71ed7d804f1a757dce27775a73d723ed527c52f01029c85b5850a0812d0"),
])
def test_an_existing_voice_keeps_its_fingerprint(settings, vid, today):
    """The values of 2026-12-28. A voice's cached audio is found by its fingerprint: a new one would throw it away."""
    model = ModelSpec(key="drama3-bf16", engine="drama3", variant="bf16", est_memory_gb=77,
                      repo="mlx-community/fish-audio-drama-3-bf16", revision="8c5496f9af370bb9342ab98130b27b5389d1b1cb")
    assert settings.voices[vid].fingerprint(model) == today


def test_the_voicedesign_model_is_registered_and_offers_no_voice(settings):
    spec = settings.models[KEY]
    assert (spec.engine, spec.variant) == ("qwen", "voicedesign")
    raw = tomllib.loads((PROJECT_ROOT / "config" / "models.toml").read_text())["models"][KEY]
    assert raw["repo"] == "mlx-community/Qwen3-TTS-12Hz-1.7B-VoiceDesign-bf16"
    assert raw["revision"] == "7d3824abff87e49756bb0f83fb5411de75d160c4"
    assert all(v.model != KEY for v in settings.voices.values())
    assert settings.studio["voice_candidates_dir"]


def _qwen(variant: str = "voicedesign") -> QwenEngine:
    return QwenEngine(ModelSpec(key=KEY, engine="qwen", variant=variant, est_memory_gb=6), Path("/nowhere"))


def _fake_mx(monkeypatch) -> list:
    seeds: list = []
    monkeypatch.setattr(engines_mod, "mx", SimpleNamespace(random=SimpleNamespace(seed=seeds.append),
                                                           clear_cache=lambda: None))
    return seeds


def test_qwen_design_passes_instruct_and_seeds(monkeypatch):
    seeds = _fake_mx(monkeypatch)
    calls: list = []

    class Model:
        def generate(self, **kw):
            calls.append(kw)
            yield SimpleNamespace(audio=np.ones(2400, dtype=np.float32))

    eng = _qwen()
    eng.model, eng.sample_rate = Model(), 24000
    audio = eng.design("A short passage to read.", 7, "A calm, mid-pitched voice")
    assert seeds == [7] and len(audio) == 2400
    assert calls == [{"text": "A short passage to read.", "instruct": "A calm, mid-pitched voice", "lang_code": "english"}]
    eng.design("清晨，山谷里起了薄雾。", 8, "A calm, mid-pitched voice", "chinese")
    assert calls[1]["lang_code"] == "chinese"


def test_qwen_design_needs_instruct(monkeypatch):
    _fake_mx(monkeypatch)
    with pytest.raises(ValueError, match="description"):
        _qwen().design("A short passage to read.", 7)
    with pytest.raises(ValueError):
        _qwen("base").design("A short passage to read.", 7, "A calm voice")


def test_qwen_voicedesign_never_reads():
    eng = _qwen()
    eng.model = object()
    with pytest.raises(ValueError, match="voicedesign"):
        eng._generate("Hello there.", VoiceSpec(id="x", model=KEY, label="x"))


def _drama() -> Drama3Engine:
    return Drama3Engine(ModelSpec(key="drama3-bf16", engine="drama3", variant="bf16", est_memory_gb=77), Path("/nowhere"))


def test_drama_design_refuses_instruct():
    with pytest.raises(ValueError, match="description"):
        _drama().design("A short passage to read.", 3, "A calm voice")


def test_drama_design_reads_any_language_as_it_is(monkeypatch):
    """Drama 3 hears the language in the text: it takes no language setting."""
    _fake_mx(monkeypatch)
    calls: list = []

    class Model:
        def generate(self, **kw):
            calls.append(kw)
            yield SimpleNamespace(audio=np.zeros(441, dtype=np.float32))

    eng = _drama()
    eng.model = Model()
    eng.design("清晨，山谷里起了薄雾。", 3, language="chinese")
    assert calls == [{"text": "清晨，山谷里起了薄雾。"}]


def test_drama_clone_reads_in_a_candidates_voice(monkeypatch, tmp_path):
    seeds = _fake_mx(monkeypatch)
    monkeypatch.setattr(engines_mod, "_read_reference", lambda path, sr: np.frombuffer(path.read_bytes(), np.uint8)
                        .astype(np.float32))
    calls: list = []

    class Model:
        def generate(self, **kw):
            calls.append(kw)
            yield SimpleNamespace(audio=np.zeros(441, dtype=np.float32))

    eng = _drama()
    eng.model, eng.sample_rate = Model(), 44100
    ref = tmp_path / "q0001-src.wav"
    ref.write_bytes(b"\x01\x01")
    out = eng.clone("Read this.", ref, "The passage it says.", 11)
    assert seeds == [11] and len(out) == 441
    assert calls[0]["text"] == "Read this." and calls[0]["ref_text"] == "The passage it says."
    assert list(calls[0]["ref_audio"]) == [1, 1]
    # A stopped `voices design` run reuses the id, so the same file name comes back with another voice in it.
    ref.write_bytes(b"\x02\x02\x02")
    eng.clone("Read this.", ref, "The passage it says.", 12)
    assert list(calls[1]["ref_audio"]) == [2, 2, 2]
    assert eng._refs == {}   # candidates are never kept in the readers' reference cache


@pytest.mark.parametrize("engine, frame", [(_qwen, "_sample_token"), (_drama, "_step")])
def test_a_take_stops_between_two_frames(engine, frame, monkeypatch, tmp_path):
    """mlx-audio's `generate` can't be told to stop: the engine looks before every frame, and leaves the model as it
    was, stopped or not."""
    import mlx.nn as nn

    from lectern.runtime import Preempted

    _fake_mx(monkeypatch)
    monkeypatch.setattr(engines_mod, "_read_reference", lambda path, sr: np.zeros(4, np.float32))
    frames: list = []

    class Model(nn.Module):
        def generate(self, **kw):
            for i in range(6):
                getattr(self, frame)(i)
            yield SimpleNamespace(audio=np.zeros(6, dtype=np.float32))
    setattr(Model, frame, lambda self, i: frames.append(i))
    eng = engine()
    eng.model, eng.sample_rate = Model(), 24000
    describe = {"instruct": "A calm voice"} if engine is _qwen else {}
    takes = [lambda stop: eng.design("A short passage to read.", 7, **describe, should_stop=stop)]
    if engine is _drama:
        takes.append(lambda stop: eng.clone("Read this.", tmp_path / "x.wav", "What it says.", 8, should_stop=stop))
    for take in takes:
        frames.clear()
        with pytest.raises(Preempted):
            take(lambda: len(frames) == 3)
        assert frames == [0, 1, 2]
        assert len(take(lambda: False)) == 6 and len(take(None)) == 6
        assert frame not in vars(eng.model)


def test_mlx_audio_calls_what_the_engines_watch_once_a_frame():
    """Private names of the pinned mlx-audio: an upgrade that renames them must not make takes unstoppable."""
    import inspect

    from mlx_audio.tts.models.fish_drama3 import drama3
    from mlx_audio.tts.models.qwen3_tts import qwen3_tts

    def loop(function) -> str:
        source = inspect.getsource(function)
        return source[source.index("\n        for "):]
    assert f"self.{Drama3Engine.EACH_FRAME}(" in loop(drama3.Model._frames)
    assert f"self.{QwenEngine.EACH_FRAME}(" in loop(qwen3_tts.Model._generate_with_instruct)


def test_the_runtime_forgets_a_reference_on_its_own_thread(settings, tmp_path, monkeypatch):
    """A removed voice's file name may come back with another recording: the engine must read it again."""
    import threading

    from lectern.runtime import Runtime

    monkeypatch.setattr(engines_mod, "_read_reference", lambda path, sr: np.frombuffer(path.read_bytes(), np.uint8))
    eng, ref, other = _drama(), tmp_path / "d3000.wav", tmp_path / "d3001.wav"
    ref.write_bytes(b"\x01")
    other.write_bytes(b"\x03")
    assert list(eng._reference(ref)) == [1] and list(eng._reference(other)) == [3]
    ref.write_bytes(b"\x02\x02")
    forget, threads = eng.forget, []
    eng.forget = lambda path: (threads.append(threading.current_thread().name), forget(path))
    rt = Runtime(settings)
    rt.batch_holdoff_s = 0
    rt.engines["drama3-bf16"] = eng
    rt.start()
    try:
        rt.forget_reference(ref).future.result(10)
        assert rt.last_interactive is None                            # no hold-off for a render, no paragraph redone
    finally:
        rt.stop(5)
    assert threads == ["mlx-gpu-worker"]
    assert list(eng._reference(ref)) == [2, 2] and other in eng._refs
