#!/usr/bin/env bash
# End-to-end check: config, key, reachability, and one real notification.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ok=0; bad=0
say() { printf '%-42s %s\n' "$1" "$2"; }
pass() { say "$1" "OK"; ok=$((ok+1)); }
fail() { say "$1" "FAIL — $2"; bad=$((bad+1)); }

[ -r "$ROOT/config.env" ] && pass "config.env readable" || fail "config.env readable" "run install.sh"
# shellcheck disable=SC1090
[ -r "$ROOT/config.env" ] && . "$ROOT/config.env"
: "${TRANSPORT:=ssh}"; : "${MAC_USER:=}"; : "${MAC_HOST:=}"; : "${MAC_SSH_PORT:=22}"
: "${MAC_SSH_JUMP:=}"; : "${MAC_SSH_KEY:=$HOME/.ssh/claude_notify}"
KEY_PATH="$(eval echo "$MAC_SSH_KEY")"

[ -n "$MAC_USER" ] && pass "MAC_USER set ($MAC_USER)" || fail "MAC_USER set" "empty in config.env"
[ -r "$KEY_PATH" ] && pass "ssh key present" || fail "ssh key present" "$KEY_PATH missing"

grep -q "notify.sh" "${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}" 2>/dev/null \
    && pass "hooks registered" || fail "hooks registered" "run install.sh"

if [ "$TRANSPORT" = "ssh" ] || [ "$TRANSPORT" = "both" ]; then
    if [ "$MAC_HOST" = "127.0.0.1" ]; then
        if ss -tln 2>/dev/null | grep -q ":$MAC_SSH_PORT "; then
            pass "reverse tunnel on 127.0.0.1:$MAC_SSH_PORT"
        else
            fail "reverse tunnel on 127.0.0.1:$MAC_SSH_PORT" "nothing listening — start ssh -N -R on the Mac"
        fi
    fi
    opts=(-i "$KEY_PATH" -o BatchMode=yes -o ConnectTimeout=5
          -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR -p "$MAC_SSH_PORT")
    [ -n "$MAC_SSH_JUMP" ] && opts+=(-J "$MAC_SSH_JUMP")
    if out=$(timeout 12 ssh "${opts[@]}" "$MAC_USER@$MAC_HOST" 'sw_vers -productVersion' 2>&1); then
        pass "ssh to the Mac (macOS $out)"
        NOTIFY_TITLE="Claude Code" NOTIFY_BODY="selftest" NOTIFY_SUBTITLE="$(basename "$PWD")" \
            "$ROOT/transports/ssh-osascript.sh" >/dev/null 2>&1 \
            && pass "notification sent — look at your Mac" \
            || fail "notification sent" "osascript failed on the Mac"
    else
        fail "ssh to the Mac" "${out:-no answer}"
    fi
fi

if [ "$TRANSPORT" = "ws" ] || [ "$TRANSPORT" = "both" ]; then
    : "${WS_PORT:=22323}"
    health="$(curl -s --max-time 3 "http://127.0.0.1:$WS_PORT/health" 2>/dev/null)"
    if [ -n "$health" ]; then
        pass "notify server on 127.0.0.1:$WS_PORT ($health)"
        NOTIFY_TITLE="Claude Code" NOTIFY_BODY="selftest" NOTIFY_SUBTITLE="$(basename "$PWD")" \
            NOTIFY_EVENT="done" "$ROOT/transports/ws-push.sh" >/dev/null 2>&1 \
            && pass "message pushed to the server" \
            || fail "message pushed to the server" "push failed"
        case "$health" in
            *'"clients": 0'*) fail "browser connected" "no extension attached — check the SSH LocalForward and that the extension is loaded" ;;
            *) pass "browser connected — look at your desktop" ;;
        esac
    else
        fail "notify server on 127.0.0.1:$WS_PORT" "not running — bin/serverctl.sh start"
    fi
fi

echo; echo "$ok passed, $bad failed"
[ "$bad" -eq 0 ]
