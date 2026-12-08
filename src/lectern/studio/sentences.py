"""Sentence splitting for book prose. Invariant: " ".join(split_sentences(t)) == t for
whitespace-normalized text, so sentence offsets map straight back to the paragraph."""

from __future__ import annotations

import re

ABBREVIATIONS = {
    "mr", "mrs", "ms", "dr", "st", "mt", "ft", "vs", "etc", "e.g", "i.e", "no", "jr", "sr", "prof", "gen", "col",
    "capt", "lt", "rev", "hon", "fig", "figs", "vol", "pp", "cf", "ca", "approx", "co", "inc", "ltd", "sq", "ave",
    "blvd", "dept", "est", "gov", "messrs", "mme", "mlle", "viz", "al",
}
# A terminator, optional closing quotes/brackets, then a space and a sentence start.
_BOUNDARY = re.compile(r"([.!?…]+)([\"'’”)\]]*) (?=[\"'‘“(\[]?[A-Z0-9À-Ý])")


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
        end = m.end(2)
        sentences.append(text[start:end])
        start = end + 1
    sentences.append(text[start:])
    return [s for s in sentences if s]
