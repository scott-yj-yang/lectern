# Audiobook Studio

Turn your own DRM-free books (EPUB, or PDF with a text layer) into audiobooks read by the same
Drama 3 voice the service uses for Zotero, with an on-device LLM adding delivery cues (pauses,
emphasis, tone). Everything runs on this Mac: Drama 3 in the academic-tts service, the LLM in
LM Studio (`qwen3.8-27b-mlx`). Personal, non-commercial use (Fish Audio Community License).

Built with Fish Audio.

## The workflow: tune on a sample, then render the book

The Studio opens on **Home**: the book you worked on last (*Continue*: Tune, Render, Show in Finder),
your library, a drop area for new books, what is running, and whether Drama 3, the LLM and Zotero are
busy. *Go* menu: ⇧⌘H Home, ⌘1–3 Chapters / Tune / Render.

1. **Import** — drop the file on Home or the sidebar (or *＋ Import*, or `atts studio import PATH`).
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
3. **Render** — pick the sections (click; ⇧-click a range; ⌘-click one; *All*, *None*, *Chapters
   Only*, *Invert*, *Not Yet Rendered*; chapters already rendered show their length and play
   button), pick the style (*From a take*, shown read-only, or *Custom*), check the summary (words,
   audio length, rough time, output folder, chapters that will be replaced) and *Start*. Phases:
   Extract → Enrich (LLM, about 20–35 min for a 60k-word book) → Narrate (Drama 3, about 4 h for 60k
   words) → Package. Finished chapters can be played immediately; the rest keeps going in the background.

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
  Takes made before word timings existed: `atts studio align-takes` (reads their stored audio).

## How the cues are made (and why the text cannot change)

The LLM receives numbered sentences and returns *edits* as JSON (sentence number, cue kind, cue, and
for pauses/emphasis the exact phrase). Python applies them as offsets over the unchanged book text and
drops any edit that would not land exactly (unknown sentence, phrase not found once, cue not allowed
at this expressiveness, overlapping cues, over the density cap). The book's own brackets are read as
text, never as cues. Every paragraph is also checked after narration with Whisper (word error rate);
a paragraph above 12 % is regenerated once.

Which cues Drama 3 honours on *this* Mac was measured, not assumed: `atts studio calibrate` reads probe
sentences with every candidate cue and without, checks with Whisper that no cue is read aloud, and
measures pause length, loudness and duration against the no-cue takes. The passing cues are the
palette in `config/cues.toml`; the report is in `results/cues/`. Cue syntax and sources:
[DRAMA3-CUES.md](DRAMA3-CUES.md).

## Command line

```
atts studio import PATH                       # EPUB or PDF
atts studio books
atts studio sample BOOK --section s05 --paras 0:1 --expr 0,35,60,85 [--direction TEXT] [--voice V]
                                              # one take per value + results/audiobook-samples/<run>/index.html
atts studio render BOOK [--from-take T | --expr N --direction TEXT] [--sections s07,s08] [--wait]
atts studio jobs | status | calibrate [--wait]
atts studio align-takes [--book BOOK]         # word timings for takes made before they existed
```

## Where things live

| What | Where |
|---|---|
| Books, takes, jobs, enrichment cache | `~/Library/Application Support/academic-tts/studio/` (private, 0700) |
| Finished audiobooks | `~/Audiobooks/` (setting: *output folder*) |
| Cue palette / calibration report | `config/cues.toml` / `results/cues/<run>/` |
| Sample comparisons | `results/audiobook-samples/<run>/index.html` (older runs in `_archive/`) |
| Settings changed in the app | `studio/settings.json` (defaults: `[studio]` in `config/academic-tts.toml`) |
| Word-timing model | `~/.cache/huggingface/hub/models--mlx-community--Qwen3-ForcedAligner-0.6B-8bit` (`studio.aligner_*`) |

## Troubleshooting

* **"LM Studio is not reachable"** — open LM Studio and turn on its local server (port 1234); then
  *Resume* the job.
* **"Not enough free memory to load the LLM"** — close other large apps or unload other LM Studio
  models; the Studio needs ≈ 32 GB free for the LLM.
* **"This PDF has no text layer"** — scanned PDFs are not supported (no OCR).
* **"This EPUB is DRM-protected"** — only DRM-free books can be read.
* **A paragraph sounds wrong** — the job report lists paragraphs that failed the Whisper check twice;
  re-render the chapter (`atts studio render BOOK --sections sNN`).
