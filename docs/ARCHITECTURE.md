# Architecture

```
 MacBook (M2 Pro)            Mac Studio (M4 Max, 128 GB)
 ┌──────────────────┐        ┌───────────────────────────────────────────────────────────────┐
 │ Zotero 10        │        │ Tailscale Serve (tailnet only, no Funnel)                     │
 │  └ OpenReader    │  WireGuard  https://<mac-studio>.<tailnet>.ts.net/  (:443)  │
 │    "OpenAI       │───────────▶  (HTTPS only; Let's Encrypt cert renewed by Tailscale) │
 │    Compatible"   │        │        │ adds Tailscale-User-Login                            │
 └──────────────────┘        │        ▼                                                      │
                             │ Lectern gateway  127.0.0.1:8000  (launchd, 1 process)         │
                             │   FastAPI: auth → voice routing → [normalize] → disk cache    │
                             │            → single-flight → bounded GPU queue (16)           │
                             │        ▼                                                      │
                             │   GPU worker thread (the only thread that touches MLX)        │
                             │     drama3-bf16       Fish Audio Drama 3 BF16   on demand, 30 min│
                             │     drama3-int8       Drama 3 8-bit experts     lazy, 30 min  │
                             │        ▼                                                      │
                             │   trim silence → gain/peak limit → ffmpeg encode (mp3 …)      │
                             └───────────────────────────────────────────────────────────────┘
```

## Request path (`POST /v1/audio/speech`)
1. **Auth** — bearer token (`~/Library/Application Support/lectern/api.token`, 0600), and,
   for requests that came through Tailscale Serve, the `Tailscale-User-Login` header, if there is one, must be in
   `allowed_tailscale_logins` (git-ignored `config/local.toml`) unless that list is empty.
   Serve strips client-supplied copies
   of that header, and the server only listens on loopback, so it cannot be spoofed from the tailnet.
2. **Routing** — the only model is the virtual `lectern` (empty model also accepted, and so is the
   id from before the rename, `legacy.MODEL_ALIASES`; `/v1/models` lists both); the
   `voice` selects a profile in `config/voices.toml`, which names an engine/model in
   `config/models.toml`. Unknown fields, voices and models are 400s whose message lists the valid
   values (OpenReader shows that message to the user).
3. **Normalization** (on by default; per-request `X-ATTS-Normalize: on|off`).
4. **Cache** — key = SHA-256 of (voice fingerprint = weights revision + speaker/instruct/reference
   audio hash/sampling/gain, spoken text, normalizer version, speed, format, encoder settings).
5. **Single-flight** — identical in-flight requests (two devices, one paper) share one synthesis.
6. **GPU queue** — bounded; full → 503 + `Retry-After`. A queued job whose client disconnected
   (an OpenReader skip; verified through Tailscale Serve) is dropped before it starts. A started job always finishes and is cached,
   so a client that timed out gets it instantly on retry.
7. **Plausibility check** — audio length vs. text length and level; implausible output (run-away
   autoregressive generation, near-silence) is regenerated once and never cached.
8. **Post-processing** — leading/trailing silence trimmed to 30/150 ms (OpenReader inserts its own
   sentence pause), optional per-voice gain, peak limit −0.3 dBFS, then ffmpeg encoding
   (mp3 128 kbps CBR by default; also wav, flac, opus, aac, pcm).

## Engine
* **Drama 3** with a fixed reference voice: mlx-audio keeps the encoded reference and its
  prefilled system prefix in a small LRU keyed by the audio content, so every sentence-level
  request reuses the same speaker conditioning (consistent identity, no re-encoding). Long text
  is chunked by mlx-audio (~300 bytes, each chunk sees the first and previous one as history).
* The Qwen3-TTS engine code remains (with sentence chunking: one-pass generation of ~4,000
  characters degenerated into babble in testing) but no Qwen model is configured.

## Lifecycle, memory and robustness
* Nothing is loaded at start-up. A model loads on its first request (Drama 3 BF16: ~13 s from
  the OS page cache, 70 GB footprint) and is released after `idle_unload_s` without requests
  (default 30 min; measured: footprint back to ~250 MB). Under macOS memory pressure an idle
  model goes sooner: 10 min at "warn", 1 min at "critical". Never while a job runs or waits.
* A model unloaded on purpose (idle, pressure, by hand) is not reloaded automatically; only a
  start-up preload that failed is retried. `lectern resident <model>` opts back into "always loaded".
* Policy changes apply live (`POST /admin/policy`) and persist in `config/local.toml`
  (`lectern idle`, the menu bar).
* The 96 GB budget means BF16 and 8-bit never co-reside: loading one releases the other.
* Menu bar control: the SwiftUI app `apps/Lectern` (built by `scripts/build-app.sh`), launched by
  its own launchd agent `local.lectern.menubar`, talking to the local API with the token
  (`lectern/menubar.py`, the earlier PyObjC menu, remains as `lectern menubar --python`). Quitting it (menu or
  SIGTERM) exits 0, which `KeepAlive: SuccessfulExit=false` leaves closed; opening
  `~/Applications/Lectern.app` again brings it back (with `--python`, `lectern/macapp.py` installs a
  shell launcher bundle there instead, which kickstarts or bootstraps the agent).
