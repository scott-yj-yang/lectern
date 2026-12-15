# More narrator voices, by two methods: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `lectern voices design|import|list|page|add` makes, checks, measures and keeps new 44.1 kHz Drama 3
reference voices, either from Drama 3 seeds or from Qwen3-TTS VoiceDesign descriptions re-voiced through Drama 3.

**Architecture:**
- The service gains a Qwen VoiceDesign `design` method, an `instruct` on `/admin/design-voice`, and a local-only
  `/admin/revoice` (Drama 3 cloning a candidate). Both run on the batch lane.
- A new pure module `voicelab.py` measures audio: F0, band energy, pace.
- `voices_cli.py` drives the service over HTTP, checks every take with the Studio's pinned Whisper, keeps a candidates
  file, writes a listening page, and adds picks to a git-ignored `config/voices.local.toml`.

**Tech Stack:** Python 3.12, FastAPI, numpy/scipy, mlx-audio 0.6.9 (Drama 3, Qwen3-TTS VoiceDesign), pytest.

**Spec:** `docs/superpowers/specs/2026-12-15-voice-design-design.md`

## Global Constraints

- **Models:** Qwen model `mlx-community/Qwen3-TTS-12Hz-1.7B-VoiceDesign-bf16` @
  `7d3824abff87e49756bb0f83fb5411de75d160c4`, key `qwen3-voicedesign`, engine `qwen`, variant `voicedesign`. No other
  download.
- **Endpoints:** both design endpoints are local-only (403 `local_only`) and run on the batch lane at `priority=-1`.
  The existing `X-ATTS-*` headers are kept.
- **Checks:** usable = WER 0, 120 ≤ wpm ≤ 185, peak < 0.999. Pitch bands: < 150 Hz lower, 150–185 middle, > 185 higher.
- **Ids:** `d<seed>` for Drama 3 seeds, `q<n>` (4 digits) for Qwen. Voice ids are `drama3-<id>`.
- **Files and permissions:** candidates in `[studio] voice_candidates_dir` (default `voices/candidates`, resolved
  against the project root), kept voices in `voices/designed/`. Folders 0700, files 0600.
- **Privacy:** logs carry seeds, ids and counts only, never text, descriptions or paths.
- **Commits:** by the owner only, with no AI attribution.

## Review Focus

1. The test `settings` fixture copies `config/` and would carry a live checkout's git-ignored `voices.local.toml`
   into every test. → Task 2 `test_the_test_config_never_carries_a_local_voice_list`.
2. A remote caller, or a path-like `candidate`, at `/admin/revoice`: refused before any disk access (403 / 400). →
   Task 3 `test_revoice_refuses_remote_callers_and_paths`.
3. A second `design --method drama` run over overlapping seeds neither duplicates nor overwrites candidates, and a
   run stopped midway leaves a valid `candidates.json`. → Task 4
   `test_a_second_run_skips_seeds_it_already_has` and `test_the_candidates_file_is_saved_after_each_take`.
4. `voices add` for an id already added, or for a candidate that failed its checks, is refused, and
   `voices.local.toml` is unchanged. → Task 5 `test_add_refuses_twice_and_refuses_unusable`.
5. A Studio job running or queued stops `voices design` before any generation; an unreachable service gives a plain
   error. → Task 4 `test_design_refuses_while_the_studio_works`.

---

### Task 1: Audio measures (`voicelab.py`)

**Files:**
- Create: `src/lectern/voicelab.py`
- Test: `tests/test_voicelab.py`

**Interfaces:**
- Produces:
  - `median_f0(audio: np.ndarray, sr: int) -> float | None`
  - `band_energy_db(audio, sr, lo: float, hi: float) -> float`: energy in [lo, hi) relative to the total, in dB;
    −200 when there is none
  - `pitch_band(f0: float | None, low: float = 150, high: float = 185) -> str`: `"lower" | "middle" | "higher" |
    "unknown"`
  - `measure(audio, sr, text: str, transcript: str) -> dict` with keys `seconds, wpm, rms_dbfs, peak, silence_pct,
    wer, f0_hz, hf_12_16_db, usable`. `wer` comes from `studio.checks.word_error_rate`.

