"""Enrichment: the LLM proposes cue edits as JSON; Python applies them as offsets and
drops anything that would not land exactly, so the book's words never change."""

from __future__ import annotations

from pathlib import Path

import random
import re

import pytest

from lectern.config import PROJECT_ROOT
from lectern.studio.cues import escape_book_text, load_palette, render_tts_text
from lectern.studio.enrich import (Enricher, _allowed, apply_edits, build_request, cues_per_1000, edit_cap,
                                   level_for, make_windows)
from lectern.studio.textmodel import Paragraph

P1 = ("Few Yosemite visitors ever see snow avalanches and fewer still know the exhilaration of riding on them. "
      "In all my mountaineering I have enjoyed only one avalanche ride, and the start was so sudden I had but "
      "little time to think of the danger, though at such times one thinks fast.")
P2 = ("The wallowing ascent had taken nearly all day, the descent only about a minute. "
      "When the avalanche swedged and came to rest I found myself on top of the crumpled pile without bruise or scar. "
      "This was a fine experience.")
PALETTE = load_palette(Path(__file__).parent / "fixtures" / "cues.toml")
SETTINGS = {"expressiveness": 55, "direction": "Calm, like a ranger by the fire."}


def paras():
    return [Paragraph("s05.p001", "subheading", "A Ride On An Avalanche"),
            Paragraph("s05.p002", "text", P1), Paragraph("s05.p003", "text", P2)]


class FakeLLM:
    model_key = "fake-model"

    def __init__(self, edits):
        self.edits, self.calls = edits, []

    def chat_json(self, system, user, schema, **kw):
        self.calls.append({"system": system, "user": user, "schema": schema, **kw})
        edits = self.edits(user) if callable(self.edits) else self.edits
        return {"edits": edits}, {"completion_tokens": 10}


def test_level_boundaries():
    """Timing-first: the slider runs Monotone to Slightly lively; Theatrical is not on it."""
    assert [level_for(x) for x in (0, 20, 21, 60, 61, 100, 150)] == [
        "monotone", "monotone", "natural", "natural", "lively", "lively", "lively"]


def test_every_slider_position_counts():
    assert [round(cues_per_1000(x), 2) for x in (0, 10, 20, 40, 60, 80, 100)] == [0, 1.5, 3, 5.44, 8, 9.95, 12]
    assert [edit_cap(1000, x) for x in (0, 10, 20, 60, 100)] == [0, 2, 3, 8, 12]
    assert edit_cap(1000, 45) < edit_cap(1000, 55)       # inside one level, still more cues further right


def test_only_timing_cues_are_ever_offered():
    """The calibrated palette on this Mac: no tone lines, stress, soft/whisper or vocal events at any position."""
    palette = load_palette(Path(__file__).parents[2] / "config" / "cues.toml")
    timing = {"pause", "long pause", "slow"}
    for x in range(0, 101):
        level, allowed = _allowed({"expressiveness": x}, palette)
        assert set(allowed["point"]) | set(allowed["span"]) <= timing and allowed["line"] is False, (x, allowed)
    assert _allowed({"expressiveness": 100}, palette)[1] == {"point": ["pause", "long pause"], "span": ["slow"],
                                                              "line": False}


def test_the_prompt_asks_for_timing_not_tone():
    system, _user, _schema, cap = build_request(make_windows(paras())[0], {"expressiveness": 100, "direction": ""}, PALETTE)
    assert "timing" in system and "Never add emotion" in system
    assert "Theatrical" not in system and "Slightly lively" in system


def test_windows_respect_paragraphs():
    long = Paragraph("s01.p009", "text", "word " * 1500)
    ps = paras() + [long, Paragraph("s01.p010", "text", "Short one here.")]
    windows = make_windows(ps, target_words=60)
    assert all(p.kind == "text" for w in windows for p in w.paragraphs)
    assert [[p.id for p in w.paragraphs] for w in windows] == [["s05.p002"], ["s05.p003"], ["s01.p009"], ["s01.p010"]]
    assert windows[1].context.id == "s05.p002" and windows[0].context is None
    assert len(make_windows(paras(), target_words=1000)) == 1


def test_build_request_numbers_sentences_and_caps():
    window = make_windows(paras())[0]
    system, user, schema, cap = build_request(window, SETTINGS, PALETTE)
    assert "[1] Few Yosemite visitors" in user and "[4] When the avalanche swedged" in user
    assert "Calm, like a ranger by the fire." in user
    assert "never change" in system.lower()
    kinds = schema["properties"]["edits"]["items"]["properties"]["kind"]["enum"]
    # 55 is Natural: the kinds this (sample, uncalibrated) palette allows there; slow starts at Lively
    assert kinds[0] == "line" and "pause" in kinds and "emphasis" in kinds and "slow" not in kinds and "whisper" not in kinds
    words = len(P1.split()) + len(P2.split())
    assert cap == round(words * cues_per_1000(55) / 1000)


