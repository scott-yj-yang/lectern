from __future__ import annotations

import pytest

from academic_tts.studio.sentences import split_sentences

CASES = [
    ("Mr. Smith went to Washington. He arrived on Monday.", ["Mr. Smith went to Washington.", "He arrived on Monday."]),
    ("The letter was signed J. Muir. It was dated 1890.", ["The letter was signed J. Muir.", "It was dated 1890."]),
    ("The value is 3.14 exactly. Next sentence here.", ["The value is 3.14 exactly.", "Next sentence here."]),
    ('"Go!" he said. Then he left.', ['"Go!" he said.', "Then he left."]),
    ("He paused... and went on. Done.", ["He paused... and went on.", "Done."]),
    ("The cañon—steep and long—was clear; we climbed it. Rest came at last!",
     ["The cañon—steep and long—was clear; we climbed it.", "Rest came at last!"]),
    ("Is it true? Yes, it is.", ["Is it true?", "Yes, it is."]),
    ("He wrote “Stop.” Then left.", ["He wrote “Stop.”", "Then left."]),
    ("See Mt. Hoffman and St. Louis, e.g. the old road. It ends.", ["See Mt. Hoffman and St. Louis, e.g. the old road.", "It ends."]),
]


@pytest.mark.parametrize("text,expected", CASES)
def test_split_sentences_roundtrip(text, expected):
    got = split_sentences(text)
    assert got == expected
    assert " ".join(got) == text


def test_single_sentence_and_empty():
    assert split_sentences("No terminator here") == ["No terminator here"]
    assert split_sentences("") == []
