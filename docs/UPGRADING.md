# Upgrading from Academic TTS

Lectern was called **Academic TTS** until December 2026: package `academic_tts`, command `atts`,
app `~/Applications/Academic TTS.app`, launchd agents `local.academic-tts.*`, data in
`~/Library/Application Support/academic-tts`. A Mac set up under those names moves to the new ones
with one command, `lectern migrate`. (This page keeps the old names on purpose;
`scripts/rename_to_lectern.py` leaves it alone.)

## What keeps working

- **OpenReader needs no changes.** Same URL and port, same API key (the token moves with the data
  folder), and the model id `academic-tts` is still accepted; `/v1/models` lists `lectern` and
  `academic-tts`. New setups use `lectern`.
- **`atts` still works**: it is an alias of `lectern`, and `~/.local/bin/atts` stays.
- The Tailscale Serve route, the pinned model weights (`~/.cache/huggingface`), your audiobooks in
  `~/Audiobooks`, and every book, take and render job. A render that was waiting resumes by itself.
- `ATTS_CONFIG_DIR`, `ATTS_LOG_DIR` and `ATTS_ALLOW_NONLOCAL` are still read when the
  `LECTERN_*` name isn't set. Requests may still send `X-ATTS-Normalize` / `X-ATTS-No-Cache`, and
  responses still carry `x-atts-*` headers.

## Upgrade

The service runs from the repository's working tree, so the new code has to be checked out first.
Do it when nothing is rendering: the migration stops the service.

```bash
cd ~/Developer/tts
atts studio jobs                       # nothing running? Otherwise pause it in the Studio (Rendering)
git switch master && git pull          # or the branch with the rename
uv sync --frozen --extra dev           # installs the lectern package; `atts` now runs Lectern too
.venv/bin/lectern migrate --dry-run    # read the plan; changes nothing
.venv/bin/lectern migrate              # do it (prints each step)
lectern doctor
```

Between `git switch` and `lectern migrate` the old service keeps running the code it already
loaded; don't restart it in between (`academic_tts` no longer exists on disk). If it was
restarted anyway, `lectern migrate` still works: it only needs the old agents' labels.

`lectern install` runs the migration too when it finds the old names. The migration refuses while
a render, take or calibration is running or waiting to run; pause it (or pause the queue) and run
it again, or use `lectern migrate --force`: the service saves the job's state as it stops, a
render resumes after the move, and a take waits for you to resume it.

## What `lectern migrate` does

Each step prints one line; `--dry-run` prints what it would do. Running it again does only what is
left, and on a migrated Mac it says there is nothing to migrate.

| Step | What |
|---|---|
| check | refuses while a job runs or waits to run; stops if `~/Library/Application Support/lectern` already exists and isn't empty (it never merges two data folders) |
| stop | boots out `local.academic-tts.gateway` and `local.academic-tts.menubar` (and any other `local.academic-tts.*` agent), waits until the service has exited, removes their plists, quits copies of the old app you opened by hand |
| data | renames `~/Library/Application Support/academic-tts` to `…/lectern` (token, Studio data, 8-bit Drama 3: one rename, nothing copied, permissions kept) and leaves a symlink at the old path |
| paths | rewrites absolute paths into the old folder stored in the Studio's JSON and in `config/local.toml` (atomic writes, 0600 kept) |
| logs | `~/Library/Logs/academic-tts` → `~/Library/Logs/lectern`; `academic-tts.log*` → `lectern.log*` |
| cache | `~/Library/Caches/academic-tts` → `~/Library/Caches/lectern` (OpenReader's clips stay cached) |
| settings | copies the app's preferences (window sizes, service URL) from `local.academic-tts.app` to `local.lectern.app` if the new domain is empty |
| command | links `~/.local/bin/lectern` next to `~/.local/bin/atts`; removes `.venv/bin/academic-tts` and `academic-tts-menu` (the copies of python the old agents ran) |
| install | installs `local.lectern.gateway` and `local.lectern.menubar` and builds `~/Applications/Lectern.app`, as `lectern install` does |
| app | moves `~/Applications/Academic TTS.app` to the Trash (never deletes it; empty the Trash yourself) |
| verify | waits for `/health` and checks that `/v1/models` lists `lectern` and `academic-tts` |

## Check OpenReader afterwards

On the Mac, without printing the token:

```bash
printf 'Authorization: Bearer %s\n' "$(cat ~/Library/Application\ Support/lectern/api.token)" |
  curl -s -H @- http://127.0.0.1:8000/v1/models        # → "lectern" and "academic-tts"
```

Then in Zotero (on this Mac and on another device over Tailscale): OpenReader → *Test
connection*, and read a sentence aloud.

## Left behind on purpose

- `~/Library/Application Support/academic-tts` is a symlink to `lectern` for one release, for
  anything that still has the old path. Remove it later with `rm ~/Library/Application\ Support/academic-tts`
  (`rm` on the link removes only the link).
- The old preferences domain (`defaults delete local.academic-tts.app` when you no longer need it)
  and `~/Library/Preferences/AcademicTTS.plist` (written by development runs of the old binary).
- `~/.local/bin/atts`.

## Rolling back

The old code is the commit before the rename (`git log --oneline -- scripts/rename_to_lectern.py`).
To go back: `lectern uninstall`, check out that commit, `uv sync --frozen --extra dev`, replace the
symlink with the folder (`rm ~/Library/Application\ Support/academic-tts && mv ~/Library/Application\ Support/lectern ~/Library/Application\ Support/academic-tts`),
move the logs and cache back likewise, then `atts install`. Put the old app back from the Trash
or rebuild it with `atts menubar`.
