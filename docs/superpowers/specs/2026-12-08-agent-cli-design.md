# Batch control for people and agents: `lectern studio …` and `lectern mcp` — design (2026-12-08)

Scott, 2026-12-08:

> Does the lectern app has API and CLI tools for the LLM to use? If not can we develop those for
> easier batch control of the output? It is a bit hard to manage those transcribe in batch.

Found: the `/studio` HTTP API already covers almost every operation (books, sections, takes,
renders, the queue, jobs). The CLI covered only `import`, `books`, `reingest`, `sample`, `render`,
`jobs`, `calibrate`, `status`, `align-takes`, mostly one book or one job at a time and without
machine-readable output; there was no MCP server. The speech-check transcripts (what Drama 3 was
given and what Whisper heard, per narrated paragraph) are stored with each render's units but no
endpoint serves them.

## Decisions (made on the owner's behalf for this round; revisable)

* **Scope.** "Transcribe in batch" is read as *managing many renders and their outputs across
  books*, from a terminal or an AI agent. Secondary: exporting the speech-check transcripts
  (per-unit `tts_text`, `heard`, `errors`) as JSONL for dataset work, to a file the user names.
* **One set of operations, two front ends.** `src/lectern/control.py` holds the operations
  (each takes the `api(method, path, body, timeout)` callable and returns plain dicts with the
  fields below). `lectern studio …` prints them for people or, with `--json`, as one JSON
  document; `lectern mcp` serves the same operations as MCP tools. Both talk to the service only
  through `lectern.cli.api`, which adds the bearer token; neither ever prints or returns it.
* **Existing endpoints first.** Everything but the transcripts uses endpoints that exist. One
  endpoint is new, because the data is otherwise unreachable: `GET /studio/books/{id}/transcripts`.
  The app does not read it, so there is no Swift model (add one with a fixture if the app ever
  shows transcripts).
* **No whole chapter text in results.** Listings and tool results carry ids, titles, counts,
  states, numbers and paths. Book text leaves the service in one place only: `transcripts`, which
  writes it to the file named by the user, created 0600 (atomically, via a 0600 temp file).
* **Destructive operations are explicit.** CLI `delete` and `cancel` ask for confirmation unless
  `--yes` (with no terminal to ask, they refuse). MCP `lectern_delete` and `lectern_cancel_jobs` say
  so in their descriptions and do nothing without `confirm: true`.
* **The MCP server is stdlib only**: JSON-RPC 2.0, one message per line on stdin/stdout;
  `initialize`, `notifications/initialized`, `tools/list`, `tools/call`, `ping`. Nothing but
  protocol messages goes to stdout; stderr gets exception class names only (never text or the
  token). It is local: it reaches the service on this Mac through `lectern.cli.api`.
  Registering it is the user's step (`claude mcp add lectern -- lectern mcp`); nothing here
  changes an agent's configuration.

### Builder's calls beyond the brief (to check with Scott)

* `cancel` asks for confirmation too (like `delete`), since a cancelled render can't be resumed.
* `wait` keeps waiting through pauses (a paused or held render resumes later); bound it with
  `--timeout`. Exit codes: 0 all done, 1 a job failed, was cancelled or is unknown, 124 timed
  out (as `timeout(1)`). `render --wait` now uses the same rule.
