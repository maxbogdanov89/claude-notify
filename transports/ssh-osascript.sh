#!/usr/bin/env bash
# Transport: SSH to the Mac and raise a notification with osascript.
# Reads NOTIFY_TITLE / NOTIFY_BODY / NOTIFY_SUBTITLE and the config from the environment.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1090
[ -r "$ROOT/config.env" ] && . "$ROOT/config.env"

: "${MAC_USER:=}"
: "${MAC_HOST:=127.0.0.1}"
: "${MAC_SSH_PORT:=22}"
: "${MAC_SSH_JUMP:=}"
: "${MAC_SSH_KEY:=$HOME/.ssh/claude_notify}"
: "${NOTIFY_SOUND:=}"

[ -n "$MAC_USER" ] && [ -r "$MAC_SSH_KEY" ] || exit 0

# AppleScript string literal: escape backslashes then double quotes.
as_str() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }

APPLESCRIPT="display notification \"$(as_str "${NOTIFY_BODY:-}")\""
APPLESCRIPT+=" with title \"$(as_str "${NOTIFY_TITLE:-Claude Code}")\""
[ -n "${NOTIFY_SUBTITLE:-}" ] && APPLESCRIPT+=" subtitle \"$(as_str "$NOTIFY_SUBTITLE")\""
[ -n "$NOTIFY_SOUND" ]        && APPLESCRIPT+=" sound name \"$(as_str "$NOTIFY_SOUND")\""

# Single-quote for the remote shell.
q="$(printf '%s' "$APPLESCRIPT" | sed "s/'/'\\\\''/g")"
# Plain osascript works when the Mac user is at the console; otherwise go through the GUI
# session explicitly.
REMOTE="osascript -e '$q' 2>/dev/null || launchctl asuser \$(id -u) osascript -e '$q'"

opts=(-i "$MAC_SSH_KEY"
      -o BatchMode=yes
      -o ConnectTimeout=4
      -o StrictHostKeyChecking=accept-new
      -o LogLevel=ERROR
      -p "$MAC_SSH_PORT")
[ -n "$MAC_SSH_JUMP" ] && opts+=(-J "$MAC_SSH_JUMP")

exec ssh "${opts[@]}" "$MAC_USER@$MAC_HOST" "$REMOTE"