- [ ] **Step 1: Write the failing tests:**
  - `test_f0_of_pure_and_harmonic_tones`: 120 Hz and 220 Hz sines, and a 140 Hz tone with harmonics, at 44.1 kHz and
    24 kHz, each within 2%; silence gives `None`.
  - `test_f0_of_the_tracked_voices`: `voices/drama3-2008.wav` ≈ 215 Hz and `voices/drama3-2009.wav` ≈ 127 Hz, within
    5% (`voices/README.md`).
  - `test_band_energy`: a 13 kHz tone at 44.1 kHz has its 12–16 kHz band above −1 dB; the same in a 24 kHz signal
    gives −200.
  - `test_pitch_bands`: 149 → `lower`, 150 → `middle`, 185 → `middle`, 186 → `higher`, `None` → `unknown`.
  - `test_measure_usable_rule`: the right text at 150 wpm is usable; one wrong word, or 100 wpm, or a clipped peak,
    is not.
- [ ] **Step 2: Watch them fail.** `uv run --offline pytest -q tests/test_voicelab.py` fails with
  ModuleNotFoundError.
- [ ] **Step 3: Implement.**
  - F0 is YIN-style:
    - 40 ms frames, 10 ms hop;
    - voiced frames only, kept where the frame energy is within 30 dB of the loudest;
    - search 60–400 Hz;
    - median over the voiced frames.
  - Band energy comes from one rFFT.
  - Silence, loudness and peak are computed as in `bench/design_voices.py`.
- [ ] **Step 4: Watch them pass.**
- [ ] **Step 5: Commit** "Voices: pitch, band energy and pace measures".

### Task 2: Config and the Qwen design method

**Files:**
- Modify:
  - `src/lectern/config.py`: load `voices.local.toml`; `[studio] voice_candidates_dir` default
  - `config/models.toml`: `[models.qwen3-voicedesign]`
  - `src/lectern/engines.py`: `QwenEngine.design`, and `Drama3Engine.design`/`clone`
  - `.gitignore`: `config/voices.local.toml`
  - `tests/conftest.py`: the fixture ignores `voices.local.toml`; `FakeEngine.design(text, seed, instruct=None)` and
    `FakeEngine.clone`
- Test: `tests/test_voice_config.py`

**Interfaces:**
- Produces:
  - `QwenEngine.design(text: str, seed: int, instruct: str | None = None) -> np.ndarray` (24 kHz)
  - `Drama3Engine.design(text, seed, instruct=None)`: raises `ValueError` if `instruct` is given
  - `Drama3Engine.clone(text: str, ref_audio: Path, ref_text: str, seed: int) -> np.ndarray` (44.1 kHz)
  - `load_settings` reads `<config>/voices.local.toml` after `voices.toml`

- [ ] **Step 1: Write the failing tests:**
  - `test_a_local_voice_list_adds_voices`: in a temp config dir, a `voices.local.toml` with `[voices.drama3-d3001]`
    gives that voice, with `ref_audio` resolved against the project root.
  - `test_a_voice_in_both_lists_is_an_error`: the same id in both raises `ValueError`.
  - `test_no_local_voice_list_is_fine`.
  - `test_the_test_config_never_carries_a_local_voice_list`: `settings.voices` has exactly the ids in
    `config/voices.toml`.
  - `test_the_voicedesign_model_is_registered_and_offers_no_voice`: the model key is present, with engine `qwen`,
    variant `voicedesign` and the pinned revision; no voice names it.
  - `test_qwen_design_passes_instruct_and_seeds`: with a fake mlx model whose `generate` records its kwargs and yields
    one result, `design("…", 7, "A calm voice")` calls `generate` with `instruct="A calm voice"` and
    `lang_code="english"`, after `mx.random.seed(7)`.
  - `test_qwen_design_needs_instruct`: no `instruct` gives `ValueError`.
  - `test_qwen_voicedesign_never_reads`: `_generate` with a voice raises.
  - `test_drama_design_refuses_instruct`.
- [ ] **Step 2: Watch them fail.**
- [ ] **Step 3: Implement.**
  - `Drama3Engine.clone` builds a throwaway `VoiceSpec(id="revoice", model=self.spec.key, label="revoice",
    ref_audio=…, ref_text=…)`, seeds `mx.random`, and returns `self.synthesize(text, spec)`.
  - Its reference cache keeps one entry per path, as today.
