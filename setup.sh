#!/usr/bin/env bash
# claude-notify — one-command setup, run ON YOUR LAPTOP (macOS or Linux).
#
# It does everything across both machines:
#   1. copies this project to the dev host
#   2. registers the Claude Code hooks there and starts the notify server
#   3. installs an agent that keeps the SSH port forward up (launchd on macOS,
#      a systemd user unit on Linux) and verifies it is actually answering
#   4. hands the server's access token to the extension, and tells you where to load the
#      extension from — this very folder, no copying
#
# Usage:
#   ./setup.sh <ssh-host> [options]
#
#   <ssh-host>            anything ssh already reaches: a Host alias or user@host
#   --remote-dir PATH     where to install on the dev host (default ~/claude-notify)
#   --port N              loopback port used on both ends (default 22323)
#   --plugin              the hooks come from the remote-notify Claude Code plugin;
#                         install the server only, register no hooks
#   --dry-run             print what would happen, change nothing

set -uo pipefail

HOST=""
# The tilde is expanded by the remote shell, on purpose.
# shellcheck disable=SC2088
REMOTE_DIR="~/claude-notify"
PORT=22323
DRY=0
HOOKS_FLAG=""

die() { echo "error: $*" >&2; exit 1; }
say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
# Every step depends on the one before it, so the first failure stops the setup — with the
# command that failed, and whatever it printed on stderr left visible above.
run() {
    if [ "$DRY" -eq 1 ]; then
        printf '  [dry-run] %s\n' "$*"
    else
        eval "$*" || die "this step failed: $*"
    fi
}

while [ $# -gt 0 ]; do
    case "$1" in
        --remote-dir)    REMOTE_DIR="$2"; shift 2 ;;
        --port)          PORT="$2"; shift 2 ;;
        --dry-run)       DRY=1; shift ;;
        --plugin)        HOOKS_FLAG="--no-hooks"; shift ;;
        -h|--help)       sed -n '2,22p' "$0"; exit 0 ;;
        -*)              die "unknown option: $1" ;;
        *)               [ -z "$HOST" ] && HOST="$1" || die "unexpected argument: $1"; shift ;;
    esac
