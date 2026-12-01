#!/usr/bin/env bash
# Start / stop / inspect the loopback notify server used by the browser extension.
#
#   serverctl.sh start | stop | restart | status | log [N]
#   serverctl.sh ensure        start quietly if configured and not running (plugin SessionStart)
#   serverctl.sh enable        install a systemd user unit, so the server survives reboots
#   serverctl.sh disable       remove that unit
#   serverctl.sh token         print the access token, for the extension's options page
#   serverctl.sh rotate-token  replace the token and restart; the old one stops working
#
# With the systemd unit installed, start/stop/restart/log go through systemctl and
# journalctl, so the two never fight over the port.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=bin/config.sh
. "$ROOT/bin/config.sh"

RUN_DIR="$(cn_private_dir)" || exit 1
PID_FILE="$RUN_DIR/server.pid"
LOG_FILE="$RUN_DIR/server.log"
UNIT="claude-notify.service"
UNIT_PATH="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$UNIT"

health() {
    curl -s --max-time 2 "http://127.0.0.1:$WS_PORT/health" 2>/dev/null
}

# A PID is our server only if we may signal it and it runs notify-server.py: pid files go
# stale, PIDs get reused, and another user's server answers /health with its PID too.
is_server_pid() {
    [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null \
        && ps -p "$1" -o args= 2>/dev/null | grep -q 'notify-server\.py'
}

# Prints the PID of our running server. The server writes the pid file itself once it has
# the port, so the file is right even when two `ensure`s raced; /health covers a server
# started some other way (an older version, by hand).
server_pid() {
    local pid
    pid="$(cat "$PID_FILE" 2>/dev/null)"
    is_server_pid "$pid" && { echo "$pid"; return 0; }
    pid="$(health | python3 -c 'import json, sys; print(json.load(sys.stdin).get("pid", ""))' 2>/dev/null)"
    is_server_pid "$pid" && { echo "$pid"; return 0; }
    return 1
}

# Only "connection refused" means free: a listener that never accepts (or a full backlog)
# makes connect() time out instead, and that port is just as unusable.
port_taken() {
    python3 -c 'import errno, socket, sys
s = socket.socket(); s.settimeout(1)
sys.exit(s.connect_ex(("127.0.0.1", int(sys.argv[1]))) == errno.ECONNREFUSED)' "$WS_PORT"
}

uses_systemd() {
    [ -f "$UNIT_PATH" ] && command -v systemctl >/dev/null 2>&1
}

start() {
    if uses_systemd; then
        systemctl --user start "$UNIT" && echo "started ($UNIT)"
        return
    fi
    local pid
    if pid="$(server_pid)"; then echo "already running (pid $pid)"; return 0; fi
    if port_taken; then
        # Most likely another user on this host runs claude-notify on the default port.
        echo "port $WS_PORT is already taken by another program or another user's server." >&2
        echo "pick a free one with: $ROOT/install.sh --port <N>  (and the same port in the" >&2
        echo "laptop's forward: setup.sh <host> --port <N>)" >&2
        return 1
    fi
    [ -r "$CONFIG" ] || echo "warning: no config at $CONFIG — running without a token"
    # setsid detaches it from the caller's session, so it outlives the hook or terminal
    # that started it. macOS has no setsid; nohup alone is enough there. (No array for the
    # optional prefix: an empty "${a[@]}" is an unbound-variable error in macOS's bash 3.2.)
    if command -v setsid >/dev/null 2>&1; then
        setsid nohup python3 "$ROOT/server/notify-server.py" --config "$CONFIG" \
            --pid-file "$PID_FILE" >> "$LOG_FILE" 2>&1 < /dev/null &
    else
        nohup python3 "$ROOT/server/notify-server.py" --config "$CONFIG" \
            --pid-file "$PID_FILE" >> "$LOG_FILE" 2>&1 < /dev/null &
    fi
    local launched=$!
    for _ in $(seq 30); do
        sleep 0.1
        pid="$(cat "$PID_FILE" 2>/dev/null)"
        if is_server_pid "$pid"; then
            echo "started on 127.0.0.1:$WS_PORT (pid $pid)"
            return 0
        fi
        kill -0 "$launched" 2>/dev/null || break   # it exited: lost the port, bad config
    done
    echo "failed to start — see $LOG_FILE" >&2
    tail -n 3 "$LOG_FILE" >&2 2>/dev/null
    return 1
}

stop() {
    if uses_systemd; then
        systemctl --user stop "$UNIT" && echo "stopped ($UNIT)"
        return
    fi
    local pid
    pid="$(server_pid)" || { echo "not running"; return 0; }
    kill "$pid" 2>/dev/null
    for _ in $(seq 30); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
    done
    echo "stopped"
}

restart() {
    if uses_systemd; then
        systemctl --user restart "$UNIT" && echo "restarted ($UNIT)"
    else
        stop && start
    fi
}

case "${1:-status}" in
    start)   start ;;
    stop)    stop ;;
    restart) restart ;;
    ensure)
        # Called on every session start by the plugin. Prints nothing: a SessionStart hook's
        # stdout is added to Claude's context.
        if [ -r "$CONFIG" ] && ! uses_systemd && ! server_pid >/dev/null && ! port_taken; then
            start >/dev/null 2>&1
        fi
        exit 0
        ;;
    status)
        if pid="$(server_pid)"; then
            echo "running (pid $pid) on 127.0.0.1:$WS_PORT, config $CONFIG"
            uses_systemd && echo "managed by systemd ($UNIT)"
            health && echo
        elif port_taken; then
            echo "port $WS_PORT is taken, but not by a server of yours (another user's?)"
            exit 1
        else
            echo "not running"
            exit 1
        fi
        ;;
    token)
        [ -n "$TOKEN" ] || { echo "no token in $CONFIG — run install.sh" >&2; exit 1; }
        echo "$TOKEN"
        ;;
    rotate-token)
        [ -r "$CONFIG" ] || { echo "no config at $CONFIG — run install.sh" >&2; exit 1; }
        TOKEN="$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')"
        cn_config_set TOKEN "$TOKEN"
        if uses_systemd || server_pid >/dev/null; then
            restart >/dev/null || { echo "token changed, but the restart failed" >&2; exit 1; }
        fi
        echo "new token: $TOKEN"
        echo "the old one no longer works. Paste the new one into the extension's options page,"
        echo "or re-run setup.sh / setup.ps1 from the laptop."
        ;;
    log)
        if uses_systemd; then
            journalctl --user -u "$UNIT" -n "${2:-40}" --no-pager
        else
            tail -n "${2:-40}" "$LOG_FILE" 2>/dev/null || echo "no log yet"
        fi
        ;;
    enable)
        command -v systemctl >/dev/null 2>&1 || { echo "systemd is not available here"; exit 1; }
        [ -r "$CONFIG" ] || { echo "no config at $CONFIG — run install.sh first"; exit 1; }
        stop >/dev/null
        mkdir -p "$(dirname "$UNIT_PATH")"
        cat > "$UNIT_PATH" <<UNIT_EOF
[Unit]
Description=claude-notify server

[Service]
ExecStart=$(command -v python3) $ROOT/server/notify-server.py --config $CONFIG
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
UNIT_EOF
        systemctl --user daemon-reload
        systemctl --user enable --now "$UNIT"
        echo "installed $UNIT_PATH"
        echo "to keep it running while you are logged out: loginctl enable-linger \$USER"
        ;;
    disable)
        systemctl --user disable --now "$UNIT" 2>/dev/null || true
        rm -f "$UNIT_PATH"
        systemctl --user daemon-reload 2>/dev/null || true
        echo "removed $UNIT_PATH"
        ;;
    *)
        echo "usage: $0 {start|stop|restart|status|log [N]|ensure|enable|disable|token|rotate-token}"
        exit 2
        ;;
esac
