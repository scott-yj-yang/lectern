# academic-tts

Private, local text-to-speech for reading scientific papers in **Zotero + OpenReader**, served
from a Mac Studio (M4 Max, 128 GB) to your devices over Tailscale.

* **Fish Audio Drama 3** (BF16, loaded on demand) with a persistent synthetic narrator voice, plus an
  8-bit build of the same official weights for faster listening.
* One OpenAI-compatible endpoint and one model id (`academic-tts`); the voice picks the engine.
* Scientific text normalization (symbols, units, scientific notation, abbreviations).
* Native MLX on the Apple GPU, no cloud, no Docker, no paid APIs. Paper text never leaves the Mac.

* **Audiobook Studio**: turn DRM-free EPUBs (and text PDFs) into chapter-split audiobooks
  (`.m4a` per chapter + one `.m4b`) read by the same voice, with an on-device LLM (LM Studio,
  Qwen3.8 27B) adding Drama 3 delivery cues; tune on a sample first, then render the book.
  Zotero always goes first. Guide: [docs/AUDIOBOOKS.md](docs/AUDIOBOOKS.md).

Built with Fish Audio.

## OpenReader settings (Zotero → Settings → OpenReader → OpenAI Compatible)
| Field | On the MacBook | On the Mac Studio |
|---|---|---|
| Base URL | `https://<mac-studio>.<tailnet>.ts.net` | `http://127.0.0.1:8000` |
| API key | `atts token --show \| pbcopy` on the Mac Studio, then paste | same |
| Model | `academic-tts` | same |
| Voices | empty (auto) | same |

Voices appear under **Multilingual** in Read Aloud's voice menu. Speed is set with Read Aloud's
slider (the server always generates at 1×). Details: [docs/OPENREADER.md](docs/OPENREADER.md).

## Voices
| Voice id | Model | Keeps up with playback to | Use |
|---|---|---|---|
| `drama3-narrator` | Drama 3 BF16 | ≈ 1.7× | **default** (male narrator) |
| `drama3-2008` | Drama 3 BF16 | ≈ 1.7× | female voice |
| `drama3-2009` | Drama 3 BF16 | ≈ 1.7× | male voice |
| `drama3-2005` | Drama 3 BF16 | ≈ 1.7× | lighter male voice |
| `drama3-narrator-int8` | Drama 3, 8-bit experts (local build from official `78e5ab7`) | ≈ 1.9–2× | faster listening; swaps in in ~7 s |

Qwen3-TTS was evaluated (faster: keeps up at 2×) and removed by choice; see
[docs/MODELS.md](docs/MODELS.md) to bring it back. Measurements: [results/BENCHMARKS.md](results/BENCHMARKS.md).
Listen: [results/samples/](results/samples/).

## Day-to-day control
**Menu bar** (the waveform icon, top right; starts at login): the **Academic TTS** app, a SwiftUI
panel showing whether Drama 3 is in memory and how many GB, Zotero activity, the audiobook job
(phase, progress, time left, pause/resume), and the memory bar. From it you can **Load now** /
**Unload now**, choose **Unload Drama 3 when idle for** 5 min … 2 h / Never, open the **Audiobook
Studio** window, and (⋯ menu) start, stop or restart the service, copy the API key or open the log.
Opening **Academic TTS** yourself (Spotlight, Launchpad or `~/Applications`) shows the Audiobook
Studio window, whether or not the app is already running; at login it starts menu-bar-only. If you
quit it, opening it brings it back; the service itself keeps running either way.
(`atts menubar --python` brings back the old PyObjC menu instead.)

**Memory policy:** nothing is loaded at start-up; the first speech request (or *Load now*) loads
Drama 3 (~15–20 s). After **30 min** without requests it is released (back to ~60 MB), sooner
if macOS reports memory pressure (10 min idle at "warn", 1 min at "critical"). It never unloads
in the middle of reading. *Stop service* frees everything. The Studio's LLM (≈ 30 GB) is never
loaded at the same time as Drama 3 BF16, and Zotero can always take its memory back.

**Zotero first:** speech requests run on an interactive lane that always goes before Audiobook
Studio work; a book paragraph being generated is abandoned the moment Zotero asks and redone
later, and book work waits until Zotero has been quiet for 60 s (measured: `results/PRIORITY.md`).

