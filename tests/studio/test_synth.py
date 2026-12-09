"""generate_unit: Drama 3 generation of one paragraph that carries the chapter's
voice/prosody history and stops as soon as Zotero needs the GPU."""

from __future__ import annotations

import mlx.core as mx
import numpy as np
import pytest

from lectern.runtime import Preempted
from lectern.studio import synth
from lectern.studio.synth import Turn, generate_unit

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


# ---- sentence pauses where chunks join -------------------------------------------------------

from lectern.studio.synth import join_chunks, join_target_s  # noqa: E402


def test_join_target_follows_how_the_chunk_ends():
    assert join_target_s("It was a fine experience.", 0.6) == 0.6
    assert join_target_s('He shouted "go!"', 0.6) == 0.6
    assert join_target_s("only about a minute. [pause]", 0.6) == 0.6
    assert join_target_s("<emphasis>a minute.</emphasis>", 0.6) == 0.6
    assert join_target_s("<|speaker:0|> Who knows?", 0.6) == 0.6
    assert join_target_s("the ascent had taken nearly all day,", 0.6) == pytest.approx(0.24)
    assert join_target_s("first this; then that;", 0.6) == pytest.approx(0.24)
    assert join_target_s("a sentence too long for one chunk was cut at", 0.6) == 0.0


def _tone(sr: int, seconds: float) -> np.ndarray:
    t = np.arange(int(sr * seconds)) / sr
    return (0.3 * np.sin(2 * np.pi * 180 * t)).astype(np.float32)


def _gap_between_tones(audio: np.ndarray, sr: int) -> float:
    quiet = np.abs(audio) < 1e-4
    voiced = np.nonzero(~quiet)[0]
    inner = quiet[voiced[0]:voiced[-1]]
    best = run = 0
    for q in inner:
        run = run + 1 if q else 0
        best = max(best, run)
    return best / sr


def test_join_pads_to_the_target_counting_existing_silence():
    sr = 8000
    a = np.concatenate([_tone(sr, 1.0), np.zeros(int(0.10 * sr), np.float32)])
    b = np.concatenate([np.zeros(int(0.15 * sr), np.float32), _tone(sr, 1.0)])
    audio, starts = join_chunks([a, b], ["One.", "Two."], sr, 0.6)
    assert _gap_between_tones(audio, sr) == pytest.approx(0.6, abs=0.02)
    assert starts[0] == 0.0 and starts[1] == pytest.approx((len(audio) - len(b)) / sr, abs=1e-6)


def test_join_never_shortens_a_longer_silence():
    sr = 8000
    a = np.concatenate([_tone(sr, 1.0), np.zeros(int(0.9 * sr), np.float32)])
    b = _tone(sr, 1.0)
    audio, _ = join_chunks([a, b], ["One.", "Two."], sr, 0.6)
    assert len(audio) == len(a) + len(b)


def test_word_cut_join_gets_no_pause_and_zero_turns_padding_off():
    sr = 8000
    a, b = _tone(sr, 1.0), _tone(sr, 1.0)
    assert len(join_chunks([a, b], ["cut at", "the space"], sr, 0.6)[0]) == 2 * len(a)
    assert len(join_chunks([a, b], ["One.", "Two."], sr, 0.0)[0]) == 2 * len(a)


def test_generate_unit_pads_sentence_joins_and_reports_chunk_starts():
    model = FakeModel()
    plain = generate_unit(model, LONG, np.zeros(10, np.float32), "ref", pinned=None, previous=None,
                          should_stop=lambda: False)
    model = FakeModel()
    padded = generate_unit(model, LONG, np.zeros(10, np.float32), "ref", pinned=None, previous=None,
                           should_stop=lambda: False, sentence_pause_s=0.5)
    joins = len(model.targets) - 1
    assert joins >= 1
    assert len(padded.chunk_starts) == len(model.targets) and padded.chunk_starts[0] == 0.0
    assert len(padded.audio) == len(plain.audio) + joins * int(round(0.5 * padded.sample_rate))


# ---- chunks without words -----------------------------------------------------------------

