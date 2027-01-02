"""Reading units for prose and speech checks. Never insert separators into book text."""

import re

# Unified ideographs (including supplementary planes), compatibility forms and ideographic zero.
HAN = re.compile(r"[〇㐀-䶿一-鿿豈-﫿\U00020000-\U0002FA1F\U00030000-\U0003347F]")
_KANA = re.compile(r"[ぁ-ゖァ-ヺ]")
# Latin names, hyphenated words and decimal numbers embedded in Chinese prose.
_MIXED_WORD = re.compile(r"[^\W_]+(?:[.'’\-][^\W_]+)*")

_LETTER = re.compile(r"[^\W\d_]")


def han_and_words(text: str) -> tuple[int, int]:
    """(Han characters, other words), counted apart: they are read at different paces."""
    if not HAN.search(text):
        return 0, len(text.split())
    other, count = HAN.subn(" ", text)
    return count, len(_MIXED_WORD.findall(other))


def reading_units(text: str) -> int:
    """One per Han character or embedded word. Preserve existing counts for spaced prose."""
    return sum(han_and_words(text))


def mostly_chinese(text: str) -> bool:
    """At least half of the text's Han characters and words are Han characters. Numbers are in no language: 3.5–4.5米 is
    Chinese. Japanese, which has many Han characters, isn't Chinese: it is full of kana, where Chinese has one at most in a
    name."""
    other, han = HAN.subn(" ", text)
    if not han or 5 * len(_KANA.findall(text)) >= han:
        return False
    return han >= sum(1 for word in _MIXED_WORD.findall(other) if _LETTER.search(word))
