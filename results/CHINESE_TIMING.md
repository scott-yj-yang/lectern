# Word timing in Chinese

2026-12-27, Mac Studio, `Qwen3-ForcedAligner-0.6B-8bit` at the pinned revision, `bench/chinese_timing.py`.

## What was wrong

The aligner has always returned a time for each Chinese character. Lectern split the text at spaces to find the words
those times belong to, and a Chinese sentence has none, so almost every time was dropped and an empty list was stored
as if the paragraph had been timed. Counted in the stored renders on this Mac before the fix: 682 Chinese paragraphs
aligned, 39 of about 126,000 characters with a time. English paragraphs had about 99.9 % of their words.

## After the fix

Twenty paragraphs of at least 60 characters from each of three stored renders, aligned again:

| | Chinese A | Chinese B | English |
|---|---|---|---|
| Audio | 20.6 min | 22.6 min | 12.8 min |
| Characters (Chinese) or words (English) | 5,008 | 4,410 | 1,692 |
| Given a time | 5,008 | 4,412 ¹ | 1,692 |
| Median length | 0.16 s | 0.24 s | 0.32 s |
| 95th percentile length | 0.32 s | 0.40 s | 0.80 s |
| Zero length ² | 1.8 % | 0.2 % | 1.8 % |
| Sentence ends that fall in a real silence | 143 of 143 | 101 of 103 | 90 of 90 |
| The same with every time moved by 1.5 s | 25 % | 17 % | 14 % |
| Aligning, per minute of audio | 0.45 s | 0.38 s | 0.42 s |

¹ Two more than counted: the aligner splits a few Latin words or numbers that the count takes as one.
² The aligner's steps are 80 ms, so a very short character can start and end on the same step. The highlight shows it
until the next one starts, and passes over it when the next one starts on that step too.

**How the times were checked.** Narration is quiet between sentences. At every sentence end inside a paragraph, the
middle of the gap between the last character and the next one should fall in, or within 0.1 s of, a silence of at least
0.12 s in the audio. Moving all times by 1.5 s shows how often that happens by chance.

## What this does and doesn't show

- It shows that every character gets a time and that sentences start and end where the voice does, as in English.
- It doesn't measure each character inside a sentence: there is no silence to compare with there. The 80 ms steps are
  the finest it can be.
- Two Chinese books, one voice each, one narration model. Both voices were made from English speech.
- The measurement ran beside a render, so the time per minute of audio is an upper bound.
