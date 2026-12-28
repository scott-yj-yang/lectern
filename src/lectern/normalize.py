"""Conservative, rule-based normalization of scientific text for speech.

Principles: expand symbols into the words a careful reader would say; never
paraphrase, summarize or reorder; never drop words (only invisible characters,
and author-year citations when explicitly enabled); keep every number, sign,
negation and relation. No language model is involved. Disabled by default.

Text that is mostly Chinese gets no English words: a symbol with a set Chinese
reading is read that way, and the rest (Greek letters, units, abbreviations,
exponents) stays as written.
"""

from __future__ import annotations

import re
import tomllib
from functools import lru_cache
from pathlib import Path

from .text_units import HAN, mostly_chinese

# Part of the audio cache's keys, beside the spoken text itself. A rule that changes what is said for some text
# already changes that text's key: raising this only throws away audio that is still right.
NORMALIZER_VERSION = 1

_LIGATURES = {"ﬀ": "ff", "ﬁ": "fi", "ﬂ": "fl", "ﬃ": "ffi", "ﬄ": "ffl", "ﬅ": "st", "ﬆ": "st"}
_INVISIBLE = re.compile("[­​‌‍⁠﻿]")
_SPACES = re.compile("[       ]")

GREEK = {
    "α": "alpha", "β": "beta", "γ": "gamma", "δ": "delta", "ε": "epsilon", "ϵ": "epsilon", "ζ": "zeta",
    "η": "eta", "θ": "theta", "ϑ": "theta", "ι": "iota", "κ": "kappa", "λ": "lambda", "μ": "mu", "µ": "mu",
    "ν": "nu", "ξ": "xi", "π": "pi", "ρ": "rho", "σ": "sigma", "ς": "sigma", "τ": "tau", "υ": "upsilon",
    "φ": "phi", "ϕ": "phi", "χ": "chi", "ψ": "psi", "ω": "omega",
    "Γ": "Gamma", "Δ": "Delta", "Θ": "Theta", "Λ": "Lambda", "Ξ": "Xi", "Π": "Pi", "Σ": "Sigma",
    "Φ": "Phi", "Ψ": "Psi", "Ω": "Omega",
}

MATH = {
    "≤": "less than or equal to", "⩽": "less than or equal to", "≥": "greater than or equal to",
    "⩾": "greater than or equal to", "≠": "not equal to", "≈": "approximately", "≃": "approximately equal to",
    "≅": "approximately equal to", "≡": "is equivalent to", "±": "plus or minus", "∓": "minus or plus",
    "×": "times", "÷": "divided by", "∞": "infinity", "∑": "sum", "∏": "product", "∫": "integral",
    "∂": "partial", "∇": "nabla", "√": "square root of", "∝": "proportional to", "∈": "in", "∉": "not in",
    "⊂": "subset of", "⊆": "subset of or equal to", "∀": "for all", "∃": "there exists", "¬": "not",
    "⇒": "implies", "⟹": "implies", "→": "to", "≪": "much less than", "≫": "much greater than",
    "′": "prime", "″": "double prime", "‰": "per mille", "∘": "composed with",
}

MATH_CHINESE = str.maketrans({
    "≤": "小于等于", "⩽": "小于等于", "≥": "大于等于", "⩾": "大于等于", "≠": "不等于", "≈": "约等于", "±": "正负",
    "÷": "除以", "∞": "无穷大", "→": "到",
})
_DASH = "[–~～∼〜]"
_CHINESE_RANGE = re.compile(rf"(?:(?<=[\d%％°℃℉])|(?<=°[CF]))\s*{_DASH}\s*(?=[-−]?\d)")
_BELOW_ZERO = re.compile(rf"(?<![A-Za-z\d)）\]%％°℃℉])-(?=\d+(?:\.\d+)?\s*(?:°\s*[CF]|[%％°℃℉])?\s*{_DASH}\s*[-−]?\d)")   # -10～-5
# Beside a number, a letter or a bracket. Else it is a cross, or stands for a name left out, as ×× does.
_CHINESE_TIMES = re.compile(r"(?<!×)×(?!×)(?:(?<=[\dA-Za-z)）\]]×)|(?<=[\dA-Za-z)）\]]\s×)|(?=\s?[\dA-Za-z(（\[]))")
_SIGN_FOLLOWS = "为是于到至"                  # 降到-5度
_MINUS_OR_HYPHEN = re.compile(r"−|-(?=[\d∞])")
_EXPONENT_BEFORE = re.compile(r"(?:\^[(（]?|\d[eE])$")   # 10^−4, 3e−4
_AFTER_A_VALUE = ")）]%％°℃℉"

