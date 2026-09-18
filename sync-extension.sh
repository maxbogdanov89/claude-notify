#!/usr/bin/env bash
# Prints the one-liner to copy the extension folder to your laptop, filled in for this host.
# Run the printed command ON YOUR LAPTOP — the dev host cannot push into it.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOST_ADDR="$(hostname -I 2>/dev/null | awk '{print $1}')"
DEST="${1:-~/claude-notify-extension}"

cat <<TXT
Run this on your laptop (add -J user@gateway if you reach this host through a jump box):

  scp -r $(whoami)@${HOST_ADDR}:${ROOT}/extension ${DEST}

Then in the browser: chrome://extensions -> Developer mode -> Load unpacked -> ${DEST}
Already loaded? Re-run the scp, then press Reload on the extension card.
TXT
