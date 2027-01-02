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
Made with Drama 3 itself: with no reference, Drama 3 picks a voice on its own, a different one per random seed.
Twelve takes of the narrator passage were generated at 44.1 kHz; all twelve transcribed exactly (Whisper WER 0); three
were rejected (two slower than 120 words/min, one with background sound). You chose 2008 (female, ~215 Hz), 2009
(male, ~127 Hz) and 2005 (male, ~159 Hz). In separate sentence requests their pitch stays within 4–9% of the
reference. The other candidates stay in `drama3-candidates/` (git-ignored).

## More voices
The easy way is the Studio's **Voices** page: *New voices…*, listen, *Keep…*, and the voice can read with no restart
([docs/AUDIOBOOKS.md](../docs/AUDIOBOOKS.md#voices)). `lectern voices` does the same from a terminal, with seeds you choose, many
descriptions at once and one page to listen to them all. Both make voices the same way and share `candidates/` and `designed/`.

There are two methods, both ending in a 44.1 kHz Drama 3 reference of the narrator passage (`narrator.txt`):

- **Drama 3 seeds:** `lectern voices design --method drama --count 50 --first-seed 3000`. Drama 3 picks a voice per
  seed.
- **A description:** `lectern voices design --method qwen --describe "A warm, mid-pitched voice in its thirties, …"`
  (or `--descriptions FILE` with `descriptions = ["…", "…"]`). Qwen3-TTS VoiceDesign (Apache-2.0, pinned in
  `config/models.toml`) makes the voice at 24 kHz; Drama 3 then reads the passage in that voice at 44.1 kHz (up to
  three tries), and that take is the reference (`--no-revoice` keeps the 24 kHz take).

`--language chinese` makes Mandarin voices: they read `narrator.zh.txt` (an original passage) and their ids start with
`zh-`, so a seed can be used once per language. They are for Chinese text, where a voice made from English speech may sound
accented. That a Mandarin one sounds less so is a hypothesis, not a measurement.

Every take must transcribe exactly (the Studio's Whisper), read at 120–185 words a minute (Mandarin: 160–300 characters;
simplified or traditional characters both count as exact) and not clip; its pitch,
pace, level and 12–16 kHz energy are recorded in `candidates/candidates.json`. The tool refuses while the Studio is
rendering or making voices (hold the queue, pause the voices job, or wait). Its takes are batch work: they wait for Zotero's requests and the hold-off after
them, though a take already under way finishes first.

Then `lectern voices page` writes `candidates/index.html`: the usable takes grouped by measured pitch (lower, middle,
higher — only a guide; voice 2005, heard as male, measures about 159 Hz). Keep one with
`lectern voices add d3012 --group female` (or `male`, `non-binary`; `--label "…"` to name it): its take goes to
`designed/` and a `[voices.drama3-d3012]` block to `config/voices.local.toml`, which is git-ignored, so new voices stay on
this Mac. It can read at once (`lectern restart` if the command says so). `lectern voices import` brings in the first round's takes (not the ones already kept as voices).

To remove a voice, use its ⋯ on the Voices page: its block leaves `config/voices.local.toml` and its files move to
`designed/_removed/`.

## Using your own voice
The Fish Audio Community License (§IV(b)) forbids imitating an identifiable person without
consent; your own voice is fine.

1. Record 10–30 s of yourself reading any paragraph, mono, quiet room (44.1 kHz WAV is ideal).
2. Save it as `voices/me.wav` and the exact words as `voices/me.txt`; `chmod 600 voices/me.*`.
3. Add a profile to `config/voices.local.toml` (git-ignored; make the file if there is none):
   ```toml
   [voices.drama3-me]
   model = "drama3-bf16"
   label = "Drama 3 · My voice"
   ref_audio = "voices/me.wav"
   ref_text_file = "voices/me.txt"
   ```
   If you read a Mandarin text, add `language = "chinese"`: the voice is then listed with the Mandarin ones.
4. Open the Studio's Voices page: the service then takes the voice in, without a restart. The new id is in OpenReader's
   voice list too (or add it to the manual list).

Audio files here are git-ignored and kept private (directory 0700, files 0600).