_SUPER = str.maketrans("⁰¹²³⁴⁵⁶⁷⁸⁹⁻⁺", "0123456789-+")
_SUB = str.maketrans("₀₁₂₃₄₅₆₇₈₉", "0123456789")
_SUPER_RUN = re.compile("[⁰¹²³⁴⁵⁶⁷⁸⁹⁻⁺]+")
_SUB_RUN = re.compile("[₀₁₂₃₄₅₆₇₈₉]+")

_MICRO_UNITS = {
    "m": "micrometers", "M": "micromolar", "s": "microseconds", "l": "microliters", "L": "microliters",
    "g": "micrograms", "A": "microamps", "V": "microvolts", "W": "microwatts", "mol": "micromoles",
}
_NUM = r"\d+(?:[.,]\d+)?"

_ABBREVIATIONS = [
    (re.compile(r"\be\.\s?g\.(?=[\s,;:)])"), "for example"),
    (re.compile(r"\bi\.\s?e\.(?=[\s,;:)])"), "that is"),
    (re.compile(r"\bw\.r\.t\.(?=[\s,;:)])"), "with respect to"),
    (re.compile(r"\ba\.k\.a\.(?=[\s,;:)])"), "also known as"),
    (re.compile(r"\bi\.i\.d\.(?=[\s,;:)])"), "I I D"),
    (re.compile(r"\bet al\.(?=\s+[a-z(\[]|[,;:)])"), "et al"),
    (re.compile(r"\b[Ff]igs\.\s*(?=[\dS])"), "Figures "),
    (re.compile(r"\b[Ff]ig\.\s*(?=[\dS])"), "Figure "),
    (re.compile(r"\bEqs\.\s*(?=\(?\d)"), "Equations "),
    (re.compile(r"\bEqn?\.\s*(?=\(?\d)"), "Equation "),
    (re.compile(r"\bSecs?\.\s*(?=\d)"), "Section "),
    (re.compile(r"\bRefs\.\s*(?=\d)"), "References "),
    (re.compile(r"\bRef\.\s*(?=\d)"), "Reference "),
    (re.compile(r"\bTab\.\s*(?=\d)"), "Table "),
    (re.compile(r"\bCh\.\s*(?=\d)"), "Chapter "),
    (re.compile(r"\bSuppl\.(?=\s)"), "Supplementary"),
    (re.compile(r"\bvs\.?(?=\s)"), "versus"),
    (re.compile(r"\bcf\.(?=\s)"), "compare"),
    (re.compile(r"\bapprox\.(?=\s)"), "approximately"),
    (re.compile(r"\bresp\.(?=[\s)])"), "respectively"),
    (re.compile(r"\bca\.\s*(?=\d)"), "circa "),
]

_AUTHOR = r"[A-Z][A-Za-z'’\-]+"
_CITE_ONE = rf"{_AUTHOR}(?:\s+(?:and|&)\s+{_AUTHOR}|\s+et\s+al\.?)?,?\s+(?:19|20)\d\d[a-z]?(?:,\s*(?:19|20)\d\d[a-z]?)*"
_CITATION = re.compile(rf"\s*\((?:see\s+|e\.g\.,?\s+)?{_CITE_ONE}(?:;\s*{_CITE_ONE})*\)")
_NUMERIC_CITATION = re.compile(r"\s*\[\d+(?:\s*[,–\-]\s*\d+)*\]")


