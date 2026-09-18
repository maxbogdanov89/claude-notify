#!/usr/bin/env bash
# Start / stop / inspect the loopback notify server used by the browser extension.
#   serverctl.sh start | stop | restart | status | log
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1090
[ -r "$ROOT/config.env" ] && . "$ROOT/config.env"
: "${WS_PORT:=22323}"

RUN_DIR="${XDG_RUNTIME_DIR:-/tmp}/claude-notify"
PID_FILE="$RUN_DIR/server.pid"
LOG_FILE="$RUN_DIR/server.log"
mkdir -p "$RUN_DIR"

running() {
    [ -r "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null
}

case "${1:-status}" in
    start)
        if running; then echo "already running (pid $(cat "$PID_FILE"))"; exit 0; fi
        nohup python3 "$ROOT/server/notify-server.py" --port "$WS_PORT" \
            >> "$LOG_FILE" 2>&1 &
        echo $! > "$PID_FILE"
        sleep 0.5
        running && echo "started on 127.0.0.1:$WS_PORT (pid $(cat "$PID_FILE"))" \
                || { echo "failed to start — see $LOG_FILE"; exit 1; }
        ;;
    stop)
        running || { echo "not running"; exit 0; }
        kill "$(cat "$PID_FILE")" 2>/dev/null
        rm -f "$PID_FILE"
        echo "stopped"
        ;;
    restart)
        "$0" stop; "$0" start
        ;;
    status)
        if running; then
            echo "running (pid $(cat "$PID_FILE")) on 127.0.0.1:$WS_PORT"
            curl -s --max-time 2 "http://127.0.0.1:$WS_PORT/health" && echo
        else
            echo "not running"
            exit 1
        fi
        ;;
    log)
        tail -n "${2:-40}" "$LOG_FILE" 2>/dev/null || echo "no log yet"
        ;;
    *)
        echo "usage: $0 {start|stop|restart|status|log}"; exit 2
        ;;
esac
