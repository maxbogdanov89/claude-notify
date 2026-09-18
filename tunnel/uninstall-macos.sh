#!/usr/bin/env bash
# Run on a Mac. Removes the tunnel agent installed by install-macos.sh.
set -euo pipefail
LABEL="com.claude-notify.tunnel"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
launchctl unload "$PLIST" 2>/dev/null || true
rm -f "$PLIST" "/tmp/$LABEL.err"
echo "removed $PLIST"