def _unicode_cleanup(t: str) -> str:
    for k, v in _LIGATURES.items():
        t = t.replace(k, v)
    t = _INVISIBLE.sub("", t)
    return _SPACES.sub(" ", t)


def _hyphenation(t: str) -> str:
    # "electro- physiology" (a line-break artifact) -> "electro-physiology", but
    # keep suspended hyphens: "pre- and post-synaptic".
    return re.sub(r"(\w)-\s+(?!(?:and|or|nor|to|vs|versus|as|but)\b)([a-z])", r"\1-\2", t)


def _scientific_notation(t: str) -> str:
    t = _SUPER_RUN.sub(lambda m: "^" + m.group().translate(_SUPER), t)
    t = re.sub(rf"(?<![\w.])({_NUM})[eE]([-+−]?)(\d+)\b", lambda m: f"{m[1]} × 10^{m[2]}{m[3]}", t)

    def power(m: re.Match) -> str:
        minus = "minus " if m[2] in ("-", "−") else ""
        return f"{m[1]} to the {minus}{m[3]}"

    t = re.sub(r"(\b10)\s*\^\s*\(?([-−+]?)(\d+)\)?", power, t)
    t = re.sub(r"\^2\b", " squared", t)
    t = re.sub(r"\^3\b", " cubed", t)
    t = re.sub(r"\^\(?([-−]?)(\d+)\)?", lambda m: f" to the power of {'minus ' if m[1] else ''}{m[2]}", t)
    return _SUB_RUN.sub(lambda m: " " + m.group().translate(_SUB), t)


def _units(t: str) -> str:
    def micro(m: re.Match) -> str:
        word = _MICRO_UNITS[m[2]]
        if m[1].strip() in ("1", "1.0"):
            word = word[:-1] if word.endswith("s") else word
        return f"{m[1]} {word}"

    t = re.sub(rf"({_NUM})\s*[µμ](mol|m|M|s|l|L|g|A|V|W)\b", micro, t)
    t = re.sub(rf"({_NUM})\s*°\s*C\b", r"\1 degrees Celsius", t)
    t = re.sub(rf"({_NUM})\s*°", r"\1 degrees", t)
    t = re.sub(rf"({_NUM})\s*kΩ", r"\1 kilo-ohms", t)
    t = re.sub(rf"({_NUM})\s*MΩ", r"\1 megaohms", t)
    return re.sub(rf"({_NUM})\s*Ω", r"\1 ohms", t)


def _abbreviations(t: str) -> str:
    for pattern, spoken in _ABBREVIATIONS:
        t = pattern.sub(spoken, t)
    return t


def _math(t: str) -> str:
    t = re.sub(r"(\d)\s*–\s*(?=\d)", r"\1 to ", t)  # numeric ranges (en dash only): 10–20 Hz
    t = re.sub(r"(?<![\w)])[−-](?=\d)", "minus ", t)   # sign: −3 dB, (-0.5)
    t = t.replace("−", " minus ")                       # remaining unicode minus signs are operators
    t = re.sub(r"(?<=[\w)\]])\s*=\s*(?=[\w(\-−.])", " equals ", t)
    t = re.sub(r"(?<=[\w)])\s*<\s*(?=[-−]?[\d.(]|[A-Za-z]\b)", " less than ", t)
    t = re.sub(r"(?<=[\w)])\s*>\s*(?=[-−]?[\d.(]|[A-Za-z]\b)", " greater than ", t)
    t = re.sub(r"(?:(?<=\s)|^)[~∼]\s*(?=\d)", "approximately ", t)
    for symbol, words in MATH.items():
        if symbol in t:
            t = t.replace(symbol, f" {words} ")
    return t


def _chinese_minus(m: re.Match) -> str:
    """负 for a sign, 减 for a subtraction. A hyphen is a sign only where nothing stands before it: 歼-20, 10-20 and
    2019-2020 keep theirs."""
    t, start, end = m.string, m.start(), m.end()
    if _EXPONENT_BEFORE.search(t, max(0, start - 2), start):
        return m.group()
    before, after = t[start - 1: start] or " ", t[end: end + 1] or " "
    word = HAN.match(before) is not None
    value = before in _AFTER_A_VALUE or (before.isalnum() and not word)
    if before in _SIGN_FOLLOWS:
        return "负"
    if m.group() == "-":
        return "-" if word or value else "负"
    if word:                                     # 气温是−3度, but 收入−成本
        return "负" if after.isdigit() or after == "∞" else "减"
    return "减" if value or after.isspace() else "负"


