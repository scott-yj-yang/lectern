# Lectern on a second Mac: remote access, streaming, offline library — design

Date: 2026-12-09. Status: approved by the owner (approach and calls, in conversation).

## Intent

The owner reads on a 16 GB MacBook; Drama 3 (~77 GB) and the LLM live on the 128 GB Mac Studio.
The same Lectern app on the MacBook should talk to the Studio's service over Tailscale: browse
the library, read along, listen (streamed), tune and render — and keep its own **offline library**
of downloaded books and chapter audio that can be read and listened to with no connection.

Success: on the MacBook, open a Studio book, press play and hear it within ~2 s; download a book
and some chapters, turn Wi-Fi off, and still read with sentence/word highlighting and listen.

## Goals

1. **Remote key.** Remote access to `/studio/*` with a separate key that only the owner holds,
   accepted only from allowed Tailscale logins.
2. **Client mode** of the same app: connect to "This Mac" (today) or "Mac Studio over Tailscale".
3. **Streaming** chapter and take audio (play while downloading, seek anywhere).
4. **Read-along over the connection and offline** using the Studio's existing word timings.
5. **Offline library**: download a book (text, pages, cover), then each chapter's audio + timings
   individually or all rendered chapters; read and listen offline.
6. **Studio-only actions** get a remote form or are hidden; **Browse on Studio** (read-only view
   of rendered files, download any) behind a switch on the Studio, off by default.

## Non-goals

- Running Drama 3 or the LLM on the MacBook. Live reading, takes and renders need the Studio.
- Exposing anything outside the tailnet (Funnel stays off; the service stays bound to loopback).
- Syncing listening positions between Macs (each Mac keeps its own; see Offline).
- An iOS app.

## Anti-goals (would be a failure even if it works)

- The Zotero/OpenReader key (`api.token`) opening the Studio from another device.
- The key in any URL, log or crash report. Book text, titles or paths in logs (invariant 4).
- A remote caller changing which folders the Studio reads or writes, enabling Browse on Studio,
  or importing from a path on the Studio.
- Losing a downloaded chapter because the Studio re-rendered it (the old copy stays until the
  new one is downloaded).

## Constraints (from the project)

- CLAUDE.md invariants hold, with invariant 4 rewritten (below). Logs: counts, ids, hashes only.
- Contract changes on both sides: pytest API test + Swift model (lenient decoding) + decoding
  fixture + docs line. Test first. Branch per step, merge with both suites green.
- Private files 0600, dirs 0700. No new Python or Swift dependencies (no downloads).
- Service is reached remotely through Tailscale Serve at
  `https://<studio>.<tailnet>.ts.net` → `http://127.0.0.1:8000`; Serve adds
  `Tailscale-User-Login` and strips forged copies. Requests without that header are local.

## Approaches considered

- **Chosen: same app, client mode + local offline library.** One codebase; the owner asked for
  "the same app". Everything live goes to the Studio; Downloads are app-managed files.
- Separate reader-only app (shared LecternKit): smaller, but not the same app; dropped.
- Sync finished books through iCloud Drive: offline for free, but no streaming, no Studio
  control, and ~30 MB per audio hour against iCloud storage; dropped.
- Streaming mechanism: **AVAssetResourceLoader with Range requests** (chosen: documented API,
  key stays in a header) over HLS (needs segmenting; chapters are single faststart m4a files) and
  over signed short-lived URLs (a second credential kind to manage).

## Design

### 1. Remote key and auth (service)

- `lectern remote-key` creates `~/Library/Application Support/lectern/remote.token` (0600,
  `secrets.token_urlsafe(32)`), prints it once with the Studio's Tailscale address, and
  `--rotate` replaces it (the old key stops working at the next request; the running service
  re-reads the file when its mtime changes; an open `/studio/events` stream re-checks at each
  2 s status tick and ends). `lectern remote-key --show` prints it again.
  Config: `[auth] remote_token_file` (default above).