done
[ -n "$HOST" ] || { sed -n '2,22p' "$0"; exit 2; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REMOTE_ABS="$REMOTE_DIR"   # replaced with the real absolute path once we can ask the host

say "claude-notify setup"
echo "  dev host:   $HOST"
echo "  remote dir: $REMOTE_DIR"
echo "  port:       $PORT"
[ "$DRY" -eq 1 ] && echo "  DRY RUN — nothing will be changed"

say "1/4  checking that '$HOST' is reachable"
# A bare word that is neither a Host alias nor user@host is the usual mistake — people pass
# the remote username. Say so before burning a 10s connect timeout on it.
if [ "$DRY" -eq 0 ] && [ "${HOST#*@}" = "$HOST" ] && [ "${HOST%%.*}" = "$HOST" ]; then
    if ! ssh -G "$HOST" 2>/dev/null | grep -qi "^hostname $HOST$"; then
        : # a matching Host block exists; ssh -G resolved it to something else
    else
        echo "  '$HOST' is not a Host alias in your ssh config and has no user@ or domain part."
        if [ -r "$HOME/.ssh/config" ]; then
            echo "  Aliases you do have:"
            grep -iE '^[[:space:]]*Host[[:space:]]+' "$HOME/.ssh/config" \
                | sed -E 's/^[[:space:]]*[Hh]ost[[:space:]]+//' | tr ' ' '\n' \
                | grep -v '[*?]' | sed 's/^/    /' | head -20
        fi
        echo
    fi
fi
if [ "$DRY" -eq 0 ]; then
    ssh -o BatchMode=yes -o ConnectTimeout=10 "$HOST" true 2>/dev/null \
        || die "$(printf '%s\n' \
             "'ssh $HOST true' did not succeed." \
             "" \
             "<ssh-host> must be something ssh can already reach on its own:" \
             "  a Host alias from ~/.ssh/config   e.g.  ./setup.sh my-dev-box" \
             "  or user@host                      e.g.  ./setup.sh you@10.0.0.17" \
             "It is not the remote username on its own." \
             "" \
             "Run 'ssh $HOST true' by hand to see what ssh says.")"
    # A tilde in a remote path is expanded by whichever shell sees it first. Resolve it now so
    # every command we print later is safe to paste.
    REMOTE_ABS="$(ssh "$HOST" "cd $REMOTE_DIR 2>/dev/null && pwd || echo $REMOTE_DIR" 2>/dev/null)"
    [ -n "$REMOTE_ABS" ] || REMOTE_ABS="$REMOTE_DIR"
fi
echo "  ok"

say "2/4  installing on the dev host"
run "ssh '$HOST' 'mkdir -p $REMOTE_DIR'"
# tar over ssh: no rsync dependency, and config.env stays local to each machine.
run "tar -C '$ROOT' -cf - --exclude config.env --exclude config.local.json --exclude .git --exclude ./tests --exclude ./docs --exclude ./.github . | ssh '$HOST' 'tar -C $REMOTE_DIR -xf -'"
run "ssh '$HOST' 'chmod +x $REMOTE_DIR/*.sh $REMOTE_DIR/bin/*.sh $REMOTE_DIR/bin/*.py $REMOTE_DIR/tunnel/*.sh $REMOTE_DIR/server/*.py'"
# install.sh creates the config with a fresh token, registers the hooks, (re)starts the server.
# Its stdout is the by-hand walkthrough this script does for you; its errors stay visible.
run "ssh '$HOST' '$REMOTE_DIR/install.sh --port $PORT $HOOKS_FLAG' >/dev/null"
if [ "$DRY" -eq 0 ]; then
    REMOTE_ABS="$(ssh "$HOST" "cd $REMOTE_DIR && pwd" 2>/dev/null || echo "$REMOTE_DIR")"
    TOKEN="$(ssh "$HOST" "$REMOTE_DIR/bin/serverctl.sh token" 2>/dev/null)"
    [ -n "$TOKEN" ] || die "could not read the access token from the dev host"
fi
if [ -n "$HOOKS_FLAG" ]; then
    echo "  server listening on the dev host's 127.0.0.1:$PORT; hooks left to the plugin"
else
    echo "  hooks registered, server listening on the dev host's 127.0.0.1:$PORT"
fi

say "3/4  port forward"
case "$(uname -s)" in
    Darwin) run "'$ROOT/tunnel/install-macos.sh' '$HOST' --port $PORT" ;;
    Linux)
        if command -v systemctl >/dev/null 2>&1; then
            run "'$ROOT/tunnel/install-linux.sh' '$HOST' --port $PORT"
        else
            echo "  no systemd here — keep this running, or put it in your ssh config:"
            echo "     ssh -N -L $PORT:127.0.0.1:$PORT $HOST"
        fi
        ;;
    *)
        echo "  unrecognised OS — keep this running, or put it in your ssh config:"
        echo "     ssh -N -L $PORT:127.0.0.1:$PORT $HOST"
        ;;
esac

say "4/4  browser extension"
# No copying: this folder is already on the machine you are sitting at, which is the machine
# with the browser. The extension loads straight from here, and reads its port and token from
# config.local.json next to it (git-ignored), so there is nothing to type into the options.
if [ "$DRY" -eq 1 ]; then
    echo "  [dry-run] would write $ROOT/extension/config.local.json with the port and token"
else
    (umask 077 && printf '{"port": %s, "token": "%s"}\n' "$PORT" "$TOKEN" \
        > "$ROOT/extension/config.local.json")
    echo "  wrote the port and token to extension/config.local.json"
fi
echo "  load it from $ROOT/extension"

if [ "$DRY" -eq 0 ]; then
    say "checking the forward"
    ok=0
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        if curl -s --max-time 3 "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then ok=1; break; fi
        sleep 1
    done
    if [ "$ok" -eq 1 ]; then
        echo "  the dev host answered on 127.0.0.1:$PORT — the forward is live"
    else
        echo "  NO answer on 127.0.0.1:$PORT after 10s."
        echo "  The rest is installed; only the forward is missing. Check it with:"
        case "$(uname -s)" in
            Darwin) echo "     tail ~/Library/Logs/com.claude-notify.tunnel.err" ;;
            Linux)  echo "     systemctl --user status claude-notify-tunnel.service" ;;
        esac
        echo "  or run it in the foreground to see the error:"
        echo "     ssh -N -L $PORT:127.0.0.1:$PORT $HOST"
    fi
fi

say "Done."
cat <<TXT
Load the extension:
  chrome://extensions  ->  Developer mode  ->  Load unpacked  ->  $ROOT/extension
  (works in Chrome, Edge, Brave, Arc, Vivaldi)

  Point the browser at this folder directly — it is already on this machine. After you pull
  changes to the project, press Reload on the extension's card and you are up to date.
  If the extension was already loaded, press Reload now so it picks up the token.

Check everything from the dev host:
  ssh $HOST $REMOTE_ABS/selftest.sh
TXT