def test_a_cue_alone_joins_the_text_after_it():
    """mlx-audio's splitter cuts a line cue off a long sentence ("[with rising excitement]" alone,
    24 bytes). Given a chunk with nothing to say, Drama 3 re-spoke its pinned history: 19 s of the
    chapter's opening inside paragraph 32 of The Yosemite (2026-12-08)."""
    chunks = ["[with rising excitement]", "Passing the Cathedral we descend.", "<emphasis>glorious</emphasis> water."]
    assert synth.speakable_chunks(chunks) == ["[with rising excitement] Passing the Cathedral we descend.",
                                              "<emphasis>glorious</emphasis> water."]


def test_wordless_chunks_join_their_neighbours():
    assert synth.speakable_chunks(["One.", "[pause]", "[softly]", "Two."]) == ["One.", "[pause] [softly] Two."]
    # At the end there is no text after it: it joins the text before.
    assert synth.speakable_chunks(["One.", "[pause]"]) == ["One. [pause]"]
    # Punctuation and markup alone are not words; emphasis around words is.
    assert synth.speakable_chunks(["— …", "<emphasis>Yes</emphasis>"]) == ["— … <emphasis>Yes</emphasis>"]
    assert synth.speakable_chunks(["Ça va.", "7091."]) == ["Ça va.", "7091."]
    assert synth.speakable_chunks(["[pause]"]) == ["[pause]"]           # nothing to join: left as it is
    assert synth.speakable_chunks([]) == []


def test_generate_unit_never_sends_a_chunk_without_words(monkeypatch):
    from mlx_audio.tts.models.fish_drama3 import chunking

    monkeypatch.setattr(chunking, "split_text", lambda text: ["[with rising excitement]", "Passing the Cathedral.", "Gliding water."])
    model = FakeModel()
    unit = generate_unit(model, "ignored", np.zeros(10, np.float32), "ref", pinned=_turn("P"), previous=None,
                         should_stop=lambda: False)
    assert model.targets == ["[with rising excitement] Passing the Cathedral.", "Gliding water."]
    assert unit.chunks == 2 and len(unit.chunk_starts) == 2


# ---- live reading: one chunk (or more) per sentence, each sentence's span in the audio --------

def test_pieces_are_chunked_apart_and_their_spans_returned():
    model = FakeModel()
    pieces = ["Few visitors ever see avalanches.", "[pause] ", "In all my mountaineering I have had one ride!"]
    unit = generate_unit(model, " ".join(pieces), np.zeros(10, np.float32), "ref", pinned=None, previous=None,
                         should_stop=lambda: False, pieces=pieces, sentence_pause_s=0.0)
    # Each piece with words is its own chunk (never merged with the next sentence); markup alone is never spoken.
    assert model.targets == [pieces[0], pieces[2]]
    assert model.histories[1] == [pieces[0]]                     # history still runs across the pieces
    sr = 44100
    chunk_s = 5 * 1024 / sr
    assert len(unit.piece_spans) == 3
    assert unit.piece_spans[0] == pytest.approx((0.0, chunk_s))
    assert unit.piece_spans[1] == pytest.approx((chunk_s, chunk_s))   # nothing said: an empty span where it stands
    assert unit.piece_spans[2] == pytest.approx((chunk_s, 2 * chunk_s))


def test_a_long_piece_spans_all_of_its_chunks():
    model = FakeModel()
    long_sentence = "When the avalanche started I threw myself on my back, " * 8 + "and it stopped."
    unit = generate_unit(model, long_sentence, np.zeros(10, np.float32), "ref", pinned=None, previous=None,
                         should_stop=lambda: False, pieces=["Short one.", long_sentence], sentence_pause_s=0.6)
    assert len(model.targets) >= 3 and model.targets[0] == "Short one."
    (a0, a1), (b0, b1) = unit.piece_spans
    assert a0 == 0.0 and b0 > a1                                  # the sentence pause sits between them
    assert b1 == pytest.approx(unit.audio.size / 44100)


def test_without_pieces_no_spans():
    unit = generate_unit(FakeModel(), LONG, np.zeros(10, np.float32), "ref", pinned=None, previous=None,
                         should_stop=lambda: False)
    assert unit.piece_spans == []
