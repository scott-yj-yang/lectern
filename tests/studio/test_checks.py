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


# ---- what Whisper writes differently from the book (The Yosemite render, 2026-12-08) --------
# Each pair is a book line and Whisper's transcript of narration that was right.

from academic_tts.studio.checks import compare, speech_failed  # noqa: E402


def test_spelling_variants_of_the_same_words_are_not_errors():
    same = [
        ("The Project Gutenberg eBook of The Yosemite", "The Project Gutenberg e-book of the Yosemite."),
        ("Other information and formats: www.gutenberg.org/ebooks/7091",
         "Other information and formats www.gutenberg.org slash ebooks slash 7091."),
        ("Characteristics Of The Cañons", "Characteristics of the Canyons"),
        ("The Minor Falls", "The miner falls."),
        ("The Illilouette Fall", "The Illalouette Fall."),
        ("to Mounts Dana, Ritter, Conness, and Mono Lake", "to Mounts Dana, Ritter, Connes, and Mono Lake"),
        ("snow storms are falling; the ant lions dig sand cups", "snowstorms are falling, the antlions dig sandcups"),
    ]
    for book, heard in same:
        assert compare(book, heard).errors == 0, (book, heard)
    # "Lyell" heard as "Lyle" is too far apart in spelling (0.67) to forgive, but one name in a
    # line is one error and does not fail it.
    c = compare("to Mounts Dana, Lyell, Ritter, Conness, and Mono Lake", "to Mounts Dana, Lyle, Ritter, Connes, and Mono Lake")
    assert c.errors == 1 and not speech_failed(c, 0.12)


def test_real_differences_still_count():
    c = compare("the cañon terminates here", "the river terminates here")
    assert c.errors == 1 and c.words == 4 and c.wer == 0.25
    # Short words are never "nearly" the same: "the" vs "a" is an error.
    assert compare("the falls", "a falls").errors == 1
    # A repeated sentence in front of the paragraph (the history leak) is many errors.
    book = "Passing the Cathedral we descend into the delightful, spacious Tuolumne Valley."
    heard = ("When I set out on the long excursion that finally led to California I wandered afoot and alone. "
             "Passing the cathedral, we descend into the delightful, spacious Tuolumne Valley.")
    assert compare(book, heard).wer > 1.0


def test_a_line_fails_only_with_two_wrong_words_and_too_many_errors():
    # "Title: The Yosemite" heard as "The Yosemite": one word of three (33 %) but one word.
    assert not speech_failed(compare("Title: The Yosemite", "The Yosemite"), 0.12)
    assert speech_failed(compare("Title: The Yosemite", "Yosemite"), 0.12)
    long = " ".join(f"word{i}" for i in range(40))
    assert not speech_failed(compare(long, long.replace("word3 ", "")), 0.12)        # 1 of 40
    dropped = " ".join(w for i, w in enumerate(long.split()) if i % 6)              # 7 of 40 missing
    assert speech_failed(compare(long, dropped), 0.12)
    # word_error_rate keeps its meaning: errors / words in the book.
    assert word_error_rate("Title: The Yosemite", "The Yosemite") == 0.3333


def test_a_repeated_or_skipped_phrase_fails_even_under_the_rate():
    """Paragraph 79: a 194-word paragraph with a sentence spoken twice came to 11.9 % — a phrase
    repeated, invented or skipped shows as a run of extra or missing words."""
    book = " ".join(f"w{i}" for i in range(150))
    repeat = " ".join(f"w{i}" for i in range(60, 70))              # 10 words said again
    heard = " ".join(f"w{i}" for i in range(70)) + " " + repeat + " " + " ".join(f"w{i}" for i in range(70, 150))
    c = compare(book, heard)
    assert c.wer < 0.12 and c.longest_extra == 10 and c.longest_missing == 0
    assert speech_failed(c, 0.12)
    skipped = " ".join(f"w{i}" for i in range(150) if not 40 <= i < 47)  # 7 words left out
    c = compare(book, skipped)
    assert c.longest_missing == 7 and speech_failed(c, 0.12)
    # Scattered single-word differences are not a run.
    scattered = " ".join("x" if i % 25 == 0 else f"w{i}" for i in range(150))
    c = compare(book, scattered)
    assert c.longest_extra <= 1 and c.longest_missing <= 1 and not speech_failed(c, 0.12)
