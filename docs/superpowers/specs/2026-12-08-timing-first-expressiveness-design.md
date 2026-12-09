# Timing-first Expressiveness — design

*2026-12-08. Supersedes the Expressiveness levels in the Audiobook Studio spec (§8: Monotone 0–15,
Natural 16–40, Lively 41–70, Theatrical 71–100).*

## Why

Scott: the theatrical end isn't good or easy to listen to, and Drama 3's tone control can be hard and off-putting:
sometimes the emotion is simply too strong and becomes a distraction. He wants the reading shaped by
**timing rather than tone**, and the slider to run from **monotone to slightly lively**.

## What changes

* **The slider** (still 0–100, the stored value) runs Monotone (0–20) · Natural (21–60) · Slightly
  lively (61–100). Theatrical is no longer on it.
* **Timing cues only.** At any position the LLM is offered only cues that change timing, all three
  measured by calibration (`docs/DRAMA3-CUES.md`): `[pause]` (Monotone up), `[long pause]` (Natural up),
  `<slow>` (Slightly lively). Never offered: tone-of-voice lines (`[solemnly]`), `<emphasis>`, `<soft>`,
  `<whisper>`, and the vocal events (sighs, soft laughs, gasps, clearing the throat). The palette keeps
  them at the `theatrical` level, which the slider no longer reaches, so calibration and old palettes
  still parse; `write_palette` writes the same levels, so a recalibration can't bring them back.
* **Every position counts.** Cues per 1,000 words rise linearly within a level instead of jumping to
  the level's maximum: 0 at 0, 3 at 20, 8 at 60, 12 at 100 (previously 4 / 10 / 20 / 35 per level).
* **The prompt** asks for a calm narrator shaped by timing alone and never more emotion or a change of
  tone; the listener's direction is followed only through these cues. `PROMPT_VERSION` 2, so cached
  enrichments made under the old rules are not reused.
* **App:** the level names under the slider are Monotone · Natural · Slightly lively; the caption says
  which cues the position allows, what higher positions add, and that the tone is left alone.

## Approaches considered

1. *Narrow the slider in the app only* (0–55 of the old scale): keeps old numbers' meaning, but still
   offers tone lines and stress at Natural, which is what Scott finds distracting. Rejected.
2. *Re-span the scale, keeping tone cues at the top* ("gentle Lively" = slower/softer phrases): softer
   than today, but `<soft>` and tone lines are still tone. Rejected after Scott's answer.
3. **Timing-first scale (chosen):** same 0–100 value, new levels, the palette decides that only timing
   cues are ever offered.

## Calls made by the builder (Scott may change any of them)

* `<emphasis>` (stressing words) counts as tone and is not offered. Bringing it back at the top is one
  line in `CANDIDATES` and `config/cues.toml`.
* Densities 3 / 8 / 12 per 1,000 words at 20 / 60 / 100.
* The default stays 35 (Natural, ≈ 4.9 cues per 1,000 words).
* Takes and renders already made keep their audio and recorded settings; their number is now read on
  the new scale (a take made at 85 shows "Slightly lively 85"). A job paused before this change and
  resumed after it enriches its remaining chapters under the new rules.
* `lectern studio sample` compares 0, 30, 60 and 100 by default.

## Not changed

The sentence pause (0.6 s) and paragraph pause (0.75 s) settings; the voice; Drama 3 itself (with no cues
it reads in its own way: Expressiveness 0 remains the plain read).
