#!/usr/bin/env bash
# Removes the claude-notify hooks from Claude Code settings and stops the notify server.
# Leaves config.env and the project itself alone.
#
# It does not touch the laptop side: the port forward and the browser extension are removed
# there (tunnel/uninstall-macos.sh, tunnel/uninstall-linux.sh, chrome://extensions).
set -euo pipefail
SETTINGS="${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}"
[ -f "$SETTINGS" ] || { echo "no settings at $SETTINGS"; exit 0; }
cp "$SETTINGS" "$SETTINGS.bak-$(date +%Y%m%d-%H%M%S)"
SETTINGS="$SETTINGS" python3 - <<'PY'
import json, os, collections
settings = os.environ['SETTINGS']
with open(settings) as fh:
    data = json.load(fh, object_pairs_hook=collections.OrderedDict)
hooks = data.get('hooks', {})
for event in list(hooks):
    hooks[event] = [e for e in hooks[event] if '/bin/notify.sh' not in json.dumps(e)]
    if not hooks[event]:
        del hooks[event]
if not hooks:
    data.pop('hooks', None)
with open(settings, 'w') as fh:
    json.dump(data, fh, indent=2, ensure_ascii=False)
    fh.write('\n')
print("claude-notify hooks removed")
PY

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
"$ROOT/bin/serverctl.sh" stop || true

echo
echo "Still installed on the machine with the browser, if you set them up there:"
echo "  tunnel/uninstall-macos.sh   or   tunnel/uninstall-linux.sh"
echo "  Windows: Unregister-ScheduledTask -TaskName claude-notify-tunnel -Confirm:\$false"
echo "  and remove the extension in chrome://extensions"
