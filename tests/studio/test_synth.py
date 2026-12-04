"""generate_unit: Drama 3 generation of one paragraph that carries the chapter's
voice/prosody history and stops as soon as Zotero needs the GPU."""

from __future__ import annotations

import mlx.core as mx
import numpy as np
import pytest

from academic_tts.runtime import Preempted
from academic_tts.studio import synth
from academic_tts.studio.synth import Turn, generate_unit

LONG = ("The wallowing ascent had taken nearly all day, the descent only about a minute. " * 3
        + "When the avalanche started I threw myself on my back and spread my arms to try to keep from sinking. " * 2)


class FakeModel:
    def __init__(self, frames_per_chunk: int = 5):
        self.histories: list[list[str]] = []
        self.targets: list[str] = []
        self.frames_per_chunk = frames_per_chunk
        self.codec = type("Codec", (), {"reset_streaming_state": lambda self: None})()

    def _voice(self, ref_audio, ref_text):
        return type("Voice", (), {"references": [(ref_text, None)]})()

    def build_frames(self, references, history, target):
        self.histories.append([text for text, _codes in history])
        self.targets.append(target)
        return np.zeros((4, 11), dtype=np.int32), 2

    def _frames(self, frames, system_rows, voice, max_frames, temperature, top_k, top_p):
        for _ in range(self.frames_per_chunk):
            yield mx.zeros((10,), dtype=mx.int32)

    def _result(self, codes, segment_idx, started, streaming, final):
        return type("Result", (), {"audio": mx.ones((len(codes) * 1024,))})()


def _turn(text: str) -> Turn:
    return Turn(text, np.zeros((10, 3), dtype=np.int32))


def test_history_uses_pinned_and_previous():
    model = FakeModel()
    generate_unit(model, LONG, np.zeros(10, np.float32), "ref", pinned=_turn("P"), previous=_turn("Q"),
                  should_stop=lambda: False)
    assert len(model.targets) >= 2
    assert model.histories[0] == ["P", "Q"]
    assert model.histories[1] == ["P", model.targets[0]]


def test_without_pinned_first_chunk_is_pinned():
    model = FakeModel()
    generate_unit(model, LONG, np.zeros(10, np.float32), "ref", pinned=None, previous=None, should_stop=lambda: False)
    assert model.histories[0] == []
    assert model.histories[1] == [model.targets[0]]
    if len(model.targets) > 2:
        assert model.histories[2] == [model.targets[0], model.targets[1]]


def test_should_stop_raises_preempted(monkeypatch):
    cleared = []
    monkeypatch.setattr(synth, "_clear_cache", lambda: cleared.append(1))
    calls = {"n": 0}

    def should_stop():
        calls["n"] += 1
        return calls["n"] > 3

    with pytest.raises(Preempted):
        generate_unit(FakeModel(), LONG, np.zeros(10, np.float32), "ref", pinned=None, previous=None,
                      should_stop=should_stop)
    assert cleared


def test_returns_first_and_last_turns():
    model = FakeModel()
    unit = generate_unit(model, LONG, np.zeros(10, np.float32), "ref", pinned=None, previous=None,
                         should_stop=lambda: False)
    assert unit.chunks == len(model.targets) >= 2
    assert unit.first.text == model.targets[0]
    assert unit.last.text == model.targets[-1]
    assert unit.last.codes.shape == (10, 5)
    assert unit.audio.dtype == np.float32 and unit.audio.size == unit.chunks * 5 * 1024


def test_turn_npz_roundtrip(tmp_path):
    turn = Turn("Hello there.", np.arange(30, dtype=np.int32).reshape(10, 3))
    turn.to_npz(tmp_path / "t.npz")
    back = Turn.from_npz(tmp_path / "t.npz")
    assert back.text == turn.text and np.array_equal(back.codes, turn.codes)
