# Drama 3 delivery cues: the text control schema

What Fish Audio Drama 3 accepts *inside the text* to direct delivery, collected on 2026-12-03 for the
Audiobook Studio's enrichment step (an LLM inserts these cues into book text). Sources, in order of
authority:

1. **Technical report**, arXiv [2610.18010](https://arxiv.org/abs/2610.18010) v2 (HTML version), §3.1–3.3,
   §5.2, §5.5–5.6, Appendix C (Table 10, "control syntax"). Appendix C reached us as a summary, not
   verbatim — the syntax below matches the report's own examples quoted in §3.2 and §5.2.
2. **vLLM-Omni recipe**: <https://recipes.vllm.ai/fishaudio/drama-3>
3. **SGLang-Omni cookbook**: <https://sgl-project.github.io/sglang-omni/cookbook/fishaudio_drama3.html>
4. **The MLX port we run** (`mlx_audio/tts/models/fish_drama3/`, mlx-audio 0.6.9): what our build
   actually does with the text (prompt template, chunking).

The vocabulary is **open**: cues are ordinary text, not special tokens ("There is no fixed tag list …
any short descriptor is accepted" — vLLM recipe). Nothing here guarantees that a given wording works
on our 8-bit/BF16 MLX build; `lectern studio calibrate` measures that (see *Calibration* below), and only
cues that pass go into the enrichment palette (`config/cues.toml`).

## The five forms

| Form | Syntax | Scope | Example | Source |
|---|---|---|---|---|
| **Point cue** | `[descriptor]` | an event or pause *at that position* | `It fell [pause] and was gone.` · `[sighs] Fine.` | report §3.2; vLLM; SGLang |
| **Scoped cue** | `<name>words</name>` | delivery of the *enclosed words only* | `<whisper>you won't tell her</whisper>` · `<emphasis>as if by enchantment</emphasis>` · `<slow>…</slow>` | report §3.2, §5.2, App. C |
| **Line style** | `[style description] line` (at the start of a line) | delivery of the *whole line* | `[with bright eager excitement] We won!` | report §3.2, App. C |
| **Speaker** | `<|speaker:N|>` N = 0…15 | who speaks what follows | `<|speaker:0|> Hi. <|speaker:1|> Hello.` | model card; report App. B/C; vLLM |
| **Language hint** | `[language: xx]` at the end of a line | names the main language; never spoken | `Bonjour. [language: fr]` | report App. C |

Also in the report but **not used** by the Studio: relative revision notes on later turns
(`[softer and warmer versus previous]`, needs the previous take's audio in context), director's notes as
`Direction:` / `Line:` blocks, duration hints `[audio tokens: N]` and infilling tokens (editing).

### Wordings the sources name
* Point cues: `[pause]`, `[sighs]`, `[laughs]`, `[laughing]`, `[gasps]`, `[clears throat]`,
  `[hesitates]`, `[coughs]`; emotion-like: `[angry]`, `[excited]`, `[sad]`, `[whisper]`/`[whispering]`,
  `[soft]`, `[breathy]`, `[embarrassed]`, `[emphasis]` (the last group is from third-party write-ups
  of Fish Audio's demo widget, lowest confidence).
* Scoped names: `whisper`, `slow`, `emphasis` (report examples; the full list is not published).
* Cues can stack: `[clears throat][serious]` (report, Figure 13).
* A control is "a few words", a short span with no nested brackets or line breaks (report, App. C).

## Rules for writing cues (what the enrichment step enforces)

1. **Never put directions in parentheses**: `( … )` is read aloud (report App. C conventions).
2. **No nesting**, no line breaks inside a cue, keep descriptors to ≤ 5 words.
3. **Prefer mid-line placement.** The vLLM recipe warns that a tag or filler at the very start of a
   line "more often renders the first word or event and then only silence until max_new_tokens".
   Line styles are *meant* to sit at the start of a line (report), so calibration measures both, and the
   service's plausibility check (audio length vs. text length) regenerates a take that runs on in silence.
4. **Never cut a cue.** The MLX port's chunker (≈ 300 UTF-8 bytes per generation chunk) treats
   `[…]`, `<name>…</name>` and `<|…|>` as uncuttable; a scoped cue longer than a chunk becomes its own
   chunk — keep spans short (a phrase, not a paragraph).
5. **Line breaks become spaces** in the MLX port (`flatten_lines`), so "start of a line" means
   "start of a generation chunk" in practice.
6. **Structural tokens are rejected**: `<|im_start|>`, `<|im_end|>`, `<|voice|>`, `<|text|>`,
   `<|interleave|>`, `<|semantic:` must never appear in text (the port raises `ValueError`).
7. **Single narrator**: no speaker tags (everything is speaker 0, which the port adds itself).

## How the MLX port builds the prompt (why it matters)

`reference-bracket-v1` template, per generation chunk:

```
<|im_start|>system
convert the provided text to speech reference to the following:

[Reference 1]
Text: <|speaker:0|> {reference transcript}
Speech: {reference audio codes}<|im_end|>
<|im_start|>user
<|speaker:0|> {previous chunk text}<|im_end|>        ← history: the first chunk and
<|im_start|>assistant
<|voice|>{previous chunk codes}<|im_end|>               the previous chunk of this call
<|im_start|>user
<|speaker:0|> {this chunk's text, cues included}<|im_end|>
<|im_start|>assistant
<|voice|>
```

Cues are therefore read by the model as part of the user turn, exactly as in the report ("directions are
natural language in the user text"). Sampling defaults (temperature 1.0, top-p 0.9, no top-k on the main
token, codebook heads capped at 30) come from SGLang-Omni; the report's own evaluation used 0.7 / 0.7 / 30.

## Calibration (what actually works here)

`lectern studio calibrate` synthesizes probe sentences with each candidate cue and without it (same text,
same voice), then measures:

* **Spoken-cue check** — Whisper (large-v3-turbo) transcript must not contain the cue's words and must
  match the sentence (word error rate);
* **Effect size** — pause length for `[pause]`, loudness drop for `<whisper>`, speech-rate change for
  `<slow>`, pitch/energy variance for emotional line styles, relative to the no-cue take;
* **Failure modes** — run-on silence, truncated output (plausibility check).

Results: `results/cues/` (report + clips). Cues that are never spoken aloud and have a measurable effect
are written to `config/cues.toml`, the palette the enrichment prompt is allowed to use.

## Results on this Mac (calibration run 2026-12-04, `results/cues/20261204-0006/`)

70 clips (BF16 narrator): each cue on two probe sentences × 2 takes, against 3 takes per probe without
cues. A measured effect must exceed the no-cue range **on every probe**; n is small (2 vs 3), so treat
these as "consistent direction", not as precise effect sizes.

| Cue | Verdict | Evidence |
|---|---|---|
| `[pause]` | pass | longest silence 0.21–0.31 s vs 0.05–0.06 s (probe with no natural break); 0.69–0.74 vs 0.51–0.59 s |
| `[long pause]` | pass | 0.40–0.41 s vs 0.05–0.06 s; 0.75 vs 0.51–0.59 s (longer than `[pause]`) |
| `<slow>` | pass | duration 5.14–5.15 vs 4.02–4.18 s; 7.11–7.18 vs 5.73–6.40 s |
| `<fast>` | **fail** | shorter on one probe only (3.78–3.80 vs 4.02–4.18 s; 5.97–6.06 vs 5.73–6.40 s) |
| `<whisper>` | pass | level in the span −36…−39 dB vs −20…−23 dB |
| `<soft>` | pass | −25…−31 dB vs −20…−23 dB |
| `<emphasis>` | pass | never read aloud; effect not measurable from the signal |
| line styles (5 tried) | pass | never read aloud; effect judged by ear |
| `[sighs]`, `[laughs softly]`, `[gasps]`, `[clears throat]` | pass | never read aloud; effect judged by ear |

No cue was read aloud in any take (Whisper transcripts in `report.html`). The first analysis pooled
the two probes and wrongly failed `[pause]`, `[long pause]` and `<slow>`; the per-probe comparison is
what the palette uses.
