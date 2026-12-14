"""Return exact substrings in order, with or without spaces between sentences."""

from __future__ import annotations

import re

ABBREVIATIONS = {
    "mr", "mrs", "ms", "dr", "st", "mt", "ft", "vs", "etc", "e.g", "i.e", "no", "jr", "sr", "prof", "gen", "col",
    "capt", "lt", "rev", "hon", "fig", "figs", "vol", "pp", "cf", "ca", "approx", "co", "inc", "ltd", "sq", "ave",
    "blvd", "dept", "est", "gov", "messrs", "mme", "mlle", "viz", "al",
}
# Chinese stops can touch the next sentence. Consume the closing quotes with the stop.
_CHINESE = r'(?:[。！？][。！？!?…]*|……+)[”’」』）》】"\x27]*\s*'
_ENGLISH = r"([.!?…]+)([\"'’”)\]]*) (?=[\"'‘“(\[]?[A-Z0-9À-Ý])"
_BOUNDARY = re.compile(_CHINESE + "|" + _ENGLISH)


def _abbreviation_before(text: str, end: int) -> bool:
    """True if the period ending at `end` belongs to an abbreviation or an initial."""
    start = end
    while start > 0 and not text[start - 1].isspace() and text[start - 1] not in "(\"'“‘[":
        start -= 1
    word = text[start:end].rstrip(".").lower()
    if not word:
        return False
    if len(word) == 1 and word.isalpha():  # "J. Muir"
        return True
    return word in ABBREVIATIONS


def split_sentences(text: str) -> list[str]:
    if not text.strip():
        return []
    sentences, start = [], 0
    for m in _BOUNDARY.finditer(text):
        terminator = m.group(1)
        if terminator == "." and _abbreviation_before(text, m.start(1) + 1):
            continue
        sentences.append(text[start:m.end()].rstrip())
        start = m.end()
    sentences.append(text[start:])
    return [s for s in sentences if s]
