# More narrator voices, by two methods: design

Status: for the owner's review (2026-12-15). A builder check was run and its questions settled below; the calls marked
*(my call)* are for the owner to check.

## Why

The owner finished a whole book in one voice and found it tiring. They want about a dozen male, a dozen female and a
dozen non-binary voices to narrate with.

They also want two things:
- **Two ways to make voices:**
  - Drama 3's own random voices;
  - voices written as a description, with Qwen3-TTS VoiceDesign.
- **Every voice at Drama 3's full 44.1 kHz quality.**

Today there are four Drama 3 voices:
- `drama3-narrator`, a Qwen VoiceDesign seed at 24 kHz;
- `drama3-2008`, `drama3-2009` and `drama3-2005`, Drama 3 no-reference takes made with `bench/design_voices.py`.

## Goals

- 12 voices that read as male, 12 as female and 12 as non-binary, chosen by the owner by ear from candidates.
- Each kept voice is a 44.1 kHz Drama 3 take with an exact transcript (Whisper WER 0) and a narrator's pace.
- A repeatable command-line tool, `lectern voices …`, using either method, any time.

**Non-goals:**
- No app UI (the owner chose the command line).
- No MCP tools for this.
- No change to how voices are used for reading.
- No cloning of real people.

**Anti-goals:**
- Delaying Zotero/OpenReader requests.
- Having the LLM and Drama 3 resident together.
- Committing tens of MB of audio to the public repo.
- Labelling a voice's gender from pitch as if it were fact: the owner's ear decides.

## Evidence so far (2026-12-15, this Mac)

**Drama 3 output is full-band even when its reference is 24 kHz.** One take of the same two sentences was made with
each voice, and the energy in each band measured relative to the take's total:

| Take | 12–16 kHz | 16–20 kHz |
|---|---|---|
| `narrator.wav` itself (Qwen VoiceDesign, 24 kHz) | −118 dB (nothing above 12 kHz) | none |
| Drama 3 cloned from `narrator.wav` | −45.5 dB | −82.7 dB |
| Drama 3 cloned from `drama3-2008.wav` | −30.7 dB | −79.5 dB |

One take per voice, and two different voices: the gap between them is not attributed to the reference.

**Other facts:**
- A Drama 3 no-reference take of the 49-word passage takes about 6 s (RTF about 0.28).
- 9 of the last 12 seeds were usable.
- Qwen3-TTS VoiceDesign, `mlx-community/Qwen3-TTS-12Hz-1.7B-VoiceDesign-bf16` @
  `7d3824abff87e49756bb0f83fb5411de75d160c4` (Apache-2.0), is downloaded with the owner's OK. The installed mlx-audio
  routes `generate(instruct=…)` to `generate_voice_design` for this model type.
- 128 GB of memory, with `memory_budget_gb = 96`.

## Approaches

The owner chose **C**, with both methods kept as tools:
- **A. Drama 3 seeds, sorted by measured pitch.**
- **B. Qwen descriptions.**
- **C. A first, then B to fill any group that comes up short.**

For the Qwen method, the owner asked whether 44.1 kHz is possible. Answer: Qwen makes the voice at 24 kHz, then Drama
3 re-reads the passage in that voice at 44.1 kHz, and Drama 3's take becomes the reference ("re-voicing").

**Rejected:**
- an audio super-resolution model (another download, and quality not shown);
- resampling the 24 kHz take (it adds no sound above 12 kHz).

## Design

### Service

- **Model.** `config/models.toml` `[models.qwen3-voicedesign]`:
  - `engine = "qwen"`, `variant = "voicedesign"`;
  - the pinned repo and revision above;
  - `pinned = false`, `preload = false`, `idle_unload_s = 300`;
  - `est_memory_gb` measured in the build (`lectern models` after a design call).

  No voice names it, so it is never offered for reading: it doesn't appear in `/v1/models` voices or the menu.
- **`QwenEngine.design(text: str, seed: int, instruct: str) -> np.ndarray`:**
  - `mx.random.seed(seed)`, then `model.generate(text=…, instruct=…, lang_code="english")` with the model's default
    sampling;
  - returns 24 kHz audio;
  - `_generate` keeps refusing the `voicedesign` variant for reading.
