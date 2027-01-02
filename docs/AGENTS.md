# Driving Lectern from an AI agent

A short guide for an LLM (or a script) that manages the Audiobook Studio in batch: many books, many
chapters, many jobs. Two ways in, with the same operations behind both (`src/lectern/control.py`):

* **The CLI with `--json`**: `lectern studio … --json` prints one JSON document on stdout; progress
  lines go to stderr. Use it from a shell tool.
* **The MCP server**: `lectern mcp` speaks MCP over stdin/stdout; its tools are listed below.

Design and the full field lists: [superpowers/specs/2026-12-08-agent-cli-design.md](superpowers/specs/2026-12-08-agent-cli-design.md).
For people, the same commands print readable tables: [AUDIOBOOKS.md](AUDIOBOOKS.md#command-line-and-automation).

## Ground rules

* **Everything stays on this Mac.** The CLI and the MCP server talk to the local service
  (`127.0.0.1:8000`) with the token in `~/Library/Application Support/lectern/api.token`; neither ever
  prints it, and you never need it.
* **Results never contain the book's text**: only ids, titles, counts, states, numbers and paths.
  The one exception is the transcripts export, which writes text to the file the user names (0600):
  keep that file private and don't paste its contents into a conversation.
* **Renders are slow and polite.** One job runs at a time and a chapter takes tens of minutes;
  reading in Zotero always goes first, so a job may sit in `waiting`. Don't poll faster than every
  few seconds. Never run `lectern restart` (or anything that restarts the service) while a job runs:
  check `lectern studio jobs --status unfinished` first, and ask the user.
* **Destructive steps need the user.** `delete` and `cancel` ask for confirmation (`--yes` skips it);
  the MCP tools `lectern_delete` and `lectern_cancel_jobs` do nothing without `confirm: true`, and
  without it they tell you what they would do. Show that to the user before confirming.

## Names

| | Looks like | From |
|---|---|---|
| book | `b_1a2b3c4d` | `books` |
| section | `s01`, `s02`, … (book order) | `sections BOOK` |
| job | `j_20261208_101500_ab12` | `render`, `jobs` |
| take (a short sample) | `t_1a2b3c4d_003` | `takes BOOK` |

Section selections take ids, ranges in book order and comma lists: `s03-s07,s09`.

A section's `state`: `rendering`, `queued`, `paused` (in an unfinished render), `failed` (its last
render failed), `excluded`, `missing` (its rendered file is gone), `not_rendered`, `issues`
(rendered, but paragraphs failed the speech check), `rendered`. `todo` = included, never rendered and
in no unfinished render (the app's *still to do*); `attention` = failed, missing or issues.

Job `status`: `queued`, `running`, `waiting` (for Zotero), `paused`, `done`, `failed`, `cancelled`.

## Exit status (CLI)

0 ok · 1 refused or failed (`{"error": {"message": …}}` with `--json`; for several items, the result
lists what `failed`) · 2 usage · 124 `wait` timed out.

## Recipes

**Render what is still to do in every book**

```bash
lectern studio render $(lectern studio books --json | jq -r '.books[] | select(.todo > 0) | .id') --json
```

MCP: `lectern_list_books`, then `lectern_render {"books": [ids with todo > 0]}`. All
books are checked before anything is queued; books with nothing left come back under `skipped` (exit 0).

Each book is rendered in its own style, as in the app: its newest render's, else its newest favorite take's, else the
default one (the default voice, expressiveness 35, no direction). `--voice`, `--expr` and `--direction` change only what
they name in that style; `--from-take T` starts from that take's instead. Each job in the answer has its `style`:
`{voice, expressiveness, direction, source: last_render | take | default, id: the job or take it is from, changed: [what
you changed]}`.

**Render finished sections again** (ask the user first: the new files replace the old ones)

```bash
lectern studio render BOOK --again --expr 50     # all included ones, but those in an unfinished render
lectern studio render BOOK --sections s04,s09    # exactly these, finished or not; --todo: only those still to do
```

MCP: `"again": true`, or `"sections": ["s04", "s09"]`.

**Watch the queue**

```bash
lectern studio queue --json                  # run order, ETA per job and for the whole queue
lectern studio job JOB --json                # chapters, recent events, eta {remaining_s, finish_at, position}
lectern studio wait JOB… --timeout 3600      # blocks; exit 0 done, 1 failed/cancelled, 124 timed out
```

MCP: `lectern_get_queue`, `lectern_get_job`, `lectern_wait_jobs {"jobs": [...], "timeout_s": 300}`
(at most 300 s per call; call again while `finished` is false).

**Pause everything, then carry on**

```bash
lectern studio queue hold        # the running render stops after its paragraph; nothing new starts
lectern studio queue release
lectern studio pause --all       # or pause individual jobs / --book BOOK; resume the same way
lectern studio resume --all
```

**Fix the chapters that need attention**

```bash
lectern studio sections BOOK --json | jq -r '[.sections[] | select(.attention) | .id] | join(",")'
lectern studio render BOOK --sections s04,s09    # in the book's own style
```

**Choose the sections first**

```bash
lectern studio exclude BOOK s01-s03 s40      # front matter, index
lectern studio include BOOK s02
```

**Import a folder of books** (EPUB/PDF files and `.epub` folders, as Apple Books keeps them)

```bash
lectern studio import ~/Books -r --json      # failed paths come back with the reason
```

**Find and export the outputs**

```bash
lectern studio outputs BOOK --json                              # the .m4b and each chapter's .m4a
lectern studio repackage BOOK --wait --json                     # rebuild them with the current pauses (no narration)
lectern studio takes BOOK --export ~/Desktop/takes --favorites  # take audio as <take_id>.m4a
lectern studio transcripts BOOK --out ~/datasets/book.jsonl     # speech-check transcripts (book text!)
```

A transcripts row (one per narrated paragraph or part of one): `book_id, section_id, job_id, unit,
paragraph_id, kind, voice, text` (the book's words), `tts_text` (what Drama 3 was given), `heard`
(what Whisper heard; null when the check was off), `wer, errors, ok, problem, attempts, duration_s,
audio` (the paragraph's FLAC). Existing files are kept unless `--force` (MCP: `overwrite: true`).

## The MCP server

Register it yourself (nothing in Lectern changes an agent's configuration):

```bash
claude mcp add lectern -- lectern mcp            # Claude Code; add --scope user for every project
```

If `lectern` is not on the agent's PATH, use the checkout's `…/.venv/bin/lectern mcp`. Other MCP
clients: a stdio server whose command is `lectern` with the argument `mcp`.

| Tool | CLI |
|---|---|
| `lectern_status` | `status` |
| `lectern_list_books` | `books` |
| `lectern_list_sections` | `sections BOOK` |
| `lectern_include_sections`, `lectern_exclude_sections` | `include` / `exclude BOOK SECTION…` |
| `lectern_import` (absolute paths) | `import PATH… [-r]` |
| `lectern_render` | `render BOOK… [--sections] [--todo] [--again] [style flags]` |
| `lectern_list_jobs`, `lectern_get_job` | `jobs`, `job JOB` |
| `lectern_wait_jobs` (≤ 300 s a call) | `wait JOB… [--timeout]` |
| `lectern_pause_jobs`, `lectern_resume_jobs` | `pause`, `resume` |
| `lectern_cancel_jobs` (**`confirm: true`**) | `cancel` |
| `lectern_get_queue`, `lectern_reorder_queue`, `lectern_hold_queue`, `lectern_release_queue` | `queue [order\|hold\|release]` |
| `lectern_list_takes`, `lectern_export_takes` | `takes BOOK [--export DIR]` |
| `lectern_delete` (**`confirm: true`**) | `delete ID…` |
| `lectern_get_outputs` | `outputs BOOK` |
| `lectern_export_transcripts` | `transcripts BOOK --out FILE` |

Files the MCP tools write (`lectern_export_takes`, `lectern_export_transcripts`) must be absolute
paths inside the home folder. Argument mistakes and refusals come back as tool results with
`isError: true` and the reason; fix the call and try again.
