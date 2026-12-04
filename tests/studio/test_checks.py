from __future__ import annotations

from academic_tts.studio.checks import word_error_rate


def test_wer():
    assert word_error_rate("the cat sat", "the cat sat") == 0.0
    assert word_error_rate("the cat sat down", "the dog sat down") == 0.25
    assert word_error_rate("Well, the cat sat.", "well the cat sat") == 0.0
    assert word_error_rate("Hunt’s avenue", "Hunt's avenue") == 0.0
    assert word_error_rate("", "") == 0.0
    assert word_error_rate("one two", "") == 1.0
