#!/bin/zsh
# Reproducible install of academic-tts on an Apple Silicon Mac.
#   scripts/install.sh            Drama 3 BF16 (resident default), service, CLI
#   scripts/install.sh --int8     also build the 8-bit Drama 3 from the official weights
# Every model is pinned to the revision in config/models.toml. Nothing here needs sudo.
set -euo pipefail
cd "$(dirname "$0")/.."
PROJECT="$PWD"
WITH_INT8=0
for arg in "$@"; do
  case "$arg" in
    --int8) WITH_INT8=1 ;;
    *) echo "unknown option $arg"; exit 2 ;;
  esac
done

[[ "$(uname -m)" == "arm64" ]] || { echo "Apple Silicon required"; exit 1; }
command -v uv >/dev/null || { echo "install uv: https://docs.astral.sh/uv/"; exit 1; }
command -v ffmpeg >/dev/null || { echo "install ffmpeg: brew install ffmpeg"; exit 1; }

echo "==> Python environment (uv.lock)"
uv sync --frozen --extra dev

hf_get() {  # repo revision
  echo "==> $1 @ ${2:0:12}"
  uv run hf download "$1" --revision "$2" >/dev/null
}
hf_get mlx-community/whisper-large-v3-turbo-asr-fp16      624c19c9af5603fa73b83bce14d4aeea96156d18   # benchmark ASR only
FREE_GB=$(df -g "$HOME" | awk 'NR==2{print $4}')
(( FREE_GB > 100 )) || { echo "Drama 3 BF16 needs ~72 GB; only ${FREE_GB} GB free"; exit 1; }
hf_get mlx-community/fish-audio-drama-3-bf16 8c5496f9af370bb9342ab98130b27b5389d1b1cb
if (( WITH_INT8 )); then
  DST="$HOME/Library/Application Support/academic-tts/models/fish-audio-drama-3-8bit-78e5ab7"
  if [[ ! -f "$DST/config.json" ]]; then
    hf_get fishaudio/drama-3 78e5ab79e49aa9a25abe8799eff2c4d73a1c3216
    SRC=$(uv run python -c "from huggingface_hub import snapshot_download as s; print(s('fishaudio/drama-3', revision='78e5ab79e49aa9a25abe8799eff2c4d73a1c3216', local_files_only=True))")
    mkdir -p "$(dirname "$DST")"
    echo "==> converting Drama 3 to 8-bit experts (torch only in a throwaway env)"
    uv run --with torch python -m mlx_audio.tts.models.fish_drama3.convert --src "$SRC" --dst "$DST" \
      --expert-bits 8 --dense-bits 0 --tower-bits 0
  fi
fi

echo "==> private directories"
mkdir -p "$HOME/Library/Application Support/academic-tts" "$HOME/Library/Logs/academic-tts" "$HOME/Library/Caches/academic-tts"
chmod 700 "$HOME/Library/Application Support/academic-tts" "$HOME/Library/Logs/academic-tts" "$HOME/Library/Caches/academic-tts" voices
chmod 600 voices/*.wav voices/*.txt 2>/dev/null || true
[[ -f voices/narrator.wav ]] || echo "!! voices/narrator.wav missing: Drama 3 voices need a reference (see voices/README.md)"

echo "==> CLI and launchd agent"
mkdir -p "$HOME/.local/bin"
ln -sf "$PROJECT/.venv/bin/atts" "$HOME/.local/bin/atts"
"$PROJECT/.venv/bin/atts" install --force
for i in {1..60}; do curl -sf http://127.0.0.1:8000/health >/dev/null && break; sleep 1; done
"$PROJECT/.venv/bin/atts" status
echo
echo "Next: docs/TAILSCALE.md (private HTTPS endpoint) and docs/OPENREADER.md (Zotero settings)."
