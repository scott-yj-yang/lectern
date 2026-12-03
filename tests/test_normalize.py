"""Normalization must expand, never rewrite: numbers, signs, negation and
relations survive; nothing is dropped unless citations are explicitly enabled."""

from __future__ import annotations

import re

import pytest

from academic_tts.config import PROJECT_ROOT
from academic_tts.normalize import normalize

OPTS = {"unicode_cleanup": True, "hyphenation": True, "greek": True, "math_symbols": True, "units": True,
        "scientific_notation": True, "abbreviations": True, "citations": False, "pronunciations": True}
DICT = PROJECT_ROOT / "config/pronunciations.toml"


def n(text, **over):
    return normalize(text, {**OPTS, **over}, DICT)


@pytest.mark.parametrize("src, expected", [
    ("Neurons fired at 40 Hz (p < 0.05).", "Neurons fired at 40 Hz (p less than 0.05)."),
    ("p<0.001", "p less than 0.001"),
    ("a learning rate of 3 × 10^-4", "a learning rate of 3 times 10 to the minus 4"),
    ("a learning rate of 3×10⁻⁴", "a learning rate of 3 times 10 to the minus 4"),
    ("lr = 1e-3", "lr equals 1 times 10 to the minus 3"),
    ("dendrites 5 μm apart", "dendrites 5 micrometers apart"),
    ("a 1 µm bead", "a 1 micrometer bead"),
    ("at 37 °C", "at 37 degrees Celsius"),
    ("α-synuclein and θ oscillations", "alpha-synuclein and theta oscillations"),
    ("ΔF/F increased", "Delta F/F increased"),
    ("x ≤ y and y ≥ z", "x less than or equal to y and y greater than or equal to z"),
    ("12 ± 3 ms", "12 plus or minus 3 ms"),
    ("a gain of −3 dB", "a gain of minus 3 dB"),
    ("bins of 10–20 ms", "bins of 10 to 20 ms"),
    ("R² = 0.91", "R squared equals 0.91"),
    ("as shown in Fig. 3B", "as shown in Figure 3B"),
    ("see Eq. (4)", "see Equation (4)"),
    ("Smith et al. (2020) showed", "Smith et al (2020) showed"),
    ("models, e.g., PPO and SAC", "models, for example, P P O and SAC"),
    ("electro- physiology", "electro-physiology"),
    ("pre- and post-synaptic", "pre- and post-synaptic"),
    ("ﬁring rates", "firing rates"),
    ("soft­hyphen", "softhyphen"),
    ("We used MuJoCo for GABAergic models", "We used Mu-Jo-Co for gabba-ergic models"),
])
def test_rules(src, expected):
    assert n(src) == expected


def test_negation_and_numbers_preserved():
    src = "Inhibition did not increase firing (n = 12, 3.5% of cells; ~40 trials)."
    out = n(src)
    assert "not increase" in out
    for number in ("12", "3.5%", "40"):
        assert number in out
    assert "approximately 40" in out


def test_no_words_dropped_without_citations():
    src = "Grid cells (Hafting et al., 2005) tile space [12]."
    out = n(src)
    words = set(re.findall(r"[A-Za-z]+", src)) - {"al"}
    assert words <= set(re.findall(r"[A-Za-z]+", out))


def test_citations_only_when_enabled():
    src = "Grid cells (Hafting et al., 2005; Moser and Moser, 2008) tile space [12, 14–16]."
    assert n(src, citations=True) == "Grid cells tile space."
    # parentheticals that are not citations are kept
    keep = "Firing rates (in Hz, 2005 trials) rose."
    assert n(keep, citations=True) == keep


def test_plain_text_unchanged():
    src = "Reinforcement learning agents explored the environment."
    assert n(src) == src
