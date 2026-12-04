"""Word timings: the forced aligner's words mapped back onto the book's text (character
offsets) and sentence timings derived from them, so the app can highlight what is spoken."""

from __future__ import annotations

import pytest

from academic_tts.studio.align import map_alignment, sentence_times, word_spans


def test_word_spans_keep_punctuation_and_skip_bare_marks():
    text = 'Few visitors — "ever" see snow… It’s 1868.'
    spans = word_spans(text)
    assert [text[a:b] for a, b, _ in spans] == ["Few", "visitors", '"ever"', "see", "snow…", "It’s", "1868."]
    assert [w for _, _, w in spans] == ["Few", "visitors", "ever", "see", "snow", "Its", "1868"]


def test_alignment_pairs_words_in_order():
    text = "Few visitors ever see snow."
    items = [("Few", 0.1, 0.3), ("visitors", 0.3, 0.8), ("ever", 0.8, 1.0), ("see", 1.0, 1.2), ("snow", 1.2, 1.6)]
    words = map_alignment(text, items)
    assert [text[w["start"]:w["end"]] for w in words] == ["Few", "visitors", "ever", "see", "snow."]
    assert words[0] == {"start": 0, "end": 3, "t0": 0.1, "t1": 0.3}
    assert words[-1]["t1"] == 1.6


def test_alignment_survives_a_missing_word():
    text = "Few visitors ever see snow."
    items = [("Few", 0.1, 0.3), ("visitors", 0.3, 0.8), ("see", 1.0, 1.2), ("snow", 1.2, 1.6)]
    words = map_alignment(text, items)
    assert [text[w["start"]:w["end"]] for w in words] == ["Few", "visitors", "see", "snow."]
    assert words[2]["t0"] == 1.0


def test_alignment_times_are_monotonic_and_clipped():
    text = "one two three"
    items = [("one", 0.5, 0.4), ("two", 0.3, 0.9), ("three", 0.9, 9.0)]
    words = map_alignment(text, items, duration_s=2.0)
    t = [(w["t0"], w["t1"]) for w in words]
    assert all(t0 <= t1 for t0, t1 in t)
    assert all(a[0] <= b[0] for a, b in zip(t, t[1:]))
    assert t[-1][1] == 2.0


def test_sentence_times_from_words():
    text = "One two. Three four five."
    spans = [(0, 8), (9, 25)]
    words = [{"start": 0, "end": 3, "t0": 0.1, "t1": 0.3}, {"start": 4, "end": 8, "t0": 0.3, "t1": 0.6},
             {"start": 9, "end": 14, "t0": 1.2, "t1": 1.5}, {"start": 15, "end": 19, "t0": 1.5, "t1": 1.8},
             {"start": 20, "end": 25, "t0": 1.8, "t1": 2.2}]
    assert sentence_times(spans, words, ranges=[(0, 25, 0.0, 2.4)]) == [
        {"start": 0, "end": 8, "t0": 0.1, "t1": 0.6}, {"start": 9, "end": 25, "t0": 1.2, "t1": 2.2}]


def test_sentence_times_without_words_spread_by_length_within_each_unit():
    spans = [(0, 10), (11, 30), (31, 40)]
    # two units: chars 0-30 play 0-6 s; chars 31-40 play 7-9 s
    got = sentence_times(spans, [], ranges=[(0, 30, 0.0, 6.0), (31, 40, 7.0, 9.0)])
    assert got[0] == {"start": 0, "end": 10, "t0": 0.0, "t1": 2.0}
    assert got[1]["t0"] == pytest.approx(2.2) and got[1]["t1"] == pytest.approx(6.0)
    assert got[2] == {"start": 31, "end": 40, "t0": 7.0, "t1": 9.0}


def test_collapsed_short_words_get_a_minimal_length():
    text = "a cat sat"
    words = map_alignment(text, [("a", 1.0, 1.0), ("cat", 1.2, 1.5), ("sat", 1.5, 1.5)], duration_s=1.55)
    assert [(w["t0"], w["t1"]) for w in words] == [(1.0, 1.08), (1.2, 1.5), (1.5, 1.55)]