- **`POST /admin/design-voice`:**
  - takes an optional `instruct` (≤ 500 chars): required for a Qwen VoiceDesign model, refused for Drama 3;
  - allowed models are Drama 3 and Qwen VoiceDesign;
  - `text` keeps its 20–600 character limit (the passage is 290);
  - answers a WAV at the engine's rate, with `X-ATTS-Sample-Rate` (the existing headers are kept).
- **`POST /admin/revoice`:** `{model, candidate, ref_text, text, seed}`:
  - Drama 3 reads `text`, cloning the audio of `candidate`;
  - `candidate` is a file name matching `^[a-z0-9-]+\.wav$`, resolved inside the candidates folder only;
  - answers a 44.1 kHz WAV.
- **Local-only.** Both endpoints are local-only (403 `local_only` for a remote caller). The Studio's existing
  `local_only` check moves to a shared place in `app.py`'s reach *(my call)*.
- **Lane.** Both run on the batch lane at a priority ahead of Studio work, and wait out the hold-off after OpenReader
  requests: OpenReader always goes first (invariant 1).
  - `runtime.design_voice` and a new `runtime.revoice` take the lane.
  - A pytest checks that an interactive job queued behind design jobs runs first.
  - `bench/priority_test.py` is re-run after deploy, as CLAUDE.md asks for `runtime.py` changes.
  - The endpoints await the job for up to 1800 s; the CLI retries a timed-out seed once.

### `lectern voices` (CLI, `src/lectern/voices_cli.py`)

**Before any design run** the CLI checks `GET /studio/jobs`: if a Studio render or take is running or queued, it
refuses ("pause or wait for the Studio's work first") *(my call)*. That keeps design jobs from interleaving with a
job's LLM phase (invariant 2), and from waiting behind a render.

**Commands:**
- **`lectern voices design --method drama --count N [--first-seed S]`:**
  - no-reference Drama 3 takes of the reference passage (`voices/narrator.txt`);
  - a seed already in the candidates file is skipped.
- **`lectern voices design --method qwen (--describe "…" | --descriptions FILE) [--seeds K]`.** For each description
  and each seed:
  1. Qwen reads the passage (24 kHz), saved as `q<n>-src.wav`.
  2. Whisper must find it exact.
  3. Drama 3 re-voices it (`/admin/revoice`).
  4. The re-voiced take is checked and measured, and saved as `q<n>.wav`.

  If the re-voiced take fails, up to 3 Drama 3 seeds are tried, then the candidate is dropped and reported *(my
  call)*. `--no-revoice` keeps the 24 kHz take as the candidate (see the check below).
- **`lectern voices page`:** writes `voices/candidates/index.html`, a plain local page with:
  - three sections by measured pitch: *Lower pitch (often heard as male)*, *Middle (often heard as androgynous)*,
    *Higher (often heard as female)*;
  - for each candidate: a player, id, pitch, pace, method and description.

  The page says the groups are only a guide.
- **`lectern voices add ID --group male|female|non-binary [--label "…"]`:**
  - the owner names the group *(my call)*;
  - copies the candidate to `voices/designed/<ID>.wav` and `.txt` (0600; folder 0700);
  - appends `[voices.drama3-<ID>]` (`model = "drama3-bf16"`) to `config/voices.local.toml`;
  - prints the `lectern restart` reminder.

  The default label is `Drama 3 · <ID> (<group>)`.
- **`lectern voices list [--json]`:** the candidates with their measures.

**Checks and measures for every candidate:**
- Whisper (the Studio's pinned `asr_repo` @ `asr_revision`, loaded offline in the CLI process through the
  `studio/checks.py` wrapper) must give WER 0;
- 120–185 words per minute;
- peak below 0.999;
- loudness, silence %;
- median F0 (a numpy/scipy estimator over voiced frames);
- 12–16 kHz energy.

The seams the tests fake are `transcribe(audio, sr) -> str` and the HTTP client.

