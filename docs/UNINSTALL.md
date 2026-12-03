# Uninstall and rollback

Everything this project changed on the Mac Studio, and how to undo it:

| Change | Undo |
|---|---|
| launchd agents `~/Library/LaunchAgents/local.academic-tts.{gateway,menubar}.plist` | `atts uninstall` (removes both and the app below) |
| `~/Applications/Academic TTS.app` (re-opens the menu bar item) | `atts uninstall`, or move it to the Trash |
| Tailscale Serve route `https://…ts.net/ → 127.0.0.1:8000` | `tailscale serve --https=443 off` |
| Tailnet HTTPS certificates (enabled in the admin console) | admin console → DNS → HTTPS Certificates → Disable (affects the whole tailnet) |
| `~/.local/bin/atts` symlink | `rm ~/.local/bin/atts` |
| `.venv/bin/academic-tts` and `academic-tts-menu` launchers | removed with the venv |
| Audio cache `~/Library/Caches/academic-tts` | `rm -rf ~/Library/Caches/academic-tts` (also caches OpenReader's source for the contract test) |
| Token `~/Library/Application Support/academic-tts/api.token` | delete the directory (also holds the 8-bit Drama 3 model) |
| 8-bit Drama 3 build (42 GB) | `rm -rf ~/Library/Application\ Support/academic-tts/models` |
| Hugging Face weights (~115 GB; shared blob store) | `uv run hf cache rm model/mlx-community/fish-audio-drama-3-bf16 model/fishaudio/drama-3 model/mlx-community/whisper-large-v3-turbo-asr-fp16` (deleting the folders alone frees nothing: large files live in `hub/blobs/`) |
| Logs `~/Library/Logs/academic-tts` | `rm -rf ~/Library/Logs/academic-tts` |
| `~/.ssh/known_hosts` entry for `scotts-macbook-pro-14` (added by a connectivity probe) | `ssh-keygen -R scotts-macbook-pro-14` |

`scripts/uninstall.sh` does the first three; `--cache`, `--models` and `--all` add the rest,
each printing what it deletes.

Not changed (nothing to roll back): system sleep, `iogpu.wired_limit_mb` and other sysctls,
tailnet ACLs, Tailscale Funnel, other launchd agents, Zotero and its
plugins, any other Python environment, the RTX 5090 workstation.

In Zotero, remove or disable the OpenAI Compatible server in OpenReader's settings.
