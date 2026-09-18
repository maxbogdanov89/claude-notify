#!/usr/bin/env bash
# claude-notify installer — registers the hooks in ~/.claude/settings.json, generates the
# SSH key if needed, and prints what still has to be done on the Mac.
# Safe to re-run: it merges into the existing settings and never overwrites config.env.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETTINGS="${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}"

echo "claude-notify installer"
echo "  project:  $ROOT"
echo "  settings: $SETTINGS"
echo

# 1. config.env
if [ ! -f "$ROOT/config.env" ]; then
    cp "$ROOT/config.env.example" "$ROOT/config.env"
    echo "* created config.env from the example — fill in MAC_USER before it will do anything"
else
    echo "* config.env already present, left untouched"
fi
# shellcheck disable=SC1090
. "$ROOT/config.env"
: "${MAC_SSH_KEY:=$HOME/.ssh/claude_notify}"
KEY_PATH="$(eval echo "$MAC_SSH_KEY")"

# 2. SSH key
if [ ! -f "$KEY_PATH" ]; then
    mkdir -p "$(dirname "$KEY_PATH")"; chmod 700 "$(dirname "$KEY_PATH")"
    ssh-keygen -t ed25519 -N '' -f "$KEY_PATH" -C "claude-notify@$(hostname)" >/dev/null
    echo "* generated $KEY_PATH"
else
    echo "* key $KEY_PATH already present"
fi
chmod 600 "$KEY_PATH"; chmod 644 "$KEY_PATH.pub"

# 3. hooks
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
    entries = [e for e in hooks.get(event, [])
               if 'claude-notify' not in json.dumps(e) and '/bin/notify.sh' not in json.dumps(e)]
    hooks[event] = entries + [cmd(arg)]
with open(settings, 'w') as fh:
    json.dump(data, fh, indent=2, ensure_ascii=False)
    fh.write('\n')
print("* hooks registered: UserPromptSubmit, Stop, Notification")
PY

echo
echo "Next, on the Mac:"
echo
echo "  1. System Settings -> General -> Sharing -> Remote Login: ON"
echo "  2. Authorise this key (run on the MAC, not on a jump host):"
echo
echo "     mkdir -p ~/.ssh && chmod 700 ~/.ssh"
echo "     cat >> ~/.ssh/authorized_keys <<'KEY'"
echo "     $(cat "$KEY_PATH.pub")"
echo "     KEY"
echo "     chmod 600 ~/.ssh/authorized_keys"
echo "     whoami        # <- put this in MAC_USER in config.env"
echo
echo "  3. System Settings -> Notifications -> Script Editor -> allow notifications."
echo "     (osascript notifications are attributed to Script Editor, not to your IDE.)"
echo
echo "  4. If this host cannot reach the Mac directly, see README.md -> Reverse tunnel."
echo
echo "Then check it end to end:  $ROOT/selftest.sh"
