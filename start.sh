#!/data/data/com.termux/files/usr/bin/bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$HOME/YTDT"

say() { printf '\n[%s] %s\n' "$1" "$2"; }
open_chrome() {
    local url="$1"
    if command -v am >/dev/null 2>&1 && am start -a android.intent.action.VIEW -d "$url" -p com.android.chrome >/dev/null 2>&1; then
        return 0
    fi
    if command -v termux-open-url >/dev/null 2>&1; then
        termux-open-url "$url" >/dev/null 2>&1 && return 0
    fi
    am start -a android.intent.action.VIEW -d "$url" >/dev/null 2>&1 || true
}
wait_for_server() {
    local url="$1"
    if ! command -v curl >/dev/null 2>&1; then sleep 3; return 0; fi
    for ((i=1; i<=25; i++)); do
        if curl -fsS --max-time 1 "$url" -o /dev/null 2>/dev/null; then return 0; fi
        sleep 1
    done
    return 1
}
detect_port() {
    local file="$1" value=""
    value=$(grep -Eo 'process\.env\.PORT[[:space:]]*\|\|[[:space:]]*[0-9]+' "$file" 2>/dev/null | grep -Eo '[0-9]+' | tail -n 1 || true)
    [[ -n "$value" ]] || value=$(grep -Eio '(const|let|var)[[:space:]]+PORT?[[:space:]]*=[[:space:]]*[0-9]+' "$file" 2>/dev/null | grep -Eo '[0-9]+' | head -n 1 || true)
    [[ -n "$value" ]] || value=$(grep -Eo 'listen\([[:space:]]*[0-9]+' "$file" 2>/dev/null | grep -Eo '[0-9]+' | head -n 1 || true)
    printf '%s' "${value:-3000}"
}

# Copy from the phone folder or cache clone into the runtime folder. This keeps
# the WhatsApp auth data local when it exists; GitHub intentionally excludes it.
if [[ "$SCRIPT_DIR" != "$APP_DIR" ]]; then
    mkdir -p "$APP_DIR"
    cp -a "$SCRIPT_DIR/." "$APP_DIR/"
fi

printf '\n==========================================\n'
printf '             YTDT AUTO STARTER\n'
printf '==========================================\n'
printf '\n  1 - YTDT\n  2 - wa-time\n\n'
read -r -p 'Which server do you want to start? [1/2]: ' CHOICE

case "$CHOICE" in
  1)
    say INFO 'Starting YTDT on port 8181...'
    PYTHON_BIN="$(command -v python || command -v python3 || true)"
    if [[ -z "$PYTHON_BIN" ]]; then
        pkg install -y python
        PYTHON_BIN="$(command -v python || command -v python3 || true)"
    fi
    [[ -n "$PYTHON_BIN" ]] || { say ERROR 'Python is unavailable.'; exit 1; }
    [[ -f "$APP_DIR/YTDT.html" ]] || { say ERROR "Missing $APP_DIR/YTDT.html (check exact filename/case)."; exit 1; }
    PORT=8181
    URL="http://127.0.0.1:${PORT}/YTDT.html"
    PID_FILE="$HOME/.ytdt-http.pid"
    LOG_FILE="$APP_DIR/.ytdt-http.log"
    if ! curl -fsS --max-time 1 "$URL" -o /dev/null 2>/dev/null; then
        if [[ -f "$PID_FILE" ]] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
            kill "$(cat "$PID_FILE")" 2>/dev/null || true
        fi
        nohup "$PYTHON_BIN" -m http.server "$PORT" --bind 127.0.0.1 --directory "$APP_DIR" >> "$LOG_FILE" 2>&1 < /dev/null &
        echo $! > "$PID_FILE"
    fi
    if wait_for_server "$URL"; then say SUCCESS 'YTDT is responding.'; else say WARNING 'YTDT did not respond within 25 seconds; opening the URL anyway.'; tail -n 15 "$LOG_FILE" 2>/dev/null || true; fi
    say INFO "Opening $URL in Chrome..."
    open_chrome "$URL"
    ;;
  2)
    say INFO 'Starting wa-time...'
    APP_DIR="$APP_DIR/wa-time"
    SERVER_FILE="$APP_DIR/server.js"
    PID_FILE="$APP_DIR/.wa-time.pid"
    LOG_FILE="$APP_DIR/server.log"
    [[ -f "$SERVER_FILE" ]] || { say ERROR "Missing $SERVER_FILE."; exit 1; }
    if ! command -v node >/dev/null 2>&1 || ! command -v npm >/dev/null 2>&1; then
        pkg install -y nodejs-lts || pkg install -y nodejs
    fi
    command -v node >/dev/null 2>&1 || { say ERROR 'Node.js is unavailable.'; exit 1; }
    command -v npm >/dev/null 2>&1 || { say ERROR 'npm is unavailable.'; exit 1; }
    cd "$APP_DIR"
    say INFO 'Running npm install...'
    npm install
    APP_PORT="$(detect_port "$SERVER_FILE")"
    URL="http://127.0.0.1:${APP_PORT}/"
    if ! curl -fsS --max-time 1 "$URL" -o /dev/null 2>/dev/null; then
        if [[ -f "$PID_FILE" ]] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
            kill "$(cat "$PID_FILE")" 2>/dev/null || true
        fi
        nohup env PORT="$APP_PORT" node server.js >> "$LOG_FILE" 2>&1 < /dev/null &
        echo $! > "$PID_FILE"
    fi
    if wait_for_server "$URL"; then say SUCCESS "wa-time is responding on port $APP_PORT."; else say WARNING "No response detected on port $APP_PORT; opening the URL anyway."; tail -n 25 "$LOG_FILE" 2>/dev/null || true; fi
    say INFO "Opening $URL in Chrome..."
    open_chrome "$URL"
    ;;
  *)
    say ERROR 'Invalid choice. Run ytdt again and select 1 or 2.'
    exit 1
    ;;
esac
