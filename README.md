<h1 align="center">Lectern</h1>

<p align="center">
  <b>Private, on-device narration for the Mac.</b><br>
  Papers read aloud as you go in Zotero, and books turned into chapter-split audiobooks —<br>
  by the same voices, on your own GPU, with nothing sent to the cloud.
</p>

<p align="center">
  <a href="https://github.com/scott-yj-yang/lectern/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/scott-yj-yang/lectern/actions/workflows/ci.yml/badge.svg"></a>
  <img alt="macOS 26 · Apple Silicon" src="https://img.shields.io/badge/macOS%2026-Apple%20Silicon-000?logo=apple">
  <img alt="Python 3.12" src="https://img.shields.io/badge/Python-3.12-3776AB?logo=python&logoColor=white">
  <img alt="Swift 6.2" src="https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white">
  <img alt="MLX" src="https://img.shields.io/badge/MLX-on--device-555">
  <img alt="Built with Fish Audio" src="https://img.shields.io/badge/Built%20with-Fish%20Audio-1f6feb">
</p>

<p align="center">
  <img src="docs/images/home.png" width="860" alt="The Audiobook Studio's Home: the book in progress, the library, recent activity, and whether Drama 3, the LLM and Zotero are busy">
</p>

Lectern is a local text-to-speech service plus a native macOS app. It runs **Fish Audio Drama 3**
with [MLX](https://github.com/ml-explore/mlx) on the Apple GPU and does two jobs:

- **Read papers aloud in Zotero.** One OpenAI-compatible endpoint that Zotero's OpenReader plug-in
  talks to, from the Mac itself or your other devices over Tailscale. Scientific notation, units
  and symbols are normalized so they're spoken correctly.
- **Make audiobooks.** The **Audiobook Studio** turns DRM-free EPUBs (and PDFs with a text layer)
  into one `.m4a` per chapter plus a single `.m4b` with chapter markers and cover. An on-device LLM
  adds delivery cues (pauses and pace), you tune the style on a sample, then render the book.

Zotero always comes first: reading a paper interrupts book work within a fraction of a second, and
book work waits until you've stopped reading.

<!-- lectern-rename: off -->
> Lectern was called **Academic TTS** (`academic-tts`, command `atts`) until December 2026. A Mac set
> up under that name moves over with `lectern migrate`: see [Upgrading from Academic TTS](#upgrading-from-academic-tts).
<!-- lectern-rename: on -->

## Contents

- [Audiobook Studio](#audiobook-studio)
- [Reading in Zotero](#reading-in-zotero)
- [How it works](#how-it-works)
- [Install](#install) · [Upgrading from Academic TTS](#upgrading-from-academic-tts) <!-- lectern-rename: keep -->
- [Everyday use](#everyday-use)
- [Voices](#voices)
- [Memory, priority and restarts](#memory-priority-and-restarts)
- [Security and privacy](#security-and-privacy)
- [Documentation](#documentation) · [Development](#development) · [Credits](#credits)

## Audiobook Studio

**Tune on a passage.** Pick a voice, an expressiveness level (Monotone → Natural → Slightly lively)
and a direction in plain English (*"Calm and unhurried, like a ranger telling a story by the fire"*).
The LLM shapes the reading with timing alone — pauses and a slower pace, never a change of tone —
inserting cues as verified edits (the book's words never change), and Drama 3 reads it. While a take plays, the spoken word is highlighted; click any word to play from there.
Choose the passage in the chapter itself — search the whole book, then drag across the sentences you
want, from one sentence to a few paragraphs — and the take reads exactly those.

<p align="center"><img src="docs/images/tune.png" width="860" alt="Tune: the enriched passage with cue chips and the spoken word highlighted, the style beside it, and the player below"></p>

<table>
<tr>
<td width="50%" valign="top">

**Keep the takes you like.** Takes are grouped by chapter and passage with their level, voice,
direction, word-error rate and cue count. Name them, star them, and A/B two takes of the same
passage — ⌘B switches between them at the same word.

</td>
<td width="50%" valign="top">

**Watch it from the menu bar.** The panel shows the render's phase, GPU load and time left, what
is queued after it and when the queue is done, whether Drama 3 is in memory, Zotero activity and
memory pressure; pause the render, play the last finished chapter, or open the Studio.

</td>
</tr>
<tr>
<td align="center"><img src="docs/images/takes.png" width="300" alt="The takes library: takes grouped by chapter and passage, two of them marked A and B"></td>
<td align="center"><img src="docs/images/panel.png" width="300" alt="The menu bar panel: Zotero, the render with its progress and what comes after it, and memory"></td>
</tr>
</table>

**Choose, hear, press.** *What to render* starts with what you came for: *Still to do*, *Need
attention* or *Choose chapters*, each with how many and how long. Every chapter shows its state —
rendered, rendering, queued, paused, *2 to check*, *failed*, *file missing* — and the ⓘ next to one
that needs attention says which paragraphs failed and why. *How it will sound* shows the book's own
style and, when that comes from a take, plays the take; *Change…* picks another take or your own settings.
The lines above the button say when it will be ready and which rendered chapters it replaces.

<p align="center"><img src="docs/images/render.png" width="860" alt="Render: What to render (still to do, need attention, choose), each chapter's state, how it will sound, and when it will be ready"></p>

**Queue books and watch them render.** Renders run one after another. The **Rendering** page shows
the one running now — phase, chapters done and in progress, audio narrated, speed against real
time, time left and the finish time — next to the GPU (live, with a 10-minute history), memory and
which models are loaded. Below it, **Up Next** lists the queue with each render's start and finish
time: drag to reorder, run one next, pause one, or pause the whole queue (the running paragraph
finishes first). Every book in the queue shows the voice, style and settings it is read with.
**History** keeps what finished, failed or was cancelled, with its report. Renders survive restarts
and step aside for Zotero.

<p align="center"><img src="docs/images/rendering.png" width="860" alt="The Rendering page: the render running now with its voice, style, chapters, speed and finish time; GPU and memory; and the queue, each book with its voice, style, start and finish times"></p>

**Manage the library.** Your books as covers, like the Books app: the Studio's books on one shelf, with
badges for their place in the queue, how far a render is, *Attention*, *Done*… and your reading status, and below them a
collapsible shelf of your Apple Books. Drop an EPUB or PDF anywhere in the Studio
window to add it; the row under the sidebar imports, shows what the service is doing and opens Settings.
Pick a collection in the sidebar (*To Read*, *Reading*, *In the Queue*,
*Needs Attention*, *In Apple Books*, or one of your tags), search, sort, resize the covers, or switch to the List
table for chapters rendered, audio length and last activity. Select several books to add them to the render
queue in one go, each in its own style, open the folder or the `.m4b` in Books, or delete. **Your Apple Books
library shows up on its own**: Lectern lists the books Apple Books syncs through iCloud without copying them, and
imports one when you open it. Give every book a reading status (*To read*, *Reading*, *Finished*, *Abandoned*)
and your own tags.

<p align="center"><img src="docs/images/library.png" width="860" alt="The Library as a cover grid: the Studio's books with their render and reading badges, and below them a shelf of books listed from Apple Books"></p>

**Read along.** Read the book in the app — the extracted text in one calm column, or the
EPUB's original pages — and click any sentence of a rendered chapter to hear the audiobook from
there, with the sentence and word highlighted and the page following the voice. A chapter that
isn't rendered yet plays too: Drama 3 reads it live, like OpenReader in Zotero (no LLM, no job;
renders pause while you listen). At a chapter's end it goes on into the next one. Select a few
sentences and *Tune this passage* takes them straight to Tune. One player stays under every page, with
chapter and 15-second buttons, speed and a position bar; the Mac's media keys and Control Centre work
it too.

**Read your way.** The **Aa** menu sets the page, book by book or for all of them: six themes from White to
Black, nine fonts (and four Chinese ones in a book with Chinese text), size, line spacing and width. The
text scrolls with the voice or a screen at a time, or turns pages like in Books — one, or two side by side
on a wide window, with the arrow keys, a swipe or a click in the margin, and for you as the voice reads.
Seven highlight styles in six colours show what is being read, in Chinese character by character: a marker,
a box, an underline, the sentence so far, a spotlight that dims the rest… You can also turn it off. The
library steps aside while you read, the contents come over the page when you ask for them, and the toolbar
fades while the voice reads.

<p align="center"><img src="docs/images/read.png" width="860" alt="The Read page: the chapter text with the sentence and word being read highlighted, and the player under it"></p>

<p align="center"><img src="docs/images/read-pages.png" width="860" alt="The Read page in Pages: the chapter as two pages side by side, the sentence and word being read highlighted, page numbers under the pages"></p>

**Hear every voice, and make your own.** The **Voices** page plays a sample of each voice in English or
Mandarin, or two voices in turn saying the same words. Make new ones, from English or Mandarin speech:
let Drama 3 surprise you, or describe the voice you want (that needs
[one more model](https://scottyang.org/lectern/docs/install.html#optional)). Listen, keep the ones you like
under a name you choose, and they can read at once, in Zotero too. Chinese books can have a default voice
of their own.

<p align="center"><img src="docs/images/voices.png" width="860" alt="The Voices page: new voices being made and the finished ones to keep or discard, and below them every voice by language and pitch, each with a play button"></p>

**Use the Studio from another Mac.** Install the same app on a MacBook, choose *Settings › Connection ›
Another Mac*, enter the Studio's Tailscale address and paste the remote key: browse, read along, tune
and render there; the books, voices and GPU stay on the Studio. You can hear and choose its voices from
there too, but new ones are made and kept on the Studio itself. See
[docs/AUDIOBOOKS.md](docs/AUDIOBOOKS.md#using-the-studio-from-another-mac).

Under the hood: cue calibration measured on this Mac (which cues Drama 3 actually honors), a
Whisper check of every paragraph (regenerated once above 12 % word errors), word timings from a
forced aligner ([added separately](#install)), sentence pauses where Drama 3's internal chunks join, and AAC at −18 LUFS.
Guide: **[docs/AUDIOBOOKS.md](docs/AUDIOBOOKS.md)** · cue schema: [docs/DRAMA3-CUES.md](docs/DRAMA3-CUES.md).

## Reading in Zotero

Zotero → Settings → OpenReader → **OpenAI Compatible**:

| Field | From another device (Tailscale) | On the Mac itself |
|---|---|---|
| Base URL | `https://<mac>.<tailnet>.ts.net` | `http://127.0.0.1:8000` |
| API key | `lectern token --show \| pbcopy` on the Mac, then paste | same |
| Model | `lectern` | same |
| Voices | empty (auto) | same |

<!-- lectern-rename: off -->
Set up before the rename with the model `academic-tts`? Nothing to change: the old id is still accepted.
<!-- lectern-rename: on -->

Voices appear under **Multilingual** in Read Aloud's voice menu; speed is Read Aloud's slider (the
server always generates at 1×). Details: [docs/OPENREADER.md](docs/OPENREADER.md) ·
remote access: [docs/TAILSCALE.md](docs/TAILSCALE.md).

## How it works

```mermaid
flowchart LR
    Z["Zotero + OpenReader"] -- "/v1/audio/speech<br/>interactive lane: always first" --> RT
    APP["Menu bar app +<br/>Audiobook Studio (SwiftUI)"] -- "/studio/* (this Mac, or another Mac<br/>through Tailscale with the remote key)" --> API
    subgraph SVC ["Lectern service · 127.0.0.1:8000 (FastAPI)"]
        API["Studio API"] --> JM["Job manager<br/>takes · render queue"]
        JM -- "batch lane: waits for Zotero" --> RT["GPU runtime<br/>one model owner"]
        RT --> D3["Drama 3 BF16 (MLX)"]
        JM --> LLM["LM Studio · Qwen3.8 27B<br/>cue enrichment"]
        JM --> QA["Whisper check +<br/>forced aligner"]
    end
    JM --> OUT[("~/Audiobooks<br/>.m4a per chapter + .m4b")]
```

- **One owner of the GPU.** A single worker runs every model call; Zotero requests go on an
  interactive lane, Studio work on a batch lane that yields between audio frames.
- **Never two big models at once.** The LLM (≈ 30 GB) and Drama 3 BF16 (≈ 77 GB) are swapped,
  not co-resident, and Zotero can always take the memory back.
- More: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Install

Requirements: an Apple Silicon Mac with plenty of memory (developed on an M4 Max with 128 GB),
macOS 26, [uv](https://docs.astral.sh/uv/), Xcode 26 (for the app), ffmpeg, and
[LM Studio](https://lmstudio.ai) with `qwen3.8-27b-mlx` for the Studio's cues.

```bash
scripts/install.sh --int8   # locked deps (uv.lock), pinned weights, 8-bit build, service, CLI
lectern menubar             # build and install the menu bar app (~/Applications/Lectern.app)
lectern doctor              # check dependencies, GPU, weights, memory, API, Tailscale
```

The installer leaves out two models. Without the one that times words, no word is highlighted or clickable:
a take follows the voice by sentence, a rendered chapter by paragraph. Without the one that makes a voice from
your description, `lectern doctor` reports `qwen3-voicedesign: missing` as a problem. Everything else works
without them; [how to add them](https://scottyang.org/lectern/docs/install.html#optional).

Then [docs/TAILSCALE.md](docs/TAILSCALE.md) for other devices. A second Mac that uses this service needs only the
app, not the installer: get the code there, `uv sync`, then `uv run lectern menubar --client`
([steps](docs/TAILSCALE.md#install-the-app-on-the-other-mac)). Rollback: [docs/UNINSTALL.md](docs/UNINSTALL.md).

<!-- lectern-rename: off -->
### Upgrading from Academic TTS

A Mac set up under the old name (`atts`, `~/Applications/Academic TTS.app`, `local.academic-tts.*`
agents, `~/Library/Application Support/academic-tts`) moves to the Lectern names in one command,
once nothing is rendering:

```bash
uv sync --frozen --extra dev              # after checking out the renamed code
.venv/bin/lectern migrate --dry-run       # the steps, nothing changed
.venv/bin/lectern migrate                 # stop the old agents, move data, logs, cache and settings, reinstall
```

OpenReader keeps working without new settings (same URL, token and port; the model id
`academic-tts` is still accepted), and `atts` stays an alias of `lectern`. Every step, and how to
roll back: [docs/UPGRADING.md](docs/UPGRADING.md).
<!-- lectern-rename: on -->

## Everyday use

The **menu bar item** (the waveform, top right) starts at login. Opening *Lectern* yourself
(Spotlight, Launchpad, `~/Applications`) shows the Audiobook Studio; the service keeps running
whether the app is open or not. **Settings** (⌘,) are grouped by what they change: voice and quality,
the library, performance, the connection to another Mac.

```text
lectern status                       service, loaded models, memory, cache
lectern load drama3-bf16 | unload    load now / free memory now
lectern idle 30 | 2h | never         release the model after this long without requests
lectern start | stop | restart       the service (launchd)
lectern studio books | sections BOOK the library; a book's sections, what is rendered and still to do
lectern studio import PATH…          add books (EPUB/PDF files, Apple Books .epub folders, folders)
lectern studio sample BOOK …         takes at several expressiveness levels + an HTML comparison
lectern studio render BOOK…          render what is still to do, in several books at once, each in its own style;
                                     --again: finished chapters too; --voice, --expr, --direction change the style
lectern studio jobs | job | queue    what's running and queued, with ETAs; reorder or hold the queue
lectern studio wait | pause | resume | cancel    one job, several, a book's, or --all
lectern studio outputs | takes | transcripts     where the audiobooks are; export takes and transcripts
lectern studio align-takes           word timings: takes from before they existed, Chinese takes before 27 Dec 2026
lectern voices design | list | page | add        make voices from the terminal, listen, keep them
lectern mcp                          the same, as an MCP server for AI agents
lectern logs [-f] | doctor | contract-test | token [--show | --rotate]
```

Every `lectern studio` command takes `--json` for scripts and agents. All of them, and the MCP server
(`claude mcp add lectern -- lectern mcp`): [docs/AUDIOBOOKS.md](docs/AUDIOBOOKS.md#command-line-and-automation)
and [docs/AGENTS.md](docs/AGENTS.md).

Processes show as **`lectern-service`** (service) and **`Lectern`** (app) in Activity Monitor.
<!-- lectern-rename: off -->
`atts`, the command's name before the rename, still works.
<!-- lectern-rename: on -->

## Voices

These come with Lectern:

| Voice | Model | Keeps up with playback to | Notes |
|---|---|---|---|
| `drama3-narrator` | Drama 3 BF16 | ≈ 1.7× | default (male narrator) |
| `drama3-2008` | Drama 3 BF16 | ≈ 1.7× | female |
| `drama3-2009` | Drama 3 BF16 | ≈ 1.7× | male |
| `drama3-2005` | Drama 3 BF16 | ≈ 1.7× | lighter male |
| `drama3-narrator-int8` | Drama 3, 8-bit experts | ≈ 1.9–2× | faster listening; swaps in in ~7 s |

All of them are synthetic: the narrator was made from a written description, the others by Drama 3 itself.
Make more, in English or Mandarin, on the Studio's **Voices** page
([docs/AUDIOBOOKS.md](docs/AUDIOBOOKS.md#voices)) or with `lectern voices`
([voices/README.md](voices/README.md)); what you keep stays on this Mac. Making one from a description needs
[one more model](https://scottyang.org/lectern/docs/install.html#optional).

Listen: [results/samples/](results/samples/) ·
measurements: [results/BENCHMARKS.md](results/BENCHMARKS.md) · models: [docs/MODELS.md](docs/MODELS.md).

## Memory, priority and restarts

- **Loaded on demand.** Nothing is loaded at start-up; the first sentence loads Drama 3 (~15–20 s).
  After 30 min without requests it's released, sooner under memory pressure — never mid-reading.
- **Zotero first.** Book work waits until Zotero has been quiet for 60 s, and a paragraph being
  generated is abandoned the moment Zotero asks ([results/PRIORITY.md](results/PRIORITY.md)).
- **Jobs survive restarts.** A render resumes at the paragraph where it stopped; the Mac is kept
  awake while a job runs.
- **After a reboot** with FileVault on, nothing runs until you log in once; then launchd starts the
  service and the menu bar app. `sudo fdesetup authrestart` skips the unlock screen once.

## Security and privacy

- The API listens on `127.0.0.1:8000` only; other devices reach it through Tailscale Serve
  (tailnet only, no Funnel), with a bearer token **and**, once you fill in
  `allowed_tailscale_logins`, an allowed Tailscale login (a tagged device has none and needs only the token).
- The Studio API answers this Mac, or another Mac through Tailscale Serve from an allowed login
  with a second key (the remote key, `lectern remote-key`; the Zotero key doesn't open it). Endpoints
  that take or change folders on the Studio stay local-only. It only writes under your home folder.
  On the other Mac the remote key lives in a private file (0600), never in logs or URLs.
- Logs record a hash of each text, never the text. Token, cache, voices and Studio data are
  private to your user (0600/0700). Runs offline from pinned weights (`HF_HUB_OFFLINE=1`).

## Documentation

| | |
|---|---|
| [AUDIOBOOKS.md](docs/AUDIOBOOKS.md) | the Audiobook Studio: workflow, voices, pauses, word timings, troubleshooting |
| [ARCHITECTURE.md](docs/ARCHITECTURE.md) | runtime lanes, memory policy, jobs, the Studio pipelines |
| [DRAMA3-CUES.md](docs/DRAMA3-CUES.md) | Drama 3's cue syntax and what calibration found |
| [OPENREADER.md](docs/OPENREADER.md) · [TAILSCALE.md](docs/TAILSCALE.md) | Zotero setup, remote access |
| [MODELS.md](docs/MODELS.md) · [TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) · [UNINSTALL.md](docs/UNINSTALL.md) | models, fixes, rollback |
| [voices/README.md](voices/README.md) | where the voices come from, making more, using your own |
| [UPGRADING.md](docs/UPGRADING.md) | moving a Mac from the old name to Lectern (`lectern migrate`) |
| [BACKLOG.md](docs/BACKLOG.md) | features planned for later, and paused work |
| [PROJECT.md](PROJECT.md) · [CLAUDE.md](CLAUDE.md) | a map of the code, and the rules for working on it |

## Development

```bash
uv sync --extra dev                       # or scripts/install.sh for the full setup
uv run pytest -q                          # service tests (fakes; no GPU or weights needed); -m "not slow" skips a few
scripts/test-service.sh                   # the same tests, in 4 processes at once
swift test --package-path apps/Lectern    # app tests
apps/Lectern/.build/debug/Lectern --demo --snapshot /tmp/shots   # screenshots, demo data
scripts/readme-images.sh                  # the images above, from results/app/
```

Work on a branch, keep both suites green, and see [PROJECT.md](PROJECT.md) for where things live.

## Credits

**Built with Fish Audio.** Drama 3 is © Fish Audio and used under the Fish Audio Community License
(personal, non-commercial use); its weights are downloaded at install time and are not part of
this repository. Speech checks use OpenAI's Whisper (large-v3-turbo) and word timings
Qwen3-ForcedAligner, both run locally through [mlx-audio](https://github.com/Blaizzy/mlx-audio).
Sample books come from Project Gutenberg.