* Before a load, macOS-reported available memory must reach the model's estimate + 4 GB
  (waiting up to 15 s for memory released by an unload); otherwise 503 instead of swapping.
  Failed preloads (e.g. memory tight right after login) are retried every minute.
* MLX's freed-buffer cache is capped at 4 GB (process-local). No system setting changed.
* One GPU worker serializes all inference. A watchdog exits the process if that worker dies or
  a job runs longer than 15 minutes; launchd (KeepAlive on failure) restarts it.
* `GET /health`: `status` (alive), `ready`, and `loaded` (models currently in memory).
* The process runs as `.venv/bin/lectern-service`, a real copy of the venv's ~50 KB python stub
  (a symlink would be resolved back to `python3.12` by Activity Monitor), with `.venv/lib`
  linking the interpreter library. `lectern install/start/restart/doctor` keep it current.

## Zotero first: interactive and batch lanes
* The GPU worker takes jobs from two lanes. **Interactive** (bounded FIFO): `/v1/audio/speech`
  (OpenReader) and `/admin/*`. **Batch** (priority queue: take > voices > render > calibration): all
  Audiobook Studio work.
* An interactive job always runs first. A batch job starts only when no interactive request has
  arrived or finished for `studio.batch_holdoff_s` (60 s), so book work pauses while you read.
* Preemption: batch narration checks `runtime.preempt_requested()` before every generated frame
  (~46 ms of audio); when an interactive job is queued it abandons the paragraph (`Preempted`) and the
  job manager redoes it after the hold-off.
* Memory handover: before any model load the runtime offers registered *memory-yield hooks* the
  chance to free memory. The Studio's hook unloads its LM Studio instance (`atts-enricher`) whenever
  it is loaded, so the LLM (≈ 30 GB) and Drama 3 BF16 (≈ 77 GB) are never resident together; an
  interrupted enrichment step is redone later. Renders evict Drama 3 for the LLM only after
  `studio.enrich_holdoff_s` (300 s) of Zotero silence. A voice's sample runs on the interactive lane too, but nobody is
  reading: after one the LLM waits for `studio.batch_holdoff_s` only.

## Audiobook Studio (`lectern.studio`, `/studio/*`)
```
SwiftUI app (menu bar panel + Studio window) ──HTTP /studio/* + SSE──▶ Lectern service
  ingest (EPUB lxml / PDF PyMuPDF) → Book (sections, paragraphs; text never changes)
  jobs: JobManager thread, one job at a time, steps with stable keys (resume after crash)
    take:      enrich → narrate units → take.m4a + take.json (segments, cue offsets, timings)
    render:    extract → enrich (4 windows at a time) → per chapter: narrate units → .m4a → .m4b
    voices:    per new voice: design (Drama 3, or Qwen and then Drama 3 again) → Whisper + pitch, pace → candidates folder
    calibrate: probe sentences ± each cue → Whisper + signal metrics → config/cues.toml
  enrich: LM Studio JSON edits (sentence, kind, cue, phrase) → offsets over the text (verified)
  synth:  Drama 3 generation per paragraph with history (chapter's first chunk + previous chunk)
  checks: plausibility + Whisper WER per paragraph (one retry); assemble: ffmpeg AAC −18 LUFS, m4b
```
State lives in `~/Library/Application Support/lectern/studio/` (books, takes, jobs, enrichment
cache); finished books in `~/Audiobooks/`. Details and the workflow: [AUDIOBOOKS.md](AUDIOBOOKS.md).

## Files
| What | Where |
|---|---|
| Code, config, docs, benchmark | this repository |
| Machine-specific config (allowed logins) | `config/local.toml` (git-ignored, 0600) |
| API token | `~/Library/Application Support/lectern/api.token` (0600) |
| Converted 8-bit Drama 3 | `~/Library/Application Support/lectern/models/` |
| Hugging Face weights (pinned) | `~/.cache/huggingface/hub/` |
| Audio cache (2 GB LRU) | `~/Library/Caches/lectern/audio/` (0700/0600) |
| Logs (10 MB × 5 rotation) | `~/Library/Logs/lectern/` (0700) |
| launchd agent | `~/Library/LaunchAgents/local.lectern.gateway.plist` (process `.venv/bin/lectern-service`) |
| Menu bar app (SwiftUI) | `~/Applications/Lectern.app`, agent `local.lectern.menubar` |
| Audiobook Studio data | `~/Library/Application Support/lectern/studio/` (0700) |
| App preferences | defaults domain `local.lectern.app` |
| Finished audiobooks | `~/Audiobooks/<Author> – <Title>/` |

## Privacy
Logs record voice, character count, timings and a 10-hex-digit hash of the text — never the
text (unless `server.log_text = true`). Of an error they record its kind and the places in the code it
came through, not its message: that can quote a book or name its file. The service runs with `HF_HUB_OFFLINE=1`; after the
one-time downloads nothing leaves the machine except audio to your own tailnet devices.
