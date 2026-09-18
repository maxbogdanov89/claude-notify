#!/usr/bin/env bash
# Run on a Linux laptop. Removes the unit installed by install-linux.sh.
set -euo pipefail
UNIT="claude-notify-tunnel.service"
UNIT_PATH="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$UNIT"
systemctl --user disable --now "$UNIT" 2>/dev/null || true
rm -f "$UNIT_PATH"
systemctl --user daemon-reload 2>/dev/null || true
echo "removed $UNIT_PATH"
