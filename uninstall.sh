#!/usr/bin/env bash
# Removes the claude-notify hooks from Claude Code settings. Leaves config.env and the key.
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
