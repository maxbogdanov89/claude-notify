#!/usr/bin/env bash
# claude-notify installer — run on the DEV HOST, where Claude Code runs.
# Creates the config (with a fresh access token), registers the hooks in
# ~/.claude/settings.json and starts the notify server.
# Safe to re-run: it merges into existing settings and never overwrites an existing config.
#
#   install.sh [--port N] [--no-hooks] [--no-start]
#
#   --port N     loopback port for the server (default 22323, or what the config already has)
#   --no-hooks   create the config and start the server, but leave the user's settings alone.
#                Use it when the hooks come from somewhere else — the Claude Code plugin, or
#                a project's .claude/settings.json. Registering them in two places delivers
#                every notification twice.
#   --no-start   do not start the server (packaging, tests, or a systemd unit owns it)

set -euo pipefail

WITH_HOOKS=1
WITH_START=1
NEW_PORT=""
while [ $# -gt 0 ]; do
    case "$1" in
        --port)     NEW_PORT="${2:-}"; shift 2 ;;
        --no-hooks) WITH_HOOKS=0; shift ;;
        --no-start) WITH_START=0; shift ;;
        -h|--help)  sed -n '2,15p' "$0"; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done
if [ -n "$NEW_PORT" ] && ! [[ "$NEW_PORT" =~ ^[0-9]+$ ]]; then
    echo "--port needs a number" >&2; exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETTINGS="${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}"
# shellcheck source=bin/config.sh
. "$ROOT/bin/config.sh"

echo "claude-notify installer"
echo "  project:  $ROOT"
echo "  config:   $CONFIG"
echo "  settings: $SETTINGS"
echo

# A pre-1.1 config inside the project moves to the shared location, where the plugin's
# hooks look for it too. Moved, not copied: two configs would drift apart.
if [ "$CONFIG" = "$ROOT/config.env" ]; then
    mkdir -p "$(dirname "$CONFIG_XDG")"
    mv "$CONFIG" "$CONFIG_XDG"
    CONFIG="$CONFIG_XDG"
    echo "* moved the config to $CONFIG"
fi

if [ ! -f "$CONFIG" ]; then
    mkdir -p "$(dirname "$CONFIG")"
    (umask 077 && cp "$ROOT/config.env.example" "$CONFIG")
    echo "* created $CONFIG from the example"
else
    echo "* config already present, kept"
fi
chmod 600 "$CONFIG"

# Every install gets its own token. A config from before 1.1 has none: add one, so an
# upgrade closes the gap instead of silently keeping the server open to every local user.
if [ -z "$TOKEN" ]; then
    cn_config_set TOKEN "$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')"
    echo "* generated an access token"
fi
if [ -n "$NEW_PORT" ]; then
    cn_config_set WS_PORT "$NEW_PORT"
    echo "* port set to $NEW_PORT"
fi
CLAUDE_NOTIFY_CONFIG="$CONFIG"
# shellcheck source=bin/config.sh
. "$ROOT/bin/config.sh"

if [ "$WITH_HOOKS" -eq 0 ]; then
    echo "* hooks NOT registered (--no-hooks)"
else

mkdir -p "$(dirname "$SETTINGS")"
[ -f "$SETTINGS" ] || echo '{}' > "$SETTINGS"
cp "$SETTINGS" "$SETTINGS.bak-$(date +%Y%m%d-%H%M%S)"
# Replaces our own previous items, including ones left by an older install path.
python3 "$ROOT/bin/settings-hooks.py" add "$SETTINGS" "$ROOT"
echo "* hooks registered: UserPromptSubmit, Stop, Notification"

fi

if [ "$WITH_START" -eq 1 ]; then
    # A server started before this install still runs with the old (or no) token.
    "$ROOT/bin/serverctl.sh" restart
    echo "  (the server must run on the machine where CLAUDE CODE runs — if you are on your"
    echo "   laptop, stop it with bin/serverctl.sh stop and use setup.sh <dev-host> instead:"
    echo "   a stray local server takes the port the forward needs, and the extension then"
    echo "   talks to it instead of the dev host.)"
fi

HOSTREF="$(whoami)@$(hostname -f 2>/dev/null || hostname)"

cat <<TXT

Next, on the machine where your browser runs:

  1. Forward the port — this is what lets the browser reach the server. Set it up once, so
     it comes back after a reboot and you never think about it again:

       macOS     tunnel/install-macos.sh $HOSTREF --port ${WS_PORT}
       Linux     tunnel/install-linux.sh $HOSTREF --port ${WS_PORT}
       Windows   .\\setup.ps1 $HOSTREF          (registers a scheduled task at logon)

     If your IDE connects to this host over SSH (JetBrains Remote Development, VS Code
     Remote), its port-forwarding UI can hold the port instead.

     For a one-off check, without installing anything:

       ssh -N -L ${WS_PORT}:127.0.0.1:${WS_PORT} $HOSTREF

  2. Load the browser extension: chrome://extensions -> Developer mode -> Load unpacked ->
     the extension/ folder of a clone of this project on that machine.

  3. Paste the access token into the extension's options page:

       ${TOKEN}

     (setup.sh / setup.ps1 do this for you when you install from the laptop.)

Then check it end to end:  $ROOT/selftest.sh
TXT
