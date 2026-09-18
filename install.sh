#!/usr/bin/env bash
# claude-notify installer — run on the DEV HOST, where Claude Code runs.
# Registers the hooks in ~/.claude/settings.json and starts the notify server.
# Safe to re-run: it merges into existing settings and never overwrites config.env.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETTINGS="${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}"

echo "claude-notify installer"
echo "  project:  $ROOT"
echo "  settings: $SETTINGS"
echo

if [ ! -f "$ROOT/config.env" ]; then
    cp "$ROOT/config.env.example" "$ROOT/config.env"
    chmod 600 "$ROOT/config.env"
    echo "* created config.env from the example"
else
    echo "* config.env already present, left untouched"
fi
# shellcheck disable=SC1090
. "$ROOT/config.env"
: "${WS_PORT:=22323}"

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

"$ROOT/bin/serverctl.sh" start

HOSTREF="$(whoami)@$(hostname -f 2>/dev/null || hostname)"

cat <<TXT

Next, on the machine where your browser runs:

  1. Forward the port — this is what lets the browser reach the server:

       ssh -N -L ${WS_PORT}:127.0.0.1:${WS_PORT} <this-host>

     To make it permanent: tunnel/install-macos.sh on a Mac, setup.ps1 on Windows, or a
     LocalForward line in your ssh config on Linux. If your IDE connects over SSH it may be
     able to forward the port for you.

  2. Load the browser extension.

     If this project folder is already on the machine with the browser — which it is when
     you ran setup.sh from your laptop — load it straight from here, no copying:

       chrome://extensions -> Developer mode -> Load unpacked -> $ROOT/extension

     Only when the browser is on a different machine than this one, copy it first:

       rm -rf ~/claude-notify-extension
       scp -r $HOSTREF:$ROOT/extension ~/claude-notify-extension

     and load ~/claude-notify-extension instead. Copy into a path that does not exist yet:
     scp -r into an existing directory nests the copy inside it, and the browser quietly
     keeps running the old files.

Then check it end to end:  $ROOT/selftest.sh
TXT