- A request is **remote** when it carries `Tailscale-User-Login`, **or** `X-Forwarded-For`, **or**
  a `Host` that is not loopback (`127.0.0.1`, `localhost`, `[::1]`, any port). *(Builder check,
  my call: Serve adds no login header for tagged devices; without this a tagged device holding
  the Zotero key would look local.)* A remote `/studio/*` request without a login is refused
  (403 `remote_not_configured`), so only untagged personal devices of allowed logins get in.
  `/v1/*` keeps today's rule. Rules:
  - Remote + login not in `allowed_tailscale_logins` → 403 (as today). **Remote access to
    `/studio/*` requires a non-empty allow-list** (fail closed): empty list → 403
    `remote_not_configured`.
  - Remote `/studio/*`: only the remote key is accepted; `api.token` → 403 `remote_key_required`.
  - Remote `/v1/*` and `/admin/*`: `api.token` (Zotero, unchanged) **or** the remote key.
  - Local requests: unchanged (`api.token`; the remote key is not needed locally).
- `this_mac_only` becomes `remote_rules`: remote callers are refused (403 `local_only`) on
  - `POST /studio/books` with `{path}` (remote imports upload instead, §6),
  - `PATCH /studio/settings` changing `output_dir`, `apple_books_dir` or `remote_browse`,
  - any endpoint that returns a Studio filesystem path for the caller to open is still allowed
    (the path is shown, not opened).
- Error JSON keeps the `{"error": {...}}` shape with a `code` the app maps to clear messages:
  `remote_key_required`, `remote_not_configured`, `local_only`, `browse_off`.
