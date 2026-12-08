"""Passages of whole sentences (passage picker round): a passage is a paragraph range whose first
and last paragraphs may be trimmed to sentence bounds. Trimming only ever takes a substring of the
book's text (invariant 3), keeps paragraph ids, and old passages (no sentence bounds) are whole
paragraphs exactly as before."""

from __future__ import annotations

import pytest

from lectern.studio.textmodel import Paragraph, Section

S = ["Few Yosemite visitors ever see snow avalanches.", "In all my mountaineering I have enjoyed only one ride.",
     "The start was sudden.", "The end came soon!"]
A = " ".join(S)
B = "The wallowing ascent had taken nearly all day. The descent took only about a minute. This was a fine experience."


def section() -> Section:
    return Section("s01", 1, "Chapter 1", "Snow", "chapter", True, None,
                   [Paragraph("s01.p001", "text", A), Paragraph("s01.p002", "subheading", "A Ride. On An Avalanche"),
                    Paragraph("s01.p003", "text", B), Paragraph("s01.p004", "text", "")])


def test_sentence_spans_point_into_the_paragraph_text():
    p = Paragraph("s01.p001", "text", A)
    assert [A[a:b] for a, b in p.sentence_spans] == S
    # A heading is read as one piece: one sentence, whatever its punctuation.
    assert Paragraph("x", "subheading", "A Ride. On An Avalanche").sentence_spans == [(0, 23)]
    assert Paragraph("x", "text", "").sentence_spans == []


def test_an_excerpt_is_a_substring_with_the_same_id_and_its_own_sentences():
    p = Paragraph("s01.p001", "text", A)
    part = p.excerpt(1, 3)
    assert part.id == p.id and part.kind == "text"
    assert part.text == " ".join(S[1:3]) and part.text in A
    assert part.sentences == S[1:3]
    assert [part.text[a:b] for a, b in part.sentence_spans] == S[1:3]
    assert part.words == len(part.text.split())
    assert p.excerpt(0, 4) is p and p.excerpt(0) is p           # the whole paragraph: itself
    with pytest.raises(ValueError):
        p.excerpt(2, 2)
    with pytest.raises(ValueError):
        p.excerpt(0, 5)


def test_a_passage_of_sentences_in_one_paragraph():
    paras = section().excerpt(0, 1, start_sentence=1, end_sentence=3)
    assert [(p.id, p.text) for p in paras] == [("s01.p001", " ".join(S[1:3]))]


def test_a_passage_across_paragraphs_trims_both_ends_only():
    paras = section().excerpt(0, 3, start_sentence=2, end_sentence=1)
    assert [p.id for p in paras] == ["s01.p001", "s01.p002", "s01.p003"]
    assert paras[0].text == " ".join(S[2:])
    assert paras[1].text == "A Ride. On An Avalanche"                       # untouched in between
    assert paras[2].text == "The wallowing ascent had taken nearly all day."


def test_without_sentence_bounds_a_passage_is_whole_paragraphs():
    s = section()
    assert s.excerpt(0, 3) == s.paragraphs[0:3]
    assert s.excerpt(0, 3, 0, None) == s.paragraphs[0:3]
    assert s.excerpt(2, 4) == s.paragraphs[2:4]                             # an empty last paragraph


@pytest.mark.parametrize("bounds", [
    (0, 1, 4, None),        # start sentence past the first paragraph's sentences
    (0, 1, 0, 5),           # end sentence past the last paragraph's sentences
    (0, 1, 2, 2),           # nothing between them
    (0, 1, 3, 1),
    (0, 3, 0, 0),           # an empty end
    (0, 3, 0, 4),
    (1, 2, 1, None),        # a heading is one sentence
    (3, 4, 1, None),        # an empty paragraph has none
    (2, 1, 0, None),        # paragraphs reversed
    (0, 5, 0, None),        # past the section
])
def test_sentence_bounds_outside_the_paragraphs_are_refused(bounds):
    start, end, ss, es = bounds
    with pytest.raises(ValueError):
        section().excerpt(start, end, ss, es)
