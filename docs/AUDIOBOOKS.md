# Audiobook Studio

Turn your own DRM-free books (EPUB, or PDF with a text layer) into audiobooks read by the same
Drama 3 voice the service uses for Zotero, with an on-device LLM adding delivery cues (pauses,
emphasis, tone). Everything runs on this Mac: Drama 3 in the Lectern service, the LLM in
LM Studio (`qwen3.8-27b-mlx`). Personal, non-commercial use (Fish Audio Community License).

Built with Fish Audio.

## The workflow: tune on a sample, then render the book

The Studio opens on **Home**: the book you worked on last (*Continue*: Tune, Render, Show in Finder),
your library, a drop area for new books, what is running, and whether Drama 3, the LLM and Zotero are
busy. While a render runs or waits, it opens on **Rendering** instead (below). *Go* menu: ⇧⌘H Home,
⇧⌘R Rendering, ⇧⌘L Library, ⌘1–3 Chapters / Tune / Render.

1. **Import** — drop the file on Home or the sidebar (or *＋ Import*, or `lectern studio import PATH`).
   Front/back matter (e.g. the Project Gutenberg header and license), contents pages and table-only
   sections are switched off automatically; check the **Chapters** tab and override any row.
2. **Tune** — pick a passage (*Choose…* or *Surprise me*), then set:
   * **Voice** — any Drama 3 voice the service offers (the BF16 narrator by default);
   * **Expressiveness** — Monotone (0–15) · Natural (16–40) · Lively (41–70) · Theatrical (71–100):
     how many cues the LLM may add (0–4, 4–10, 10–20, 20–35 per 1,000 words) and which kinds;
   * **Your direction** — plain English, e.g. *"Calm and unhurried, like a ranger telling a story by the
     fire. Let the excitement build during the avalanche, then settle."*

   *Generate* makes a numbered take (about 1½–2 minutes for a paragraph: the LLM adds cues, then
   Drama 3 reads). The enriched text shows each cue where it landed — purple: tone for a sentence,
   gray: pause, blue underline: emphasis, orange: vocal events. While a take plays, the word being
   spoken is marked in yellow and its sentence tinted; **click any word to play from there**.
   Take 0-expressiveness is the plain read, your baseline.

   The **Takes** tab (next to *Style*) is the takes library: takes grouped by chapter and passage,
   newest first, each with its level, voice, direction, length, time, word errors and cue count.
   Rename a take, star it, delete it, or show only this passage / favourites. To compare, mark two
   takes of the same passage **A** and **B** (the A/B button on each row); ⌘B switches between them
   at the same word.
3. **Render** — pick the sections, pick the style (*From a take*, shown read-only, or *Custom*),
   check the summary and *Render Now* (nothing else queued) or *Add to Queue*. Phases: Extract →
   Enrich (LLM, about 20–35 min for a 60k-word book) → Narrate (Drama 3, about 4 h for 60k words)
   → Package. Finished chapters can be played immediately; the rest keeps going in the background.

   Each section in the picker shows its **state**:

   | State | Means |
   |---|---|
   | Rendered | a chapter file exists (with the style it was made in and when; ▶ plays it) |
   | *n* paragraphs failed | rendered, but those paragraphs failed the speech check even after a retry |
   | Last render failed | the render that included it stopped before finishing it (the reason is shown) |
   | File missing | it was rendered, but the chapter file was deleted or moved |
   | Rendering *n* % / Queued / Paused | a render that hasn't finished includes it; it can't be selected again |
   | Not rendered / Excluded | to do / switched off on the Chapters tab |

   The chips filter and count them: **To Do** (included, no file, not in a render), **Needs
   Attention** (the three problem states), **Rendered**, **In Progress**, **Excluded** — they overlap
   on purpose (a failed chapter with no file is both to do and needs attention). Select with click,
   ⇧-click a range, ⌘-click one, ↑↓ and space, *To Do (n)*, *Needs Attention (n)*, *All*, *None*,
   *Invert*, or a range typed like `3-7, 10`; search by title or number; front matter, chapters and
   back matter are groups you can fold. The ⓘ on a chapter that needs attention lists the failed
   paragraphs (¶ number, what was wrong, word-error rate) and selects it to render again. The
   summary says words, audio length, rough time, the output folder, which rendered chapters will
   be replaced (and how many of those need attention), and when it would start and finish behind
   what is already queued.

