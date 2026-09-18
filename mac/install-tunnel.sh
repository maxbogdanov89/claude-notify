#!/usr/bin/env bash
# Run this ON YOUR MAC. It installs a launchd agent that keeps the SSH tunnels to the dev
# host up — across reboots, sleep, and network changes — and starts it immediately.
#
#   ./install-tunnel.sh <ssh-host-alias> [--local-port 22323] [--remote-port 22322] [--no-remote]
#
# <ssh-host-alias> is any target `ssh` already reaches, e.g. a Host block from ~/.ssh/config
# or user@host. Your ssh config is not modified: the forwards live in the agent's command
# line, so removing the agent removes every trace.
#
#   -L local-port   browser extension  -> notify server on the dev host
#   -R remote-port  dev host           -> sshd on this Mac (the osascript transport)
#
# Use --no-remote if you only want the browser extension.

set -euo pipefail

ALIAS="${1:-}"
LOCAL_PORT=22323
REMOTE_PORT=22322
WANT_REMOTE=1
shift || true
while [ $# -gt 0 ]; do
    case "$1" in
        --local-port)  LOCAL_PORT="$2"; shift 2 ;;
        --remote-port) REMOTE_PORT="$2"; shift 2 ;;
        --no-remote)   WANT_REMOTE=0; shift ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done

if [ -z "$ALIAS" ]; then
    echo "usage: $0 <ssh-host-alias> [--local-port N] [--remote-port N] [--no-remote]" >&2
    exit 2
fi

LABEL="com.claude-notify.tunnel"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
SSH_BIN="$(command -v ssh || echo /usr/bin/ssh)"

echo "Checking that '$ALIAS' is reachable..."
if ! ssh -o BatchMode=yes -o ConnectTimeout=8 "$ALIAS" true 2>/dev/null; then
    echo "  cannot reach '$ALIAS' non-interactively." >&2
    echo "  Fix that first: 'ssh $ALIAS true' must succeed without a prompt." >&2
    exit 1
fi
echo "  ok"

args=("$SSH_BIN" -N
      -o ExitOnForwardFailure=yes
      -o ServerAliveInterval=30
      -o ServerAliveCountMax=3
      -L "${LOCAL_PORT}:127.0.0.1:${LOCAL_PORT}")
[ "$WANT_REMOTE" -eq 1 ] && args+=(-R "${REMOTE_PORT}:localhost:22")
args+=("$ALIAS")

mkdir -p "$HOME/Library/LaunchAgents"
{
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
    echo '<plist version="1.0">'
    echo '<dict>'
    echo "    <key>Label</key><string>$LABEL</string>"
    echo '    <key>ProgramArguments</key>'
    echo '    <array>'
    for a in "${args[@]}"; do
        printf '        <string>%s</string>\n' "$a"
    done
    echo '    </array>'
    echo '    <key>RunAtLoad</key><true/>'
    echo '    <key>KeepAlive</key><true/>'
    # Without this, a tunnel that fails fast (dev host down) is respawned in a hot loop.
    echo '    <key>ThrottleInterval</key><integer>15</integer>'
    echo "    <key>StandardErrorPath</key><string>/tmp/$LABEL.err</string>"
    echo '</dict>'
    echo '</plist>'
} > "$PLIST"

launchctl unload "$PLIST" 2>/dev/null || true
launchctl load -w "$PLIST"
sleep 2

echo
echo "Installed $PLIST"
printf 'Command: '; printf '%q ' "${args[@]}"; echo
echo

if nc -z 127.0.0.1 "$LOCAL_PORT" 2>/dev/null; then
    echo "Local forward is up: 127.0.0.1:$LOCAL_PORT answers."
    echo "Reload the browser extension if it was loaded before this point."
else
    echo "Local forward is NOT answering yet on 127.0.0.1:$LOCAL_PORT."
    echo "Give it a few seconds, then check: tail /tmp/$LABEL.err"
fi
echo
echo "Manage it with:"
echo "  launchctl unload $PLIST      # stop"
echo "  launchctl load -w $PLIST     # start"
echo "  tail -f /tmp/$LABEL.err      # why it is failing"
