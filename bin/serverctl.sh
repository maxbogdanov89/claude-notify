#!/usr/bin/env bash
# Start / stop / inspect the loopback notify server used by the browser extension.
#
#   serverctl.sh start | stop | restart | status | log [N]
#   serverctl.sh ensure     start quietly if configured and not running (plugin SessionStart)
#   serverctl.sh enable     install a systemd user unit, so the server survives reboots
#   serverctl.sh disable    remove that unit
#   serverctl.sh token      print the access token, for the extension's options page
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=bin/config.sh
. "$ROOT/bin/config.sh"

RUN_DIR="${XDG_RUNTIME_DIR:-/tmp}/claude-notify"
PID_FILE="$RUN_DIR/server.pid"
LOG_FILE="$RUN_DIR/server.log"
UNIT="claude-notify.service"
UNIT_PATH="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$UNIT"
mkdir -p "$RUN_DIR"

running() {
    [ -r "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null
}

start() {
    if running; then echo "already running (pid $(cat "$PID_FILE"))"; return 0; fi
    [ -r "$CONFIG" ] || echo "warning: no config at $CONFIG — running without a token"
    # setsid detaches it from the caller's session, so it outlives the hook or terminal
    # that started it.
    if command -v setsid >/dev/null 2>&1; then
        setsid nohup python3 "$ROOT/server/notify-server.py" --config "$CONFIG" \
            >> "$LOG_FILE" 2>&1 < /dev/null &
    else
        nohup python3 "$ROOT/server/notify-server.py" --config "$CONFIG" \
            >> "$LOG_FILE" 2>&1 < /dev/null &
    fi
    echo $! > "$PID_FILE"
    sleep 0.5
    if running; then
        echo "started on 127.0.0.1:$WS_PORT (pid $(cat "$PID_FILE"))"
    else
        echo "failed to start — see $LOG_FILE"
        return 1
    fi
}

stop() {
    running || { echo "not running"; return 0; }
    kill "$(cat "$PID_FILE")" 2>/dev/null
    rm -f "$PID_FILE"
    echo "stopped"
}

case "${1:-status}" in
    start)   start ;;
    stop)    stop ;;
    restart) stop; start ;;
    ensure)
        # Called on every session start by the plugin. Prints nothing: a SessionStart hook's
        # stdout is added to Claude's context.
        if [ -r "$CONFIG" ] && ! running \
            && ! curl -s --max-time 1 "http://127.0.0.1:$WS_PORT/health" >/dev/null 2>&1; then
            start >/dev/null 2>&1
        fi
        exit 0
        ;;
    status)
        if running; then
            echo "running (pid $(cat "$PID_FILE")) on 127.0.0.1:$WS_PORT, config $CONFIG"
            curl -s --max-time 2 "http://127.0.0.1:$WS_PORT/health" && echo
        elif health="$(curl -s --max-time 2 "http://127.0.0.1:$WS_PORT/health")" && [ -n "$health" ]; then
            echo "running on 127.0.0.1:$WS_PORT, started outside serverctl (systemd unit?)"
            echo "$health"
        else
            echo "not running"
            exit 1
        fi
        ;;
    token)
        [ -n "$TOKEN" ] || { echo "no token in $CONFIG — run install.sh" >&2; exit 1; }
        echo "$TOKEN"
        ;;
    log)
        tail -n "${2:-40}" "$LOG_FILE" 2>/dev/null || echo "no log yet"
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
        echo "usage: $0 {start|stop|restart|status|log [N]|ensure|enable|disable|token}"; exit 2
        ;;
esac
