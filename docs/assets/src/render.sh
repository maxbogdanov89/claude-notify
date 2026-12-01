#!/usr/bin/env bash
# Re-renders the PNGs in docs/assets and the extension icon from the sources in this folder.
# Needs a Chromium-based browser on PATH (google-chrome, chromium) for headless screenshots.
set -euo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SRC/../../.." && pwd)"
CHROME="${CHROME:-$(command -v google-chrome || command -v chromium || command -v chromium-browser)}"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

shot() {   # shot <source> <width> <height> <target>
    "$CHROME" --headless=new --disable-gpu --hide-scrollbars --no-sandbox \
        --user-data-dir="$OUT/profile" --default-background-color=00000000 \
        --window-size="$2,$3" --screenshot="$OUT/shot.png" "file://$1" >/dev/null 2>&1
    mv "$OUT/shot.png" "$4"
    echo "wrote $4"
}

shot "$SRC/icon.svg"       512  512 "$ROOT/.claude-plugin/icon.png"
shot "$SRC/icon-128.html"  128  128 "$ROOT/extension/icon128.png"
shot "$SRC/hero.html"     1280  560 "$ROOT/docs/assets/hero.png"
shot "$SRC/social.html"   1280  640 "$ROOT/docs/assets/social-preview.png"
