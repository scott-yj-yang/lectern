"""Word timings: the forced aligner's words mapped back onto the book's text (character
offsets) and sentence timings derived from them, so the app can highlight what is spoken."""

from __future__ import annotations

import pytest

from lectern.studio.align import (TIMING_REV, _language_name, map_alignment, needs_timing, sentence_times,
                                  word_spans)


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


def spoken(text, words):
    return [text[w["start"]:w["end"]] for w in words]


def chars(s, step=0.2):
    """The aligner's items for Chinese: one per character."""
    return [(c, i * step, (i + 1) * step) for i, c in enumerate(s)]


def test_chinese_is_timed_by_character():
    text = "月亮升起来。他说：“你好！”"
    words = map_alignment(text, chars("月亮升起来他说你好"))
    assert spoken(text, words) == list("月亮升起来他说你好")
    assert words[5] == {"start": 6, "end": 7, "t0": 1.0, "t1": 1.2}


def test_repeated_characters_keep_their_order():
    text = "看看，看。"
    words = map_alignment(text, chars("看看看"))
    assert [(w["start"], w["t0"]) for w in words] == [(0, 0.0), (1, 0.2), (3, 0.4)]


@pytest.mark.parametrize("items", [["她", "用", "Python", "312", "写", "了", "它"],
                                   ["她", "用", "Python", "3", "12", "写", "了", "它"]])
def test_mixed_text_maps_with_either_tokenizer(items):
    text = "她用 Python 3.12 写了它。"
    words = map_alignment(text, [(w, i * 0.3, i * 0.3 + 0.2) for i, w in enumerate(items)])
    assert spoken(text, words)[:3] == ["她", "用", "Python"]
    assert spoken(text, words)[-3:] == ["写", "了", "它"]
    assert "".join(spoken(text, words)[3:-3]) == "3.12"


def test_latin_glued_to_han_is_a_word_of_its_own():
    text = "他说hello,world吧"
    words = map_alignment(text, [("他", 0, .1), ("说", .1, .2), ("helloworld", .2, .8), ("吧", .8, 1)])
    assert spoken(text, words) == ["他", "说", "hello,world", "吧"]


def test_chinese_survives_a_missing_character():
    text = "月亮升起来。"
    words = map_alignment(text, [("月", 0, .1), ("亮", .1, .2), ("起", .4, .5), ("来", .5, .6)])
    assert spoken(text, words) == ["月", "亮", "起", "来"]


def test_word_spans_split_han_and_keep_latin_words():
    text = "用 Python写。"
    assert [(text[a:b], w) for a, b, w in word_spans(text)] == [("用", "用"), ("Python", "Python"), ("写", "写")]


def test_needs_timing():
    zh, en = "月亮升起来。", "Few visitors ever."
    assert needs_timing(zh, None) and needs_timing(zh, {"word_times": None})
    assert needs_timing(zh, {"word_times": []})                                   # the old mapper's empty result
    assert not needs_timing(zh, {"word_times": [], "timing_rev": TIMING_REV})     # tried by this one: not again
    assert not needs_timing(zh, {"word_times": [[i, i + 1, i, i + 1] for i in range(5)]})
    assert needs_timing("她用 Python 写了一个很长的程序。", {"word_times": [[3, 9, 0, 1]]})
    assert not needs_timing(en, {"word_times": [[0, 3, 0, 1], [4, 12, 1, 2]]})
    for bare in ("* * *", "……", ""):
        assert not needs_timing(bare, None)


def test_half_of_the_letters_timed_is_enough():
    """The border of the rule, for timings of the old mapper: its count is of letters and digits, not of words."""
    for text, half in (("月亮升起", 2), ("abcd", 2), ("「月亮」，升起。", 3)):   # a span may take punctuation in
        assert not needs_timing(text, {"word_times": [[0, half, 0, 1]]}), text
        assert needs_timing(text, {"word_times": [[0, half - 1, 0, 1]]}), text
    assert needs_timing("月亮升起来", {"word_times": [[0, 2, 0, 1]]})                # 2 of 5


def test_cantonese_keeps_its_name_whatever_the_text():
    """The aligner knows it as a language of its own; half Han makes a text Chinese only under other codes."""
    for code in ("yue", "yue-Hant-HK", "yue_HK", "YUE"):
        assert _language_name(code) == _language_name(code, "佢哋話今日落雪。") == "Cantonese", code
    assert _language_name("Cantonese", "佢哋話今日落雪。") == "Cantonese"
    assert _language_name("en", "月亮ab") == "Chinese" and _language_name("en", "月亮abc") == "English"   # half, and under


def test_punctuated_latin_words_keep_their_offsets():
    """In a token with Han the outer punctuation is left out; in one without, it belongs to the word."""
    text = "他用C++和“state-of-the-art”方法，don’t问。 (U.S.A.) ok!"
    spans = [(text[a:b], w) for a, b, w in word_spans(text)]
    assert spans == [("他", "他"), ("用", "用"), ("C", "C"), ("和", "和"), ("state-of-the-art", "stateoftheart"), ("方", "方"),
                     ("法", "法"), ("don’t", "dont"), ("问", "问"), ("(U.S.A.)", "USA"), ("ok!", "ok")]
    words = map_alignment(text, [(w, i * 0.2, i * 0.2 + 0.2) for i, (_a, _b, w) in enumerate(word_spans(text))])
    assert spoken(text, words) == [shown for shown, _ in spans]


def test_the_language_follows_the_text_when_it_is_han():
    assert [_language_name(c) for c in ("zh", "zh-CN", "zh_CN", "zho", "chi", "cmn", "ZH-Hant")] == ["Chinese"] * 7
    assert _language_name("yue") == "Cantonese"
    assert _language_name("en", "月亮升起来。") == "Chinese"          # a wrong EPUB tag
    assert _language_name("ja", "月が昇る。私はそれを見た。") == "Japanese"
    assert _language_name("en-US", "The word 道 means way.") == "English"
    assert _language_name("und") == "English"
