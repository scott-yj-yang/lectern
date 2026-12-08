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