- `GET /studio/status` gains `caller: "local" | "remote"` and `gpu_percent` (service-side
  sampler: `ioreg -r -d 1 -c IOAccelerator` "Device Utilization %", at most every 5 s, cached, only for remote callers (forking the ~100 GB service every 2 s while a client's event stream is open is an unmeasured cost); null if
  unreadable). Logs record `remote` as a boolean per refused request, never the login.
- Invariant 4 becomes: "`/studio/*` is local, or remote through Tailscale Serve from an allowed
  login with the remote key; endpoints that take or change Studio paths stay local-only."

### 2. Client mode (app)

- Settings › Connection: **This Mac** | **Another Mac** (address field, remote key field).
  The key is stored in `~/Library/Application Support/Lectern/remote.key` (file 0600, dir 0700)
  on the client — like `api.token` on the Studio — never in UserDefaults, logs or URLs.
  *(Builder check, my call: the app is signed ad hoc, so its code identity changes with every
  build and a Keychain item would prompt for access after each update.)* `APIClient` takes a
  token provider (the api.token file for local, remote.key for remote). Switching reconnects (existing `reconnect(baseURL:)`).
- 401/403 map by `code` to specific messages ("This key is the Zotero key; paste the remote key
  from `lectern remote-key`", …) instead of the generic api.token message.
- `AppState.isRemote` (from the connection setting, confirmed by `status.caller`) drives:
  - hidden: Start/Stop/Restart Service, Open Log, Copy API Key, launch-at-login of the service;
  - Show in Finder / Open in Books → **Browse on Studio** (when allowed) and **Download**;
  - folder settings (output, Apple Books) shown read-only with "Change these on the Studio";
  - GPU graph fed by `status.gpu_percent` (a `GPUUtilizationSource` for remote);
  - "Service not running" copy names the Studio and suggests checking it is awake.
- The menu bar panel works the same remotely.

### 3. Streaming

- `StreamingAudio`: an `AVURLAsset` with a custom scheme (`lectern-stream://…`) and an
  `AVAssetResourceLoaderDelegate` that turns loading requests into HTTP Range GETs with the
  Bearer header, fills `contentInformationRequest` (type m4a/mp3, length from `Content-Range`,
  byte-range access) and streams data as it arrives. Used for chapter audio and takes when the
  file is not readable locally; local mode keeps playing files from disk.
- Service: chapter/take audio already are `FileResponse` (Starlette Range support); add tests
  that `Range` returns 206 + `Content-Range` + `Accept-Ranges: bytes`, also through the remote
  auth path.
- Live reading is unchanged (JSON with base64 MP3 per piece; works remotely, only latency).

### 4. Read-along

- Existing: `GET /studio/books/{id}/sections/{sid}/reading` (segments, sentences, words, timing
  `"words"` or `"paragraphs"`, `aligning`) and `POST …/align` (queues word timing).
- Remote: unchanged API; the reader streams the audio (§3) and highlights as today.
- Offline: a downloaded chapter stores its `reading` JSON next to its audio. If timing is
  `"paragraphs"`, downloading also queues `align` and re-fetches `reading` when the align job is
  done (job event or poll), replacing the stored JSON; until then the offline reader highlights
  by paragraph. *(Builder check, my call:)* download-triggered aligns keep the priority aligns
  have today (no change to `jobs.py`), and a download asks for **one align at a time**, waiting
  for it before asking for the next chapter's, so a "Download All Rendered" never queues a pile
  of aligns ahead of renders. Align cost gets measured with `bench/align_cost.py` after deploy.

### 5. Offline library (app)

- Store: `~/Library/Application Support/Lectern/Offline/<server-key>/<book_id>/` (0700), where
  `server-key` is a hash of the service address. Per book: `book.json` (the `GET /studio/books/{id}`
  model), `cover`, `pages/<sid>.html` (each section's page **as the service serves it** — it
  carries the paragraph marks the reader's highlighting needs; *builder check, my call*),
  `source/` (the stored EPUB extracted with `/usr/bin/ditto -x -k`, only for the pages'
  resources: CSS, images, fonts), `chapters/<sid>.m4a`, `chapters/<sid>.reading.json`,
  `manifest.json` (what is downloaded, render `job_id` per chapter, sizes, dates).
- Service: `GET /studio/books/{id}/source` returns the stored copy (EPUB/PDF) as a file.
- Download manager in LecternKit: per-book queue, sequential, resumable at chapter granularity
  (a half-written file is a `.part` and is redone), cancel, remove. Writes atomically.
- A chapter is **stale** when the Studio's newest render `job_id` differs; the Library shows
  "Update available"; the old copy plays until the new one replaces it.
- UI: Library gets a **Downloaded** filter and a badge (downloaded / partly / updating);
  book menu **Download for Offline** / **Remove Download**; Chapters tab: per-chapter download
  button, **Download All Rendered**, sizes; a Downloads section in Settings with total size.
- **Offline mode** (service unreachable, or the user picks "Work Offline"): Library shows only
  downloaded books; Read works from the store (text view, original pages, audio, highlighting);
  Tune/Render/queue show "Needs the Studio". Reading status and tag changes made offline are
  queued in `pending.json` with the time they were made and sent on reconnect. *(Builder check,
  my call — real last-write-wins:)* `PATCH /studio/library/{key}` and `/studio/library/batch`
  accept an optional `changed_at` (epoch seconds); the service keeps `updated_at` per record and
  ignores a change older than it (answers with the current record and `"stale": true`);
  library items include `updated_at`. Without `changed_at` a change applies as today.
  `changed_at` must be finite (inf/NaN → 400); one later than the Studio's clock (ms, a clock
  ahead) is clamped to now, never refused, since the app drops a refused offline change; the app
  also clamps it to its own clock before sending.
  Listening position stays per Mac.
- Local mode can use Downloads too (harmless), but the menus offer it only when remote.

### 6. Studio-only actions with a remote form

- **Import:** remote callers upload: `POST /studio/books/upload` (raw body, `X-Filename`
  header, ≤ 300 MB, `.epub`/`.pdf` only) → written to `<data>/uploads/` (0600) → existing
  import → the upload file is removed. Drag-and-drop and Import… use it when remote.
- **Apple Books in iCloud:** remote opening of a listed book still in iCloud calls
  `POST /studio/discovered/{id}/download`, which asks the Studio's own iCloud to fetch it
  (`brctl download <path>` on the Studio; reading, never writing the folder), then retries.
- **Browse on Studio:** service setting `remote_browse` (default false; changeable only
  locally). `GET /studio/files?path=` lists `{name, kind, size, mtime}` under the output folder;
  `GET /studio/files/content?path=` returns a file (Range-capable). Paths are relative, resolved
  and confined to the output folder (no `..`, no symlinks out); off → 403 `browse_off` for
  remote callers. App: a sheet opened from a book's menu at that book's folder; navigate,
  download a file or all to `~/Downloads/Lectern/`.

### 7. Getting the app onto the client Mac

*(Builder check, my call.)* `lectern menubar --client` builds and installs only the app and its
login agent from a checkout (needs uv and the Xcode command line tools) and never installs or
starts the service; on a Mac with no local service the app opens Settings › Connection on first
launch. `scripts/package-app.sh` zips a built app (`ditto -c -k --keepParent`) into
`dist/Lectern-app.zip` to copy over instead (docs: `scp` over Tailscale, or AirDrop then
`xattr -dr com.apple.quarantine ~/Applications/Lectern.app`). The remote key lives in a file,
so updates never prompt.

## Order of delivery (each a PR, usable on its own)

1. Remote access: §1, §2, §7, upload import, iCloud download remote, gpu_percent, docs.
2. Streaming + read-along over the connection: §3, §4 (online part).
3. Offline library: §5, §4 (offline part), `/source`.
4. Browse on Studio: §6 last bullet.

## Verification

- pytest: auth matrix (local/remote — remote by login header, by X-Forwarded-For, by Host —
  × api.token/remote key/none × allow-list empty/present × endpoint class), `changed_at`
  last-write-wins, Range 206, upload limits and cleanup, browse confinement (`..`, symlink,
  absolute), `remote_browse` only locally changeable, logs contain no login or path.
- Swift: token provider + remote.key file (0600, never logged), error-code messages,
  resource-loader range math with a stub transport, offline store (atomic writes, stale
  detection, pending changes flush), remote UI state (what is hidden), decoding fixtures.
- Snapshots (`--demo --snapshot`): Settings › Connection, Library with Downloaded badges,
  Chapters with download buttons, Browse on Studio sheet, an offline Library.
- Live, after deploy: from the Studio itself through `https://<studio>.ts.net` (Serve adds the
  identity header), check the auth matrix with curl, Range through Serve, SSE through Serve;
  the owner then tries the MacBook.

## Left to the builder

File layout inside LecternKit, view composition, exact copy beyond the error codes, download
concurrency (sequential is fine), how the app detects "unreachable" (existing connection state).

## Decisions made in the build (Part 1)

- `local_only` is checked per endpoint and first, before any disk access. Settings compare values, because the app
  sends its whole form; unchanged folders skip the home check.
- No remote key on the Studio gives `remote_not_configured`.
- While `remote.token` exists the service never binds beyond loopback, even with `LECTERN_ALLOW_NONLOCAL=1`.
- Switching connections clears every per-Studio state, and a Settings draft from the old Studio cannot be saved.
- The remote key is not accepted locally.
- 300 MB means 300 MiB.
- GPU sampled only for remote callers, at most every 5 s (owner's ruling; the spec first said 2 s), with `close_fds=False` (cost
  unmeasured until deploy).
- Apple Books folders are zipped with `ditto` before upload.
- The app has no service launch-at-login control to hide.
- Remote Settings saves leave out the Studio's folder keys (they are read-only remotely).
- In Settings › Connection, "Connect" applies both modes (it replaces "Apply" for This Mac, so a remote setup can
  switch back).
- Answers from a previous connection are dropped (a generation check on every request whose answer is stored).
- Host suffixes other than `:<digits>` after a loopback host count as remote.

## Decisions made in the build (Part 2)

- Streams read 512 KiB chunks.
- A 200 reply to a Range request is sliced to the requested bytes.
- A length change mid-stream reloads the chapter's reading and stream and resumes at the same sentence. A ranged reply
  with no total, or a 416 inside the announced length, counts as a changed file.
- Render identity is `job_id` and `audio.duration_s` (master's repackage keeps the job_id).
- A stream confirms once, after its first `info()`, that the reading it plays against is still the current render (one
  extra reading GET per stream start; cost unmeasured).
- Stream failures surface by code (the remote-key refusal copy for 401/403; unreachable for a lost connection) and
  unload the player.
- The same-sentence resume applies on the Read page; a chapter played from the chapter list stops with a message.
- Remote takes stream with no waveform.
- A remote reader never opens `audio.file`.

## Decisions made in the build (Part 3)

- Section texts are stored too.
- Each page's EPUB path is kept in the manifest.
- Offline resources are only CSS, images and fonts.
- The download queue persists in `queue.json`.
- A chapter is taken only when its timings name its audio's render; its audio is staged as `<sid>.next.m4a` and
  committed reading-first.
- Downloads and the offline store exist only in remote mode, and creating them touches no disk.
- Online, a stale copy is not played for the new render; offline the stored copy plays; a re-render never deletes the
  stored copy.
- A chapter is stale when its render's `job_id` OR its duration differs (master's repackage keeps the `job_id`).
- The manifest's per-chapter duration is the listing's `RenderedChapter.durationS` (0.1 s), compared with a 0.01 s
  tolerance; "same render" checks compare reading to reading (`job_id` and duration), never across precisions.
- Each chapter attempt reads the book listing once (for that duration); the commit drops the chapter's manifest entry
  first (crash-safe) and restores the old pair if the commit fails.
- Download-triggered aligns run one at a time after downloads, yield to new downloads, and are given up after 360 polls
  (about 1 h at 10 s).
- *(Final review, C6.)* A stored chapter with paragraph (or sentence) timings is looked at again whenever the Studio
  lists its book with the same render (`refreshDownloadState` → `DownloadManager.improveTimings`): it joins the same
  one-at-a-time align follow-up. The follow-up first reads the reading and takes words the Studio already has (no align,
  no GPU time); a re-rendered chapter is left alone. A given-up align is asked again at the next refresh (the Studio
  hands back its running job); a "turned off" answer stops refreshes from asking (until an align is accepted), and a
  failed align, or one that gave nothing finer, isn't asked again by refreshes (a new render downloaded is).
- *(Final review.)* A download stopped by a lost request while the app stays online goes on by itself: the app asks
  the manager at each connection and status update, which retries 5 s after the stop, then waits twice as long after
  each stop in a row (at most 5 min). A failed download says so in the banner (also inside Browse on Studio) and in
  Settings › Downloads; a refusal says that downloads stopped. A Browse download that loses the connection says so
  in the sheet.
- *(Final review.)* The library is saved for offline as soon as the first book is stored, so offline changes made
  before any later library read are kept. Back online, every reading the store stood in for is read again; a chapter
  playing from a stored copy the Studio has re-rendered since goes on in the Studio's render at the same sentence.
- *(Final review, C7.)* A pending change is sent with `changed_at` no later than this Mac's clock (a stamp that isn't
  a time is sent as now); the Studio clamps it to its own clock too.
- Work Offline pauses downloads and streams (the queue is kept) and resumes them when turned off; a brief drop keeps a
  stream playing, and a stream that loses the Studio falls back to the stored copy.
- Offline, nothing shows "Update available" (staleness is checked only against the Studio's listing).
- Pending changes are sent in order, one per change; they are also sent whenever the Studio becomes reachable (for
  example after a relaunch); an unreadable `pending.json` is set aside as `pending.json.corrupt`; a change refused with
  a permanent 4xx is dropped (401, 403, 408 and 429 keep it).
- "Update Download" is the manual update.
- Offline, the Library's Studio-only actions (Add to Render Queue, Import, Delete) are disabled.

## Decisions made in the build (Part 4)

- A malformed path (absolute, `~`, `..` or NUL) is 400; anything not inside the audiobooks folder is 404, like a
  missing one.
- Hidden names are neither listed nor served, also when reached through a symlink; symlinks pointing outside the folder
  are not listed.
- The Studio's own key files and data folder are never browsable, even with the audiobooks folder set to `~`. They are
  compared by file identity (device and inode), so letter case can't get round it. A key folder that contains the
  audiobooks folder isn't refused as a folder, but its key files are.
- Unreadable files and folders (the top included) answer 404; an audiobooks folder whose path can't be resolved (a
  symlink loop) 500. All with fixed messages, and nothing logged.
- `remote_browse` must be exactly `true`.
- The download is named as requested (the last part of the path asked for, also for a symlink).
- Folder reads, and resolving the folder, run off the event loop.
- "Download All" means the files of the folder shown (not its subfolders).
- The sheet opens at the book's folder name, or at the top when the book has none or it is gone.
- `+` in a query value is sent as `%2B` (the service reads the query as a form, where `+` is a space).
- Each download claims its name first (`O_EXCL`), so it never replaces a file; a name whose `.part` exists counts as
  taken.
- A file that changes mid-download is fetched once more, then given up with a message (nothing kept).
- In a downloaded file's name `/`, `:` and leading dots become `-`; an empty name is "Untitled".
- Remote Settings saves never send `remote_browse`.
- The app and the Studio use the same `browse_off` sentence.
- Closing the sheet ("Stop and Close") stops a download in progress; the files already saved stay.
- Another Mac sees the switch change at its next settings read (when it connects, reconnects or sees the service
  restart); a switch turned off shows as `browse_off` in the sheet, and a `browse_off` answer also hides the book
  menu's item at once.
- *(Final review.)* For `remote_not_configured` the app shows the Studio's own message (its three causes need
  different fixes); the other codes keep the app's fixed copy. The demo's Browse sheet downloads nothing.