**Pitch bands:** below 150 Hz, 150–185, above 185, changeable by flags. Voice 2005 (heard as male) measures about
159 Hz: the bands are a guide, and the owner groups each voice when adding it.

### Storage *(my call)*

- **`voices/candidates/`:** git-ignored, 0700. It holds:
  - `candidates.json` (one record per id: method, seed, description, the measures, files, status);
  - `descriptions.toml`;
  - the WAVs.
- **Ids:** `d<seed>` for Drama 3 seeds and `q<n>` (n counts up) for Qwen voices. Ids never repeat, so voice ids
  `drama3-d3012` and `drama3-q0005` can't collide with `voices.toml` ones.
- **The first round's six unused usable takes** (`voices/drama3-candidates/seed2000–2004, 2011`) are imported as
  `d2000…` and measured again. That folder is otherwise left alone.
- **`config/voices.local.toml`:**
  - new and git-ignored;
  - its `[voices.*]` blocks add voices on this Mac, loaded after `voices.toml`; an id in both is an error;
  - separate from `local.toml`'s field overrides, which still work;
  - relative `ref_audio` paths resolve against the project root as today.
- **Which tree:** the `lectern` CLI and the service both use the installed working tree, the live checkout. Adds
  happen there after merge.

### Checking that re-voicing is worth it

- **Setup:** for 3 Qwen voices (the first three that pass), the same 2 fixed test texts are cloned with Drama 3 at 3
  fixed seeds from:
  - (a) the 24 kHz Qwen take;
  - (b) the re-voiced 44.1 kHz take.

  Only the reference differs.
- **Measured:** the 12–16 kHz energy and the median F0's drift from the Qwen source.
- **Rule:** re-voicing stays the default if, across the 18 takes per side, (b)'s mean 12–16 kHz energy is not more
  than 3 dB below (a)'s and its mean F0 drift is not more than 3 percentage points above. Otherwise `--no-revoice`
  becomes the default.
- **Where it's recorded:** `results/VOICE_DESIGN.md`, with the samples kept locally for the owner to listen to.

### The first batch (approach C)

1. Import the six old candidates, then `lectern voices design --method drama --count 150 --first-seed 3000`, about
   25 minutes.
2. `lectern voices page`.
3. Each pitch band should end with at least 16 usable candidates (a shortlist to pick 12 from). Qwen descriptions
   fill any band short of that, written for variety:
   - ages (twenties to sixties);
   - English accents (American, British, Irish, Scottish, Australian, Indian, South African and others);
   - timbres (warm, bright, husky, breathy, resonant);
   - paces.

   If a band is still short after 2 rounds of descriptions, report it and ask.
4. The owner listens and picks. `lectern voices add` keeps them; then `lectern restart`.

## Constraints

- **Pinned and offline:**
  - the new model is pinned;
  - Whisper is already cached at its pinned revision;
  - no other download.
- **Privacy:**
  - logs carry counts, seeds and ids, never text, descriptions or paths;
  - candidate files are 0600 in a 0700 folder.
- **Memory:** Qwen (about 5 GB, to be measured) and Drama 3 (77 GB) fit the 96 GB budget together. No Studio job runs
  meanwhile (the refusal above), so the LLM isn't loaded by Lectern. Qwen idles out after 300 s.
- **Tests are hermetic:**
  - the pitch estimator is tested on synthetic tones and on the tracked `voices/drama3-2008.wav` and
    `drama3-2009.wav` (about 215 Hz and 127 Hz per `voices/README.md`, within 5%);
  - the endpoints use fake engines;
  - the CLI uses a fake HTTP client and a fake `transcribe`;
  - `voices.local.toml` loading is tested in a temp config dir.
- **Docs:** `voices/README.md` (the new tool replaces the script recipe), `PROJECT.md` (the new module and files),
  and `docs/AUDIOBOOKS.md` (choosing voices).

## Left to the builder

- The F0 algorithm (YIN-style or autocorrelation), within the 5% accuracy above.
- The JSON field names.
- The page's look (plain, no scripts beyond the players).
- Whether `bench/design_voices.py` is kept as a thin wrapper or retired (the tool replaces it).
