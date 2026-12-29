# Chinese read by English and by Mandarin voices — 2026-12-29 00:20

3 Chinese texts × seeds [11, 12], read by Drama 3 with 4 reference voices of each kind (`bench/mandarin_voices.py`).

| Reference | takes | character errors | syllable errors | takes with a wrong syllable | characters a minute | pitch off the reference |
|---|---|---|---|---|---|---|
| English reference | 24 | 0.0 % | 0.0 % | 0 | 221 | 6.4 % |
| Mandarin, Drama 3's own | 24 | 0.0 % | 0.0 % | 0 | 218 | 4.7 % |
| Mandarin, described | 24 | 0.0 % | 0.0 % | 0 | 217 | 4.1 % |

| Voice | takes | character errors | syllable errors | takes with a wrong syllable | characters a minute | pitch off the reference |
|---|---|---|---|---|---|---|
| d2004 (English reference) | 6 | 0.0 % | 0.0 % | 0 | 206 | 5.8 % |
| d2000 (English reference) | 6 | 0.0 % | 0.0 % | 0 | 214 | 9.8 % |
| d2002 (English reference) | 6 | 0.0 % | 0.0 % | 0 | 230 | 6.2 % |
| d2011 (English reference) | 6 | 0.0 % | 0.0 % | 0 | 236 | 4.0 % |
| zh-d3000 (Mandarin, Drama 3's own) | 6 | 0.0 % | 0.0 % | 0 | 221 | 4.0 % |
| zh-d3002 (Mandarin, Drama 3's own) | 6 | 0.0 % | 0.0 % | 0 | 240 | 3.8 % |
| zh-d3003 (Mandarin, Drama 3's own) | 6 | 0.0 % | 0.0 % | 0 | 222 | 4.9 % |
| zh-d3004 (Mandarin, Drama 3's own) | 6 | 0.0 % | 0.0 % | 0 | 188 | 6.2 % |
| zh-q0001 (Mandarin, described) | 6 | 0.0 % | 0.0 % | 0 | 223 | 2.5 % |
| zh-q0002 (Mandarin, described) | 6 | 0.0 % | 0.0 % | 0 | 232 | 5.6 % |
| zh-q0003 (Mandarin, described) | 6 | 0.0 % | 0.0 % | 0 | 178 | 3.5 % |
| zh-q0004 (Mandarin, described) | 6 | 0.0 % | 0.0 % | 0 | 236 | 4.7 % |

## Reading

- **The words**: every one of the 72 takes says every word right, whatever the reference. (Whisper wrote 三百 as 300 in
  six takes; that is not counted.) The pace is the same too, within 4 characters a minute.
- **The pitch** of a Mandarin reference was held a little closer (4.1 % and 4.7 % against 6.4 %). The voices are different
  speakers and there are 4 of each kind, so this is no proof that the language of the reference is the cause.
- **The accent** is not measured here. That a Mandarin reference takes the foreign accent away stays a hypothesis. The test
  is the owner's ear: the same text by both kinds, on `voices/candidates/mandarin-check/index.html` (local only).

## The voices made (2026-12-28, on the installed service)

| Method | made | usable | lower | middle | higher |
|---|---|---|---|---|---|
| Drama 3's own (seeds 3000 to 3011) | 12 | 11 (1 too slow) | 1 | 0 | 10 |
| Described (Qwen VoiceDesign, read again by Drama 3) | 6 | 6 | 2 | 1 | 3 |

Drama 3 left to itself mostly makes higher Mandarin voices; for a lower one, describe it.
