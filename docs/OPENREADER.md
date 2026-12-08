# Zotero OpenReader integration

Verified against OpenReader's source at commit `dc5c59d` (1.17.5-beta, 2026-11-30; release
1.17.4 has the same provider code) and by running the plugin's **own** provider module
(`src/core/providers/compatible.ts`) against this server: `lectern contract-test`.

## Settings (OpenReader → *OpenAI Compatible*)
| Field | Value |
|---|---|
| Enabled | on |
| Base URL | `https://<mac-studio>.<tailnet>.ts.net` (from any tailnet device). On the Mac Studio itself `http://127.0.0.1:8000` also works. With or without `/v1` — OpenReader strips it. |
| API key | the token: on the Mac Studio run `lectern token --show` and paste it |
| Model | `lectern` <!-- lectern-rename: keep -->(set up before the rename with `academic-tts`? that id is still accepted) |
| Voices | leave **empty** (the server publishes its list), or type `drama3-narrator, drama3-2008, drama3-2009, drama3-2005, drama3-narrator-int8` |
| Extra headers | empty. Optional: `X-ATTS-Normalize: off` to disable scientific text normalization for this device (on by default) |

Press **Test connection**: it lists models and voices and synthesizes "Hi" with the first voice (Drama 3 BF16: ~1 s if loaded; if it was released, use the menu bar's *Load now* first — the test allows only 15 s).
Voices appear in Zotero's Read Aloud voice menu under **Multilingual** (OpenReader files voices of
OpenAI-compatible servers under the `mul` locale), labelled "Drama 3 · Narrator (BF16)" and "Drama 3 · Narrator (8-bit, faster)".

Switching voices is just picking another one there; the server address and model never change.

## What OpenReader actually does (from its source)
| Topic | Behaviour | Consequence here |
|---|---|---|
| Request | `POST {base}/v1/audio/speech` with exactly `{model, voice, input, response_format: "mp3"}` | Implemented; anything else is rejected explicitly |
| Speed | **Never sent.** Audio is always made at 1×; Read Aloud's slider time-stretches it on playback (WSOLA, copied from Zotero) | No double speed-up. The server's `speed` field exists only for other clients |
| Audio check | Reply types `text/*`, `json`, `html`, `xml` are refused as "not audio" | Replies are `audio/mpeg` |
| Errors | Quotes `error.message` / `error.param` from OpenAI-style JSON | Messages name the valid voices/models |
| Auth | `Authorization: Bearer <API key>` when the key is set; extra headers from the *headers* field | Bearer token required |
| Model probe | `GET /v1/models` (`{data:[{id}]}`) | Lists `lectern` and its pre-rename alias (`legacy.MODEL_ALIASES`); speech accepts either |
| Voice list | `GET /v1/audio/voices`, parsed as `{voices:[{id, name}]}`; typed voices win | Lists installed voices only |
| Long segments | Over 4,096 characters: split at sentence ends, all pieces requested **at once**, MP3s joined (ID3/Xing stripped) | Works (contract test: 4,388 chars → 312 s of audio) |
| Timeout | 60 s per synthesis (`DEFAULT_SYNTHESIS_TIMEOUT_MS`), 15 s for *Test connection* | Queue waits are capped at 55 s; a started job is finished and cached so a retry is instant |
| Prefetch | Defaults: **5 sentences ahead, 2 requests at once** (pane: 3–20 / 1–5), ordered by risk of arriving late; the sentence being played is requested immediately on top | Server serializes on one GPU; queued requests are dropped when OpenReader aborts them (skip) |
| Cache | In-memory LRU, 64 MiB, per Zotero process (lost on restart, not shared between Macs) | Server adds a 2 GB disk cache shared by all devices |
| Highlighting | No timestamps from OpenAI-compatible servers → **sentence-level** highlighting | As designed (no forced alignment) |
| Pauses | Adds 200 ms between sentences and before paragraphs (adjustable, divided by speed) | Server trims model silence so pauses don't stack |
| Text | Already strips `[…]` and `<…>` (numeric citations) and applies your *Replacements* | Server normalization expands symbols and keeps citations by default |

## Recommended reading setup
* **`drama3-narrator`** (BF16) up to about 1.7×. The first sentence after a break of 30+ min
  takes ~15–20 s while the model loads; press *Load now* in the menu bar before you start to avoid it.
* **`drama3-narrator-int8`** if you listen at 1.8–2×. Selecting it swaps the models (~7 s for
  the first sentence); either one is released after 30 idle minutes.
* Prefetch defaults (5 sentences, 2 requests) are fine; more requests do not help, the GPU
  generates one sentence at a time.
* If *Test connection* times out, Drama 3 was not in memory and is still loading (the test
  allows 15 s): press *Load now* in the menu bar (or `lectern load drama3-bf16`) and test again.

## Testing on the MacBook (manual — could not be automated from the Mac Studio)
1. Tailscale connected on the MacBook. In Terminal:
   ```bash
   curl -s https://<mac-studio>.<tailnet>.ts.net/health
   ```
   expect `{"status":"ok","worker_alive":true}`.
2. Enter the settings above in Zotero → OpenReader, press *Test connection*.
3. Open a PDF, start Read Aloud, pick a voice from *Multilingual*, try 1×, 1.5× and 2×.
