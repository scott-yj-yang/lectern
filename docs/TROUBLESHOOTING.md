# Troubleshooting

Start with `lectern doctor` — it checks dependencies, the GPU, weights, memory, disk, the
service, the API (including an OpenReader-shaped request) and Tailscale.

| Symptom | Likely cause | Fix |
|---|---|---|
| OpenReader: "Cannot reach …" | service down, or Tailscale off on the client | `lectern status`; on the client `curl https://<mac-studio>.<tailnet>.ts.net/health` |
| OpenReader: "the server rejected the API key (401)" | token missing/rotated | `lectern token --show`, paste into OpenReader's API key |
| 403 "This tailnet identity is not allowed" | request came through Serve from a login not in `config/local.toml` | add the login to `allowed_tailscale_logins`, `lectern restart` |
| "Unknown voice 'x'. Available voices: […]", or "Voice 'x' needs model 'y', which is not installed" | typo in OpenReader's Voices field, or the voice's model is not installed | use an id from the list |
| First sentence after a break takes 15–30 s | Drama 3 was released after the idle timeout (or never loaded since start-up) and is loading | press *Load now* in the menu bar before reading, or lengthen the timeout (`lectern idle 2h`) |
| Menu bar icon missing | it was quit (menu or Activity Monitor) | open **Lectern** (Spotlight / `~/Applications`), or `lectern menubar`; errors in `~/Library/Logs/lectern/menubar.err.log` |
| Nothing works after the Mac rebooted | FileVault: nothing starts until you log in | log in once (planned reboots: `sudo fdesetup authrestart`) |
| 503 "insufficient_memory" | macOS reports less free memory than the model needs + 4 GB | close large apps, or `lectern unload`; check `lectern status` |
| 503 "queue_full" | >16 requests waiting (several devices prefetching at once) | transient; OpenReader retries |
| Playback pauses between sentences above ~1.7× | Drama 3 BF16 generates at RTF ≈ 0.58 | use `drama3-narrator-int8` (≈ 1.9–2×) or listen slower |
| A sentence sounds wrong and *Retry* plays the same audio | the server cache returns the stored clip | `lectern cache-clear` (or send `X-ATTS-No-Cache: 1`) |
| A technical term is mispronounced | model's reading | add it to `config/pronunciations.toml` (normalization is on), or use OpenReader *Replacements* |
| Service keeps restarting | crash loop; launchd throttles restarts to every 15 s | `lectern logs`, `~/Library/Logs/lectern/launchd.err.log` |
| Port 8000 already in use | another local server | change `server.port` in `config/local.toml` and the Serve target |
| Service won't start; `launchd.err.log` says "run `lectern migrate`" | the code is Lectern but the data is still in the folder of the old name | `lectern migrate --dry-run`, then `lectern migrate` ([UPGRADING.md](UPGRADING.md)) |
| `lectern migrate` (or `lectern install`) says REFUSED | a render, take or calibration is running or waiting to run | pause it in the Studio (Rendering) or pause the queue, run it again; or `lectern migrate --force` (a render resumes after the move) |
| `lectern migrate` says STOP: both data folders exist | something created `~/Library/Application Support/lectern` before the migration | look inside it; if it holds only a fresh token, move it aside, then run `lectern migrate` again |

## Logs
* `lectern logs -f` — the gateway log (one line per request: voice, characters, a hash of the
  text, generation time, audio duration, RTF; never the text itself).
* `~/Library/Logs/lectern/launchd.err.log` — warnings and crashes.
* Of an error both hold its kind and the places in the code, never its message. The message of a failed job is in
  the app, and in `lectern studio job JOB`.

## Checking a single request
```bash
TOKEN=$(lectern token --show)
curl -s -o /tmp/t.mp3 -D - -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"model":"lectern","voice":"drama3-narrator","input":"Proprioception was impaired."}' \
  http://127.0.0.1:8000/v1/audio/speech | grep -i '^x-atts'
```
Headers report the cache state, generation seconds and audio seconds.

## Offline operation
The service sets `HF_HUB_OFFLINE=1`; weights are resolved from the local cache by pinned
revision. If `lectern doctor` reports a model as missing, re-run `scripts/install.sh` while online (with
`--int8` for `drama3-int8`). It doesn't fetch `qwen3-voicedesign`, which only making a voice from a description needs:
[add it](https://scottyang.org/lectern/docs/install.html#optional), or leave it missing.
