# The pace behind the time estimates

1 January 2027. Every finished render on this Mac with more than ten minutes of audio: 19 of them, 311 hours.

| Text | Renders | Audio | Pace | Slowest and fastest render |
|---|---|---|---|---|
| English | 14 | 248.1 h | **117.3 words a minute** | 102.8 to 141.5 |
| Chinese | 5 | 63.1 h | **182.9 characters a minute** | 174.3 to 201.4 |

Words and characters are counted as the Studio counts them, over the length of the finished audio. So the pauses between
sentences, paragraphs and chapters are in the pace, as they have to be: it is for telling how long a book will be. It isn't
how fast the voice speaks (Chinese takes without those pauses: about 220 characters a minute, `MANDARIN_VOICES.md`).
No script in `bench/` repeats this measurement.

## What it changed

Every estimate used 155 a minute for words and characters alike. English books came out about a third longer than
estimated (155 / 117.3), Chinese ones about 15 % shorter (155 / 182.9).

Estimates now use 117 words or 183 Chinese characters a minute (`WORDS_PER_MINUTE`, `HAN_PER_MINUTE` in
`src/lectern/studio/textmodel.py`; `RenderEstimate` in the app). Mixed text counts by its parts. Languages other than these
two were not measured and use the English pace.

One render can still be 20 % off: voices, pause settings and books differ. So once a book has finished chapters that were
estimated at ten minutes or more, the rest of that book is estimated at the pace of those (`measured_pace`).
