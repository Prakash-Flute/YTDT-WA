#!/data/data/com.termux/files/usr/bin/bash
# One-time YTDT-WA bootstrap for Termux.
# Creates a private GitHub repo, uploads the local project (excluding secrets),
# stores the PAT with owner-only permissions, and installs the global `ytdt` command.
set -Eeuo pipefail

OWNER="Prakash-Flute"
REPO="YTDT-WA"
FULL_REPO="${OWNER}/${REPO}"
REPO_URL="https://github.com/${FULL_REPO}.git"
PHONE_DIR="/storage/emulated/0/YTDT"
APP_HOME="$HOME/YTDT"
CONFIG_DIR="$HOME/.config/ytdt"
TOKEN_FILE="$CONFIG_DIR/github_token"
ASKPASS_FILE="$CONFIG_DIR/git-askpass.sh"
GLOBAL_CMD="${PREFIX:-/data/data/com.termux/files/usr}/bin/ytdt"

say() { printf '\n[%s] %s\n' "$1" "$2"; }
die() { say 'ERROR' "$1"; exit 1; }

if [[ -z "${PREFIX:-}" || ! -d "${PREFIX:-/nonexistent}" ]]; then
    die "This installer must be run inside Termux."
fi

if [[ ! -d "$PHONE_DIR" ]]; then
    die "Cannot find $PHONE_DIR. First allow Termux storage access (termux-setup-storage) and confirm the folder exists."
fi

if [[ ! -f "$PHONE_DIR/YTDT.html" ]]; then
    say 'WARNING' "YTDT.html was not found at the project root. The folder will still be uploaded; check the filename if option 1 should open it."
fi

say 'INFO' 'Installing required Termux packages (git and curl)...'
pkg install -y git curl >/dev/null

mkdir -p "$CONFIG_DIR"
chmod 700 "$CONFIG_DIR"

# Git asks this helper for HTTPS credentials. The PAT is never embedded in a URL
# or printed to the terminal, and the helper reads it from the private token file.
cat > "$ASKPASS_FILE" <<'ASKPASS'
#!/data/data/com.termux/files/usr/bin/sh
case "$1" in
  *Username*) printf '%s\n' 'x-access-token' ;;
  *) cat "$HOME/.config/ytdt/github_token" ;;
esac
ASKPASS
chmod 700 "$ASKPASS_FILE"