def _chinese_math(t: str) -> str:
    t = _CHINESE_RANGE.sub("到", _BELOW_ZERO.sub("负", t))
    t = _MINUS_OR_HYPHEN.sub(_chinese_minus, t)
    t = re.sub(r"(?<=[\w)\]）%％])(\s*)[=＝](?=\s*[\w(（.])", r"\1等于", t)
    number_or_letter = r"(?=\s*(?:负?[\d.(（]|[A-Za-z](?![A-Za-z>＞])))"
    t = re.sub(r"(?<=[\w)）%％])(\s*)[<＜]" + number_or_letter, r"\1小于", t)
    t = re.sub(r"(?<=[\w)）%％])(\s*)[>＞]" + number_or_letter, r"\1大于", t)
    return _CHINESE_TIMES.sub("乘以", t).translate(MATH_CHINESE)


def _chinese_degrees(t: str) -> str:
    t = re.sub(r"°\s*C(?![A-Za-z])|℃", "摄氏度", t)
    t = re.sub(r"°\s*F(?![A-Za-z])|℉", "华氏度", t)
    return t.replace("°", "度")


def _greek(t: str) -> str:
    def name(m: re.Match) -> str:
        before = m.string[m.start() - 1] if m.start() > 0 else " "
        after = m.string[m.end()] if m.end() < len(m.string) else " "
        word = GREEK[m.group()]
        return f"{' ' if before.isalnum() else ''}{word}{' ' if after.isalnum() else ''}"

    return re.sub("[" + "".join(GREEK) + "]", name, t)


@lru_cache(maxsize=4)
def _dictionary(path: str, mtime: float) -> list[tuple[re.Pattern, str]]:
    with open(path, "rb") as fh:
        terms = tomllib.load(fh).get("terms", {})
    entries = sorted(terms.items(), key=lambda kv: -len(kv[0]))
    return [(re.compile(rf"(?<![\w-]){re.escape(k)}(?![\w])"), v) for k, v in entries if k != v]


def _pronunciations(t: str, path: Path) -> str:
    if not path.exists():
        return t
    for pattern, spoken in _dictionary(str(path), path.stat().st_mtime):
        t = pattern.sub(spoken, t)
    return t


def normalize(text: str, options: dict, dictionary_path: Path | None = None, *, chinese: bool | None = None) -> str:
    """`chinese`: whether the text is part of mostly Chinese text (None: decided from the text itself)."""
    t = text
    if chinese is None:
        chinese = mostly_chinese(text)
    if options.get("unicode_cleanup", True):
        t = _unicode_cleanup(t)
    t = re.sub(r"\s*\n\s*", " ", t)
    if options.get("hyphenation", True):
        t = _hyphenation(t)
    if options.get("citations", False):
        t = _CITATION.sub("", t)
        t = _NUMERIC_CITATION.sub("", t)
    if chinese:
        if options.get("math_symbols", True):
            t = _chinese_math(t)
        if options.get("units", True):
            t = _chinese_degrees(t)
    else:
        if options.get("scientific_notation", True):
            t = _scientific_notation(t)
        if options.get("units", True):
            t = _units(t)
        if options.get("abbreviations", True):
            t = _abbreviations(t)
        if options.get("math_symbols", True):
            t = _math(t)
        if options.get("greek", True):
            t = _greek(t)
    if options.get("pronunciations", True) and dictionary_path is not None:
        t = _pronunciations(t, dictionary_path)
    t = re.sub(r"[ \t]{2,}", " ", t)
    t = re.sub(r"\s+([,.;:!?)])", r"\1", t)
    t = re.sub(r"\(\s+", "(", t)
    return t.strip()