```
atts status                 # service, loaded models, memory, cache
atts idle 30 | 2h | never   # idle release timeout (persists; same as the menu bar picker)
atts load drama3-bf16       # load now;  atts unload [model]  frees memory now
atts models                 # each model: loaded?, policy, pinned weights revision
atts resident drama3-bf16   # opt-in: keep a model loaded permanently (atts idle 30 undoes it)
atts warmup drama3-narrator # load + one short synthesis
atts logs [-f]              # request log (no paper text)
atts start | stop | restart | menubar
atts studio import PATH | books | sample … | render … | jobs | calibrate | status   # docs/AUDIOBOOKS.md
atts doctor                 # deps, GPU, weights, memory, disk, API, Tailscale, OpenReader request
atts contract-test          # OpenReader's own provider code against the server
atts cache-clear | token [--show | --rotate] | benchmark ...
```
Processes are listed as **`academic-tts`** (service) and **`AcademicTTS`** (menu bar app) in Activity Monitor, `ps` and Login Items.

## After a restart of the Mac
* **FileVault is on**, so after any reboot the Mac waits at the unlock screen and *nothing* runs
  (not Tailscale, not this service) until you log in once. A system daemon would not change that.
* After login: launchd starts the service (nothing loaded yet) and the menu bar item. The first
  sentence you play loads Drama 3 (~15–20 s; longer right after a reboot while the weights are
  read from disk).
* Tailscale (App Store version) must be set to open at login; `tailscale serve --bg` routes persist.
* Crash → launchd restarts it (15 s throttle). A dead or hung GPU worker → the watchdog exits
  the process so launchd restarts it. Planned reboots (e.g. updates): `sudo fdesetup authrestart`
  skips the FileVault screen once, so everything comes back without you.

## Install / reproduce
```bash
scripts/install.sh --int8     # pinned deps (uv.lock), pinned weights, 8-bit build, service, CLI
```
Then [docs/TAILSCALE.md](docs/TAILSCALE.md). This machine's actual address is in the git-ignored `docs/LOCAL-ENDPOINT.md`. Rollback: [docs/UNINSTALL.md](docs/UNINSTALL.md).

## Layout
```
config/        academic-tts.toml ([studio] section)  models.toml (pinned revisions)  voices.toml
               pronunciations.toml  cues.toml (calibrated Drama 3 cue palette)
               local.toml (git-ignored: allowed tailnet logins, residency choice)
src/academic_tts/  app.py (API) runtime.py (GPU worker: interactive + batch lanes) engines.py (MLX)
               audio.py cache.py normalize.py cli.py doctor.py server.py menubar.py (fallback menu)
src/academic_tts/studio/  ingest (EPUB/PDF) enrich (LLM cues) synth (preemptible Drama 3) jobs
               pipelines (take/render/calibrate) assemble (m4a/m4b) checks (Whisper) api (/studio)
apps/AcademicTTS/  SwiftUI menu bar panel + Audiobook Studio window (SwiftPM; scripts/build-app.sh)
launchd/       LaunchAgent templates     scripts/  install, uninstall, build-app, fetch-openreader
tests/         API contract, runtime lanes, studio (pytest); OpenReader contract (node)
bench/         corpus, benchmark, analysis, normalization A/B, priority test, report
results/       BENCHMARKS.md, PRIORITY.md, cues/ (calibration), audiobook-samples/, samples
docs/          ARCHITECTURE, AUDIOBOOKS, DRAMA3-CUES, OPENREADER, TAILSCALE, MODELS, TROUBLESHOOTING, UNINSTALL
```

## Security and privacy
* API on `127.0.0.1:8000` only; other devices reach it only through Tailscale Serve (tailnet
  only, no Funnel, no port forwarding).
* Bearer token **and** a Tailscale identity allowlist (another user's device is in the tailnet;
  Serve replaces any forged identity header — verified).
* Logs hold a hash of each text, never the text. Cache, voices, token, logs: 0600/0700.
* Runs offline (`HF_HUB_OFFLINE=1`) from pinned weights. The RTX 5090 workstation is not used.
