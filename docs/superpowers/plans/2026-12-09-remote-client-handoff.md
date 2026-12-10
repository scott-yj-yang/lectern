# Remote client: where the work stopped (handoff, 2026-12-09 evening)

The owner paused this work to save quota. All four parts of the plan are built, reviewed and pushed. What's left is the final review, merging, and live checks with the MacBook.

- Spec: `docs/superpowers/specs/2026-12-09-remote-client-design.md`
- Plan: `docs/superpowers/plans/2026-12-09-remote-client.md` (Tasks 1–28, then the final review)
- Ledger (every ruling, deviation and deferred minor, task by task):
  - `.worktrees/remote-client/.superpowers/sdd/2026-12-09-remote-client/progress.md`. It is git-ignored and lives on disk in the worktree.
  - A copy sits in `~/Developer/ClaudeCode_PromptHistory/2026-12-08-1-render-queue-dashboard/remote-client-progress.md`.
  - Its "C6–C8" lines are the controller's open items.

## Where each part is

| Part | Plan tasks | Branch (pushed) | Head | PR | Verified by me in a clean checkout |
|---|---|---|---|---|---|
| 1. Remote key, auth, Tailscale Serve | 1–8 | `feature/remote-part1` | ba6bcff | #15 → master | pytest 578, swift 422/41 |
| 2. Streaming, sentence timings | 9–16 | `feature/remote-part2` | 2aaf874 | #16 → part1 | pytest 581, swift 461/45 |
| 3. Offline library | 17–24 | `feature/remote-part3` | 08bf25d | #17 → part2 | pytest 585, swift 568/53 |
| 4. Browse on Studio (on/off) | 25–28 | `feature/remote-part4` | faa6182 | none yet | the controller reports pytest 608 and swift 592/54; I haven't checked this myself |

`feature/remote-client` is the working branch. It equals `feature/remote-part4` plus this handoff note.

Every review ended clean, and every commit is the owner's with no attribution lines. The PRs stay open, unmerged, until the live checks pass.

## To do, in order

### 1. Verify Part 4 and open its PR (about 10 min)
- In a detached worktree at `origin/feature/remote-part4`, run:
  - `uv sync --extra dev --frozen --offline`
  - `uv run --offline pytest -q`
  - `swift test --package-path apps/Lectern`
- Check that `~/Library/Preferences` has no new `lectern-test-*` files.
- Run `git log origin/feature/remote-part3..HEAD --format='%B' | grep -iE 'co-authored|claude|anthropic'`. It must print nothing.
- Open the PR with base `feature/remote-part3`.

### 2. Final whole-branch review (master..`feature/remote-client`), then one fix wave
A fresh reviewer reads the whole branch. Then one implementer takes these, each with tests:
- **C6: stored chapters never re-queued for align.** The owner asked for sentence-level reading offline, so this gap matters.
  - The gap: a chapter already stored keeps paragraph timings forever. That happens when its align was given up after about an hour behind renders, or when it was downloaded while word timing was off.
  - The fix: when the Studio is reachable and word timing is on, re-check stored chapters whose timings are paragraph-level. Use the same one-at-a-time align follow-up, yielding to downloads.
- **C7: `changed_at` unbounded, in the future, or in milliseconds** can mark a record stale forever. Clamp or reject it on both the service and the app, with a test on each side.
- **C8: hypothesis, untested.** A repackage writes the chapter file before its package record, so a reading served in between pairs the old duration with new bytes, and the client can't tell.
  - Triage only. If a fix needs a contract field, propose it rather than build it: an audio version (size + mtime) or an ETag, which also closes Part 2's gap where a re-render with the same byte length goes unnoticed.
  - `feature/fast-packaging` (being merged now) rewrites `studio/pipelines.py` and `assemble.py`, so re-check C8 against it.
- **Deferred minors from the ledger.** Fix the cheap ones and list the rest. The notable ones:
  - Part 1 logs every auth refusal at WARNING.
  - A temp path shows up in the error for a broken PDF upload.
  - `uploads/` is never swept at startup.
  - Part 2 makes one extra GET of the reading per stream.
  - Task 25: the browse resolve-then-reopen gap (use O_NOFOLLOW/fstat streaming).
  - Task 27: the sheet shows no message when the connection drops mid-download; `browse_off` doesn't clear the pref; there is no preview guard on `downloadFromStudio`.

### 3. Merge (after `feature/fast-packaging` is in master)
- `feature/fast-packaging` merges first (PR in progress at the time of this note).
- Then bring master into the stack and expect conflicts in `studio/pipelines.py`, `api.py`, `PROJECT.md`, `docs/AUDIOBOOKS.md` and `results/app/`.
- Re-run both suites after each merge, then merge #15, #16, #17 and Part 4's PR in order. Both suites must be green each time.

### 4. Live checks on the Studio (through `https://<studio>.ts.net`, Tailscale Serve)
- **Auth:** the curl matrix of no key, wrong key, right key, a disallowed login, and local-only endpoints refused remotely.
- **Through Serve:** Range requests on chapter audio, and SSE events.
- **Files:** `brctl download` behavior for books in iCloud (unverified so far).
- **Browse on Studio:** off by default; turn it on, list, download.

### 5. Deploy and set up the MacBook (needs the owner at the MacBook)
- **On the Studio:**
  - Check `lectern studio jobs`. Restarting during a render needs the owner's OK; pause the render first and resume it afterwards.
  - Run `lectern restart`, `lectern doctor` and `lectern menubar`.
  - Create the key with `lectern remote-key`. Never print or paste the token into chat.
- **On the MacBook:**
  - Install with `lectern menubar --client`, or a package from `scripts/package-app.sh`.
  - Enter the server URL and key in Settings → Remote. The key is stored at `~/Library/Application Support/Lectern/remote.key`, 0600.
- **Then check, on the MacBook:**
  - streaming start time;
  - a drop mid-stream;
  - downloading a book;
  - Work Offline reading with sentence highlights;
  - offline status and tag changes syncing back.

## How the work was run
- The method is subagent-driven development: one controller agent, a fresh implementer and a fresh reviewer per task, and a ledger of rulings.
- To resume, start a fresh controller from this note plus the ledger. The old controller's context was large.
- Rules to keep:
  - Commits by the owner only, no attribution lines.
  - Tests hermetic: never the live service on :8000, LM Studio, real tokens or the real Apple Books folder.
  - Nothing may leak into `~/Library/Preferences`.
  - Logs carry no titles, paths, logins or keys.
  - No downloads; `uv ... --offline`.
