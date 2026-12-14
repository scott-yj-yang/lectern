# Chapter encoding: AAC bit rate and encoder (2026-12-09)

The owner heard the audiobook as slightly grainy ("rastered") and asked whether it is downsampled.

**Chain (no downsampling):** Drama 3 BF16 → 44.1 kHz float → FLAC 44.1 kHz/16-bit units → one gain to
−18 LUFS + limiter at −1.5 dBFS → AAC-LC 44.1 kHz mono chapter `.m4a` → `.m4b` (stream copy).

**Measured** with `bench/aac_quality.py` on one narrated unit of *Ace* (66.3 s, gain +0.6 dB; numbers
only, no book text). SNR compares each decoded encoding with the same chain written losslessly; the
4–12 kHz column is where breath and sibilance (and grain) sit.

| encoding | size (kB) | SNR (dB) | SNR 4–12 kHz (dB) | energy > 13 kHz (dB) |
|---|---:|---:|---:|---:|
| ffmpeg `aac` 64k (before) | 543 | 23.2 | 8.8 | −33.0 |
| Apple `aac_at` 64k | 530 | 24.3 | 9.9 | −33.7 |
| ffmpeg `aac` 128k | 1113 | 32.8 | 19.5 | −33.5 |
| Apple `aac_at` 128k (now) | 1049 | 36.3 | 22.1 | −33.6 |

* The bit rate is the lever: 128 kb/s puts coding noise ~13 dB further under the voice at 4–12 kHz;
  at 128k Apple's encoder is 2.6 dB better than ffmpeg's and 6% smaller.
* Bandwidth is not the issue: every encoding keeps what Drama 3 produces (its own output has almost
  nothing above ~13–15 kHz; 99.9 % of the energy is below 12.2 kHz).
* SNR ranks encodings; it does not measure audibility (AAC hides noise where hearing masks it). The
  decision rests on the owner's listening: the same 25 s as lossless, `aac` 64k and `aac_at` 128k —
  "C (Apple AAC 128k) definitely sounded better".

**Decision:** chapters are AAC 128 kb/s with `aac_at` when ffmpeg lists it (`assemble.aac_encoder`),
else ffmpeg's `aac`. Files are about twice as large (*Ace*: ~317 → ~610 MB). Package records name the
encoding, so `lectern studio repackage` re-encodes older chapters from the lossless units.

**Open hypothesis (untested):** the narrator voice's reference clip (`voices/narrator.wav`) is 24 kHz
with a 10.3 kHz rolloff; Drama 3 may carry its character into the clone. Test: a take with a 44.1/48 kHz
reference of the same voice, compared with this bench.
