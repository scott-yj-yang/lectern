from __future__ import annotations

from academic_tts.studio.checks import word_error_rate


def test_wer():
    assert word_error_rate("the cat sat", "the cat sat") == 0.0
    assert word_error_rate("the cat sat down", "the dog sat down") == 0.25
    assert word_error_rate("Well, the cat sat.", "well the cat sat") == 0.0
    assert word_error_rate("Hunt’s avenue", "Hunt's avenue") == 0.0
    assert word_error_rate("", "") == 0.0
    assert word_error_rate("one two", "") == 1.0


def test_segments_past_the_end_are_whisper_hallucinations():
    """2026-12-04: a 69.4 s clip came back with 'segments' at 69.2-97.8 s (Whisper inventing text on
    the padding of its last 30 s window), which failed a correct narration at WER 0.30."""
    from academic_tts.studio.checks import transcript_from_segments

    segs = [{"start": 0.0, "end": 30.6, "text": " In the spring, the streams sing."},
            {"start": 59.5, "end": 69.2, "text": " before reaching the Valley."},
            {"start": 69.22, "end": 73.3, "text": " The fair thing to do is I plant it."},
            {"start": 75.8, "end": 97.7, "text": " Well there's a lot of water there."}]
    assert transcript_from_segments(segs, duration_s=69.41) == "In the spring, the streams sing. before reaching the Valley."