## The render queue and the Rendering page

Renders run **one at a time, in queue order**; takes you generate while a book renders go first,
between two paragraphs. The **Rendering** page (sidebar, with a live badge) shows:

* **Now rendering** — the book, its phase, the chapters done / in progress (failed paragraphs
  marked; ▶ plays a finished one), audio narrated, speed (× real time and words a minute),
  time left and the finish time if nothing pauses it; *Pause*, *Cancel…*, *Open Book*, *Show in
  Finder*.
* **System** — GPU utilization now and over the last 10 minutes (read from the GPU driver's
  statistics every 2 s, no special permissions), memory (Drama 3, LLM, other, free) and which
  models are loaded.
* **Up Next** — every waiting render with its size, audio length and estimated start and finish.
  Drag a row (or use the arrows, *Run Next*, *Remove*) to reorder; the running render always
  finishes first. Pause one render (*Paused by you*: it is skipped and has no times until you
  resume it) or the whole queue with **Pause Queue** — the paragraph being read finishes, then
  nothing new starts until *Resume Queue*. The queue and its pause survive restarts.
* **History** — renders that finished, failed or were cancelled, with their report.

The panel in the menu bar shows the same: the running render, GPU %, and *Then 2 more · all
done ≈ 5:20 PM*.

**Estimates.** Narration time is measured: the service keeps the seconds per narrated word of
the last 10 renders (≥ 100 words each) and adds 7 % for paragraph handling (measured 6–7 % on
four uninterrupted renders); enrichment counts 60 words a second plus a minute to load the LLM.
Times assume Zotero doesn't interrupt; reading a paper pushes everything back by as long as you
read (plus the 60 s hold-off).

## The Library

