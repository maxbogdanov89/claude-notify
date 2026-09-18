#!/usr/bin/env bash
# Run this ON YOUR LAPTOP to refresh the project from the dev host, when the dev host is
# where the changes are made and you have no git remote to pull from.
#
#   ./pull.sh <ssh-host> [--remote-dir ~/claude-notify]
#
# Your local config.env is kept. After it finishes, press Reload on the extension's card in
# chrome://extensions — the folder the browser loads from does not change.

set -euo pipefail

HOST="${1:-}"
REMOTE_DIR="~/claude-notify"
shift || true
while [ $# -gt 0 ]; do
    case "$1" in
        --remote-dir) REMOTE_DIR="$2"; shift 2 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done
[ -n "$HOST" ] || { echo "usage: $0 <ssh-host> [--remote-dir PATH]" >&2; exit 2; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# tar over ssh rather than scp: it replaces files in place, so the folder the browser already
# points at keeps working, and nothing ends up nested one level deeper.
ssh "$HOST" "tar -C $REMOTE_DIR -cf - --exclude config.env --exclude .git ." \
    | tar -C "$ROOT" -xf -

echo "refreshed $ROOT from $HOST:$REMOTE_DIR (config.env kept)"
echo "now press Reload on the extension's card in chrome://extensions"
