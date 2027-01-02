# Render queue, status page and chapter states — design (2026-12-08)

Scott, after using round 2:

1. **Chapter picker.** With many chapters it is hard to choose what to render, and the picker
   doesn't show which chapters are being rendered right now or which need attention.
2. **Library.** Good, but not intuitive enough for *managing* books.
3. **A rendering-focused status page:** current progress, GPU usage, ETA of finish.
4. **A queue:** several audiobooks rendered one after another.

Found: jobs already run one at a time (`JobManager._pick`: takes first, then renders by creation
time), so a second book's render waits; what's missing is seeing and controlling that order,
an ETA for the whole queue, per-chapter states and problem reports. GPU utilization is readable
without root (`IOAccelerator` → `PerformanceStatistics["Device Utilization %"]`).

## Builder's calls (Scott asked to implement directly; these are mine to check with him)

* "Dedicated to rendering" = a **Rendering** page (sidebar, under Home) that is the Studio's
  control room for long jobs: now rendering, queue, GPU/memory, history. Tune stays.
* "Needs attention" = a chapter whose last render **failed**, or that was rendered with
  **paragraphs that failed the speech check** (WER above threshold after the retry), or whose
  rendered file has gone missing. Not rendered yet is "to do", not attention.
* Queue control: reorder (drag / move up / "Run next"), remove (= cancel), pause/resume the
  whole queue. Reordering never interrupts the render that is running; it decides what's next.
* GPU usage is sampled by the app via IOKit every 2 s (10-minute history); no service change.
* Library management: a Library page (table) with search, status filter, sort, multi-select,
  "Add to queue", Show in Finder, Open in Books, Delete. No renaming of books (the output folder
  is named after title/author; renaming would split a book's files).

## Contract additions (service → app; snake_case JSON)

### Chapters of a render job (`job.chapters[]`)
After a chapter is packaged: `units`, `failed_units`, `wer` (word-weighted, null if unchecked),
`issues` (≤ 20 × `{"unit": key, "problem": str|null, "wer": float|null}`), `finished_at`.

### Book sections (`book.sections[]`)
* `rendered` (exists) gains `job_id`, `failed_units`, `wer`, `issues`, `settings` (the style it was
  rendered with: voice, expressiveness, direction, advanced) and `from_take` (take id or null).
* `render_state`: `null` or `{"state": "rendering"|"queued"|"paused"|"failed"|"missing", "job_id": str,
  "progress": 0..1, "position": int|null, "message": str|null}` — the newest unfinished render
  that includes the section (`rendering` = being narrated now; `queued` = waiting in the queue or
  later in the running job; `position` = the job's place in the queue, 1 = running/next;
  `failed` = its last render failed before this chapter was finished; `missing` = the newest
  rendered file of the chapter is gone and no older one exists — `rendered` is then `null` and
  `message` names the file). The app shows `missing` as "File missing" (needs attention) unless
  the section is excluded. Renders paused by the user are not scheduled: their `est_start_at` /
  `est_finish_at` are `null` and the queue's `est_finish_at` leaves them out.
* Book gains `updated_at` (newest of: added, a take, a job created/finished).

### Jobs (`job` summaries)
`queue_pos` (float; order within the queue), `eta_at` (when `eta_s` was computed), and `stats`
(`narrate_s`, `narrate_words`). Since December 2026 also `from_take`: `{"id": str, "name": str|null}` for a
render started from a take (`name` null when the take is gone), else `null`.

### Queue
* `GET /studio/queue` →
  `{"held": bool, "seconds_per_word": float, "seconds_per_word_in": {"english": float, "chinese": float}, "est_finish_at": ts|null,
    "jobs": [job summary + {"position": int, "words": int, "est_remaining_s": float,
             "est_start_at": ts, "est_finish_at": ts}]}` — unfinished render/calibrate jobs in the
  order they will run (the running one first). Estimates: running job from its `eta_s` minus the
  time since `eta_at`; others from their words × measured seconds-per-word + enrichment.
* `POST /studio/queue/order` `{"job_ids": [...]}` → the given unfinished jobs in that order
  (others keep their relative order after them); returns the queue.
* `POST /studio/queue/hold` / `POST /studio/queue/release` → pause / resume the whole queue: the
  running render stops after its current paragraph and waits (`status: "queued"`,
  `pause_reason: "held"`), as does one midway that waited for another job; takes still run.
  Persists across restarts. Returns the queue.
* Removing a job from the queue = `POST /studio/jobs/{id}/cancel` (exists).