* `pause`/`resume`/`cancel` with `--book`/`--all` pick: pause → queued, running or waiting jobs;
  resume → paused jobs (not failed ones: name a failed job's id to retry it); cancel → every
  unfinished job. Ids given by name are passed through as they are.
* `transcripts` refuses to overwrite an existing file unless `--force` (MCP: `overwrite: true`).
* MCP paths (`lectern_import`, `lectern_export_takes`, `lectern_export_transcripts`) must be
  absolute; export targets must be inside the home folder (the agent, not the user, types them).
  The CLI resolves relative paths against the current folder and has no such limit.
* `import` of a plain folder takes its EPUB and PDF files and its `.epub` folders (how Apple Books
  keeps books); `-r` also searches its subfolders (hidden ones are skipped).
* Section selections accept ids, ranges in book order and comma lists: `s03-s07,s09`.
* `jobs` gains `--limit` (newest first) and the status `unfinished` (anything not done, failed or
  cancelled).
* Takes export as `<take_id>.m4a` (0600) into the folder you name; only finished takes.
* Not exposed as MCP tools this round: `sample`, `calibrate`, `reingest`, `align-takes` (rare,
  or they write reports into the repo); the CLI still has them.

## The commands

Every listing and action takes `--json`. Exit status: 0 ok, 1 refused or failed (the message, or
`{"error": {"message": …}}` with `--json`), 2 usage (also an unknown `--status`/`--kind`, or job
ids together with `--book`/`--all`), 124 `wait` timed out. Progress lines go to
stderr, so `--json` output on stdout is always one document.

| Command | What |
|---|---|
| `books` | the library |
| `import PATH… [-r]` | files, `.epub` folders and folders of books |
| `sections BOOK` | each section's id, title, words, included or not, state, still to do |
| `include BOOK SEL…` / `exclude BOOK SEL…` | choose sections: `s03`, `s03-s07`, `s03,s05` |
| `render BOOK… [--sections SEL] [--todo] [--again] [style flags] [--wait]` | queue renders of several books |
| `jobs [--book B] [--status S,…] [--kind K,…] [--limit N]` | jobs, newest first |
| `job JOB [--events N]` | one job: chapters, recent events, ETA |
| `wait JOB… [--timeout S]` | block until the jobs finish |
| `pause` / `resume` / `cancel [JOB…] [--book B] [--all] [--yes]` | several jobs at once |
| `queue [order JOB… \| hold \| release]` | the render queue: show, reorder, pause or release it |
| `takes BOOK [--export DIR] [--ids T,…] [--favorites]` | list takes, or write their audio |
| `delete ID… [--yes]` | books (`b_…`) and takes (`t_…`) |
| `outputs BOOK` | where the finished audiobook and chapter files are |
| `transcripts BOOK --out FILE.jsonl [--sections SEL] [--force]` | speech-check transcripts |

(`reingest`, `sample`, `calibrate`, `status`, `align-takes` are as before, with `--json`.)

### `--todo` ("still to do")

*Since 1 January 2027 this is what `render` covers without `--sections`, where it used to render every included
section, finished ones too. `--again` adds the finished ones, and `--todo` matters only with `--sections`. The style is
the book's own (newest render, else newest favorite take, else the default), where it used to be the default one;
each job of the result has a `style` that says where it is from.*

The app's rule (`ChapterFilter.toDo`): included, never rendered (no rendered file), and in no
unfinished render (not rendering, queued or paused). With `--sections`, the still-to-do sections
of that selection. A book with nothing left is reported under `skipped`, not as an error. All
books are checked before any render is queued, so an unknown book or section queues nothing.

## JSON shapes (stable; new fields may be added, none removed)

* **Listings** — books `{books}`, sections `{book_id, title, author, sections}`, jobs `{jobs}`, takes
  `{book_id, takes}`, queue (below).
* **Book** — `id, title, author, status, sections, included, rendered, todo, attention,
  words_included, est_audio_s, output {folder, m4b}` (counts are numbers of sections).
* **Section** — `id, label, title, kind, words, est_audio_s, include, reason, state, todo,
  attention, file, duration_s, failed_units, job_id, progress, position`. `state` follows the
  app's precedence: `rendering | queued | paused | failed` (an unfinished or failed render),
  then `excluded`, `missing` (the rendered file is gone), `not_rendered`, `issues` (rendered,
  paragraphs failed the speech check), `rendered`. `attention`: failed, missing or issues.
* **Job** — `id, kind, status, pause_reason, message, book_id, book_title, phase, progress,
  current, eta_s, created_at, started_at, finished_at, take_id, output {folder, m4b}`.
  `job` adds `settings {voice, expressiveness, direction}`, `chapters [{section_id, title,
  status, progress, duration_s, file, failed_units, wer}]`, `events [{at, text}]` and `eta
  {remaining_s, finish_at, position, start_at}`.
* **Queue** — `held, est_finish_at, jobs [Job + {position, words, est_remaining_s, est_start_at,
  est_finish_at}]`.
* **Take** — `id, book_id, number, name, status, favorite, created_at, duration_s, section_id,
  passage_title, words, voice, expressiveness, direction, fidelity_ok, wer, job_id`.
* **Results** — render `{jobs, skipped [{book_id, reason}], failed [{book_id, error}]}` (each job also
  has the `sections` it asked for and its `style {voice, expressiveness, direction, source, id, changed}`; `--wait` adds `wait`); pause/resume/cancel
  `{action, jobs, failed [{id, error}]}`; include/exclude `{book_id, changed, included, words_included}`; import
  `{imported [Book], failed [{path, error}]}`; delete `{deleted, failed}`; wait `{ok, finished,
  timed_out, jobs}`; takes export `{out, files [{take_id, path, bytes}], skipped}`; outputs
  `{book_id, title, author, folder, m4b, m4b_exists, chapters [{section_id, title, file, exists,
  duration_s}]}`; transcripts `{book_id, out, units, sections, failed_units, missing}`; sample `{report,
  folder, takes}`; align-takes `{aligned [{take_id, words}], failed [{take_id, error}]}`; calibrate a Job
  (+ `wait`).
* **Status** — CLI `status --json` prints the API's `/studio/status` payload as before. MCP
  `lectern_status`: `service_up, version, models_loaded, llm_loaded, zotero_active, memory
  {available_gb, total_gb, pressure}, job`.

## The transcripts export

`GET /studio/books/{id}/transcripts[?sections=s01,s02]` (local-only, like all of `/studio`) →
`{"book_id", "units": [row…], "missing": int}`, one row per narrated unit of each chapter's
newest rendered file (`StudioServices.transcripts`; the units are planned again with that
render's cues and settings, as the Read page does). Unknown book 404, unknown section 400.
`missing` counts units whose stored record is gone. A row (also one JSONL line):

`book_id, section_id, job_id, unit, paragraph_id, kind (title | heading | text), voice,
text` (the book's words of the unit), `tts_text` (what Drama 3 was given: normalized, with cues),
`heard` (Whisper's transcript; null when the speech check was off), `wer, errors, ok, problem,
attempts, duration_s, audio` (the unit's FLAC).

## MCP tools

`lectern_status`, `lectern_list_books`, `lectern_list_sections`, `lectern_include_sections`,
`lectern_exclude_sections`, `lectern_import`, `lectern_render`, `lectern_list_jobs`,
`lectern_get_job`, `lectern_wait_jobs` (bounded: `timeout_s` ≤ 300, default 30; call again to keep
waiting), `lectern_pause_jobs`, `lectern_resume_jobs`, `lectern_cancel_jobs` (destructive,
`confirm`), `lectern_get_queue`, `lectern_reorder_queue`, `lectern_hold_queue`,
`lectern_release_queue`, `lectern_list_takes`, `lectern_export_takes`, `lectern_delete`
(destructive, `confirm`), `lectern_get_outputs`, `lectern_export_transcripts`. Each carries MCP
annotations (`readOnlyHint`, `destructiveHint`, `idempotentHint`, `openWorldHint: false`).
Results are the JSON shapes above, as `structuredContent` and as JSON text. Problems a model can
fix (bad arguments, a refused request, a missing `confirm`) come back as `isError: true` results
with the reason; an unknown tool or non-object params is JSON-RPC error -32602, an unknown method
-32601, bad JSON -32700, a batch (array) or malformed message -32600; notifications get no reply. Protocol versions: the client's if it is one of 2025-11-25, 2025-06-18, 2025-03-26,
2024-11-05, else 2025-11-25.

## Tests

`tests/studio/test_cli_batch.py` (CLI against `tests/fake_studio.py`, an in-memory fake of the
`/studio` API), `tests/test_mcp.py` (handshake, `tools/list`, calls, errors, the confirm guard,
no token in the output), and an API test of the transcripts endpoint in
`tests/studio/test_api_studio.py`. `tests/conftest.py` now points `lectern.cli` at a closed port,
so no test can reach the live service even by mistake.
