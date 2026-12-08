# Rename everything to Lectern, and migrate the installed data

Status: approved by Scott 2026-12-08 ("Everything, with migration"; "Yes, build it"). Built last,
on top of the Reader and the passage picker, so it covers their code.

## Why
The repository and the project are Lectern; the app, the command, the services and the folders
still say Academic TTS / academic-tts / atts. Scott wants one name everywhere.

## Goals
- Product name **Lectern** everywhere a person sees it: `~/Applications/Lectern.app` (Finder,
  Dock, ⌘-Tab, About), menu bar panel and tooltips, window titles, notifications, FastAPI title,
  CLI help, docs, README, screenshots.
- Internal names: Python package `academic_tts` → `lectern` (`src/lectern`), distribution
  `lectern`; command `lectern` (keep `atts` as an alias so scripts and habits keep working);
  Swift package `apps/AcademicTTS` → `apps/Lectern`, targets `Lectern`, `LecternKit`,
  `LecternKitTests`; bundle id `local.academic-tts.app` → `local.lectern.app`, executable
  `Lectern`; launchd labels `local.academic-tts.*` → `local.lectern.*`; data
  `~/Library/Application Support/academic-tts` → `…/lectern`; logs and config file names likewise
  (inventory every `academic-tts`, `academic_tts`, `AcademicTTS`, `ACADEMIC_TTS`, `atts`).
- **Migration** `lectern migrate` (also run by `lectern install`, idempotent, `--dry-run` prints
  the plan): refuses while a render or take is running (unless `--force`); stops and removes the
  old launchd agents; moves the data folder (stops if the new one already exists), logs and config;
  rewrites stored absolute paths that contain the old folder (inventory the JSON first) and leaves a
  symlink at the old data path for one release; copies the app's preferences from the old defaults
  domain to the new one; moves the old `Academic TTS.app` to the Trash (never deletes); installs
  and starts the new agents and app; checks the service answers. Private files stay 0600, dirs 0700.

## Must keep working (anti-goals: breaking these is a failure even if the rename is complete)
- OpenReader on Scott's Macs: same URL, same token (moves with the data folder), and the model id
  `academic-tts` must still be accepted (list `lectern` and keep `academic-tts` as an alias).
- Tailscale serve (same port), Zotero-first priority, pinned offline models (HF cache untouched),
  in-flight and finished jobs (jobs resume after migration), `~/Audiobooks` outputs.

## Non-goals
Renaming the repo folder `~/Developer/tts` or the GitHub repo (already `lectern`).

## Design notes
- Do the code rename as one scripted, reviewable commit (git mv + rewrite), then migration code
  and tests in separate commits. Tests: migration against a fake HOME (old layout → new layout,
  idempotent second run, refuses with a running job, dry run changes nothing, symlink, defaults).
- Both test suites green; regenerate screenshots (old ones to `results/app/_archive/`).
- Deploying runs the migration on Scott's Mac: it stops the service, so it needs his explicit OK
  and no render running.

## Left to the builder
Exact migration order and messages, the alias mechanism for `atts`, how defaults are copied.

## As built (2026-12-08, branch `feature/rename-lectern`)
- Commits: the script (`scripts/rename_to_lectern.py`), exactly its output, then hand fixes,
  the compatibility layer, the migration, docs. The script is rule-based and idempotent (`--check`),
  so branches started on the old names are renamed by running it, committing, and merging.
- Kept on purpose: `x-atts-*` / `X-ATTS-*` HTTP headers (clients may send `X-ATTS-Normalize`),
  the LM Studio instance `atts-enricher` (renaming it would orphan a loaded instance next to
  Drama 3), `results/`, `_archive/` and the dated specs and plans.
- Every remaining old name lives in `src/lectern/legacy.py` (model-id alias `academic-tts`, the
  `ATTS_*` environment names, the old layout); `migrate.py` and the tests use it.
- `atts` is a second console script of the same CLI. The service's process is
  `.venv/bin/lectern-service` (`lectern` is the CLI in the same folder).
- Migration order: check → stop (wait for the old service to exit; never move data under it) →
  data (one rename + symlink) → stored paths → logs → cache → preferences → `~/.local/bin/lectern` →
  install → old app to the Trash (after the install, so a failed build leaves the old app) → verify.
  Exit codes: 0 done or nothing to do, 1 a step failed (run again to continue), 2 both data folders
  exist, 3 refused (a job is running or waiting to run).
- The new service refuses to start while the old data folder exists and the new one doesn't, so it
  can never create a second data folder with a fresh API token before the migration.
- Inventory of Scott's Mac (read-only, 2026-12-08): agents `local.academic-tts.gateway` and
  `.menubar`; data folder with `api.token`, `models/` (8-bit Drama 3) and `studio/` — its JSON stores
  no absolute paths into the data folder (outputs point at `~/Audiobooks`; take audio is a
  `/studio/...` URL), so the paths step is a safety net; logs in `~/Library/Logs/academic-tts`;
  cache in `~/Library/Caches/academic-tts` (audio, OpenReader source); preferences
  `local.academic-tts.app` (window frames only); `~/.local/bin/atts`; `config/local.toml` has no
  old paths; nothing in `~/.config`.
