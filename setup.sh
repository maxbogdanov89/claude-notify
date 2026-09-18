#!/usr/bin/env bash
# claude-notify — one-command setup, run ON YOUR LAPTOP (macOS or Linux).
#
# It does everything across both machines:
#   1. copies this project to the dev host
#   2. registers the Claude Code hooks there and starts the notify server
#   3. installs an agent that keeps the SSH port forward up (macOS)
#   4. copies the browser extension here and tells you where to load it from
#
# Usage:
#   ./setup.sh <ssh-host> [options]
#
#   <ssh-host>            anything ssh already reaches: a Host alias or user@host
#   --remote-dir PATH     where to install on the dev host (default ~/claude-notify)
#   --port N              loopback port used on both ends (default 22323)
#   --extension-dir PATH  where to put the extension locally (default ~/claude-notify-extension)
#   --dry-run             print what would happen, change nothing

set -uo pipefail

HOST=""
REMOTE_DIR="~/claude-notify"
PORT=22323
EXT_DIR="$HOME/claude-notify-extension"
DRY=0

die() { echo "error: $*" >&2; exit 1; }
say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
run() { if [ "$DRY" -eq 1 ]; then printf '  [dry-run] %s\n' "$*"; else eval "$@"; fi; }

while [ $# -gt 0 ]; do
    case "$1" in
        --remote-dir)    REMOTE_DIR="$2"; shift 2 ;;
        --port)          PORT="$2"; shift 2 ;;
        --extension-dir) EXT_DIR="$2"; shift 2 ;;
        --dry-run)       DRY=1; shift ;;
        -h|--help)       sed -n '2,20p' "$0"; exit 0 ;;
        -*)              die "unknown option: $1" ;;
        *)               [ -z "$HOST" ] && HOST="$1" || die "unexpected argument: $1"; shift ;;
    esac
done
[ -n "$HOST" ] || { sed -n '2,20p' "$0"; exit 2; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IS_MAC=0; [ "$(uname -s)" = "Darwin" ] && IS_MAC=1

say "claude-notify setup"
echo "  dev host:   $HOST"
echo "  remote dir: $REMOTE_DIR"
echo "  port:       $PORT"
[ "$DRY" -eq 1 ] && echo "  DRY RUN — nothing will be changed"

say "1/4  checking that '$HOST' is reachable"
if [ "$DRY" -eq 0 ]; then
    ssh -o BatchMode=yes -o ConnectTimeout=10 "$HOST" true 2>/dev/null \
        || die "'ssh $HOST true' failed. Make it work without a prompt first (key, config, VPN)."
fi
echo "  ok"

say "2/4  installing on the dev host"
run "ssh '$HOST' 'mkdir -p $REMOTE_DIR'"
# tar over ssh: no rsync dependency, and config.env stays local to each machine.
run "tar -C '$ROOT' -cf - --exclude config.env --exclude .git . | ssh '$HOST' 'tar -C $REMOTE_DIR -xf -'"
run "ssh '$HOST' 'chmod +x $REMOTE_DIR/*.sh $REMOTE_DIR/bin/*.sh $REMOTE_DIR/tunnel/*.sh $REMOTE_DIR/server/*.py'"
run "ssh '$HOST' \"sed -i.bak 's|^WS_PORT=.*|WS_PORT=\\\"$PORT\\\"|' $REMOTE_DIR/config.env 2>/dev/null || true\""
run "ssh '$HOST' '$REMOTE_DIR/install.sh' >/dev/null"
run "ssh '$HOST' \"sed -i 's|^WS_PORT=.*|WS_PORT=\\\"$PORT\\\"|' $REMOTE_DIR/config.env\""
run "ssh '$HOST' '$REMOTE_DIR/bin/serverctl.sh restart' >/dev/null"
echo "  hooks registered, server listening on the dev host's 127.0.0.1:$PORT"

say "3/4  port forward"
if [ "$IS_MAC" -eq 1 ]; then
    run "'$ROOT/tunnel/install-macos.sh' '$HOST' --port $PORT"
else
    echo "  not macOS — keep this running, or add it to your ssh config:"
    echo "     ssh -N -L $PORT:127.0.0.1:$PORT $HOST"
fi

say "4/4  browser extension"
if [ "$DRY" -eq 0 ]; then
    # Copying into an existing directory nests the copy inside it, and the browser quietly
    # keeps running the old files. Always start from a clean path.
    rm -rf "$EXT_DIR"
    scp -qr "$HOST:$REMOTE_DIR/extension" "$EXT_DIR" || die "could not copy the extension"
    echo "  copied to $EXT_DIR"
else
    echo "  [dry-run] would copy the extension to $EXT_DIR"
fi

if [ "$DRY" -eq 0 ]; then
    say "checking the forward"
    if curl -s --max-time 5 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then
        echo "  the dev host answered on 127.0.0.1:$PORT"
    else
        echo "  no answer yet on 127.0.0.1:$PORT — give the agent a few seconds, then:"
        echo "     curl http://127.0.0.1:$PORT/health"
    fi
fi

say "Done."
cat <<TXT
Load the extension:
  chrome://extensions  ->  Developer mode  ->  Load unpacked  ->  $EXT_DIR
  (works in Chrome, Edge, Brave, Arc, Vivaldi)

Check everything from the dev host:
  ssh $HOST $REMOTE_DIR/selftest.sh
TXT
