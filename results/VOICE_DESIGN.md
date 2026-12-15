# Re-voicing check — 2026-12-15 12:33

Qwen voices q0001, q0002, q0003; 2 fixed texts × seeds [11, 12, 13], cloned by Drama 3 from (a) the 24 kHz Qwen take and (b) the re-voiced 44.1 kHz take. Only the reference differs.

| Reference | takes | mean 12–16 kHz energy | mean F0 drift from the Qwen source |
|---|---|---|---|
| (a) Qwen take, 24 kHz | 18 | -45.7 dB | 6.1 % |
| (b) re-voiced, 44.1 kHz | 18 | -47.5 dB | 7.9 % |

| Voice | source F0 | (a) energy | (b) energy | (a) drift | (b) drift |
|---|---|---|---|---|---|
| q0001 | 145 Hz | -45.9 dB | -47.9 dB | 6.0 % | 13.2 % |
| q0002 | 144 Hz | -44.2 dB | -48.3 dB | 9.0 % | 3.7 % |
| q0003 | 189 Hz | -47.0 dB | -46.2 dB | 3.4 % | 6.7 % |

Rule (spec): re-voicing stays the default if (b)'s mean energy is not more than 3 dB below (a)'s and its mean drift is not more than 3 points above. **Re-voicing stays the default.**

One take per text and seed; the takes are in `voices/candidates/revoice-check/` (local only).


## Reading

The rule keeps re-voicing as the default. On these takes, though, cloning straight from the 24 kHz Qwen take was at
least as full-band ((a) 1.8 dB more 12–16 kHz energy) and drifted less in pitch ((a) 6.1 % against (b) 7.9 %); q0001
drifted most when re-voiced (13.2 %). Drama 3 restores the high band whatever the reference's bandwidth: both sides sit
near −46 dB, against −118 dB in a 24 kHz Qwen take itself.

Hypothesis: re-voicing adds a step without making the voice fuller, and `--no-revoice` would do as well. Test that would
decide it: more voices (10 or more), several takes per text and seed, and a blind listen of (a) against (b).

## The first batch (2026-12-15)

- Imported from the first round: 6 takes, all usable (the 3 already kept as voices left out).
- `lectern voices design --method drama --count 150 --first-seed 3000`: 114 usable of 149 new takes (d3000 was made
  before a restart); 36 rejected by the checks.
- Usable by measured pitch band: lower 88, middle 14, higher 18.
- Qwen VoiceDesign, 10 descriptions written for the middle band (`--seeds 1`): 9 usable (1 failed its 3 re-voicing
  tries); only 3 landed in the middle band (164–166 Hz), 5 higher, 1 lower. Middle band then 17.
- Qwen VoiceDesign resident memory: 4.6 GB, beside Drama 3's 72.7 GB.