def test_apply_edits_offsets():
    window = make_windows(paras())[0]
    edits = [{"sentence": 1, "kind": "line", "cue": "with quiet wonder", "phrase": ""},
             {"sentence": 2, "kind": "pause", "cue": "pause", "phrase": "though at such times"},
             {"sentence": 3, "kind": "emphasis", "cue": "emphasis", "phrase": "only about a minute"}]
    result = apply_edits(window, edits, PALETTE, "lively", cap=10)
    assert result.dropped == []
    c1 = result.cues["s05.p002"]
    assert [(c.kind, c.name, c.start) for c in c1] == [("line", "with quiet wonder", 0),
                                                       ("point", "pause", P1.index("though at such times"))]
    (span,) = result.cues["s05.p003"]
    assert P2[span.start:span.end] == "only about a minute"
    assert render_tts_text(P2, [span]).startswith("The wallowing ascent had taken nearly all day, the descent "
                                                  "<emphasis>only about a minute</emphasis>.")


def test_apply_drops_bad_edits():
    window = make_windows(paras())[0]
    edits = [{"sentence": 99, "kind": "pause", "cue": "pause", "phrase": "x y"},                    # unknown sentence
             {"sentence": 1, "kind": "whisper", "cue": "whisper", "phrase": "snow avalanches"},      # not allowed (lively)
             {"sentence": 1, "kind": "pause", "cue": "pause", "phrase": "not in the sentence"},     # phrase missing
             {"sentence": 1, "kind": "line", "cue": "(softly)", "phrase": ""},                      # bad words
             {"sentence": 3, "kind": "emphasis", "cue": "emphasis", "phrase": "nearly all day"},
             {"sentence": 3, "kind": "slow", "cue": "slow", "phrase": "all day, the descent"}]       # overlaps the span
    result = apply_edits(window, edits, PALETTE, "lively", cap=10)
    reasons = [r for _, r in result.dropped]
    assert reasons == ["unknown sentence", "kind not allowed", "phrase not found exactly once", "invalid cue words",
                       "overlaps another cue"]
    assert len(result.cues["s05.p003"]) == 1


def test_curly_apostrophe_phrase_matches():
    p = Paragraph("s01.p001", "text", "It was Hunt’s avenue that led there. Then rest.")
    window = make_windows([p])[0]
    result = apply_edits(window, [{"sentence": 1, "kind": "emphasis", "cue": "emphasis", "phrase": "Hunt's avenue"}],
                         PALETTE, "lively", cap=5)
    (cue,) = result.cues["s01.p001"]
    assert p.text[cue.start:cue.end] == "Hunt’s avenue"


def test_density_cap():
    window = make_windows(paras())[0]
    edits = [{"sentence": s, "kind": "pause", "cue": "pause", "phrase": w}
             for s, w in ((1, "and fewer still"), (2, "and the start"), (3, "the descent only"), (4, "I found myself"))]
    result = apply_edits(window, edits, PALETTE, "natural", cap=2)
    assert sum(len(v) for v in result.cues.values()) == 2
    assert [r for _, r in result.dropped] == ["over density cap", "over density cap"]
    assert [c.start for c in result.cues["s05.p002"]] == [P1.index("and fewer still"), P1.index("and the start")]


def test_monotone_skips_llm_when_no_cues_allowed(tmp_path):
    llm = FakeLLM([])
    enricher = Enricher(llm, PALETTE, tmp_path)
    out = enricher.enrich(paras(), {"expressiveness": 0, "direction": ""})
    # monotone allows only [pause]; with a short window the cap rounds to 0 -> no LLM call
    assert llm.calls == [] and all(v == [] for v in out.values())


def test_cache_hit_skips_llm(tmp_path):
    llm = FakeLLM([{"sentence": 1, "kind": "line", "cue": "with quiet wonder", "phrase": ""}])
    first = Enricher(llm, PALETTE, tmp_path).enrich(paras(), SETTINGS)
    second = Enricher(llm, PALETTE, tmp_path).enrich(paras(), SETTINGS)
    assert len(llm.calls) == 1 and first == second and first["s05.p002"][0].name == "with quiet wonder"
    Enricher(llm, PALETTE, tmp_path).enrich(paras(), {**SETTINGS, "direction": "Different."})
    assert len(llm.calls) == 2


