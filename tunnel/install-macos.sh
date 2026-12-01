#!/usr/bin/env bash
# Run this ON A MAC. Installs a launchd agent that keeps the SSH port forward to the dev
# host up — across reboots, sleep and network changes — and starts it immediately.
#
#   ./install-macos.sh <ssh-host> [--port 22323]
#
# <ssh-host> is anything `ssh` already reaches: a Host block from ~/.ssh/config, or
# user@host. Your ssh config is not modified — the forward lives in the agent's command
# line, so uninstall-macos.sh removes every trace.

set -euo pipefail

HOST="${1:-}"
PORT=22323
shift || true
while [ $# -gt 0 ]; do
    case "$1" in
        --port) PORT="$2"; shift 2 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done
[ -n "$HOST" ] || { echo "usage: $0 <ssh-host> [--port N]" >&2; exit 2; }

LABEL="com.claude-notify.tunnel"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
SSH_BIN="$(command -v ssh || echo /usr/bin/ssh)"

echo "Checking that '$HOST' is reachable..."
ssh -o BatchMode=yes -o ConnectTimeout=8 "$HOST" true 2>/dev/null \
    || { echo "  cannot reach '$HOST' without a prompt — fix 'ssh $HOST true' first" >&2; exit 1; }
echo "  ok"


if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1 || nc -z 127.0.0.1 "$PORT" 2>/dev/null; then
    cat <<TXT

Note: something is already listening on 127.0.0.1:$PORT.

  Usually that is a LocalForward line for this host in ~/.ssh/config. Two forwards cannot
  bind the same port: whichever starts second prints "bind: Address already in use" and,
  with ExitOnForwardFailure, dies. Pick one owner of the port — either remove the
  LocalForward line from ~/.ssh/config and let this agent hold it, or skip this agent and
  keep the config line.

TXT
fi

args=("$SSH_BIN" -N
      -o ExitOnForwardFailure=yes
      -o ServerAliveInterval=30
      -o ServerAliveCountMax=3
      -L "${PORT}:127.0.0.1:${PORT}"
      "$HOST")

mkdir -p "$HOME/Library/LaunchAgents"
{
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
    echo '<plist version="1.0">'
    echo '<dict>'
    echo "    <key>Label</key><string>$LABEL</string>"
    echo '    <key>ProgramArguments</key>'
    echo '    <array>'
    for a in "${args[@]}"; do printf '        <string>%s</string>\n' "$a"; done
    echo '    </array>'
    echo '    <key>RunAtLoad</key><true/>'
    echo '    <key>KeepAlive</key><true/>'
    # Without this, a forward that fails fast (dev host down) respawns in a hot loop.
    echo '    <key>ThrottleInterval</key><integer>15</integer>'
    echo "    <key>StandardErrorPath</key><string>$HOME/Library/Logs/$LABEL.err</string>"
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
if nc -z 127.0.0.1 "$PORT" 2>/dev/null; then
    echo "Forward is up: 127.0.0.1:$PORT answers. Reload the extension if it was already loaded."
else
    echo "Forward is not answering yet on 127.0.0.1:$PORT — wait a few seconds, then:"
    echo "  tail $HOME/Library/Logs/$LABEL.err"
fi
echo
echo "Manage it with:"
echo "  launchctl unload $PLIST      # stop"
echo "  launchctl load -w $PLIST     # start"
echo "  tail -f $HOME/Library/Logs/$LABEL.err      # why it is failing"
