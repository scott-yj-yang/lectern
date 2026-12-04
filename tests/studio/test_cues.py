"""Cue grammar: cues are offsets over the book's unchanged text; rendering to Drama 3
syntax escapes the book's own brackets so they are read as text, never as cues."""

from __future__ import annotations

from pathlib import Path

from academic_tts.config import PROJECT_ROOT
from academic_tts.studio.cues import (Cue, cue_positions_valid, load_palette, normalize_protected, render_tts_text,
                                      valid_cue_words)

TEXT = "It fell quickly. The wallowing ascent had taken nearly all day, the descent only about a minute."


def _cues():
    return [Cue("line", "with quiet wonder", 17, 17),
            Cue("point", "pause", TEXT.index("the descent"), TEXT.index("the descent")),
            Cue("span", "emphasis", TEXT.index("nearly all day"), TEXT.index("nearly all day") + len("nearly all day"))]


def test_render_line_point_span():
    assert render_tts_text(TEXT, _cues()) == (
        "It fell quickly. [with quiet wonder] The wallowing ascent had taken <emphasis>nearly all day</emphasis>, "
        "[pause] the descent only about a minute.")


def test_book_brackets_render_as_text():
    text = "See [Illustration] and x<y and <|speaker:1|> here."
    assert render_tts_text(text, []) == "See (Illustration) and x‹y and ‹|speaker:1|› here."
    at = text.index("and x")
    assert render_tts_text(text, [Cue("point", "pause", at, at)]).startswith("See (Illustration) [pause] and x‹y")


def test_overlap_rejected():
    span = Cue("span", "emphasis", 30, 50)
    assert cue_positions_valid(TEXT, [span, Cue("span", "slow", 40, 60)])
    assert cue_positions_valid(TEXT, [span, Cue("point", "pause", 35, 35)])
    assert cue_positions_valid(TEXT, [Cue("line", "a", 17, 17), Cue("line", "b", 17, 17)])
    assert cue_positions_valid(TEXT, _cues()) == []


def test_palette_levels():
    palette = load_palette(Path(__file__).parent / "fixtures" / "cues.toml")
    natural = palette.allowed("natural")
    assert {"pause", "long pause"} <= set(natural["point"]) and "emphasis" in natural["span"] and natural["line"]
    assert "whisper" not in natural["span"] and "sighs" not in natural["point"]
    monotone = palette.allowed("monotone")
    assert monotone == {"point": ["pause"], "span": [], "line": False}
    assert "whisper" in palette.allowed("theatrical")["span"]


def test_valid_cue_words():
    assert valid_cue_words("with quiet wonder") and valid_cue_words("pause")
    for bad in ("(soft)", "a b c d e f", "<x>", "", "[pause]", "calm\nwarm"):
        assert not valid_cue_words(bad)


def test_normalize_protected_keeps_cues_and_spacing():
    rendered = render_tts_text(TEXT, _cues())
    out = normalize_protected(rendered, lambda s: s.upper().strip())
    assert "[with quiet wonder]" in out and "<emphasis>NEARLY ALL DAY</emphasis>" in out
    assert "DAY</emphasis>, [pause] THE DESCENT" in out


def test_book_closing_tag_lookalike_is_text():
    """'</' in book text must never render as a span tag."""
    rendered = render_tts_text("Use a </x > b here.", [])
    assert "</" not in rendered
