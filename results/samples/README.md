# Example audio

`drama3-narrator_*.mp3`: the deployed voice (Drama 3 BF16, synthetic narrator reference, normalization on). `qwen-ryan_*_for-comparison.mp3`: the same passages from the benchmark run of Qwen3-TTS (since removed).

Passage texts are in `bench/passages/academic.json` (ids p1, p2, l1, x2, a1).

`drama3-2008_s*.mp3`, `drama3-2009_s*.mp3`, `drama3-2005_s*.mp3`: the three voices Drama 3 designed
itself, each reading three sentences sent as separate requests (as OpenReader does).
