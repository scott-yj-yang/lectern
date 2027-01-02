# PROJECT.md — a map of Lectern for code agents

What lives where, how data flows, and how to make the common kinds of change. Rules for working
here are in [CLAUDE.md](CLAUDE.md); the user-facing story is in [README.md](README.md).

## Two programs, one contract

| | Service | App |
|---|---|---|
| What | TTS gateway + Audiobook Studio backend | Menu bar panel + Audiobook Studio window |
| Code | `src/lectern/` (Python 3.12, FastAPI, MLX) | `apps/Lectern/` (SwiftPM, Swift 6.2, SwiftUI, macOS 26) |
| Runs as | launchd agent `local.lectern.gateway` → `.venv/bin/lectern-service -m lectern.server` (a copy of the venv's python) on `127.0.0.1:8000`, from **this working tree** | launchd agent `local.lectern.menubar` → `~/Applications/Lectern.app` (`--login`: menu bar only) |
| Talks | `/v1/*` (OpenReader), `/admin/*` (menu/CLI), `/studio/*` (app) | `APIClient` (HTTP + bearer token) and `EventStream` (SSE `/studio/events`) |
| Tests | `tests/` (pytest; fakes, no GPU; `tests/fake_studio.py` fakes the `/studio` API for the CLI and MCP tests; `tests/ffmpeg_replay.py` runs ffmpeg once for the same question; `scripts/test-service.sh` runs all in 4 processes) | `apps/Lectern/Tests/LecternKitTests` (Swift Testing; JSON fixtures) |

The contract between them is JSON in snake_case (the app decodes camelCase, leniently). Each round
of changes is written down in `docs/superpowers/specs/YYYY-MM-DD-*-design.md`.

## Service: `src/lectern/`

| Module | Role |
|---|---|
| `server.py` | entry point launchd runs; sets offline/telemetry env, starts uvicorn (refuses to start beside unmigrated data); on a stop it ends the apps' event streams, so only audio on its way is waited for (30 s at most) |
| `app.py` | FastAPI app: `/health`, `/v1/models`, `/v1/audio/voices`, `/v1/audio/speech`, `/admin/*`; mounts the Studio router; auth (api.token; from an allowed Tailscale login the remote key; `/studio` is local or remote-with-key, see `remote.py`); model id `lectern` plus the aliases in `legacy.py` |
| `logs.py` | what the logs say of an error: its kind and the places in the code, never its text or a traceback (`safe_error`, the handlers' `Formatter`) |
| `runtime.py` | **the GPU runtime**: one worker thread owns every model; interactive lane (FIFO) before batch lane (priority heap); hold-off, per-frame preemption, memory-yield hooks, idle unload |
| `engines.py` | MLX engines (Drama 3 BF16/int8): load, synthesize, `synthesize_unit` for the Studio |
| `normalize.py` | scientific-text normalization (symbols, units, Greek, notation); in mostly Chinese text symbols get their Chinese reading and no English word is added |
| `audio.py` | trim, gain, plausibility checks, encoding |
| `cache.py` | bounded on-disk audio cache for OpenReader requests |
| `config.py` | settings: `config/lectern.toml` + git-ignored `config/local.toml`; `STUDIO_DEFAULTS` |
| `cli.py` | `lectern …` (service control, models, `studio …`, `menubar`, `migrate`, install helpers); `atts` is the same entry point <!-- lectern-rename: keep --> |
| `voicemaking.py` | making reference voices in English or Mandarin: Drama 3 seeds or Qwen VoiceDesign descriptions (re-voiced by Drama 3 at 44.1 kHz), checked with the Studio's Whisper; the candidates folder; keeping one in `config/voices.local.toml` |
| `voices_cli.py` | `lectern voices design|import|list|page|add`: `voicemaking.py` through the running service, and the listening page |
| `voicelab.py` | measures of a candidate voice take: median F0 (YIN), 12–16 kHz energy, pace (words or, in Mandarin, characters a minute), level, the strict-WER usable rule |
| `studio_cli.py` | `lectern studio …` batch commands (books, sections, renders, jobs, queue, takes, outputs, transcripts): arguments and printing, `--json` everywhere |
| `control.py` | the operations behind `lectern studio …` and `lectern mcp`: each takes `cli.api` and returns stable JSON shapes (no book text); `transcripts` writes the only text, to a 0600 file |
| `mcp_server.py` | `lectern mcp`: stdio MCP server (stdlib JSON-RPC) whose tools are `control.py`'s operations; guide `docs/AGENTS.md` |
| `remote.py` | remote access: telling local from remote callers (headers), the remote key (`remote.token`, `lectern remote-key`), the auth decision and its refusal log (ids and booleans only) |
| `gpu.py` | GPU utilization for remote callers' `/studio/status` (the local app reads IOKit itself); sampled at most every 5 s, `close_fds=False` |
| `doctor.py` | `lectern doctor` |
| `legacy.py` | every name from before the rename, in one file the rename script skips: the model-id alias, `ATTS_*` env names, the old layout |
| `migrate.py` | `lectern migrate` (also run by `lectern install`): moves a Mac from the old names, step by step, idempotent, `--dry-run`; see `docs/UPGRADING.md` |
| `menubar.py`, `macapp.py` | the old PyObjC menu (fallback: `lectern menubar --python`) and its launcher app |

### Studio: `src/lectern/studio/`

```
import ─ ingest.py (EPUB lxml / PDF PyMuPDF) → textmodel.py (Book → Section → Paragraph) ─ store.py
take/render job (jobs.py JobManager, one at a time, resumable steps) runs a pipeline (pipelines.py):
  enrich ─ enrich.py + llm.py (LM Studio; JSON edits → cues.py offsets, verified)
  narrate ─ plan_units (≤ 1,200-byte units) → synth.py generate_unit (Drama 3, preemptible,
            cross-paragraph history, sentence pauses at chunk joins) → checks.py (Whisper WER,
            one retry) → align.py (word timings: takes; renders if studio.align_renders)
  package ─ in the background on packaging.py's PackagePool while the next chapter is narrated:
            assemble.py (per pass, measure then encode, one ffmpeg decodes all of a chapter's FLAC
            units + the pause after each, the chapter's end included; BS.1770 loudness in-process → AAC
            −18 LUFS .m4a per chapter → .m4b
            with chapters + cover); how each chapter file is laid out and the gain it was measured at
            (reused next time) are recorded in jobs/<render>/package/<sid>.json (files from before
            2026-12-09 have none)
repackage job (RepackagePipeline) ─ a rendered book's chapter files and .m4b laid out again from the
            stored units with the current pauses, in place; nothing narrated
align job (AlignPipeline) ─ align.py over a rendered chapter's stored units, on demand from the Read page
voices job (VoicePipeline) ─ new candidate voices, one a step: voicemaking.py with the models of this process
reading ─ render_units + unit_layout (the chapter's package record, else the old layout) + take_segments:
          a rendered chapter's text timed on its .m4a
live ─ live.py: sentences of any chapter read now by Drama 3 on the interactive lane (no LLM, no job),
       each sentence its own chunk (synth pieces) so it is timed; cached in the OpenReader audio cache
pages.py ─ the EPUB's original pages, paragraphs marked with data-pid, scripts stripped
api.py ─ /studio/* routes (local, or remote with the remote key; the endpoints that take Studio paths stay local-only); report.py ─ HTML/Markdown sample reports
```

| Module | Role |
|---|---|
| `jobs.py` | `JobManager`: picks the next job (takes > chapter align > new voices > renders > calibration; renders by `queue_pos`), waits for Zotero, swaps LLM ↔ Drama 3, pause/resume/cancel, queue hold, resume after restart; `summary` is what every route and live event says of a job |
| `pipelines.py` | `TakePipeline`, `RenderPipeline`, `CalibratePipeline`, `AlignPipeline`, `RepackagePipeline`; `StudioServices` (what the API calls: takes, renders, repackaging, queue view, section states, reading); `plan_units` (units and the pauses between them, `GAP_*`), `render_units`, `narrate_unit`, `chapter_gaps` / `legacy_gaps` (a chapter file's layout now / before 2026-12-09), `unit_layout`, `take_segments` |
| `pages.py` | original EPUB pages for the Read page: `data-pid` on the elements ingest read, cleaning, manifest-only resources; `section_breaks` (paragraphs after an ornament or `<hr>`, for the pauses) |
| `discover.py` | Apple Books discovery: `scan` lists the iCloud folder from metadata alone (incremental, read-only; `FolderPackage` + the OPF helpers in `ingest.py`), links entries to books; `Discovery` runs it in its own thread (`studio-discovery`) and keeps `discovery.json` |
| `library.py` | reading status and tags per library key (`b_…` book, `d_…` listed entry) in `library.json`; tag rules, rename/merge, batch |
| `uploads.py` | `books/upload`: a book sent by a remote client (≤ 300 MiB, `.epub`/`.pdf`), staged in `<data>/uploads/` (0700/0600), imported, removed |
| `library_api.py` | `/studio/library`, `/studio/discovery/scan`, `/studio/discovered/*`: one list of books and listed entries, import on open; included by `api.py`'s router |
| `browse.py` | Browse on Studio (`files`, `files/content`): the audiobooks folder listed and served read-only, paths confined to it; hidden names and the Studio's key files and data folder refused (compared by file identity); run off the event loop; another Mac only when `remote_browse` is `true` (checked in `api.py`) |
| `api.py` | the router; thin — logic belongs in `StudioServices` |
| `cues.py` | cue grammar, palette (`config/cues.toml`), rendering cues into TTS text, escaping book brackets |
| `enrich.py` / `llm.py` | windows of paragraphs → LLM edits → applied cues; cache per window |
| `synth.py` | Drama 3 unit generation (mirrors mlx-audio 0.6.9 `Model.generate`) + `join_chunks`; `pieces` (one chunk run per sentence, with their spans) for live reading |
| `live.py` | `LiveReader`: the Read page's live pieces (plan, book voice, cache key, interactive-lane synthesis, trim/level/pad/encode, in-flight dedupe, dropped when the app leaves) |
| `voices.py` | `VoiceLibrary`: voices and candidates listed, samples (interactive lane, one at a time), pitch, names, keeping and removing without a restart; `default_voice_for` a language, `book_language` from the text |
| `voice_job.py` | `make_voices` (what `voices/make` calls: the seeds, the job) and `VoicePipeline`: candidates made on the batch lane, checked with Whisper, stopped for OpenReader |
| `voices_api.py` | `/studio/voices/*`; included by `api.py`'s router |
| `checks.py` / `align.py` | Whisper word-error check / Qwen3-ForcedAligner word timings |
| `assemble.py` | ffmpeg plumbing: one-pass chapter decode, BS.1770 loudness, AAC, m4b |
| `packaging.py` | `PackagePool`: bounded daemon workers (`[studio] package_workers`) for chapter packaging, tasks per job, coalesced `.m4b` rebuilds |
| `store.py` | the on-disk state (below) |

### `/studio` API (see `api.py`)

`GET status, events (SSE), books, books/{id}, books/{id}/sections/{sid}, books/{id}/sections/{sid}/reading,
books/{id}/pages/{sid}, books/{id}/epub/{path}, books/{id}/source (the book's source file, for offline), books/{id}/passages, books/{id}/transcripts,
books/{id}/cover, books/{id}/takes, takes/{id}, takes/{id}/audio, books/{id}/chapters/{sid}/audio,
queue, jobs, jobs/{id}, palette, settings, library, discovered/{id}/cover, voices, voices/{id}/sample, voices/candidates/{id}/audio,
files (Browse on Studio: a folder of the audiobooks folder), files/content (one of its files)` ·
`POST books ({path}: local only), books/upload, books/{id}/reingest, books/{id}/repackage, books/{id}/takes, takes/{id}/align, books/{id}/sections/{sid}/align, books/{id}/sections/{sid}/live, books/{id}/renders, queue/order, queue/hold,
queue/release, jobs/{id}/{pause|resume|cancel}, calibrate, policy, library/batch, library/tags/rename, discovery/scan,
discovered/{id}/import, discovered/{id}/download, discovered/unhide, voices/{id}/sample, voices/make and voices/candidates/{id}/{keep|discard} (local only)` ·
`PATCH books/{id}/sections, takes/{id}, settings, library/{key}, voices/{id} (local only)` ·
`DELETE books/{id}, takes/{id}, library/tags/{name}, discovered/{id}, voices/{id} (local only)`

## App: `apps/Lectern/`

| Path | Role |
|---|---|
| `Sources/Lectern/LecternApp.swift` | `@main` `Launch`: an option it doesn't know (`LaunchIntent.mistake`) ends the program before the app begins; `LecternApp`: `MenuBarExtra` + `Window("Audiobook Studio")`; launch intent, single instance, the menus; only the app's own launch makes the real media centre (`SystemPlayback.ofThisMac`, when `LaunchIntent.takesMediaKeys`: not `--snapshot`, `--dump-status-item`, `--demo` or Xcode previews) |
| `Sources/Lectern/Snapshot.swift`, `Snapshot+Reader.swift`, `Snapshot+Jobs.swift`, `StatusItemDump.swift` | dev aids: `--snapshot DIR [--demo]` (all pictures or some: *Checking a change* below), `--dump-status-item DIR` |
| `Sources/LecternKit/SnapshotRun.swift` | what a snapshot run is asked for (`SnapshotOptions`), and when a view has settled and can be drawn (`Settling`) |
| `Sources/LecternKit/Models.swift` | every API type (lenient `Decodable`) |
| `…/APIClient.swift`, `EventStream.swift` | HTTP client (token from `~/Library/Application Support/lectern/api.token`, or the remote key when connected to another Mac), SSE |
| `…/Remote/` | the connection to another Mac: `RemoteKey` (`remote.key`, 0600), `Connection` (This Mac / Another Mac), `ConnectionApply` (Connect), `AppState+Remote`, `RemoteUI` (what is hidden when remote) |
| `…/Remote/RangeStreaming.swift`, `StreamingAudio.swift`, `AudioSource.swift` | streaming over the connection: Range GETs in 512 KiB chunks (`fetchRange`, `RangeStreamer`, `RangePlan`; a changed file is detected by the `Content-Range` total), an `AVAssetResourceLoader` delegate that plays them, and `AudioSource` / `AudioSourcing` / `AppState.play` choosing a local file or a stream |
| `…/Remote/BrowseModel.swift`, `BrowseStudioSheet.swift` | Browse on Studio from another Mac: `BrowseModel` (the book's folder, crumbs, what Download / Download All take), `DownloadsFolder` (`~/Downloads/Lectern`, 0700; each file claims a free name first, never replacing one), `AppState.listStudioFolder` / `downloadFromStudio`; the sheet opened from a book's menu (folder table, crumbs, progress, Stop and Close) |
| `…/Offline/` | the offline library of a Studio: `OfflineStore` (per-Studio folder, manifest, private atomic writes, stale chapters), `DownloadManager` (one download at a time from `queue.json`; a chapter's audio is staged as `<sid>.next.m4a` and taken only when its reading names the same render before and after), `PendingChanges` (reading status, tags and place changed offline, kept in `pending.json` and sent in order when the Studio is reachable), `OfflineViews` (download buttons, badges, the Downloads and offline states), `AppState+Offline` (Work Offline, downloads, the offline fallbacks of the Library and Read page) |
| `…/AppState.swift` | the observable app state: status, books, jobs, takes, selection, player |
| `…/AudioPlayer.swift` | playback (word highlighting polls it at ~30 Hz while playing); an `AVQueuePlayer`, so live pieces queue back to back; the speeds offered; hold / drag / release of the scrubber's thumb |
| `…/SystemPlayback.swift`, `MediaCenter.swift` | media keys, headphones and Control Centre: `SystemPlayback` tells the system what plays and does what it asks, through `NowPlayingCenter` (`MediaCenter` in the app, a fake in tests) |
| `…/GPUMonitor.swift` | GPU utilization from IOKit (`IOAccelerator` → `PerformanceStatistics`), sampled every 2 s, 10-minute history |
| `…/Panel/` | menu bar panel: what is playing, cards, and the menu bar icon (`MenuBarIcon` draws a template image) |
| `…/Controls/` | the Studio's own controls; every state is in the `controls-*` snapshots. `ActionStyles`: the button styles `PrimaryActionStyle`, `SecondaryActionStyle`, `IconActionStyle`, `PlayActionStyle` |
| `…/Controls/ChoiceBar.swift`, `ChoiceCard.swift`, `TogglePill.swift`, `SwitchRow.swift`, `InfoButton.swift` | a segmented choice (← →; `ChoiceStep` is the pure part), large options with a line of detail (`choiceCards(_:)` goes round a group), a pill per on/off option, a row that switches, the ⓘ |
| `…/Controls/MenuField.swift`, `MenuFieldModel.swift` | the pop-up button: a field and its list with sections, ticks and search. Pure, in the second file: `MenuFieldModel` (sections, matches), `MenuFieldList` (the highlight, keys, typing), `MenuFieldMetrics` |
| `…/Controls/PopoverPress.swift` | a click on the button of an open popover closes it (`MenuField`, `InfoButton`, the sidebar's status, a render's direction) |
| `…/Controls/StepField.swift` | − value +, typed or stepped. Pure: `StepFormat` (text and units), `StepScale` (steps, range), `HoldRepeat` (a held button). `TypedNumber.take()` takes the number still being typed when a button is pressed |
| `…/Controls/DisclosureRow.swift`, `DirectionField.swift` | a row that opens and closes what is under it; the field for a direction (a `TextField`: a `TextEditor` would take a dropped book and paste its path) |
| `…/Studio/` | Home, Rendering (queue + status), Voices, Library, Chapters, Tune (enriched text, timing), takes library, Render (chapter picker, plan), settings, commands |
| `…/Studio/RenderingView.swift`, `QueueModel.swift` | the Rendering page: now rendering, System (GPU, memory, models), Up Next (reorder, hold), History; queue order, start/finish times, speed |
| `…/Studio/JobChapters.swift` | a render's chapters (▶, failed paragraphs, how far), on Rendering and on the Render page's progress |
| `…/Studio/CurrentJob.swift`, `FailedRender.swift` | the one job the menu bar, the panel and Home stand for (`CurrentJob`) and what Pause or Resume beside it does (`JobControl`); whether a failed render can go on, and its Resume |
| `…/Studio/StyleStrip.swift` | how a render is read, as pills (Now Rendering, an opened row of Up Next, the Render page's progress) or one line (Up Next); `StyleStripModel` is the pure part, worded by `StyleText` |
| `…/Studio/RenderView.swift`, `RenderSummary.swift` | the Render page: a render under way, or the setup; the bottom right of the setup (`RenderSentence` and `RenderAction` are the pure part) |
| `…/Studio/ChapterPicker.swift`, `RenderScope.swift`, `ChapterStates.swift`, `ChapterInfoView.swift` | the Render page's *What to render* (still to do / need attention / choose) and chapter list: per-chapter state, search, keyboard; behind a chapter's ⓘ, how it was rendered and why it needs attention |
| `…/Studio/StyleCard.swift`, `StyleEditor.swift`, `ExpressivenessControl.swift` | how a book will sound: the card (`StyleText` words it), the sheet behind Change… (`StyleDraft` is the copy it works on; `StudioWindow` shows it, so no change of page closes it), the three levels over a fine slider (also in Tune's inspector) |
| `…/Studio/AddToQueueSheet.swift` | Add to Render Queue: which chapters, and each book's style for these renders |
| `…/Studio/Voices/VoiceLibrary.swift`, `VoicesModel.swift` | the voices, first what `/studio/voices` answers (`StudioVoice`, `VoiceCandidate`, `VoiceGroups`) and what `AppState` does with them (play, compare, keep, rename, remove, make, defaults); then the pure part of the page: `VoiceText` (its words), `VoiceNames`, `NewVoiceList` (the last batch, the earlier ones, those not usable), `VoiceEstimate`, `VoiceTicks`, `VoiceCompare` |
| `…/Studio/Voices/DismissedJobs.swift` | the jobs making voices that broke off and that you dismissed, remembered for each Studio |
| `…/Studio/Voices/VoicesPage.swift`, `VoiceRow.swift`, `CandidateList.swift`, `NewVoicesSheet.swift`, `VoiceMark.swift`, `VoiceUndo.swift` | the Voices page; a voice's row and its ⋯; the new voices with the job that makes them; New voices… and the sheet that names one; what stands for a voice where a book has its cover; the line with Undo where a discarded voice stood |
| `…/Studio/Voices/VoiceField.swift`, `LiveVoiceMenu.swift`, `AudioFiles.swift` | the voice menu of Tune, Render and Add to Queue, with `VoiceLanguageNote` and `SampleButton` (▶) and `SampleName` (a click on the name, the same); the one in the player, for a chapter read live; the files of samples the app fetched, which go once they were heard |
| `…/Studio/LibraryView.swift`, `LibraryModel.swift`, `BookActions.swift` | the Library page (toolbar: search, Grid/List, sort, cover size; the List table of books and books listed from Apple Books with reading status, tags, render status, groups; the action bar), `LibraryModel`'s filters and sort, the book menu shared by Home, sidebar and Library; what the sidebar lists; the playback → Reading rule |
| `…/Studio/LibraryGridModel.swift`, `LibraryGrid.swift` | the Library's cover grid: `LibraryGridModel` holds the decisions (collection → query and counts, the two shelves and their rows, cover badges, ⌘/⇧ range selection, the arrow keys' moves, ⌘A and Return, the remembered view settings); `LibraryGrid` draws the shelves and cover cards and maps the keys to the model |
| `…/Studio/LibrarySidebar.swift`, `SidebarFooter.swift` | the sidebar: the list, and under it (never over it) one row: Import book…, the status button (`ServiceSummary` is the pure line; `ServiceDetails` its popover), Settings |
| `…/Studio/Settings/` | the Settings window. `SettingsWindow`: the categories (`SettingsCategory`; set `AppState.settingsCategory`, then `openSettings()`, to open one) and a view for each: `VoiceQualitySettings`, `LibrarySettings`, `PerformanceSettings`, `ConnectionSettingsView`, `DownloadsSettings`, built from the pieces in `SettingsRow`. `SaveBeforeQuit`: what ⌘Q waits for. `SettingsEditor` saves each change on its own (`PrefChange`: one `PrefKey` and its value), only to the connection it was made on, and keeps a refusal for its row; `ConnectionDraft`: what is typed in Connection, until Connect; `SettingsActions`: the other requests (a scan, the idle time…), whether one runs and why it failed; `SettingsNotice`: why the settings can't be shown, and the button that helps. Its pictures: `Sources/Lectern/Snapshot+Settings.swift` |
| `…/Studio/ServiceDown.swift` | a service that doesn't answer, in the panel, Home and the Studio window (Voices too, and Read when the chapter or the book's own page isn't there; Read also says why one that answers refuses): its words, and the one button that helps (Retry, Start Service, or Connection settings… on a Mac without the service); `ServiceButton`, also in Settings, and `ServiceFailureLine`: why Start or Restart didn't work (`AppState.serviceFailure`), with Open Log; `AppState.serviceCommands` is what the panel's menus offer |
| `…/Studio/BookImport.swift`, `BookDrop.swift` | what counts as a book and how it is uploaded; dropping one anywhere in the Studio window (`BookDrop` reads the names off the drag pasteboard; queue rows take books too, and only a waiting render's id moves one; the *Original* page's web view takes no drags, so the window gets them; `DropOverlay`) |
| `…/Studio/LibraryTagging.swift`, `DiscoveredImporter.swift` | Set Status and Tags menus, tag chips, New Tag / Manage Tags sheets; opening a listed Apple Books book (import, iCloud download and wait) |
| `…/Studio/Reader*.swift` | the Read page: `ReaderView` (one column: toolbar, text, contents), `ReaderModel` (pure: what plays, what's highlighted, follow, next chapter; `ReaderPlace`, a book's chapter and look, and `ReaderMemory`, which stores it), `ReaderState` (its part of AppState), `ReaderTextView` (scrolling), `ReaderOriginalView` + `ReaderPage`/`ReaderPageScript` (EPUB pages in a WKWebView, `lectern-book://`, offline), `ReaderLive` (AppState: reading a chapter live), `ReaderPaging` (pure: spread geometry, turning, following, the paged text's offsets) + `ReaderPagesView` (Pages: TextKit, one text container per page) |
| `…/Studio/Reader/ReaderAppearance.swift`, `ReaderLook.swift`, `HanSpacing.swift` | how the page looks: the themes and their colours (one table for the app and the Original page's CSS; `ReaderAppearanceTests` checks the contrast), the fonts this Mac has, spacing, width; `ReaderLook` makes colours, fonts and measures of a `ReaderPlace`, and its `layoutKey` is what moves a line (everything else only repaints); Chinese punctuation one character wide |
| `…/Studio/Reader/HighlightStyle.swift`, `PagedHighlight.swift`, `PointerRest.swift`, `SpokenPlace.swift` | what is being read: `SpokenPlace` is where the voice is, to the character (Pages turn by it); `HighlightStyle.look` (pure) says how each piece of text looks in a style, and Scroll, Pages and Original draw it; the tints and their shades per theme; the same as ranges for Pages; letting go of the sentence under a pointer that rests |
| `…/Studio/Reader/AdvanceMode.swift`, `PageKeys.swift` | how the page goes on: the four ways, one or two columns, `ReaderSpot` (your place to the line), `ScreenAdvance` (pure: when a screen moves, and where to); the keys that scroll, and when the page takes them |
| `…/Studio/Reader/ReaderToolbar.swift`, `ReaderAppearancePopover.swift`, `ReaderContentsDrawer.swift`, `ReaderChrome.swift`, `ReaderLookForAll.swift`, `ReaderMissingText.swift` | what stands round the text: the toolbar, the Aa menu, the contents (over the page or beside it); in the last one, pure: `ReaderChrome` (when the toolbar shows) and `SidebarMemory` (the library's sidebar goes while you read and comes back), and `MenuClickShield` (the click that closes the Aa menu isn't for the page); *Use for all books* and its Undo; what stands there when a chapter's text couldn't be had |
| `…/Studio/PlaybackBarModel.swift`, `PlaybackBar.swift`, `PlaybackScrubber.swift`, `PlaybackControls.swift`, `NowPlaying.swift` | the one player under every page (`StudioWindow` mounts it): `PlaybackBarModel` (pure: when it shows and what, what fits a width, the live line) and `PlaybackLook` (its colours); the bar and its transport; `PlaybackScrub` (pure: dragging, times, steps) and the scrubber; speed, the live voice, A/B and ✕; `NowPlaying` (what is loaded or loading) and the playback actions of `AppState` |
| `…/Studio/PlaybackCommands.swift`, `SpaceBar.swift`, `MenuKeys.swift` | the player by keyboard: the Playback menu and its keys; Space in the Studio window (`SpaceKey`, and where Space is left alone); the menus brought up to date as a ⌘ key goes down |
| `…/Studio/LiveReading.swift` | live reading, pure: `LivePiece` (the service's answer), `LivePlan` (a chapter's pieces, the prefetch window), `LiveSession` (the text it began with, what to ask for, what is highlighted), `LiveStatus` (the player's words) |
| `…/Studio/Timing.swift`, `EnrichedTextView.swift`, `CueLayout.swift`, `HighlightShape.swift` | timed text shared by Tune and Read: `TimedText`, `TimedParagraph` + `TimedTextStyle`, `PlaybackCursor`, `TextHitMap`, `TextFollow`; how far the spoken word's box reaches (`HighlightShape`: less around Han characters) |
| `…/Studio/ChapterText.swift` | a chapter as the Read page sets it (`ChapterTextColumn`: header, timed paragraphs, sentence selection by click and drag), shared by Read and the passage picker |
| `…/Studio/NeverBlank.swift` | `neverBlank`, for a scroll view with a chapter in it: the lazy stack can build nothing where it only guessed a height; this notices and goes back to the line that was on top |
| `…/Studio/PassagePicker.swift`, `PassageSelection.swift`, `BookSearch.swift` | Tune's passage picker (chapters or search on the left, the chapter on the right, Use Passage); whole-sentence selection, selection → `Passage`; search over the whole book in the app |
| `…/Studio/BookStyle.swift` | each book's own style: what it is worked out from (last render, newest starred take, default voice), what a render of it sends, whether it is known, whether the LLM runs |
| `…/PreviewData.swift`, `PreviewData+Reader.swift`, `PreviewData+Reading.swift` (a Chinese book), `PreviewData+Player.swift`, `PreviewData+Voices.swift` | demo data for `--demo`, previews and snapshots (`Snapshot+Reader.swift` and `Snapshot+Voices.swift`, beside `Snapshot.swift`, draw the Read page's and the voices' pictures). A demo reaches no service: its client is cut off (`APIClient.cutOff`), Start, Stop, the key and the log do nothing but say so, and Settings keeps what Connect saves in the temp folder |

Pure logic sits in small types next to the views (e.g. `Timing.swift`, `RenderPlan.swift`,
`TakesLibrary.swift`, `HomeModel.swift`, `ChapterStates.swift`, `QueueModel.swift`, `LibraryModel.swift`)
so it can be tested without UI.

## State on the Mac (not in git)

| What | Where |
|---|---|
| API token | `~/Library/Application Support/lectern/api.token` (0600) |
| Remote key, on the Studio (made by `lectern remote-key`) | `~/Library/Application Support/lectern/remote.token` (0600) |
| Remote key, on the client Mac | `~/Library/Application Support/Lectern/remote.key` (0600, directory 0700) |
| Uploads from a remote client (transient; removed after import) | `<data>/uploads/` (0700) |
| Offline library on the client Mac (remote mode only): per book `book.json`, `cover`, `sections/`, `pages/`, `source/`, `manifest.json`, `chapters/<sid>.m4a` + `<sid>.reading.json`; per Studio `library.json` (reading status, tags), `queue.json` (downloads), `pending.json` (changes made offline) | `~/Library/Application Support/Lectern/Offline/<server-key>/` (files 0600, folders 0700) |
| Studio data: books, takes, jobs (a render's narrated units in `jobs/<id>/units/<sid>/`, how each chapter file is laid out in `jobs/<id>/package/<sid>.json`), enrichment cache, `settings.json`, `queue.json`, `discovery.json` (Apple Books listing), `library.json` (reading status, tags), `voices/` (names, samples, measured pitch) | `~/Library/Application Support/lectern/studio/` |
| Apple Books' library (read only, never written) | `~/Library/Mobile Documents/iCloud~com~apple~iBooks/Documents/` |
| Finished audiobooks | `~/Audiobooks/<Author> – <Title>/` |
| Model weights (pinned) | `~/.cache/huggingface/hub/` |
| Logs | `~/Library/Logs/lectern/` (`lectern.log`, `launchd.*.log`, `menubar.*.log`) |
| Audio cache (OpenReader) | `~/Library/Caches/lectern/audio/` |
| App preferences | defaults domain `local.lectern.app` |
| Machine-specific config | `config/local.toml` (git-ignored) |

A Mac migrated from the old names also has a symlink at the old data path (one release) and the
old preferences domain; `docs/UPGRADING.md` lists what is left behind.

## Everything else

| Path | What |
|---|---|
| `config/` | `lectern.toml` (service + `[studio]`), `models.toml` (pinned revisions), `voices.toml`, git-ignored `voices.local.toml` (voices made on this Mac), `pronunciations.toml`, `cues.toml` (calibrated palette) |
| `voices/` | synthetic reference voices (personal recordings are git-ignored); `candidates/` (`lectern voices` takes, `candidates.json`, the listening page) and `designed/` (kept voices) are git-ignored |
| `launchd/` | LaunchAgent templates; `scripts/install.sh`, `build-app.sh`, `uninstall.sh`, `readme-images.sh`, `fetch-openreader.sh` |
| `scripts/rename_to_lectern.py` | the scripted rename (idempotent; `--check`): run it on a branch started before the rename, then merge |
| `bench/` | benchmarks and measurements: `run_benchmark.py`, `priority_test.py`, `normalization_eval.py`, `sentence_gaps.py`, `picker_search.py`, `package_speed.py`, `revoice_check.py`, `chinese_timing.py`, … |
| `results/` | measured results (BENCHMARKS, PRIORITY, PRIORITY-VOICES, VOICE_DESIGN, MANDARIN_VOICES, NARRATION_PACE, PACKAGE_SPEED, CHINESE_TIMING, cue calibration, samples, app screenshots in `results/app/`) |
| `apps/Lectern/Tests/LecternKitTests/RemoteTestSupport.swift` | shared Swift test helpers; `withTestDefaults` keeps UserDefaults suites out of `~/Library/Preferences` (use it, never a bare `UserDefaults(suiteName:)`); `tempDir()` is a folder that goes when the run ends (use it, never the temporary directory itself), and every `APIClient` with a `transport:` fetches to one of its own; `CoverableWindow.swift`: windows never on screen, with the sheet or popover a test puts over them |
| `tests/openreader/` | OpenReader's own provider code run against the server (`lectern contract-test`) |
| `docs/` | user and design docs (`AGENTS.md`: driving Lectern from an AI agent); `docs/superpowers/specs|plans/` hold each round's design and plan |

## Checking a change to the app

Pictures of only what you changed, with demo data and out of sight. The full set takes about two minutes, one page 3 to 20 seconds:

```bash
app=apps/Lectern/.build/debug/Lectern
$app --demo --snapshot DIR --only read,settings            # names that begin like this ("studio-" may be left out)
$app --demo --snapshot DIR --only read --appearance light  # light or dark, not both
$app --demo --snapshot --list                              # the names, nothing drawn
```

`results/app/` holds the main states of every page, not each picture the command can draw; `scripts/readme-images.sh`
makes the README's and the site's pictures (`docs/images/`) from them.

A name no picture has ends the run with an error and the names. A picture is the same alone as in the full set, and is taken
once the view has been still for a moment; the `wait` in `shot(_:wait:)` is only the longest it may take.

`swift test --package-path apps/Lectern --filter SUITE` runs one suite; all of them take about a minute. Most tests share the main
thread, so what one test holds up, all wait for:

- wait for a condition (`eventually`), not for a time, and do long work off the main thread;
- say what the test needs of the Mac: GitHub's have Reduce Motion on, and three cores;
- one that has the focus in a text field needs the `.typing` trait, and runs alone among those. When most of it is waiting for
  something else, put only the part with the focus in `Typing.turn { … }`.

GitHub runs them with `scripts/test-app.sh`, which also prints what the main thread is doing when they take three minutes and more.

## Recipes

- **New `/studio` field or endpoint:** `StudioServices` (+ `api.py` route) → pytest in
  `tests/studio/test_api_studio.py` → Swift model in `Models.swift` (lenient) + `APIClient` method
  → fixture + decoding test → UI → docs. The voices' fixtures are the service's own answers, written and compared by
  `tests/studio/test_app_fixtures.py`; `tests/test_docs.py` checks that the guide has every `/studio/voices` route and error
  code, that this map has the voices' files, and that links between the docs lead somewhere.
- **New batch operation (CLI + MCP):** a function in `control.py` (stable shape, no book text) → a
  command in `studio_cli.py` (with `--json`) → a tool in `mcp_server.py` (annotations; `confirm` if
  destructive) → tests against `tests/fake_studio.py` → `docs/AGENTS.md`.
- **New job step:** yield a `Step(phase, stable_key, run, needs)` from a pipeline; `needs` is
  `none | llm | tts` (the manager arranges memory and waits for Zotero before model steps).
- **New cue:** add it as a candidate in `pipelines.CANDIDATES`, run `lectern studio calibrate`, and keep
  it only if it passes (`config/cues.toml`, report in `results/cues/`).
- **New screen:** view + pure model type in `LecternKit/Studio/`, demo data in `PreviewData`,
  a shot in `Snapshot.swift`, tests for the model type.
- **New voice:** the Studio's Voices page (New voices…, listen, Keep…), or `lectern voices design --method drama|qwen …` →
  `lectern voices page` (listen) → `lectern voices add ID --group …` → `lectern restart` (see `voices/README.md`).
