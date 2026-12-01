#!/usr/bin/env bash
# claude-notify — hook entrypoint.
#
# Claude Code's built-in notification channels all speak to the terminal (OSC 9, OSC 777,
# BEL). When Claude runs on a remote host inside an IDE terminal that swallows those
# sequences, every channel resolves to "no_method_available" and nothing ever reaches your
# desktop. This goes around the terminal: the notification is handed to a local server, and
# a browser extension on your laptop turns it into a desktop notification.
#
#   notify.sh start   <- UserPromptSubmit hook: records when the turn began
#   notify.sh done    <- Stop hook:             "task finished"
#   notify.sh input   <- Notification hook:     "needs your input"
#
# Every path exits 0 and never blocks the turn. With no config.env it is a silent no-op.
# Where config.env is looked up: bin/config.sh.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck source=bin/config.sh
. "$ROOT/bin/config.sh"
[ -r "$CONFIG" ] || exit 0
STATE_DIR="$(cn_private_dir 2>/dev/null)" || exit 0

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
SESSION="${SESSION//[^A-Za-z0-9._-]/_}"   # it becomes a file name
CWD="$(json_field cwd)";           [ -n "$CWD" ]     || CWD="$PWD"
STAMP="$STATE_DIR/$SESSION.start"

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
    input)
        # Claude Code puts the real reason in the payload's `message` — "Claude needs your
        # permission to use Bash", "Claude needs your input", and so on. Showing it beats a
        # fixed string: you can tell a permission prompt from a question without switching
        # windows. TEXT_INPUT stays as the fallback.
        BODY="$(json_field message)"
        [ -n "$BODY" ] || BODY="$TEXT_INPUT"
        ;;
    *)  BODY="$TEXT_DONE" ;;
esac

# One-shot capture for debugging what a hook actually sends; create the file to arm it.
[ -w "$STATE_DIR/payload.log" ] && printf '%s %s %s\n' "$(date +%H:%M:%S)" "$EVENT" "$PAYLOAD" \
    >> "$STATE_DIR/payload.log" 2>/dev/null

# Fire and forget: a stopped server or a closed laptop must never delay the turn.
# The token travels in the environment, not on the command line: argv is visible to every
# user on the host through ps, the environment of someone else's process is not.
(
    CLAUDE_NOTIFY_TOKEN="$TOKEN" \
    python3 - "$WS_PORT" "$TITLE" "$BODY" "$(basename "$CWD")" "$EVENT" <<'PY'
import json, os, sys, urllib.request

port, title, body, subtitle, event = sys.argv[1:6]
payload = json.dumps({"title": title, "body": body,
                      "subtitle": subtitle, "event": event}).encode()
headers = {"Content-Type": "application/json"}
if os.environ.get("CLAUDE_NOTIFY_TOKEN"):
    headers["Authorization"] = "Bearer " + os.environ["CLAUDE_NOTIFY_TOKEN"]
req = urllib.request.Request("http://127.0.0.1:%s/notify" % port,
                             data=payload, headers=headers)
try:
    urllib.request.urlopen(req, timeout=3).read()
except Exception:
    pass   # server down, or nobody listening — never a reason to fail the turn
PY
) >/dev/null 2>&1 &

exit 0
