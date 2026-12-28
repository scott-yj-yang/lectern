# Voices Page and Mandarin Voices Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Voices page to hear every voice, make new ones in English or Mandarin, and keep the ones you like, usable at once.

**Architecture:** The voice-making logic moves from the CLI process into a module both the CLI and a new Studio job use. `studio/voices.py` lists, samples, keeps, renames and removes voices; it replaces `settings.voices` with a new dict so nothing restarts. The app gets a page, a sheet, and voice menus that know languages.

**Tech Stack:** Python 3.12, FastAPI, numpy/scipy, mlx-audio 0.6.9 (Drama 3, Qwen3-TTS VoiceDesign, Whisper); Swift 6.2, SwiftUI; pytest, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-27-ui-overhaul-design.md`, *Look and rules for every screen* and *Phase 6*

## Global Constraints

- Zotero first: making voices is batch work. A sample someone asked for uses the interactive lane like live reading, and its text is at most two short sentences.
- One big model at a time: voice steps are `needs="tts"`; the LLM is never resident with them.
- No downloads: only models already pinned in `config/models.toml` and `[studio]`; loaded offline. A missing model is reported, not fetched.
- Existing voices keep their fingerprints (no cached audio is invalidated): `language` stays `english` by default and new fields stay out of `fingerprint`.
- Files 0600, folders 0700, only under `$HOME`. Voice files, `voices.local.toml` and candidates stay git-ignored. Logs carry ids and counts, never text, names or descriptions.
- Listing and samples work remotely with the remote key; making, keeping, renaming, removing and choosing defaults call `local_only` first. `GET /v1/audio/voices` keeps its shape (OpenReader reads it).
- A `/studio` change needs both sides: pytest API test, lenient Swift decoding with a fixture, docs.
- "Mandarin references remove the accent" is a hypothesis: no text in the app, docs or commits states it as a fact.
- Python with `uv run --offline`. Only `--demo --snapshot`. Commit messages: no `Co-Authored-By`, no AI attribution. Never commit to `master`.

## Review Focus

1. A voice used by a running, queued or paused render, or a default, can't be removed; the message says which. Task 2.
2. The service stops or the job is cancelled halfway through making voices: finished candidates stay, the rest go on or not, no half-written file is offered. Task 3.
3. `voices.local.toml` was edited by hand, or two changes come at once: nothing already there is lost; if the result can't be read, the file is left as it was. Task 2.
4. Whisper answers in traditional characters, or with other punctuation: a correct Mandarin take isn't rejected. Task 1.
5. A book tagged `en` whose text is Chinese gets the Mandarin default. Tasks 2, 5.

---

### Task 1: Mandarin in the voice lab

**Files:** Create `voices/narrator.zh.txt`, `src/lectern/voicemaking.py` (moved from `voices_cli.py`: `CandidateStore`, the two methods, keeping a voice); modify `voicelab.py`, `voices_cli.py`, `engines.py` (`design`), `runtime.py` (`design_voice`), `app.py` (`DesignRequest`), `normalize.py`. Tests: `test_voicelab.py`, `test_voices_cli.py`, `test_api.py`, `test_normalize*.py`, `tests/studio/test_chinese.py`.

**Interfaces — produces:**
- `voices/narrator.zh.txt`, exactly: `清晨，山谷里起了薄雾。老人推开木门，看见远处湖面闪着微光。风从松林吹来，带着泥土和雨水清香。小船慢慢靠岸，有人轻声问道：“今天天气怎么样？”老人笑了笑，回答说：“雨停了，我们出发吧！”` (original text, 75 Han characters, 276 bytes: one Drama 3 chunk).
- `passage(language: str) -> str` for `"english"` and `"chinese"`; `WHISPER_LANGUAGE = {"english": "en", "chinese": "zh"}`.
- `measure(audio, sr, text, transcript, language="english") -> dict`: Chinese pace is `reading_units` per minute in the key `cpm` with `USABLE_CPM = (160, 300)`; English keeps `wpm`. Traditional characters of the passage are folded to simplified by a table that covers the passage's characters only.
- Candidate ids: English as today (`d<seed>`, `q<nnnn>`); Chinese `zh-d<seed>`, `zh-q<nnnn>`. Records gain `language` (absent = english).
- `Engine.design(text, seed, instruct=None, language="english")`; `DesignRequest.language: Literal["english", "chinese"] = "english"`; Qwen gets `lang_code=language`, Drama 3 ignores it.
- `lectern voices design --language english|chinese`; a kept Chinese voice's block has `language = "chinese"` and its transcript is the Mandarin passage.
- `normalize(text, …)`: in text where Han characters are at least half of `reading_units`, no rule may add an English word: symbols with a set Chinese reading use it (± 正负, ≤ 小于等于, ≥ 大于等于, ≠ 不等于, ≈ 约等于, × 乘以, ÷ 除以, ∞ 无穷大, → 到, ° 度, °C 摄氏度, = 等于, minus sign 负 / 减, number ranges 到), the others (Greek letters, abbreviations, units, `^`) stay as written. English text: unchanged, byte for byte.

- [ ] Failing tests: the passage's length limits; Chinese pace and usability at 150, 200 and 310 characters a minute; a traditional transcript of the passage has WER 0 and one wrong character doesn't; ids don't collide; `language` reaches Qwen and Whisper; a kept Chinese voice loads with `language == "chinese"`, and an existing voice's fingerprint is unchanged (compare with a stored value); for Chinese text `误差±3`, `α波`, `37°C`, `10–20`, `5≤x` gain no Latin letter that wasn't there, and every existing normaliser test passes unmodified; the cache keys of English text don't change (look at how `NORMALIZER_VERSION` is used before touching it).
- [ ] Implement; full `uv run --offline pytest -q`; commit: `Voices: a Mandarin passage, pace and transcript check; no English words read into Chinese text`.

---

### Task 2: The Studio's voice library

**Files:** Create `src/lectern/studio/voices.py` (`VoiceLibrary`), `src/lectern/studio/voices_api.py`; modify `app.py`, `studio/api.py`, `studio/pipelines.py` (`StudioServices.voice`, defaults), `studio/live.py` (`book_voice`), `config.py` (load voices on their own: `load_voices(config_dir, models, overrides) -> dict[str, VoiceSpec]`). Tests: `tests/studio/test_voices_api.py`, `test_voice_config.py`, `test_api_remote_auth.py`, `tests/fake_studio.py`.

**Contract — produces:**
```
GET    /studio/voices                      {voices: [Voice], candidates: [Candidate], defaults: {english, chinese}, languages: ["english","chinese"], can_design: {drama: bool, qwen: bool}}
Voice      {id, name, language, band: lower|middle|higher|unknown, f0_hz, made: builtin|drama|qwen, description, default_for: [language], removable, used_by: ["render"|"default"], samples: {english: ready|missing, chinese: …}}
Candidate  {id, language, method, seed, description, band, f0_hz, pace, pace_unit: "wpm"|"cpm", seconds, status: candidate|rejected|revoice_failed|kept|discarded, reason, made_at}
GET    /studio/voices/{id}/sample?language=…           audio (the reference itself in the voice's own language); 404 code sample_missing
POST   /studio/voices/{id}/sample {language}           makes it and stores it; answers when ready
GET    /studio/voices/candidates/{id}/audio
POST   /studio/voices/candidates/{id}/keep {name}      local only → Voice, usable at once
POST   /studio/voices/candidates/{id}/discard          local only
PATCH  /studio/voices/{id} {name}                      local only
DELETE /studio/voices/{id}                             local only; 409 code voice_in_use with used_by
PATCH  /studio/settings {default_voice_chinese}        local only is not needed; validated like default_voice
```
- Samples: `<data_dir>/voices/samples/<fingerprint>-<language>-<rev>.wav`; made from two fixed short sentences per language; never evicted; two requests for the same one make it once. Pitch of a voice is measured from its reference once and cached beside them.
- Kept voices go where the CLI puts them (`voices/designed/`, `config/voices.local.toml`); names of any voice live in `<data_dir>/voices/names.json` and show in `/v1/audio/voices` too. Removing moves the voice's files to `voices/designed/_removed/` and takes its block out of the toml; only voices from `voices.local.toml` are removable. Every toml write is checked: what it parses to must be the old content plus or minus exactly that voice.
- After a change: a new dict is assigned to `settings.voices`; the fingerprints in `app.py` and `LiveReader`, and `Drama3Engine._refs` (on the GPU worker), forget the voice.
- `default_voice_for(settings, language)`; `book_language(book)`: chinese when most `reading_units` of its text are Han, whatever its tag; used where a book has no voice yet (live reading, the default style). An unknown stored default falls back to `default_voice`.

- [ ] Failing tests for every route, local and remote; Review Focus 1, 3 and 5; a kept voice reads (`FakeEngine`) without a restart; a running render keeps its voice object; no text or names in the log. Implement; full pytest; commit: `Studio: the voice library, with samples, defaults per language, and no restart`.

---

### Task 3: Making voices as a job

**Files:** Create `src/lectern/studio/voice_job.py` (`VoicePipeline`); modify `studio/jobs.py`, `app.py`, `studio/voices_api.py`, `studio_cli.py` (its job listing). Tests: `tests/studio/test_voice_job.py`, `test_jobs.py`.

**Contract — produces:** `POST /studio/voices/make {language, method: "drama"|"qwen", count: 1…12, descriptions?: [str ≤ 500 chars] (1…6)}` local only → a job summary with `kind: "voices"`. `KIND_PRIORITY["voices"] = 0.6` (after takes and chapter timing, before renders: a render steps aside at a paragraph, as for a take); in `RESUMABLE_KINDS`; not in `QUEUE_KINDS`. Phase `voices` with done / total; `current` says "Voice 3 of 12".
- One step per candidate, key `voice:<candidate id>`, seeds chosen when the job is made and stored in its payload (the first unused ones for that language). Each step: design (and re-voice for Qwen) on the batch lane, check with the Studio's own Whisper on the GPU worker, store the WAV and then the record. A step whose record exists does nothing.
- Preempted by OpenReader: the step is redone later. A rejected take is recorded with its reason in plain words ("said a word wrong", "too fast", "clipped"). When a method's model isn't installed: 409 code `model_missing`.
- A Qwen take's 24 kHz source is freed as today's CLI does; the CLI and the job share `voicemaking.py`, and the CLI refuses while a voices job runs.

- [ ] Failing tests: order against takes, renders and a held queue; cancel, pause, restart in the middle; the LLM is unloaded first; priorities in the summary; both methods in both languages with fake engines. Implement; full pytest; commit: `Studio: make voices as a job that goes before renders`.

---

### Task 4: The app's voice model

**Files:** Create `Studio/Voices/VoiceLibrary.swift` (models, `extension AppState`); modify `Models.swift` (`JobKind.voices`, lenient), `APIClient.swift`, `AppState.swift`, `NowPlaying.swift` (`Kind.sample`), `AudioPlayer.swift` (`Item.sample(id:language:)`), `PreviewData`. Tests: `VoiceLibraryTests.swift`, `DecodingTests.swift` with fixtures `voices.json`, `job-voices.json`, `NowPlayingTests.swift`.

- `VoiceGroups.make(_ voices:, language filter:) -> [VoiceGroup]`: by language (the default language first), then lower, middle, higher; titles "Lower", "Middle", "Higher" (never a gender).
- `AppState.playSample(voice:language:)`: plays a ready one at once; else asks, shows the player loading, plays it when ready unless something else was started since. Samples and candidates play in the one player (title: voice name; subtitle: "Sample in English"); no chapter memory is touched.
- An older service without `/studio/voices`: the page says it needs an update; everything else works as today.

- [ ] Failing tests, implement, full `swift test`, commit: `Studio app: voices, samples and voice jobs`.

---

### Task 5: The Voices page

**Files:** Create `Studio/Voices/VoicesPage.swift`, `VoiceRow.swift`, `NewVoicesSheet.swift`, `CandidateList.swift`; modify `LibrarySidebar.swift`, `StudioWindow.swift`, `StudioCommands.swift`, `StyleControls`/voice `MenuField`s, `VoiceQualitySettings.swift`, `Snapshot.swift`. Tests: `VoicesPageTests.swift`.

- Sidebar: **Voices** (`person.wave.2`) under Home and Rendering; Go menu, ⇧⌘V if free. Header: *Voices*, sample language `ChoiceBar` (English / 中文), **New voices…**.
- Rows, 52 pt: play/pause (32 pt), name, "Mandarin, lower pitch, made with Drama 3", default badge, ⋯: Use for "<book>" (when one is open), Use as the default for English / Mandarin, Rename…, Remove… (with why when it can't be). A playing row shows it by icon and by a moving level (still under Reduce Motion). Grouped with quiet headings; a filter field above 12 voices.
- *New voices* sheet: language, method as two `ChoiceCard`s ("Surprise me": Drama 3's own voices; "Describe a voice": a text field with examples in place), how many (`StepField`, 1…12), an estimate in minutes from measured takes, and a line that renders wait meanwhile. Not shown from another Mac.
- Candidates sit on top while there are any: progress, ▶, pitch and pace, **Keep…** (name field with a suggestion) and **Discard**; rejected ones behind "3 weren't usable" with reasons.
- *Compare* : with two voices ticked, one button plays the same sample in one and then the other: how the owner can hear an English-reference and a Mandarin-reference voice side by side.
- Voice menus everywhere: grouped, the book's language first, ▶ on each row; choosing a voice of another language shows "This voice was made from English speech. Chinese may sound accented." with *See Mandarin voices*. Settings: Default voice for English and for Mandarin.

- [ ] Failing tests for the pure parts (groups, suggestion of names, when the language note shows, why Remove is off), implement, snapshots `voices`, `voices-candidates`, `voices-new`, `voices-remote`, `voices-empty`, look at them, full `swift test`, commit: `Studio: a Voices page to hear, make and keep voices`.

---

### Task 6: Real Mandarin voices, measured; docs

- [ ] On the installed service (after the merge, by the controller): make Mandarin candidates with both methods; record how many were usable, their pace and pitch in `results/MANDARIN_VOICES.md`; render the same Chinese passage with an English-reference and a Mandarin-reference voice; Whisper error of both. The accent itself is for the owner's ear: say so, with where to listen.
- [ ] `docs/AUDIOBOOKS.md`, `README.md`, `PROJECT.md`, `voices/README.md`, `docs/BACKLOG.md`. Regenerate and archive screenshots, `scripts/readme-images.sh`. Commit: `Docs: the Voices page and Mandarin voices`.
