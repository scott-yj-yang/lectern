# Voice references

`narrator.wav` + `narrator.txt` condition the Drama 3 voices (`drama3-narrator`,
`drama3-narrator-int8`) and the Qwen Base clone (`qwen-custom-narrator`).

**Provenance (legally clean):** the narrator is a *synthetic* voice designed with
Qwen3-TTS 1.7B VoiceDesign (Apache-2.0) from a text description — not a recording
of any real person — reading an original passage written for this project. Six
candidates were generated (seeds 1000–1005); all transcribed by Whisper large-v3-turbo
with WER 0. Seed 1004 was chosen on objective criteria (148 words/min, −22.8 dBFS,
regular pauses, 19.9 s). The other five are in `candidates/` if you prefer another.

Instruction used:
> A male narrator in his early forties with a warm, clear, mid-low voice and a neutral American
> accent. Calm, articulate and measured, like a professional audiobook narrator reading a
> scientific book. Even, natural intonation, relaxed breathing, no dramatic emotion.

## Drama 3 voices 2008, 2009, 2005
Made with Drama 3 itself (`bench/design_voices.py`): with no reference, Drama 3 picks a voice
on its own, a different one per random seed. Twelve takes of the narrator passage were
generated at 44.1 kHz; all twelve transcribed exactly (Whisper WER 0); three were rejected
(two slower than 120 words/min, one with background sound). You chose 2008 (female, ~215 Hz),
2009 (male, ~127 Hz) and 2005 (male, ~159 Hz). In separate sentence requests their pitch stays
within 4–9% of the reference. The other candidates stay in `drama3-candidates/` (git-ignored).
To make more: `.venv/bin/python bench/design_voices.py --seeds 12 --first-seed 3000`, listen,
then add a `[voices.…]` block like the existing ones and `lectern restart`.

## Using your own voice
The Fish Audio Community License (§IV(b)) forbids imitating an identifiable person without
consent; your own voice is fine.

1. Record 10–30 s of yourself reading any paragraph, mono, quiet room (44.1 kHz WAV is ideal).
2. Save it as `voices/me.wav` and the exact words as `voices/me.txt`; `chmod 600 voices/me.*`.
3. Add a profile to `config/voices.toml`:
   ```toml
   [voices.drama3-me]
   model = "drama3-bf16"
   label = "Drama 3 · My voice"
   ref_audio = "voices/me.wav"
   ref_text_file = "voices/me.txt"
   ```
4. `lectern restart`. The new id appears in OpenReader's voice list (or add it to the manual list).

Audio files here are git-ignored and kept private (directory 0700, files 0600).
