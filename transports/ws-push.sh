#!/usr/bin/env bash
# Transport: hand the notification to the local notify server, which pushes it to any
# connected browser extension. No inbound access to your laptop is required.

set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1090
[ -r "$ROOT/config.env" ] && . "$ROOT/config.env"
: "${WS_PORT:=22323}"

python3 - "$WS_PORT" <<'PY'
import json, os, sys, urllib.request

port = sys.argv[1]
payload = json.dumps({
    "title":    os.environ.get("NOTIFY_TITLE", "Claude Code"),
    "body":     os.environ.get("NOTIFY_BODY", ""),
    "subtitle": os.environ.get("NOTIFY_SUBTITLE", ""),
    "event":    os.environ.get("NOTIFY_EVENT", "done"),
}).encode()

req = urllib.request.Request(
    "http://127.0.0.1:%s/notify" % port,
    data=payload,
    headers={"Content-Type": "application/json"},
)
try:
    urllib.request.urlopen(req, timeout=3).read()
except Exception:
    # Server not running, or nobody listening — never a reason to fail the turn.
    pass
PY
