#!/usr/bin/env bash
# claude-notify — one-command setup, run ON YOUR LAPTOP (macOS or Linux).
#
# It does everything across both machines:
#   1. copies this project to the dev host
#   2. runs the remote installer (hooks + key)
#   3. writes the remote config for the transport you picked
#   4. starts the notify server there, if the browser transport is used
#   5. authorises the notification key on this Mac, for the osascript transport
#   6. installs a launchd agent that keeps the SSH tunnels up
#   7. copies the browser extension here and tells you where to load it from
#
# Usage:
#   ./setup.sh <ssh-host> [options]
#
#   <ssh-host>            anything ssh already reaches: a Host alias or user@host
#   --transport ws|ssh|both   default: ws on Linux, both on macOS
#   --remote-dir PATH     where to install on the dev host (default ~/claude-notify)
#   --local-port N        browser <-> server port (default 22323)
#   --remote-port N       reverse tunnel port for the osascript transport (default 22322)
#   --extension-dir PATH  where to put the extension locally (default ~/claude-notify-extension)
#   --dry-run             print what would happen, change nothing

set -uo pipefail

HOST=""
TRANSPORT=""
REMOTE_DIR="~/claude-notify"
LOCAL_PORT=22323
REMOTE_PORT=22322
EXT_DIR="$HOME/claude-notify-extension"
DRY=0

die() { echo "error: $*" >&2; exit 1; }
say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
run() { if [ "$DRY" -eq 1 ]; then printf '  [dry-run] %s\n' "$*"; else eval "$@"; fi; }

while [ $# -gt 0 ]; do
    case "$1" in
        --transport)     TRANSPORT="$2"; shift 2 ;;
        --remote-dir)    REMOTE_DIR="$2"; shift 2 ;;
        --local-port)    LOCAL_PORT="$2"; shift 2 ;;
        --remote-port)   REMOTE_PORT="$2"; shift 2 ;;
        --extension-dir) EXT_DIR="$2"; shift 2 ;;
        --dry-run)       DRY=1; shift ;;
        -h|--help)       sed -n '2,25p' "$0"; exit 0 ;;
        -*)              die "unknown option: $1" ;;
        *)               [ -z "$HOST" ] && HOST="$1" || die "unexpected argument: $1"; shift ;;
    esac
done

[ -n "$HOST" ] || { sed -n '2,25p' "$0"; exit 2; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IS_MAC=0; [ "$(uname -s)" = "Darwin" ] && IS_MAC=1
[ -n "$TRANSPORT" ] || { TRANSPORT=$([ "$IS_MAC" -eq 1 ] && echo both || echo ws); }
case "$TRANSPORT" in ws|ssh|both) ;; *) die "--transport must be ws, ssh or both" ;; esac
if [ "$IS_MAC" -eq 0 ] && [ "$TRANSPORT" != "ws" ]; then
    die "the ssh transport uses osascript, which only exists on macOS — use --transport ws"
fi

say "claude-notify setup"
echo "  dev host:   $HOST"
echo "  transport:  $TRANSPORT"
echo "  remote dir: $REMOTE_DIR"
echo "  this Mac:   $([ "$IS_MAC" -eq 1 ] && echo yes || echo 'no — Linux laptop')"
[ "$DRY" -eq 1 ] && echo "  DRY RUN — nothing will be changed"

# ── 1. reachability ──────────────────────────────────────────────────────────
say "1/7  checking that '$HOST' is reachable"
if [ "$DRY" -eq 0 ]; then
    ssh -o BatchMode=yes -o ConnectTimeout=10 "$HOST" true 2>/dev/null \
        || die "'ssh $HOST true' failed. Make it work without a prompt first (key, config, VPN)."
fi
echo "  ok"

# ── 2. copy the project over ─────────────────────────────────────────────────
say "2/7  copying the project to $HOST:$REMOTE_DIR"
run "ssh '$HOST' 'mkdir -p $REMOTE_DIR'"
# tar over ssh: no rsync dependency, and config.env stays local to each machine.
run "tar -C '$ROOT' -cf - --exclude config.env --exclude .git . | ssh '$HOST' 'tar -C $REMOTE_DIR -xf -'"
run "ssh '$HOST' 'chmod +x $REMOTE_DIR/*.sh $REMOTE_DIR/bin/*.sh $REMOTE_DIR/transports/*.sh $REMOTE_DIR/server/*.py'"
echo "  copied"

# ── 3. remote install ────────────────────────────────────────────────────────
say "3/7  installing hooks on the dev host"
run "ssh '$HOST' '$REMOTE_DIR/install.sh' >/dev/null"
echo "  hooks registered in ~/.claude/settings.json"

