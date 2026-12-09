#!/bin/zsh
# Zip the built app for another Mac: scripts/package-app.sh [APP]
#   APP defaults to ~/Applications/Lectern.app; the zip goes to ${LECTERN_DIST:-dist}/Lectern-app.zip
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:-$HOME/Applications/Lectern.app}"
OUT="${LECTERN_DIST:-dist}"

[[ -d "$APP" ]] || { echo "no app at $APP: run scripts/build-app.sh first"; exit 1; }
mkdir -p "$OUT"
rm -f "$OUT/Lectern-app.zip"
/usr/bin/ditto -c -k --keepParent "$APP" "$OUT/Lectern-app.zip"
echo "$OUT/Lectern-app.zip"
