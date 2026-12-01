#!/usr/bin/env bash
# End-to-end check, run on the dev host: config, hooks, server, browser, and one real
# notification.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ok=0; bad=0
say()  { printf '%-46s %s\n' "$1" "$2"; }
pass() { say "$1" "OK"; ok=$((ok+1)); }
fail() { say "$1" "FAIL — $2"; bad=$((bad+1)); }
warn() { say "$1" "WARN — $2"; }

# shellcheck source=bin/config.sh
. "$ROOT/bin/config.sh"

[ -r "$CONFIG" ] && pass "config readable ($CONFIG)" || fail "config readable" "run install.sh"
[ -n "$TOKEN" ] && pass "access token set" \
    || warn "access token set" "none — any local user can read your notifications; re-run install.sh"

if grep -q "notify.sh" "${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}" 2>/dev/null; then
    pass "hooks registered in settings.json"
elif grep -rqs '"remote-notify@' "$HOME/.claude/settings.json" "$HOME/.claude/plugins" 2>/dev/null; then
    pass "hooks provided by the remote-notify plugin"
else
    fail "hooks registered" "run install.sh, or install the plugin"
fi

health="$(curl -s --max-time 3 "http://127.0.0.1:$WS_PORT/health" 2>/dev/null)"
if [ -z "$health" ]; then
    fail "notify server on 127.0.0.1:$WS_PORT" "not running — bin/serverctl.sh start"
else
    pass "notify server on 127.0.0.1:$WS_PORT"
    case "$health" in
        *'"clients": 0'*)
            fail "browser connected" "no extension attached — check the SSH local forward on your laptop, that the extension is loaded, and its token" ;;
        *)
            pass "browser connected ($health)"
            MIN_SECONDS=0 "$ROOT/bin/notify.sh" "done" <<< '{"session_id":"selftest","cwd":"'"$PWD"'"}' \
                && pass "notification sent — look at your laptop" \
                || fail "notification sent" "the hook returned non-zero" ;;
    esac
fi

echo; echo "$ok passed, $bad failed"
[ "$bad" -eq 0 ]