# ── 4. remote config ─────────────────────────────────────────────────────────
say "4/7  writing the remote config"
MAC_USER_VALUE=""
[ "$IS_MAC" -eq 1 ] && MAC_USER_VALUE="$(whoami)"
run "ssh '$HOST' \"sed -i.bak \
    -e 's|^TRANSPORT=.*|TRANSPORT=\\\"$TRANSPORT\\\"|' \
    -e 's|^WS_PORT=.*|WS_PORT=\\\"$LOCAL_PORT\\\"|' \
    -e 's|^MAC_SSH_PORT=.*|MAC_SSH_PORT=\\\"$REMOTE_PORT\\\"|' \
    -e 's|^MAC_HOST=.*|MAC_HOST=\\\"127.0.0.1\\\"|' \
    -e 's|^MAC_USER=.*|MAC_USER=\\\"$MAC_USER_VALUE\\\"|' \
    $REMOTE_DIR/config.env\""
echo "  transport=$TRANSPORT, ws port=$LOCAL_PORT, reverse port=$REMOTE_PORT"

# ── 5. notification key on this Mac ──────────────────────────────────────────
if [ "$TRANSPORT" != "ws" ]; then
    say "5/7  authorising the notification key on this Mac"
    if [ "$DRY" -eq 0 ]; then
        PUBKEY="$(ssh "$HOST" 'cat ~/.ssh/claude_notify.pub' 2>/dev/null)"
        [ -n "$PUBKEY" ] || die "could not read the public key from the dev host"
        mkdir -p "$HOME/.ssh"; chmod 700 "$HOME/.ssh"
        touch "$HOME/.ssh/authorized_keys"; chmod 600 "$HOME/.ssh/authorized_keys"
        if grep -qF "$PUBKEY" "$HOME/.ssh/authorized_keys"; then
            echo "  already authorised"
        else
            printf '%s\n' "$PUBKEY" >> "$HOME/.ssh/authorized_keys"
            echo "  added to ~/.ssh/authorized_keys"
        fi
        if systemsetup -getremotelogin 2>/dev/null | grep -qi 'on'; then
            echo "  Remote Login is on"
        else
            echo "  !! Remote Login is OFF — turn it on:"
            echo "     System Settings -> General -> Sharing -> Remote Login"
            echo "     (or: sudo systemsetup -setremotelogin on)"
        fi
    else
        echo "  [dry-run] would fetch the key and append it to ~/.ssh/authorized_keys"
    fi
else
    say "5/7  notification key — skipped (browser transport needs no inbound SSH)"
fi

# ── 6. tunnels ───────────────────────────────────────────────────────────────
say "6/7  installing the tunnel agent"
if [ "$IS_MAC" -eq 1 ]; then
    TUNNEL_ARGS=("$HOST" --local-port "$LOCAL_PORT" --remote-port "$REMOTE_PORT")
    [ "$TRANSPORT" = "ws" ] && TUNNEL_ARGS+=(--no-remote)
    run "'$ROOT/mac/install-tunnel.sh' ${TUNNEL_ARGS[*]}"
else
    echo "  not macOS — start the forward yourself, or add it to your ssh config:"
    echo "     ssh -N -L $LOCAL_PORT:127.0.0.1:$LOCAL_PORT $HOST"
fi

# ── 7. server + extension ────────────────────────────────────────────────────
say "7/7  notify server and browser extension"
if [ "$TRANSPORT" != "ssh" ]; then
    run "ssh '$HOST' '$REMOTE_DIR/bin/serverctl.sh start'"
    if [ "$DRY" -eq 0 ]; then
        rm -rf "$EXT_DIR"
        # scp -r into an existing directory nests the copy inside it; the browser then keeps
        # running the old files. Always copy into a fresh path.
        scp -qr "$HOST:$REMOTE_DIR/extension" "$EXT_DIR" \
            && echo "  extension copied to $EXT_DIR" \
            || die "could not copy the extension"
    else
        echo "  [dry-run] would start the server and copy the extension to $EXT_DIR"
    fi
else
    echo "  skipped (osascript transport only)"
fi

say "Done."
if [ "$TRANSPORT" != "ssh" ]; then
    cat <<TXT
Load the extension:
  chrome://extensions  ->  Developer mode  ->  Load unpacked  ->  $EXT_DIR
  (works in Chrome, Edge, Brave, Arc, Vivaldi)

Check the tunnel from here:
  curl http://127.0.0.1:$LOCAL_PORT/health     -> {"clients": 0}, then 1 once loaded
TXT
fi
echo
echo "Check everything from the dev host:  ssh $HOST $REMOTE_DIR/selftest.sh"
