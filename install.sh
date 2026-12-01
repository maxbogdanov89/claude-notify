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

if [ ! -f "$CONFIG" ]; then
    mkdir -p "$(dirname "$CONFIG")"
    (umask 077 && cp "$ROOT/config.env.example" "$CONFIG")
    echo "* created $CONFIG from the example"
else
    echo "* config already present, left untouched"
fi

# Every install gets its own token. A config from before 1.1 has none: add one, so an
# upgrade closes the gap instead of silently keeping the server open to every local user.
if ! grep -q '^TOKEN="..*"' "$CONFIG"; then
    token="$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')"
    if grep -q '^TOKEN=' "$CONFIG"; then
        sed -i.bak "s|^TOKEN=.*|TOKEN=\"$token\"|" "$CONFIG" && rm -f "$CONFIG.bak"
    else
        printf '\n# Shared secret between the hooks, the server and the extension.\nTOKEN="%s"\n' \
            "$token" >> "$CONFIG"
    fi
    chmod 600 "$CONFIG"
    echo "* generated an access token"
fi
if [ -n "$NEW_PORT" ]; then
    sed -i.bak "s|^WS_PORT=.*|WS_PORT=\"$NEW_PORT\"|" "$CONFIG" && rm -f "$CONFIG.bak"
    echo "* port set to $NEW_PORT"
fi
# shellcheck disable=SC1090
. "$CONFIG"

if [ "$WITH_HOOKS" -eq 0 ]; then
    echo "* hooks NOT registered (--no-hooks)"
else

mkdir -p "$(dirname "$SETTINGS")"
[ -f "$SETTINGS" ] || echo '{}' > "$SETTINGS"
cp "$SETTINGS" "$SETTINGS.bak-$(date +%Y%m%d-%H%M%S)"

ROOT="$ROOT" SETTINGS="$SETTINGS" python3 - <<'PY'
import json, os, collections
settings, root = os.environ['SETTINGS'], os.environ['ROOT']
with open(settings) as fh:
    data = json.load(fh, object_pairs_hook=collections.OrderedDict)
hooks = data.setdefault('hooks', collections.OrderedDict())
cmd = lambda arg: {"hooks": [{"type": "command",
                              "command": f"{root}/bin/notify.sh {arg}",
                              "timeout": 10}]}
for event, arg in (("UserPromptSubmit", "start"), ("Stop", "done"), ("Notification", "input")):
    # Drop our own previous entries (including ones from an older install path) and re-add.
    entries = [e for e in hooks.get(event, []) if '/bin/notify.sh' not in json.dumps(e)]
    hooks[event] = entries + [cmd(arg)]
with open(settings, 'w') as fh:
    json.dump(data, fh, indent=2, ensure_ascii=False)
    fh.write('\n')
print("* hooks registered: UserPromptSubmit, Stop, Notification")
PY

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
