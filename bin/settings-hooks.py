#!/usr/bin/env python3
"""Adds or removes the claude-notify hooks in a Claude Code settings.json.

    settings-hooks.py add    SETTINGS ROOT
    settings-hooks.py remove SETTINGS

Only hook items that are ours are touched: a command of exactly `<dir>/bin/notify.sh
start|done|input`, where <dir> is a claude-notify checkout or no longer exists (an install
that was moved or deleted). Everything else in the file — other hooks in the same group,
a group's matcher, unrelated settings, key order — is kept. A group is dropped only when
removing our item leaves it empty.
"""

import collections
import json
import os
import shlex
import sys
import tempfile

EVENTS = (("UserPromptSubmit", "start"), ("Stop", "done"), ("Notification", "input"))
ARGS = {arg for _, arg in EVENTS}


def is_ours(hook):
    try:
        argv = shlex.split(hook.get("command", ""))
    except (AttributeError, ValueError):
        return False
    if len(argv) != 2 or argv[1] not in ARGS or not argv[0].endswith("/bin/notify.sh"):
        return False
    project = os.path.dirname(os.path.dirname(argv[0]))
    return (not os.path.exists(argv[0])
            or os.path.exists(os.path.join(project, "server", "notify-server.py")))


def without_ours(groups):
    kept = []
    for group in groups:
        hooks = group.get("hooks", []) if isinstance(group, dict) else []
        remaining = [h for h in hooks if not (isinstance(h, dict) and is_ours(h))]
        if len(remaining) == len(hooks):
            kept.append(group)
        elif remaining:
            group = collections.OrderedDict(group)
            group["hooks"] = remaining
            kept.append(group)
    return kept


def write(path, data):
    """Through a temporary file and a rename: a crash never leaves the user's settings
    truncated, and the file keeps its mode. A settings.json symlinked from a dotfiles repo
    stays a symlink: the rename happens next to its target."""
    path = os.path.realpath(path)
    mode = os.stat(path).st_mode & 0o777 if os.path.exists(path) else 0o600
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".settings.json.")
    with os.fdopen(fd, "w") as fh:
        json.dump(data, fh, indent=2, ensure_ascii=False)
        fh.write("\n")
    os.chmod(tmp, mode)
    os.replace(tmp, path)


def main(argv):
    if len(argv) < 3 or argv[1] not in ("add", "remove") or (argv[1] == "add") != (len(argv) == 4):
        sys.exit(__doc__)
    action, path = argv[1], argv[2]
    with open(path) as fh:
        data = json.load(fh, object_pairs_hook=collections.OrderedDict)
    hooks = data.setdefault("hooks", collections.OrderedDict())

    for event, arg in EVENTS:
        groups = without_ours(hooks.get(event, []))
        if action == "add":
            # Quoted, so a project path with spaces still runs.
            command = "%s %s" % (shlex.quote(os.path.join(argv[3], "bin", "notify.sh")), arg)
            groups.append({"hooks": [{"type": "command", "command": command, "timeout": 10}]})
        if groups:
            hooks[event] = groups
        else:
            hooks.pop(event, None)
    if not hooks:
        data.pop("hooks")
    write(path, data)


if __name__ == "__main__":
    main(sys.argv)
