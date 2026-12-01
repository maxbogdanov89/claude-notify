# shellcheck shell=bash
# claude-notify — shared config lookup and helpers. Sourced, never executed.
#
# Sets CONFIG to the first config.env that applies and loads it if it exists:
#
#   1. $CLAUDE_NOTIFY_CONFIG                                    explicit override
#   2. ${XDG_CONFIG_HOME:-~/.config}/claude-notify/config.env   the default from 1.1 on
#   3. <project>/config.env                                     installs made before 1.1
#   4. the XDG path from 2, when nothing exists yet
#
# The default lives outside the project on purpose: the Claude Code plugin is installed into
# a versioned cache directory that is replaced on every update, and a config kept there
# would be lost with it. It also comes first, so the plugin's hooks and a clone of the
# project always agree on the same file; install.sh moves a pre-1.1 config there.
# Callers must set ROOT (the project directory) before sourcing.

CONFIG_XDG="${XDG_CONFIG_HOME:-$HOME/.config}/claude-notify/config.env"
if [ -n "${CLAUDE_NOTIFY_CONFIG:-}" ]; then
    CONFIG="$CLAUDE_NOTIFY_CONFIG"
elif [ -f "$CONFIG_XDG" ]; then
    CONFIG="$CONFIG_XDG"
elif [ -f "$ROOT/config.env" ]; then
    CONFIG="$ROOT/config.env"
else
    CONFIG="$CONFIG_XDG"
fi

# The keys are common words; a TOKEN or TITLE exported by something else must not leak in
# when the config happens not to set it.
unset WS_PORT TOKEN MIN_SECONDS TITLE TEXT_DONE TEXT_INPUT
if [ -r "$CONFIG" ]; then
    # shellcheck disable=SC1090
    . "$CONFIG"
fi

: "${WS_PORT:=22323}"
: "${TOKEN:=}"

# Prints a directory only this user can write to, for the pid file, the log and the hooks'
# turn timestamps. Never a shared /tmp path: another user could pre-create it, or plant a
# symlink where the log is written. XDG_RUNTIME_DIR is per-user by definition; without it
# (macOS, cron) the state directory in HOME is.
cn_private_dir() {
    local base dir
    if [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -d "$XDG_RUNTIME_DIR" ]; then
        base="$XDG_RUNTIME_DIR"
    else
        base="${XDG_STATE_HOME:-$HOME/.local/state}"
    fi
    dir="$base/claude-notify"
    mkdir -p "$base" 2>/dev/null
    mkdir -m 700 "$dir" 2>/dev/null
    if [ -d "$dir" ] && [ ! -L "$dir" ] && [ -O "$dir" ]; then
        chmod 700 "$dir" 2>/dev/null
        echo "$dir"
        return 0
    fi
    echo "claude-notify: refusing $dir — not a directory owned by $(id -un)" >&2
    return 1
}

# cn_config_set KEY VALUE — sets KEY="VALUE" in $CONFIG whatever quoting the line had,
# appends it when missing, keeps every other line, and leaves the file private. Written
# through a temporary file and a rename, so a crash never leaves half a config.
cn_config_set() {
    python3 - "$CONFIG" "$1" "$2" <<'PY'
import os, re, sys, tempfile

# A config symlinked from a dotfiles repo stays a symlink: the target is what gets rewritten.
path, key, value = sys.argv[1:4]
path = os.path.realpath(path)
line = '%s="%s"\n' % (key, value)
try:
    with open(path) as fh:
        lines = fh.readlines()
except FileNotFoundError:
    lines = []

pattern = re.compile(r"^\s*(export\s+)?%s=" % re.escape(key))
out, done = [], False
for current in lines:
    if pattern.match(current):
        if not done:
            out.append(line)
            done = True
        continue
    out.append(current)
if not done:
    if out and not out[-1].endswith("\n"):
        out[-1] += "\n"
    out.append(line)

fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path) or ".", prefix=".config.env.")
with os.fdopen(fd, "w") as fh:
    fh.writelines(out)
os.chmod(tmp, 0o600)
os.replace(tmp, path)
PY
}
