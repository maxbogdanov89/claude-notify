#!/usr/bin/env bash
# claude-notify — hook entrypoint.
#
# Claude Code's built-in notification channels all speak to the terminal (OSC 9, OSC 777,
# BEL). When Claude runs on a remote host inside an IDE terminal that swallows those
# sequences, every channel resolves to "no_method_available" and nothing ever reaches the
# desktop. This goes around the terminal instead.
#
#   notify.sh start   <- UserPromptSubmit hook: records when the turn began
#   notify.sh done    <- Stop hook:             "task finished"
#   notify.sh input   <- Notification hook:     "needs your input"
#
# Every path exits 0 and never blocks the turn. With no config.env it is a silent no-op.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="$ROOT/config.env"
STATE_DIR="${TMPDIR:-/tmp}/claude-notify-$(id -u)"

[ -r "$CONFIG" ] || exit 0
# shellcheck disable=SC1090
. "$CONFIG"

: "${TRANSPORT:=ssh}"
: "${MIN_SECONDS:=60}"
: "${TITLE:=Claude Code}"
: "${TEXT_DONE:=Task finished}"
: "${TEXT_INPUT:=Needs your input}"

EVENT="${1:-done}"
PAYLOAD="$(cat 2>/dev/null || true)"

json_field() {
    printf '%s' "$PAYLOAD" | python3 -c '
import json, sys
try:
    print(json.load(sys.stdin).get(sys.argv[1], "") or "")
except Exception:
    print("")
' "$1" 2>/dev/null
}

SESSION="$(json_field session_id)"; [ -n "$SESSION" ] || SESSION="default"
CWD="$(json_field cwd)";           [ -n "$CWD" ]     || CWD="$PWD"
PROJECT="$(basename "$CWD")"
STAMP="$STATE_DIR/$SESSION.start"

mkdir -p "$STATE_DIR" 2>/dev/null

if [ "$EVENT" = "start" ]; then
    date +%s > "$STAMP" 2>/dev/null
    exit 0
fi

# Announce a finished turn only if it ran long enough to be worth interrupting for.
if [ "$EVENT" = "done" ] && [ "${MIN_SECONDS:-0}" -gt 0 ] && [ -r "$STAMP" ]; then
    started="$(cat "$STAMP" 2>/dev/null || echo 0)"
    elapsed=$(( $(date +%s) - started ))
    rm -f "$STAMP" 2>/dev/null
    [ "$elapsed" -ge "$MIN_SECONDS" ] || exit 0
fi

case "$EVENT" in
    input) BODY="$TEXT_INPUT" ;;
    *)     BODY="$TEXT_DONE"  ;;
esac

export NOTIFY_TITLE="$TITLE" NOTIFY_BODY="$BODY" NOTIFY_SUBTITLE="$PROJECT" NOTIFY_EVENT="$EVENT"

run_transport() {
    local t="$ROOT/transports/$1.sh"
    [ -x "$t" ] || return 0
    # Fire and forget: a sleeping Mac or a stopped server must never delay the turn.
    ( "$t" >/dev/null 2>&1 ) &
}

case "$TRANSPORT" in
    ssh)  run_transport ssh-osascript ;;
    ws)   run_transport ws-push ;;
    both) run_transport ssh-osascript; run_transport ws-push ;;
esac

exit 0
