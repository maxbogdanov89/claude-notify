#!/usr/bin/env bash
# End-to-end check: config, hooks, server, browser, and one real notification.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ok=0; bad=0
say()  { printf '%-46s %s\n' "$1" "$2"; }
pass() { say "$1" "OK"; ok=$((ok+1)); }
fail() { say "$1" "FAIL — $2"; bad=$((bad+1)); }

[ -r "$ROOT/config.env" ] && pass "config.env readable" || fail "config.env readable" "run install.sh"
# shellcheck disable=SC1090
[ -r "$ROOT/config.env" ] && . "$ROOT/config.env"
: "${WS_PORT:=22323}"

grep -q "notify.sh" "${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}" 2>/dev/null \
    && pass "hooks registered" || fail "hooks registered" "run install.sh"

health="$(curl -s --max-time 3 "http://127.0.0.1:$WS_PORT/health" 2>/dev/null)"
if [ -z "$health" ]; then
    fail "notify server on 127.0.0.1:$WS_PORT" "not running — bin/serverctl.sh start"
else
    pass "notify server on 127.0.0.1:$WS_PORT"
    case "$health" in
        *'"clients": 0'*)
            fail "browser connected" "no extension attached — check the SSH local forward on your laptop and that the extension is loaded" ;;
        *)
            pass "browser connected ($health)"
            MIN_SECONDS=0 "$ROOT/bin/notify.sh" done <<< '{"session_id":"selftest","cwd":"'"$PWD"'"}' \
                && pass "notification sent — look at your laptop" \
                || fail "notification sent" "the hook returned non-zero" ;;
    esac
fi

echo; echo "$ok passed, $bad failed"
[ "$bad" -eq 0 ]
