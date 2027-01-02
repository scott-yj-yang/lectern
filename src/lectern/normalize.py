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

# 20%-30%: a hyphen (or a dash) between two numbers, one of which has a sign or a unit, means a range. Not in a formula
# (8%-3%=5%), a date or a longer row of numbers; without any sign or unit it stays as it is: 2019-2020, pp. 20-30, 555-1234.
_MONEY = r"(?:[A-Z]{1,2})?[$€£¥￥₹]\s?"
_RANGE_NUMBER = r"\d++(?:[.,]\d++)*+"
_RANGE_UNIT = r"(?:\s*°(?:\s*[CFK]\b)?|\s*[%％‰℃℉]|\s*[µμ](?:mol|[mMslLgAVW])\b|\s*[kM]?Ω|[$€£¥￥₹])"


def _range(unit: str, not_after: str, thousands: str = "") -> re.Pattern:
    one = (r"(?P<minus{0}>[-−])?(?P<value{0}>(?P<money{0}>" + _MONEY + r")?(?P<number{0}>" + _RANGE_NUMBER
           + ")" + thousands + "(?P<unit{0}>" + unit + ")?+)")
    return re.compile(rf"(?<![{not_after}.,/^+×*÷)\]）%％‰°℃℉$€£¥￥₹\-−–]){one.replace('{0}', '1')}[-–]{one.replace('{0}', '2')}"
                      r"(?!\s*[=＝+×*÷^]|[-–−]\d)")


_HYPHEN_RANGE = _range(_RANGE_UNIT, r"\w")
_CHINESE_UNIT = (r"(?:\s*°(?:\s*[CF](?![A-Za-z]))?|\s*[%％‰℃℉]|\s*(?:(?:[摄华]氏)?度|分贝|[毫厘千]?米|[毫微千]?伏|元|块)"
                 r"|[$€£¥￥])")
_CHINESE_HYPHEN_RANGE = _range(_CHINESE_UNIT, r"A-Za-z\d", "[百千万亿]*+")
_CHINESE_UNIT_RANGE = re.compile(rf"(\d{_CHINESE_UNIT})\s*{_DASH}\s*(?=[-−]?\d)")
_CHINESE_RANGE = re.compile(rf"(?:(?<=[\d%％°℃℉])|(?<=°[CF]))\s*{_DASH}\s*(?=[-−]?\d)")
# -10～-5, whose hyphen is a minus. After a word (歼-20～30架, 图-3～5) only when the range ends below zero, has a unit that
# can be, or follows a place or time where it is cold (夜里-10～5, but 下午-3～5点), or a word that a value follows (在-5～5以内).
_UNIT_WITH_A_SIGN = r"°\s*[CF]|(?:[摄华]氏)?度|[°℃℉%％‰]|[毫微千]?伏|分贝|[毫厘]?米|(?:[mkμµ]?V|dB|[mc]?m)(?![A-Za-z])"
_RANGE_AFTER_HYPHEN = re.compile(
    rf"(?<![A-Za-z\d)）\]%％°℃℉])-(?=\d+(?:\.\d+)?\s*(?P<unit>{_UNIT_WITH_A_SIGN})?\s*{_DASH}\s*(?P<below>[-−])?\d++(?:\.\d++)?"
    rf"\s*(?:(?P<end_unit>{_UNIT_WITH_A_SIGN})|(?P<clock>[点时日号月年]))?)")
_BEFORE_A_SIGN = re.compile(
    r"(?:[夜晚晨午]|(?<!公)里|[室屋舱车箱洞]内|[室户屋窗舱]外|[早晚山海地]上|[山地水冰]下|[夜日]间|[白今明昨冬春夏秋]天|"
    r"[冬春夏秋]季|山[顶区]|[南北]方|当地|气温|温度|[高低]温|海拔|[在从自]|(?<![合条公])约|最[高低])$")
# 最低-3度: one number after a word. Below zero when its unit says so (degrees, percent, decibels), or when such a place, time or
# word stands before it and metres, volts or nothing follow: 海拔-3米, 最低-3，but 宽-3米, 在-3楼, 歼-20.
_VALUE_AFTER_HYPHEN = re.compile(
    r"\d++(?:\.\d++)?\s*(?:(?P<unit>°|(?:[摄华]氏)?度|[℃℉%％‰]|分贝|dB(?![A-Za-z]))|(?:[毫厘]?米|[毫微千]?伏|(?:[mkμµ]?V|[mc]?m)(?![A-Za-z])"
    r"|左右|上下|以[上下内]|之[间下上]|[到至](?!\s*\d+\s*[点时日号月年])|[，。；、！？）,;)]|\.(?!\d)|$))")
