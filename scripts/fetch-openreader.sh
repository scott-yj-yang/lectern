#!/bin/zsh
# Fetch Zotero-OpenReader's source at a pinned commit for the contract test.
# (AGPL-3.0 code: fetched into the cache dir, not vendored into this repo.)
set -euo pipefail
COMMIT="${OPENREADER_COMMIT:-dc5c59d04e0d4cf1e9613eeccd87aa46a519b2e7}"   # 1.17.5-beta main, 2026-11-30
DEST="${OPENREADER_SRC:-$HOME/Library/Caches/academic-tts/openreader-src}"
if [[ -d "$DEST/.git" ]] && [[ "$(git -C "$DEST" rev-parse HEAD)" == "$COMMIT" ]]; then
  echo "$DEST"; exit 0
fi
rm -rf "$DEST"
mkdir -p "$DEST"
git -C "$DEST" init -q
git -C "$DEST" remote add origin https://github.com/xujialiu/Zotero-OpenReader
git -C "$DEST" fetch -q --depth 1 origin "$COMMIT"
git -C "$DEST" checkout -q FETCH_HEAD
echo "$DEST"
