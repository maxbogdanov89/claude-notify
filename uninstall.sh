#!/usr/bin/env bash
# Removes the claude-notify hooks from Claude Code settings and stops the notify server.
# Leaves the config and the project itself alone.
#
# It does not touch the laptop side: the port forward and the browser extension are removed
# there (tunnel/uninstall-macos.sh, tunnel/uninstall-linux.sh, chrome://extensions).
set -euo pipefail
# It acts on the real settings the moment it runs, so anything but no arguments is refused —
# `uninstall.sh --help` must not uninstall.
case "${1:-}" in
    "")        ;;
    -h|--help) sed -n '2,6p' "$0"; exit 0 ;;
    *)         echo "unknown option: $1 (uninstall.sh takes none)" >&2; exit 2 ;;
esac
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETTINGS="${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}"
# shellcheck source=bin/config.sh
. "$ROOT/bin/config.sh"

if [ -f "$SETTINGS" ]; then
    cp "$SETTINGS" "$SETTINGS.bak-$(date +%Y%m%d-%H%M%S)"
    python3 "$ROOT/bin/settings-hooks.py" remove "$SETTINGS"
    echo "claude-notify hooks removed"
else
    echo "no settings at $SETTINGS"
fi

"$ROOT/bin/serverctl.sh" stop || true
[ -f "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/claude-notify.service" ] \
    && "$ROOT/bin/serverctl.sh" disable

echo
echo "Kept: $CONFIG (delete it to forget the token)"
echo
echo "Still installed on the machine with the browser, if you set them up there:"
echo "  tunnel/uninstall-macos.sh   or   tunnel/uninstall-linux.sh"
echo "  Windows: Unregister-ScheduledTask -TaskName claude-notify-tunnel -Confirm:\$false"
echo "           Remove-Item -Recurse \$env:LOCALAPPDATA\\claude-notify"
echo "  and remove the extension in chrome://extensions"
