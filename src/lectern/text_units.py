"""Reading units for prose and speech checks. Never insert separators into book text."""

import re

# Unified ideographs (including supplementary planes), compatibility forms and ideographic zero.
HAN = re.compile(r"[〇㐀-䶿一-鿿豈-﫿\U00020000-\U0002FA1F\U00030000-\U0003347F]")
_KANA = re.compile(r"[ぁ-ゖァ-ヺ]")
# Latin names, hyphenated words and decimal numbers embedded in Chinese prose.
_MIXED_WORD = re.compile(r"[^\W_]+(?:[.'’\-][^\W_]+)*")


def reading_units(text: str) -> int:
    """One per Han character or embedded word. Preserve existing counts for spaced prose."""
    if not HAN.search(text):
        return len(text.split())
    other, count = HAN.subn(" ", text)
    return count + len(_MIXED_WORD.findall(other))


def mostly_chinese(text: str) -> bool:
    """At least half of the text's reading units are Han characters. Japanese, which has many of them, isn't Chinese: it is
    full of kana, where Chinese has one at most in a name."""
    han = len(HAN.findall(text))
    return han > 0 and 2 * han >= reading_units(text) and 5 * len(_KANA.findall(text)) < han