- [ ] **Step 4: Watch them pass.** Then run the whole suite, `uv run --offline pytest -q`, and expect it all green.
- [ ] **Step 5: Commit** "Voices: Qwen VoiceDesign model, design and clone methods, a local voice list".

### Task 3: Design endpoints on the batch lane

**Files:**
- Modify:
  - `src/lectern/runtime.py`: `design_voice(key, text, seed, instruct=None)` and a new `revoice(key, ref_audio,
    ref_text, text, seed)`, both `lane="batch", priority=-1`
  - `src/lectern/app.py`: `DesignRequest.instruct`, `RevoiceRequest`, a `local_only` dependency, `/admin/revoice`,
    the timeout raised to 1800 s
- Test: `tests/test_api.py`, `tests/test_runtime_lanes.py`

**Interfaces:**
- Consumes: Task 2's engine methods.
- Produces:
  - `POST /admin/design-voice {text, seed, model, instruct?}`, answering a WAV at the engine's rate with
    `X-ATTS-Sample-Rate`
  - `POST /admin/revoice {model, candidate, ref_text, text, seed}`, answering a 44.1 kHz WAV

- [ ] **Step 1: Write the failing tests:**
  - `test_design_voice_with_a_description`:
    - `model="qwen3-voicedesign"` with `instruct` gives 200 and `X-ATTS-Sample-Rate: 24000`;
    - without `instruct` gives 400;
    - Drama 3 with `instruct` gives 400;
    - an `instruct` over 500 characters gives 422 (pydantic);
    - the existing `test_design_voice_returns_wav` still passes.
  - `test_revoice_clones_a_candidate`: a WAV written to the tmp `voice_candidates_dir` gives 200 and
    `X-ATTS-Sample-Rate: 44100`; the fake's clone call got that path and `ref_text`.
  - `test_revoice_refuses_remote_callers_and_paths`:
    - `remote_headers()` gives 403 `local_only`, for revoice and for design-voice;
    - `candidate` set to `../x.wav`, `a/b.wav`, `X.WAV` or `x.mp3` gives 400;
    - a missing candidate gives 404.
  - `test_design_jobs_wait_for_interactive_work` (runtime lanes): a design job queued before an interactive job
    starts after it.
- [ ] **Step 2: Watch them fail.**
- [ ] **Step 3: Implement.**
  - `local_only` follows the Studio's: `is_remote(request.headers)` → `log_refusal(True, 403, "local_only")` → 403.
    It runs as the first dependency, before the body touches disk.
  - The candidate name must match `^[a-z0-9-]+\.wav$`, and its path is resolved under `voice_candidates_dir`.
- [ ] **Step 4: Watch them pass**, then the whole suite.
- [ ] **Step 5: Commit** "Voices: description design and re-voicing endpoints, local-only, on the batch lane".

### Task 4: `lectern voices design`, `import` and `list`

**Files:**
- Create: `src/lectern/voices_cli.py`
- Modify: `src/lectern/cli.py` (a `voices` sub-parser and dispatch)
- Test: `tests/test_voices_cli.py`

**Interfaces:**
- Consumes: Task 1's `measure` and `pitch_band`; Task 3's endpoints.
- Produces:
  - `CandidateStore(folder: Path)`, with `.records: dict[str, dict]`, `.has_seed(seed)`, `.next_qwen_id() -> str`,
    `.save()` (atomic, 0600) and `.wav(id) -> Path`
  - `Service`, a protocol: `post_wav(path, body) -> tuple[bytes, int]`, `get_json(path) -> dict`
  - `studio_busy(service) -> bool`
  - `design_drama(service, store, transcribe, text, seeds) -> list[str]`
  - `design_qwen(service, store, transcribe, text, descriptions: list[str], seeds_per: int, revoice: bool = True) ->
    list[str]`
  - `import_old(store, transcribe, folder) -> list[str]`
  - `transcribe` is `(audio, sr) -> str`

