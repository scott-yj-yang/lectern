# Drama 3 cue calibration

70 clips: 6 without cues (baseline) and the rest with one cue each; Whisper large-v3-turbo transcripts; signal metrics on the trimmed clip (max silence gap, duration, RMS in the cued region).

| Cue | Verdict | Effect | Why |
|---|---|---|---|
| `line:calm and warm` | pass | unmeasured | not read aloud; effect judged by ear |
| `line:solemnly` | pass | unmeasured | not read aloud; effect judged by ear |
| `line:tense and urgent` | pass | unmeasured | not read aloud; effect judged by ear |
| `line:with quiet wonder` | pass | unmeasured | not read aloud; effect judged by ear |
| `line:with rising excitement` | pass | unmeasured | not read aloud; effect judged by ear |
| `point:clears throat` | pass | unmeasured | not read aloud; effect judged by ear |
| `point:gasps` | pass | unmeasured | not read aloud; effect judged by ear |
| `point:laughs softly` | pass | unmeasured | not read aloud; effect judged by ear |
| `point:long pause` | pass | measured | max_gap_s probe 0: 0.75–0.75 vs. no-cue 0.51–0.59; probe 1: 0.40–0.41 vs. no-cue 0.05–0.06 |
| `point:pause` | pass | measured | max_gap_s probe 0: 0.69–0.74 vs. no-cue 0.51–0.59; probe 1: 0.21–0.31 vs. no-cue 0.05–0.06 |
| `point:sighs` | pass | unmeasured | not read aloud; effect judged by ear |
| `span:emphasis` | pass | unmeasured | not read aloud; effect judged by ear |
| `span:fast` | fail | measured | duration_s probe 0: 5.97–6.06 vs. no-cue 5.73–6.40 (no effect); probe 1: 3.78–3.80 vs. no-cue 4.02–4.18 |
| `span:slow` | pass | measured | duration_s probe 0: 7.11–7.18 vs. no-cue 5.73–6.40; probe 1: 5.14–5.15 vs. no-cue 4.02–4.18 |
| `span:soft` | pass | measured | rms_db probe 0: -26.24–-24.79 vs. no-cue -22.58–-21.05; probe 1: -30.82–-28.50 vs. no-cue -22.49–-20.28 |
| `span:whisper` | pass | measured | rms_db probe 0: -38.91–-38.42 vs. no-cue -22.58–-21.05; probe 1: -36.50–-36.01 vs. no-cue -22.49–-20.28 |

Line styles and vocal events cannot be measured from the signal alone: they pass when they are never read aloud and cause no errors; their effect is for you to judge by ear (clips below).

Clips and transcripts: `report.html`.