# Use an already saved token when it is valid; otherwise prompt once, silently.
valid_saved_token=0
if [[ -s "$TOKEN_FILE" ]]; then
    http_code=$(curl -sS -o "$CONFIG_DIR/user-check.json" -w '%{http_code}' \
        -H "Authorization: Bearer $(cat "$TOKEN_FILE")" \
        -H 'Accept: application/vnd.github+json' \
        https://api.github.com/user || true)
    if [[ "$http_code" == "200" ]] && grep -Eq '"login"[[:space:]]*:[[:space:]]*"Prakash-Flute"' "$CONFIG_DIR/user-check.json"; then
        valid_saved_token=1
        say 'INFO' 'Using the already saved GitHub token.'
    fi
    rm -f "$CONFIG_DIR/user-check.json"
fi

if [[ "$valid_saved_token" -ne 1 ]]; then
    printf '\nGitHub PAT for %s\n' "$OWNER"
    printf 'Paste it here (input stays hidden): '
    IFS= read -r -s PAT
    printf '\n'
    [[ -n "$PAT" ]] || die 'No token entered.'

    http_code=$(curl -sS -o "$CONFIG_DIR/user-check.json" -w '%{http_code}' \
        -H "Authorization: Bearer $PAT" \
        -H 'Accept: application/vnd.github+json' \
        https://api.github.com/user || true)
    if [[ "$http_code" != "200" ]] || ! grep -Eq '"login"[[:space:]]*:[[:space:]]*"Prakash-Flute"' "$CONFIG_DIR/user-check.json"; then
        rm -f "$CONFIG_DIR/user-check.json"
        unset PAT
        die "Token validation failed or it belongs to a different GitHub account. Expected $OWNER. Check token permissions and try again."
    fi
    rm -f "$CONFIG_DIR/user-check.json"
    printf '%s' "$PAT" > "$TOKEN_FILE"
    chmod 600 "$TOKEN_FILE"
    unset PAT
    say 'SUCCESS' 'GitHub token validated and saved privately in Termux.'
fi

TOKEN=$(cat "$TOKEN_FILE")
API_HEADERS=( -H "Authorization: Bearer $TOKEN" -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28' )
API_TMP="$CONFIG_DIR/api-response.json"

# Check whether the repository exists; create it as PRIVATE if it does not.
http_code=$(curl -sS -o "$API_TMP" -w '%{http_code}' "${API_HEADERS[@]}" \
    "https://api.github.com/repos/$FULL_REPO" || true)

if [[ "$http_code" == "404" ]]; then
    say 'INFO' "Creating private GitHub repository $FULL_REPO..."
    http_code=$(curl -sS -o "$API_TMP" -w '%{http_code}' -X POST \
        "${API_HEADERS[@]}" -H 'Content-Type: application/json' \
        https://api.github.com/user/repos \
        -d '{"name":"YTDT-WA","description":"Private Termux launcher and YTDT / wa-time project backup","private":true,"auto_init":false}' || true)
    [[ "$http_code" == "201" ]] || die "GitHub could not create the repository (HTTP $http_code). Check that the PAT has repository-creation permission and write access. Response: $(head -c 500 "$API_TMP")"
elif [[ "$http_code" == "200" ]]; then
    say 'INFO' "Repository $FULL_REPO already exists; checking privacy..."
    if ! grep -Fq '"private":true' "$API_TMP"; then
        say 'WARNING' 'Repository is currently public; changing it to private as requested...'
        http_code=$(curl -sS -o "$API_TMP" -w '%{http_code}' -X PATCH \
            "${API_HEADERS[@]}" -H 'Content-Type: application/json' \
            "https://api.github.com/repos/$FULL_REPO" -d '{"private":true}' || true)
        [[ "$http_code" == "200" ]] || die "Could not change repository visibility to private (HTTP $http_code)."
    fi
else
    die "Could not inspect the GitHub repository (HTTP $http_code). Check token access. Response: $(head -c 500 "$API_TMP")"
fi
rm -f "$API_TMP"
unset TOKEN API_HEADERS

# Add ignore rules before copying/committing. WhatsApp multi-device auth contains
# private session keys and MUST remain on this phone, not in GitHub.
add_ignore_rule() {
    local file="$1" rule="$2"
    touch "$file"
    grep -Fqx "$rule" "$file" || printf '%s\n' "$rule" >> "$file"
}
for ignore_file in "$PHONE_DIR/.gitignore"; do
    add_ignore_rule "$ignore_file" '# Local secrets / generated files'
    add_ignore_rule "$ignore_file" 'wa-time/baileys_auth/'
    add_ignore_rule "$ignore_file" '**/baileys_auth/'
    add_ignore_rule "$ignore_file" '.env'
    add_ignore_rule "$ignore_file" '.env.*'
    add_ignore_rule "$ignore_file" 'node_modules/'
    add_ignore_rule "$ignore_file" '**/node_modules/'
    add_ignore_rule "$ignore_file" '*.log'
    add_ignore_rule "$ignore_file" '*.pid'
    add_ignore_rule "$ignore_file" '.DS_Store'
done

# Create the project start.sh in the phone folder. It always runs the app from
# $HOME/YTDT; when launched from the GitHub clone it copies the project there too.
cat > "$PHONE_DIR/start.sh" <<'START_SCRIPT'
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
START_SCRIPT
chmod 700 "$PHONE_DIR/start.sh"

# Copy the complete phone folder to Termux HOME. Keep the existing local
# baileys_auth folder here if present; it is excluded from the Git commit below.
mkdir -p "$APP_HOME"
cp -a "$PHONE_DIR/." "$APP_HOME/"
chmod 700 "$APP_HOME/start.sh"

# Ensure the same start.sh is committed in the repository copy.
cp -f "$PHONE_DIR/start.sh" "$APP_HOME/start.sh"

# Local .gitignore also protects the HOME copy in case the source already had one.
for rule in '# Local secrets / generated files' 'wa-time/baileys_auth/' '**/baileys_auth/' '.env' '.env.*' 'node_modules/' '**/node_modules/' '*.log' '*.pid' '.DS_Store'; do
    add_ignore_rule "$APP_HOME/.gitignore" "$rule"
done

# Initialize / update local Git repository.
if [[ ! -d "$APP_HOME/.git" ]]; then
    git -C "$APP_HOME" init -b main >/dev/null 2>&1 || { git -C "$APP_HOME" init >/dev/null; git -C "$APP_HOME" branch -M main; }
else
    git -C "$APP_HOME" branch -M main
fi
git -C "$APP_HOME" config user.name "$OWNER"
git -C "$APP_HOME" config user.email '264173292+Prakash-Flute@users.noreply.github.com'
git -C "$APP_HOME" remote remove origin >/dev/null 2>&1 || true
git -C "$APP_HOME" remote add origin "$REPO_URL"

# If credentials were ever accidentally staged locally but not yet pushed,
# untrack them before adding the safe project files.
git -C "$APP_HOME" rm -r --cached --ignore-unmatch wa-time/baileys_auth >/dev/null 2>&1 || true
git -C "$APP_HOME" add -A
if ! git -C "$APP_HOME" diff --cached --quiet; then
    git -C "$APP_HOME" commit -m 'Initial private YTDT-WA project backup' >/dev/null
fi

say 'INFO' 'Uploading project to the private GitHub repository...'
GIT_ASKPASS="$ASKPASS_FILE" GIT_TERMINAL_PROMPT=0 \
    git -C "$APP_HOME" -c credential.helper= push -u origin main

# Install global ytdt launcher in Termux's private app storage ($PREFIX/bin).
cat > "$GLOBAL_CMD" <<'GLOBAL_LAUNCHER'
#!/data/data/com.termux/files/usr/bin/bash
set -Eeuo pipefail
OWNER='Prakash-Flute'
REPO='YTDT-WA'
REPO_URL="https://github.com/${OWNER}/${REPO}.git"
PHONE_DIR='/storage/emulated/0/YTDT'
APP_HOME="$HOME/YTDT"
CACHE_DIR="$HOME/.cache/ytdt/YTDT-WA"
ASKPASS_FILE="$HOME/.config/ytdt/git-askpass.sh"

if [[ -f "$PHONE_DIR/start.sh" ]]; then
    exec bash "$PHONE_DIR/start.sh" "$@"
fi

if [[ ! -s "$HOME/.config/ytdt/github_token" ]]; then
    printf '\n[ERROR] GitHub PAT is not installed. Run the one-time setup script again.\n' >&2
    exit 1
fi
if ! command -v git >/dev/null 2>&1; then
    pkg install -y git
fi

export GIT_ASKPASS="$ASKPASS_FILE"
export GIT_TERMINAL_PROMPT=0

if [[ -d "$APP_HOME/.git" ]]; then
    printf '\n[+] Phone folder is missing. Updating the saved HOME clone from GitHub...\n'
    git -C "$APP_HOME" -c credential.helper= pull --ff-only origin main
    exec bash "$APP_HOME/start.sh" "$@"
fi

mkdir -p "$(dirname "$CACHE_DIR")"
if [[ -d "$CACHE_DIR/.git" ]]; then
    printf '\n[+] Updating YTDT-WA clone...\n'
    git -C "$CACHE_DIR" -c credential.helper= pull --ff-only origin main
else
    rm -rf "$CACHE_DIR"
    printf '\n[+] Phone folder is missing. Cloning private YTDT-WA from GitHub...\n'
    git -c credential.helper= clone "$REPO_URL" "$CACHE_DIR"
fi
exec bash "$CACHE_DIR/start.sh" "$@"
GLOBAL_LAUNCHER
chmod 700 "$GLOBAL_CMD"

say 'SUCCESS' "Private repo uploaded: https://github.com/$FULL_REPO"
say 'SUCCESS' "Global command installed: ytdt"
say 'INFO' "PAT stored at $TOKEN_FILE with chmod 600. It stays inside Termux app storage; it will not survive Termux app-data deletion/uninstall."
say 'INFO' 'WhatsApp baileys_auth was excluded from GitHub and preserved locally.'
printf '\nNow run: ytdt\n'