**Library** (sidebar, ⇧⌘L) is one table of every book: status (*Not started*, *Tuning*, *In
queue #n*, *Rendering n %*, *Needs attention (n chapters)*, *Partly rendered*, *Done*), chapters
rendered of those included, audio length (≈ estimated until rendered) and last activity. Search
by title or author, filter by status, sort by recent, title or status. Select several books to
**Add to Render Queue** in one sheet (each with what to render — its not-yet-rendered chapters or
every included chapter — and its style: its starred take or a custom one); *Open*,
*Show in Finder*, *Open in Books* and *Delete…* (which also cancels the book's queued render;
finished audiobooks in `~/Audiobooks` are kept). The same menu is on Home's cards and the sidebar.

Output: `~/Audiobooks/<Author> – <Title>/` with one `.m4a` per chapter and a single `.m4b` with
chapter markers and the cover (opens in Apple Books; *Export → Open in Books*).

## Zotero always goes first

* Zotero/OpenReader requests jump ahead of any Studio work; a book paragraph that is being generated
  is abandoned within a fraction of a second and redone later.
* While you read in Zotero, the Studio waits; it resumes 60 s after your last sentence (setting:
  *batch hold-off*).
* A render only swaps Drama 3 out for the LLM after 5 min without Zotero use (*enrich hold-off*).
  If you start reading while the LLM is loaded, the service unloads it and loads Drama 3 (≈ 20–30 s,
  like the first sentence after an idle unload); enrichment continues later.
* The LLM and Drama 3 BF16 are never in memory together (≈ 30 GB + ≈ 77 GB would not fit well in
  128 GB). The Studio only ever loads or unloads the LM Studio instance named `atts-enricher`
  (with a 15-minute TTL, so a crash cannot leave it behind); your own LM Studio chats are untouched.
* The Mac is kept awake (`caffeinate -i`) while a job runs. Jobs survive restarts: a render picks up
  at the paragraph where it stopped.

## Pauses and word timings

* **Sentence pause** (*Advanced*, default 0.6 s). Drama 3 reads long text in ~300-byte chunks, each
  a separate turn, and mlx-audio joins them with no pause: on the Yosemite takes the silence where a
  sentence started a new chunk had a median of 0.19 s (25 joins), against 0.68 s between sentences
  inside a chunk (41). The Studio now pads every join to the sentence pause (a cut at a comma gets
  40 % of it, a cut between words none); silence already there counts and is never shortened.
  Same passage and settings, measured at every sentence boundary with the word timings: joins went
  from median 0.32 s (6 joins, 3 under 0.3 s; Take 10) to 0.59–0.61 s (Take 24), while boundaries
  inside a chunk stayed at about 0.8 s (9 each). Raise it if breaks still feel short.
  *Paragraph pause* (default 0.75 s) is the gap between paragraphs.
* **Word timings.** After each paragraph of a take is narrated, a small forced aligner
  (Qwen3-ForcedAligner 0.6B 8-bit, 1.3 GB, Apache-2.0, pinned revision) times every word against the
  audio — about 0.5 s per minute of speech. The Studio highlights the word being spoken and plays from
  any word you click. Validation: on three takes, all 22 aligned sentence boundaries fell within
  120 ms of a silence. If alignment fails, the take is still made and highlights by sentence.
  Takes made before word timings existed: `lectern studio align-takes` (reads their stored audio).

## How the cues are made (and why the text cannot change)

The LLM receives numbered sentences and returns *edits* as JSON (sentence number, cue kind, cue, and
for pauses/emphasis the exact phrase). Python applies them as offsets over the unchanged book text and
drops any edit that would not land exactly (unknown sentence, phrase not found once, cue not allowed
at this expressiveness, overlapping cues, over the density cap). The book's own brackets are read as
text, never as cues. Every paragraph is also checked after narration with Whisper (word error rate);
a paragraph above 12 % is regenerated once.

Which cues Drama 3 honours on *this* Mac was measured, not assumed: `lectern studio calibrate` reads probe
sentences with every candidate cue and without, checks with Whisper that no cue is read aloud, and
measures pause length, loudness and duration against the no-cue takes. The passing cues are the
palette in `config/cues.toml`; the report is in `results/cues/`. Cue syntax and sources:
[DRAMA3-CUES.md](DRAMA3-CUES.md).

## Command line

```
lectern studio import PATH                       # EPUB or PDF
lectern studio books
lectern studio sample BOOK --section s05 --paras 0:1 --expr 0,35,60,85 [--direction TEXT] [--voice V]
                                              # one take per value + results/audiobook-samples/<run>/index.html
lectern studio render BOOK [--from-take T | --expr N --direction TEXT] [--sections s07,s08] [--wait]
lectern studio jobs | status | calibrate [--wait]
lectern studio align-takes [--book BOOK]         # word timings for takes made before they existed
```

## Where things live

| What | Where |
|---|---|
| Books, takes, jobs, enrichment cache | `~/Library/Application Support/lectern/studio/` (private, 0700) |
| Finished audiobooks | `~/Audiobooks/` (setting: *output folder*) |
| Cue palette / calibration report | `config/cues.toml` / `results/cues/<run>/` |
| Sample comparisons | `results/audiobook-samples/<run>/index.html` (older runs in `_archive/`) |
| Settings changed in the app | `studio/settings.json` (defaults: `[studio]` in `config/lectern.toml`) |
| Word-timing model | `~/.cache/huggingface/hub/models--mlx-community--Qwen3-ForcedAligner-0.6B-8bit` (`studio.aligner_*`) |

## Troubleshooting

* **"LM Studio is not reachable"** — open LM Studio and turn on its local server (port 1234); then
  *Resume* the job.
* **"Not enough free memory to load the LLM"** — close other large apps or unload other LM Studio
  models; the Studio needs ≈ 32 GB free for the LLM.
* **"This PDF has no text layer"** — scanned PDFs are not supported (no OCR).
* **"This EPUB is DRM-protected"** — only DRM-free books can be read.
* **A paragraph sounds wrong** — chapters with paragraphs that failed the Whisper check twice show
  under **Needs Attention** on the Render page (ⓘ lists them; the job report too); listen, and
  re-render the chapter if needed (or `lectern studio render BOOK --sections sNN`).
* **A chapter says "File missing"** — its `.m4a` was deleted or moved out of the book's folder; put
  it back, or render the chapter again.
