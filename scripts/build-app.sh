#!/bin/zsh
# Build the SwiftUI menu bar app (apps/Lectern) and install it as
# ~/Applications/Lectern.app (ad-hoc signed, no Xcode project needed).
#   scripts/build-app.sh            build + install
set -euo pipefail
cd "$(dirname "$0")/.."
PROJECT="$PWD"
PKG="$PROJECT/apps/Lectern"
APP="$HOME/Applications/Lectern.app"
VERSION="0.2.0"

command -v swift >/dev/null || { echo "swift not found: install Xcode or the command line tools"; exit 1; }
swift build -c release --package-path "$PKG" --product Lectern
BIN_DIR="$(swift build -c release --package-path "$PKG" --show-bin-path)"

STAGE="$(mktemp -d)/Lectern.app"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp "$BIN_DIR/Lectern" "$STAGE/Contents/MacOS/Lectern"
for bundle in "$BIN_DIR"/*.bundle(N); do cp -R "$bundle" "$STAGE/Contents/Resources/"; done
sed -e "s|@PROJECT@|$PROJECT|g" -e "s|@VERSION@|$VERSION|g" -e "s|@BUILD@|$(date +%Y%m%d%H%M)|g" \
    scripts/Lectern-Info.plist.in > "$STAGE/Contents/Info.plist"
"$PROJECT/.venv/bin/python" - "$STAGE/Contents/Resources" <<'PY'
import sys
from pathlib import Path
from lectern.macapp import _build_icon
_build_icon(Path(sys.argv[1]))
PY
codesign --force --deep --sign - --timestamp=none "$STAGE"
mkdir -p "$HOME/Applications"
rm -rf "$APP"
mv "$STAGE" "$APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" >/dev/null 2>&1 || true
codesign -v "$APP" && echo "$APP"
