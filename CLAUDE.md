# CLAUDE.md — Lectern

Rules for code agents working in this repository. Start with **[PROJECT.md](PROJECT.md)**: the
map of the code, the data that flows through it, and where state lives on the Mac.

Lectern = a local TTS service (Python, FastAPI, MLX; package `lectern`, CLI `lectern`) + a SwiftUI
menu bar app with the Audiobook Studio (`apps/Lectern`). It runs on one Apple Silicon Mac and
serves Zotero/OpenReader live while rendering audiobooks in the background.
<!-- lectern-rename: off -->
Until December 2026 it was called Academic TTS (`academic_tts`, `atts`, `apps/AcademicTTS`); see
*Names* below.
<!-- lectern-rename: on -->

## Commands

```bash
uv sync --extra dev                       # environment (.venv at the repo root; never pip into system Python)
scripts/test-service.sh                   # service tests: hermetic, fakes for every model; 4 processes, ~30 s
uv run pytest -q                          # the same tests in one process
swift test --package-path apps/Lectern    # app tests
swift build --package-path apps/Lectern   # debug build of the app
apps/Lectern/.build/debug/Lectern --demo --snapshot DIR   # PNGs of every screen with demo data
```

On the machine where Lectern is installed (`lectern` on PATH):

```bash
lectern restart        # the launchd service runs from this working tree: code changes go live only after this
lectern menubar        # rebuild + reinstall ~/Applications/Lectern.app (quits other copies)
lectern studio jobs    # check nothing is rendering before you restart anything
lectern doctor
lectern migrate --dry-run   # a Mac still on the old names: what the migration would do (docs/UPGRADING.md)
```

## Invariants — do not break these

1. **Zotero first.** OpenReader requests run on the runtime's interactive lane and always go before
   Studio work; batch work yields between audio frames (`runtime.preempt_requested`) and waits for
   the hold-off after the last interactive request. Measured in `results/PRIORITY.md` — re-run
   `bench/priority_test.py` if you touch `runtime.py` or `studio/jobs.py`.
2. **One big model at a time.** The LLM (LM Studio, ~30 GB) and Drama 3 BF16 (~77 GB) are never
   resident together; the Studio only ever loads/unloads the LM Studio instance `atts-enricher`.
3. **The book's words never change.** Cues are offsets over unchanged text (`studio/cues.py`); the
   LLM returns edits that are applied and verified deterministically. Takes report `fidelity_ok`.
4. **Privacy.** Logs never contain text (hashes only). `/studio/*` is local, or remote through
   Tailscale Serve from an allowed login with the remote key; endpoints that take or change Studio
   paths stay local-only. The Studio writes only under `$HOME`. Private files are 0600, dirs 0700.
   Never commit `config/local.toml`, tokens, personal voice recordings, books or audio outputs.
5. **Pinned and offline.** Model weights are pinned by revision (`config/models.toml`, `[studio]`
   `*_revision`) and loaded with `HF_HUB_OFFLINE=1`. New downloads need the owner's OK.
6. **Resumable jobs.** Job steps have stable keys; a finished key is never redone. Keep new steps
   idempotent and never make a failure terminal when a resume could continue it.
7. **`studio/synth.py` mirrors mlx-audio 0.6.9's Drama 3 `Model.generate`** (plus preemption,
   history and sentence pauses). Re-verify it whenever mlx-audio is upgraded.

## How to work

- **Branch per change** (`feature/…`, `fix/…`, `docs/…`) off `master`; never commit straight to
  `master`. Merge only with both test suites green; push branches to `origin` as you go.
- **Test first.** Write the failing test, watch it fail, implement, watch it pass. Service tests use
  the fakes in `tests/conftest.py` and `tests/studio/test_pipelines.py`; app logic lives in testable
  types in `LecternKit` with Swift Testing tests and JSON fixtures in `Tests/…/Fixtures`.
- **Change the contract on both sides.** A new or changed `/studio` field needs: the Python side +
  a pytest API test, the Swift model (lenient decoding — old data lacks new fields) + a decoding
  test with a fixture, and a line in the relevant design doc / `docs/AUDIOBOOKS.md`.
- **Evidence over assertion.** Claims about speed, quality or cause need a measurement (scripts in
  `bench/`, results in `results/`). If two runs differ in more than one factor, call it a hypothesis.
- **Docs move with the code:** user-facing behavior → `docs/AUDIOBOOKS.md` / `README.md`; design
  decisions → `docs/superpowers/specs/`; layout changes → `PROJECT.md`.
- **Screenshots:** regenerate with `--demo --snapshot`, keep the current set in `results/app/`,
  move superseded ones to `results/app/_archive/` (never delete), then `scripts/readme-images.sh`.
- **Commits** are authored by the repository owner only: no `Co-Authored-By` lines or other AI
  attribution in commit messages.
<!-- lectern-rename: off -->
- **Names.** Everything is Lectern. The old names (Academic TTS, `academic-tts`, `academic_tts`,
  `AcademicTTS`, `atts`) appear only where they must: `src/lectern/legacy.py` (the model-id alias
  `academic-tts`, the `ATTS_*` variables, the old layout), `src/lectern/migrate.py`, their tests,
  `docs/UPGRADING.md`, dated specs and `results/`. Kept as is on purpose: the `x-atts-*` HTTP headers
  (wire contract) and the LM Studio instance `atts-enricher`. A branch started before the rename:
  run `scripts/rename_to_lectern.py` on it, commit, merge the rename; `--check` must then find nothing.
<!-- lectern-rename: on -->

## Gotchas

- SourceKit in editors reports "No such module 'Testing'" and missing types in test files —
  noise; `swift test` is the truth.
- Window snapshots can't draw the sidebar: it comes out black (glass).
- LM Studio returns JSON-schema output in `reasoning_content` when thinking can't be disabled
  (`studio/llm.py` reads whichever field is filled).
- Whisper invents text on the zero padding past a clip's end: `checks.transcript_from_segments`
  drops segments that start at the end.
- Killing the `lms load` CLI does not abort the server-side load.
- The menu bar label must be a template **image** (`MenuBarIcon`); a SwiftUI `Text` with inline
  symbols renders as an empty attachment character in the status bar.
