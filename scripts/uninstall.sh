#!/bin/zsh
# Roll back academic-tts. By default removes only the service, the Serve route and the CLI link;
# data is removed only with explicit flags, and each step says what it deletes.
#   scripts/uninstall.sh                 stop service, remove launchd agent, Serve route, `atts` link
#   scripts/uninstall.sh --cache         also delete cached audio (~/Library/Caches/academic-tts)
#   scripts/uninstall.sh --models        also delete the downloaded/converted weights (~157 GB)
#   scripts/uninstall.sh --all           everything above plus token, logs and the venv
set -euo pipefail
cd "$(dirname "$0")/.."
TS=$(command -v tailscale || echo /Applications/Tailscale.app/Contents/MacOS/Tailscale)
CACHE=0; MODELS=0; ALL=0
for arg in "$@"; do
  case "$arg" in
    --cache) CACHE=1 ;;
    --models) MODELS=1 ;;
    --all) CACHE=1; MODELS=1; ALL=1 ;;
    *) echo "unknown option $arg"; exit 2 ;;
  esac
done

echo "==> launchd agent"
[[ -x .venv/bin/atts ]] && .venv/bin/atts uninstall || {
  launchctl bootout "gui/$(id -u)/local.academic-tts.gateway" 2>/dev/null || true
  rm -f "$HOME/Library/LaunchAgents/local.academic-tts.gateway.plist"
}

echo "==> Tailscale Serve route (only ours; other routes are left alone)"
"$TS" serve --http=80 off 2>/dev/null || true
"$TS" serve --https=443 off 2>/dev/null || true
"$TS" serve status || true

echo "==> CLI link"
[[ -L "$HOME/.local/bin/atts" ]] && rm "$HOME/.local/bin/atts"

if (( CACHE )); then
  echo "==> deleting cached audio"
  rm -rf "$HOME/Library/Caches/academic-tts"
fi
if (( MODELS )); then
  echo "==> deleting model weights"
  # The HF cache keeps large files in a shared blob store; only `hf cache rm` frees them.
  uv run hf cache rm -y model/mlx-community/fish-audio-drama-3-bf16 model/fishaudio/drama-3 \
    model/mlx-community/whisper-large-v3-turbo-asr-fp16 2>/dev/null || true
  rm -rf "$HOME/Library/Application Support/academic-tts/models"
fi
if (( ALL )); then
  echo "==> deleting token, logs and virtualenv"
  rm -rf "$HOME/Library/Application Support/academic-tts" "$HOME/Library/Logs/academic-tts" .venv
fi
echo "done. Remove the OpenAI Compatible server from OpenReader's settings in Zotero."
