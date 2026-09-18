#!/usr/bin/env bash
# Run on the Mac. Removes the tunnel agent installed by install-tunnel.sh.
set -euo pipefail
LABEL="com.claude-notify.tunnel"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
launchctl unload "$PLIST" 2>/dev/null || true
rm -f "$PLIST" "/tmp/$LABEL.err"
echo "removed $PLIST"
