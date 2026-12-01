# shellcheck shell=bash
# claude-notify — shared config lookup. Sourced, never executed.
#
# Sets CONFIG to the first config.env that applies and loads it if it exists:
#
#   1. $CLAUDE_NOTIFY_CONFIG                         explicit override
#   2. <project>/config.env                          installs made before 1.1, kept working
#   3. ${XDG_CONFIG_HOME:-~/.config}/claude-notify/config.env   the default from 1.1 on
#
# The default lives outside the project on purpose: the Claude Code plugin is installed into
# a versioned cache directory that is replaced on every update, and a config kept there
# would be lost with it. Callers must set ROOT (the project directory) before sourcing.

if [ -n "${CLAUDE_NOTIFY_CONFIG:-}" ]; then
    CONFIG="$CLAUDE_NOTIFY_CONFIG"
elif [ -f "$ROOT/config.env" ]; then
    CONFIG="$ROOT/config.env"
else
    CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/claude-notify/config.env"
fi

if [ -r "$CONFIG" ]; then
    # shellcheck disable=SC1090
    . "$CONFIG"
fi

: "${WS_PORT:=22323}"
: "${TOKEN:=}"