_VOLTS_BEFORE = re.compile(r"电[位压势]$")
# Beside a number, a letter or a bracket, or between measures and Chinese numerals (长×宽×高, 两×三, 三米×四米). Else it is a
# cross, or stands for a name left out, as ×× does. 个 is no unit here: a cross follows it (打了三个×两个√).
_CHINESE_TIMES = re.compile(r"(?<!×)×(?!×)(?:(?<=[\dA-Za-z)）\]]×)|(?<=[\dA-Za-z)）\]]\s×)|(?=\s?[\dA-Za-z(（\[]))")
_FACTOR = ("(?:[长宽高厚深底边〇零一二两三四五六七八九十百千万亿半]|半径|直径|面积|体积|[长宽高厚深速密]度|身高|体重|时间|质量|重量|数量|"
           "单价|[个次人天]数)")
_NUMBER_WITH_UNIT = (r"[\d〇零一二两三四五六七八九十百千万亿半](?:(?:平方|立方)?(?:[毫厘分千]?米|公[里分尺])|[英市]?[寸尺]|[丈里元吨天]|"
                     r"公?斤|[千毫]?克|毫?升|小时|分钟)")
_CHINESE_PRODUCT = re.compile(rf"((?:{_FACTOR}|{_NUMBER_WITH_UNIT})\s?)×(?=\s?{_FACTOR})")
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


def _say_range(m: re.Match, minus: str, to: str) -> str:
    """A range as it is said, or as it was written when it may be anything else."""
    marked = [m[f"money{i}"] or m[f"unit{i}"] for i in (1, 2)]
    if not any(marked) or (not marked[1] and re.match(r"-?[A-Za-z]", m.string[m.end():])):   # 10-20 Hz, a 5%-10-year bond
        return m.group()
    if not m["minus1"] and re.search(r"[=＝]\s*$", m.string[:m.start()]) and _amount(m["number1"]) > _amount(m["number2"]):
        return m.group()                                                                       # margin = 8%-3%
    return (minus if m["minus1"] else "") + m["value1"] + to + (minus if m["minus2"] else "") + m["value2"]


def _amount(number: str) -> float:
    whole, _, rest = number.replace(",", "").partition(".")
    return float(f"{whole}.{rest.replace('.', '')}")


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


def _chinese_range_sign(m: re.Match) -> str:
    """A range's first hyphen: 负, or still a hyphen after a word when nothing says that it can begin below zero."""
    before = m.string[max(0, m.start() - 3): m.start()]
    if not HAN.match(before[-1:]) or m["below"] or m["unit"] or m["end_unit"]:
        return "负"
    return "负" if _BEFORE_A_SIGN.search(before) and not m["clock"] else "-"


def _below_zero(t: str, start: int, end: int) -> bool:
    """Whether the hyphen t[start:end], right after a word, is the sign of the number that follows."""
    value, before = _VALUE_AFTER_HYPHEN.match(t, end), t[max(0, start - 3): start]
    return value is not None and bool(value["unit"] or _BEFORE_A_SIGN.search(before) or _VOLTS_BEFORE.search(before))


def _chinese_minus(m: re.Match) -> str:
    """负 for a sign, 减 for a subtraction. A hyphen is a sign where nothing stands before it, or where the word before and
    what follows the number say so: 歼-20, 10-20 and 2019-2020 keep theirs."""
    t, start, end = m.string, m.start(), m.end()
    if _EXPONENT_BEFORE.search(t, max(0, start - 2), start):
        return m.group()
    before, after = t[start - 1: start] or " ", t[end: end + 1] or " "
    word = HAN.match(before) is not None
    value = before in _AFTER_A_VALUE or (before.isalnum() and not word)
    if before in _SIGN_FOLLOWS:
        return "负"
    if m.group() == "-":
        return "-" if value or (word and not _below_zero(t, start, end)) else "负"
    if word:                                     # 气温是−3度, but 收入−成本
        return "负" if after.isdigit() or after == "∞" else "减"
    return "减" if value or after.isspace() else "负"


def _chinese_math(t: str) -> str:
    t = _CHINESE_HYPHEN_RANGE.sub(lambda m: _say_range(m, "负", "到"), t)
    t = _CHINESE_RANGE.sub("到", _CHINESE_UNIT_RANGE.sub(r"\1到", _RANGE_AFTER_HYPHEN.sub(_chinese_range_sign, t)))
    t = _MINUS_OR_HYPHEN.sub(_chinese_minus, t)
    t = re.sub(r"(?<=[\w)\]）%％])(\s*)[=＝](?=\s*[\w(（.])", r"\1等于", t)
    number_or_letter = r"(?=\s*(?:负?[\d.(（]|[A-Za-z](?![A-Za-z>＞])))"
    t = re.sub(r"(?<=[\w)）%％])(\s*)[<＜]" + number_or_letter, r"\1小于", t)
    t = re.sub(r"(?<=[\w)）%％])(\s*)[>＞]" + number_or_letter, r"\1大于", t)
    t = _CHINESE_PRODUCT.sub(r"\1乘以", t)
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
        if options.get("math_symbols", True):   # before the units are written out
            t = _HYPHEN_RANGE.sub(lambda m: _say_range(m, "minus ", " to "), t)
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