def test_bad_output_retried_then_empty(tmp_path):
    from lectern.studio.llm import LLMError

    class Broken(FakeLLM):
        def chat_json(self, system, user, schema, **kw):
            self.calls.append(kw)
            raise LLMError("bad_output", "nope")

    llm = Broken([])
    out = Enricher(llm, PALETTE, tmp_path).enrich(paras(), SETTINGS)
    assert len(llm.calls) == 2 and llm.calls[1]["temperature"] == 0.1
    assert out == {"s05.p002": [], "s05.p003": []}


_STRIP = re.compile(r"\[[^\[\]]+\] |</?[a-z][a-z \-]*>")


def test_text_never_changes():
    rng = random.Random(7)
    window = make_windows(paras())[0]
    sentences = [s for p in window.paragraphs for s in p.sentences]
    kinds = ["line", "pause", "long pause", "emphasis", "slow", "whisper", "sighs"]
    for _ in range(50):
        edits = []
        for _ in range(rng.randint(1, 12)):
            n = rng.randint(1, len(sentences))
            words = sentences[n - 1].split()
            i = rng.randint(0, len(words) - 2)
            phrase = " ".join(words[i:i + rng.randint(1, 4)])
            kind = rng.choice(kinds)
            edits.append({"sentence": n, "kind": kind, "cue": "with quiet wonder" if kind == "line" else kind,
                          "phrase": "" if kind == "line" else phrase})
        result = apply_edits(window, edits, PALETTE, "theatrical", cap=50)
        for p in window.paragraphs:
            rendered = render_tts_text(p.text, result.cues.get(p.id, []))
            assert _STRIP.sub("", rendered) == escape_book_text(p.text)


def test_pending_lists_only_windows_needing_the_llm(tmp_path):
    llm = FakeLLM([{"sentence": 1, "kind": "line", "cue": "with quiet wonder", "phrase": ""}])
    enricher = Enricher(llm, PALETTE, tmp_path)
    windows = make_windows(paras())
    assert enricher.pending(windows, SETTINGS) == windows
    enricher.enrich_windows(windows, SETTINGS)
    assert enricher.pending(windows, SETTINGS) == []
    assert enricher.pending(windows, {"expressiveness": 0, "direction": ""}) == []   # monotone: cap 0


def test_expressiveness_zero_is_the_plain_baseline(tmp_path):
    """0 = no cues at all (the flat read to compare against); 1-15 = monotone with rare pauses."""
    long = [Paragraph(f"s01.p{i:03d}", "text", P1 + " " + P2) for i in range(1, 9)]
    window = make_windows(long)[0]
    assert build_request(window, {"expressiveness": 0}, PALETTE)[3] == 0
    assert build_request(window, {"expressiveness": 10}, PALETTE)[3] > 0
    llm = FakeLLM([])
    assert Enricher(llm, PALETTE, tmp_path).pending(make_windows(long), {"expressiveness": 0}) == []


def test_expressiveness_zero_ignores_a_stale_cache(tmp_path):
    """A window cached before the 0 = plain-read rule must not bring cues back."""
    llm = FakeLLM([{"sentence": 1, "kind": "pause", "cue": "pause", "phrase": "and fewer still"}])
    enricher = Enricher(llm, PALETTE, tmp_path)
    window = make_windows(paras())[0]
    stale = {"cues": {"s05.p002": [{"kind": "point", "name": "pause", "start": 40, "end": 40}]}, "requested": 1, "dropped": []}
    (tmp_path / f"{enricher._key(window, {'expressiveness': 0})}.json").write_text(__import__("json").dumps(stale))
    assert enricher.enrich(paras(), {"expressiveness": 0}) == {"s05.p002": [], "s05.p003": []}


def test_every_cue_type_off_means_no_cues_and_no_llm(tmp_path):
    """The app sends `allowed_kinds: []` when every cue type is turned off; only null or missing means all."""
    off = {**SETTINGS, "advanced": {"allowed_kinds": []}}
    assert _allowed(off, PALETTE)[1] == {"point": [], "span": [], "line": False}
    llm = FakeLLM([{"sentence": 1, "kind": "pause", "cue": "pause", "phrase": "snow avalanches"}])
    enricher = Enricher(llm, PALETTE, tmp_path)
    assert enricher.pending(make_windows(paras()), off) == []
    assert all(not cues for cues in enricher.enrich(paras(), off).values())
    assert llm.calls == []
    for every in ({**SETTINGS, "advanced": {"allowed_kinds": None}}, {**SETTINGS, "advanced": {}}):
        assert _allowed(every, PALETTE) == _allowed(SETTINGS, PALETTE)