- [ ] **Step 1: Write the failing tests** (a fake service with recorded calls that answers sine WAVs at 44.1 kHz or 24
  kHz, and a fake `transcribe` returning the passage or a wrong one):
  - `test_design_drama_records_measured_candidates`:
    - 3 seeds give `d3000`–`d3002`, each with `f0_hz`, `band` and `usable`;
    - files are 0600 in a 0700 folder.
  - `test_unusable_takes_are_kept_as_rejected`: a wrong transcript gives `usable` false and `status` `rejected`.
  - `test_a_second_run_skips_seeds_it_already_has`: seeds 3000–3004 after 3000–3002 make 2 calls.
  - `test_the_candidates_file_is_saved_after_each_take`: the service raises on the 2nd seed, and the file still
    holds `d3000`.
  - `test_design_qwen_revoices_and_retries`:
    - the Qwen take passes, the first re-voice fails WER and the second passes;
    - the record holds `q0001` with `source` `q0001-src.wav`, `revoice_seed` = the 2nd seed, and 24 kHz → 44.1 kHz;
    - after 3 failures it is dropped with `status` `revoice_failed`.
  - `test_no_revoice_keeps_the_qwen_take`.
  - `test_design_refuses_while_the_studio_works`: `/studio/jobs` with a running render → `design` returns exit 1
    with "pause or wait", and no `post_wav` call is made.
  - `test_import_old_measures_the_first_rounds_takes`: `seed2000.wav` becomes `d2000`, and `rejected-*` files are
    skipped.
  - `test_list_json`.
- [ ] **Step 2: Watch them fail.**
- [ ] **Step 3: Implement.**
  - The real service uses httpx with the token from `settings.token_file`.
  - The real `transcribe` is `studio.checks.Checker(asr_repo, asr_revision).transcribe`, with `HF_HUB_OFFLINE=1`.
  - The CLI prints one line per take (id, f0, band, usable). Logs get counts only.
- [ ] **Step 4: Watch them pass**, then the whole suite.
- [ ] **Step 5: Commit** "Voices: lectern voices design, import and list".

### Task 5: `lectern voices page` and `add`, and docs

**Files:**
- Modify: `src/lectern/voices_cli.py`, `src/lectern/cli.py`
- Modify:
  - `voices/README.md` (the new tool replaces the script recipe);
  - `PROJECT.md` (`voicelab.py`, `voices_cli.py`, `voices/candidates/`, `voices/designed/`, `voices.local.toml`);
  - `docs/AUDIOBOOKS.md` (more voices);
  - `bench/design_voices.py`: retired; its docstring points to `lectern voices`.
- Test: `tests/test_voices_cli.py`

**Interfaces:**
- Produces:
  - `render_page(store) -> str`
  - `add_voice(store, id, group, label, designed_dir, local_toml) -> str`, which returns the voice id

- [ ] **Step 1: Write the failing tests:**
  - `test_page_groups_by_pitch_band`:
    - three sections in the order lower, middle, higher, each candidate's `<audio src>` relative to the page, and
      rejected ones absent;
    - the text says the groups are a guide;
    - a description containing `<script>` is escaped.
  - `test_add_copies_and_appends_a_voice`:
    - `voices/designed/d3001.wav` and `.txt` are 0600;
    - `voices.local.toml` gets `[voices.drama3-d3001]` with `model = "drama3-bf16"` and the label
      `Drama 3 · d3001 (female)`;
    - `load_settings` on that config dir offers it.
  - `test_add_refuses_twice_and_refuses_unusable`.
- [ ] **Step 2: Watch them fail.**
- [ ] **Step 3: Implement.** Docs as listed.
- [ ] **Step 4: Watch them pass**, then the whole suite and `scripts/rename_to_lectern.py --check`.
- [ ] **Step 5: Commit** "Voices: listening page and adding voices; docs".

---

## After the merge (owner's OK for merge and restart)

These steps are not code tasks; they run on the live service.

1. `lectern studio jobs` must show nothing running. Then `lectern restart`.
2. `bench/priority_test.py`: OpenReader latency with design jobs queued, recorded in `results/PRIORITY.md`.
3. `lectern voices import voices/drama3-candidates`, then `lectern voices design --method drama --count 150
   --first-seed 3000`.
4. Measure `est_memory_gb` for Qwen (`lectern models` after the first Qwen design), and set it in `models.toml`
   through a small follow-up change.
5. **The re-voicing check** (spec): 3 Qwen voices × 2 texts × 3 seeds × (a)/(b), results in
   `results/VOICE_DESIGN.md`, and the default set by the rule.
6. Qwen descriptions fill each band to 16 usable candidates.
7. `lectern voices page`; the owner listens and adds.
