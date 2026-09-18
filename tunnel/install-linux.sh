#!/usr/bin/env bash
# Run this ON A LINUX LAPTOP. Installs a systemd user unit that keeps the SSH port forward
# to the dev host up — at login, after a drop, and across reboots — and starts it.
#
#   ./install-linux.sh <ssh-host> [--port 22323] [--dry-run]
#
# <ssh-host> is anything `ssh` already reaches: a Host block from ~/.ssh/config, or
# user@host. Your ssh config is not modified — the forward lives in the unit's ExecStart,
# so uninstall-linux.sh removes every trace.

set -euo pipefail

HOST="${1:-}"
PORT=22323
DRY=0
shift || true
while [ $# -gt 0 ]; do
    case "$1" in
        --port)    PORT="$2"; shift 2 ;;
        --dry-run) DRY=1; shift ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done
[ -n "$HOST" ] || { echo "usage: $0 <ssh-host> [--port N] [--dry-run]" >&2; exit 2; }

UNIT="claude-notify-tunnel.service"
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
UNIT_PATH="$UNIT_DIR/$UNIT"
SSH_BIN="$(command -v ssh || echo /usr/bin/ssh)"

if ! command -v systemctl >/dev/null 2>&1; then
    cat >&2 <<TXT
systemd is not available here, so there is nothing to install into.
Keep the forward up some other way, e.g. in your ssh config:

    Host <alias>
        LocalForward $PORT 127.0.0.1:$PORT
        ServerAliveInterval 30
        ExitOnForwardFailure yes
TXT
    exit 1
fi

if [ "$DRY" -eq 0 ]; then
    echo "Checking that '$HOST' is reachable..."
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$HOST" true 2>/dev/null \
        || { echo "  cannot reach '$HOST' without a prompt — fix 'ssh $HOST true' first" >&2; exit 1; }
    echo "  ok"
fi


if (exec 3<>/dev/tcp/127.0.0.1/"$PORT") 2>/dev/null; then
    cat <<TXT

Note: something is already listening on 127.0.0.1:$PORT.

  Usually that is a LocalForward line for this host in ~/.ssh/config. Two forwards cannot
  bind the same port: whichever starts second prints "bind: Address already in use" and,
  with ExitOnForwardFailure, dies. Pick one owner of the port — either remove the
  LocalForward line from ~/.ssh/config and let this unit hold it, or skip this unit and keep
  the config line.

TXT
fi

read -r -d '' UNIT_BODY <<TXT || true
[Unit]
Description=claude-notify SSH port forward to $HOST
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=$SSH_BIN -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -L $PORT:127.0.0.1:$PORT $HOST
Restart=always
# Without a delay, a forward that fails fast (dev host down) restarts in a hot loop.
RestartSec=15

[Install]
WantedBy=default.target
TXT

if [ "$DRY" -eq 1 ]; then
    echo "[dry-run] would write $UNIT_PATH:"
    printf '%s\n' "$UNIT_BODY" | sed 's/^/    /'
    echo "[dry-run] would run: systemctl --user daemon-reload && systemctl --user enable --now $UNIT"
    exit 0
fi

mkdir -p "$UNIT_DIR"
printf '%s\n' "$UNIT_BODY" > "$UNIT_PATH"
systemctl --user daemon-reload
systemctl --user enable --now "$UNIT"
sleep 2

echo
echo "Installed $UNIT_PATH"
if (exec 3<>/dev/tcp/127.0.0.1/"$PORT") 2>/dev/null; then
    echo "Forward is up: 127.0.0.1:$PORT answers. Reload the extension if it was already loaded."
else
    echo "Forward is not answering yet on 127.0.0.1:$PORT — wait a few seconds, then:"
    echo "  systemctl --user status $UNIT"
fi
echo
echo "Manage it with:"
echo "  systemctl --user stop $UNIT"
echo "  systemctl --user start $UNIT"
echo "  journalctl --user -u $UNIT -f"
echo
echo "To keep it running while you are not logged in:  loginctl enable-linger \$USER"
