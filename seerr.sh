#!/bin/bash
# thx flyingsausages and swizzin team
# based on the overseerr install script
set -uo pipefail

readonly SEERR_DIR="$HOME/seerr"
readonly SEERR_PREVIOUS_DIR="$HOME/seerr.previous"
readonly CONFIG_DIR="$HOME/.config/seerr"
readonly SYSTEMD_DIR="$HOME/.config/systemd/user"
readonly LOG_DIR="$HOME/.logs"
readonly INSTALL_DIR="$HOME/.install"
readonly LEDGER_FILE="$CONFIG_DIR/install.conf"
readonly SEERR_NVM_TAG="v0.40.3"
readonly SEERR_NODE_MAJOR="22"
readonly SEERR_BUILD_CPUS="6"
readonly SEERR_REPO="seerr-team/seerr"
# The host's Nginx serves the Ombi route at /<username>/ombi, so that is where Seerr is proxied
OMBI_BASE_PATH="/$(whoami)/ombi"
readonly OMBI_BASE_PATH

export log="$LOG_DIR/seerr.log"
export COREPACK_ENABLE_DOWNLOAD_PROMPT=0

# 256-color modern ANSI palette
readonly C_RESET=$'\033[0m'
readonly C_BOLD=$'\033[1m'
readonly C_ACCENT=$'\033[1;38;5;141m'     # Soft violet/indigo
readonly C_CYAN=$'\033[1;38;5;81m'        # Electric sky cyan
readonly C_GREEN=$'\033[1;38;5;48m'       # Emerald green
readonly C_AMBER=$'\033[1;38;5;214m'      # Warm amber
readonly C_RED=$'\033[1;38;5;203m'        # Coral red
readonly C_TEXT=$'\033[38;5;252m'         # Off-white (Zinc-200)
readonly C_MUTED=$'\033[38;5;244m'        # Slate muted (Zinc-400)
readonly C_BORDER=$'\033[38;5;239m'       # Subtle card border (Zinc-700)
readonly C_WARN_BORDER=$'\033[38;5;136m'  # Muted amber border
readonly C_ROW_BG=$'\033[48;5;236m'       # Active row highlight
readonly C_BADGE_ON=$'\033[1;48;5;22;38;5;48m'
readonly C_BADGE_OFF=$'\033[48;5;237;38;5;245m'
readonly C_KEY=$'\033[1;48;5;237;38;5;253m'

# Pure-ASCII-encoded UTF-8 glyphs (keeps source ASCII-clean while rendering modern TUI)
readonly G_TL=$'\xe2\x95\xad'      # ╭
readonly G_BL=$'\xe2\x95\xb0'      # ╰
readonly G_HZ=$'\xe2\x94\x80'      # ─
readonly G_VT=$'\xe2\x94\x82'      # │
readonly G_DIAMOND=$'\xe2\x97\x86' # ◆
readonly G_DOT=$'\xe2\x97\x8f'     # ●
readonly G_RING=$'\xe2\x97\x8b'    # ○
readonly G_CHECK=$'\xe2\x9c\x94'   # ✔
readonly G_CROSS=$'\xe2\x9c\x96'   # ✖
readonly G_WARN=$'\xe2\x9a\xa0'    # ⚠
readonly G_PTR=$'\xe2\x9d\xaf'     # ❯
readonly G_BULLET=$'\xe2\x80\xa2'  # •
readonly G_UD=$'\xe2\x86\x95'      # ↕

TMP_TARBALL=""
SUBNET_IP=""
LATEST_RELEASE_TAG=""
LOG_STARTED=0
RESTART_SEERR_ON_EXIT=0
SEERR_BACKUP_DIR=""
SEERR_WAS_ACTIVE=0
PROXY_WAS_ACTIVE=0

# Put the previous install back if a new build was started but never finished
# shellcheck disable=SC2329 # Invoked indirectly via trap
_restore_previous_install() {
    if [[ -z "${SEERR_BACKUP_DIR:-}" || ! -d "$SEERR_BACKUP_DIR" ]]; then
        return 0
    fi
    local backup="$SEERR_BACKUP_DIR"
    SEERR_BACKUP_DIR=""
    rm -rf "$SEERR_DIR"
    if mv "$backup" "$SEERR_DIR"; then
        _warn "Install did not finish — the previous Seerr install was restored"
        if [[ "$SEERR_WAS_ACTIVE" -eq 1 ]]; then
            systemctl --user start seerr 2>/dev/null || true
        fi
        if [[ "$PROXY_WAS_ACTIVE" -eq 1 ]]; then
            systemctl --user start seerr-proxy 2>/dev/null || true
        fi
    else
        _warn "Could not restore the previous install; it is still at $backup"
    fi
}

# shellcheck disable=SC2329 # Invoked indirectly via trap
_cleanup() {
    tput cnorm 2>/dev/null || true
    if [[ -n "${TMP_TARBALL:-}" && -f "$TMP_TARBALL" ]]; then
        rm -f "$TMP_TARBALL"
    fi
    _restore_previous_install
    if [[ "$RESTART_SEERR_ON_EXIT" -eq 1 ]]; then
        RESTART_SEERR_ON_EXIT=0
        _warn "Starting Seerr again (it was stopped to update settings.json)"
        systemctl --user start seerr 2>/dev/null || true
    fi
}
trap _cleanup EXIT
# Exit on Ctrl-C / SIGTERM (the EXIT trap then runs _cleanup) instead of carrying on with the next step
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p "$LOG_DIR"
chmod 700 "$LOG_DIR" 2>/dev/null || true

# Start a fresh log for an action that writes one. The previous run's log is kept as seerr.log.1,
# so opening the menu again after a failed build does not throw the build output away.
_start_log() {
    if [[ -s "$log" ]]; then
        mv -f "$log" "$log.1" 2>/dev/null || true
    fi
    : > "$log"
    LOG_STARTED=1
}

# Styled log helpers
_step() { printf '  %b%s%b  %b%s%b\n' "$C_ACCENT" "$G_DIAMOND" "$C_RESET" "$C_TEXT" "$1" "$C_RESET"; }
_ok()   { printf '  %b%s%b  %b%s%b\n' "$C_GREEN" "$G_CHECK" "$C_RESET" "$C_TEXT" "$1" "$C_RESET"; }
_warn() { printf '  %b%s%b  %b%s%b\n' "$C_AMBER" "$G_WARN" "$C_RESET" "$C_AMBER" "$1" "$C_RESET"; }
_info() { printf '     %b%s%b\n' "$C_MUTED" "$1" "$C_RESET"; }

_fail() {
    printf '\n  %b%s  ERROR:%b %b%s%b\n' "$C_RED" "$G_CROSS" "$C_RESET" "$C_TEXT" "$1" "$C_RESET" >&2
    if [[ "$LOG_STARTED" -eq 1 && -s "$log" ]]; then
        printf '  %b--- Last 20 lines of %s ---%b\n' "$C_MUTED" "$log" "$C_RESET" >&2
        tail -n 20 "$log" >&2
    fi
    exit 1
}

_repeat_char() {
    local char="$1" count="$2" out="" i
    for ((i = 0; i < count; i++)); do
        out+="$char"
    done
    printf '%s' "$out"
}

_preflight() {
    local missing=()
    local cmd
    for cmd in curl jq tar ss systemctl awk sed grep comm seq shuf; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing+=("$cmd")
        fi
    done
    if ((${#missing[@]} > 0)); then
        _fail "Missing required system commands: ${missing[*]}"
    fi
}

_save_ledger() {
    local use_proxy="${1:-0}"
    local seerr_port="${2:-}"
    local seerr_host="${3:-}"
    local proxy_port="${4:-}"
    local base_path="${5:-}"
    local auto_apps="${6:-${AUTO_CONFIG_APPS:-0}}"

    # Keep the subnet IP found this run; if none was looked up, keep the one already on file
    local subnet_ip="$SUBNET_IP"
    if [[ -z "$subnet_ip" && -f "$LEDGER_FILE" ]]; then
        subnet_ip="$(grep -E '^SUBNET_IP=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
    fi

    mkdir -p "$CONFIG_DIR"
    chmod 700 "$CONFIG_DIR" 2>/dev/null || true
    cat > "$LEDGER_FILE" << EOF
# Seerr installer choices ledger (used by update/reinstall)
USE_OMBI_PROXY=${use_proxy}
AUTO_CONFIG_APPS=${auto_apps}
SEERR_PORT=${seerr_port}
SEERR_HOST=${seerr_host}
PROXY_PORT=${proxy_port}
BASE_PATH=${base_path}
SUBNET_IP=${subnet_ip}
EOF
    chmod 600 "$LEDGER_FILE" 2>/dev/null || true
}

_load_ledger() {
    LEDGER_USE_OMBI_PROXY=""
    LEDGER_AUTO_CONFIG_APPS=""
    LEDGER_SEERR_PORT=""
    LEDGER_SEERR_HOST=""
    LEDGER_SUBNET_IP=""

    if [[ -f "$LEDGER_FILE" ]]; then
        LEDGER_USE_OMBI_PROXY="$(grep -E '^USE_OMBI_PROXY=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
        LEDGER_AUTO_CONFIG_APPS="$(grep -E '^AUTO_CONFIG_APPS=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
        LEDGER_SEERR_PORT="$(grep -E '^SEERR_PORT=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
        LEDGER_SEERR_HOST="$(grep -E '^SEERR_HOST=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
        LEDGER_SUBNET_IP="$(grep -E '^SUBNET_IP=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
    fi
}

_load_nvm() {
    NVM_DIR="$([ -z "${XDG_CONFIG_HOME-}" ] && printf %s "${HOME}/.nvm" || printf %s "${XDG_CONFIG_HOME}/nvm")"
    export NVM_DIR
    # shellcheck disable=SC1091
    [[ -s "$NVM_DIR/nvm.sh" ]] && \. "$NVM_DIR/nvm.sh"
}

_deps() {
    _load_nvm
    if [[ ! -s "${NVM_DIR}/nvm.sh" ]]; then
        _step "Installing nvm (${SEERR_NVM_TAG})..."
        local nvm_script
        nvm_script="$(mktemp)"
        curl -fsSL --proto '=https' --tlsv1.2 \
            "https://raw.githubusercontent.com/nvm-sh/nvm/${SEERR_NVM_TAG}/install.sh" \
            -o "$nvm_script" >> "$log" 2>&1 || {
            rm -f "$nvm_script"
            _fail "Failed to download nvm installer"
        }
        bash "$nvm_script" >> "$log" 2>&1 || {
            rm -f "$nvm_script"
            _fail "nvm failed to install"
        }
        rm -f "$nvm_script"
        _load_nvm
        _ok "nvm installed"
    else
        _ok "nvm already installed"
    fi

    _step "Ensuring Node.js ${SEERR_NODE_MAJOR}..."
    nvm install "$SEERR_NODE_MAJOR" >> "$log" 2>&1 || _fail "Node ${SEERR_NODE_MAJOR} failed to install"
    nvm use "$SEERR_NODE_MAJOR" >> "$log" 2>&1 || _fail "Failed to activate Node ${SEERR_NODE_MAJOR}"
    local active_node=""
    active_node="$(node -v 2>>"$log" || true)"
    [[ "$active_node" == "v${SEERR_NODE_MAJOR}."* ]] || _fail "Expected Node v${SEERR_NODE_MAJOR}.x, got '${active_node:-none}'"
    _ok "Node ${active_node} active"

    _step "Ensuring pnpm 10..."
    if ! command -v pnpm >/dev/null 2>&1 || [[ "$(pnpm -v 2>/dev/null)" != 10.* ]]; then
        npm install -g --force pnpm@10 >> "$log" 2>&1 || \
        (corepack enable && corepack prepare pnpm@latest-10 --activate) >> "$log" 2>&1 || \
        _fail "pnpm failed to install"
    fi
    _ok "pnpm $(pnpm -v) active"
}

# Find the tag of the latest Seerr release and keep it in LATEST_RELEASE_TAG (looked up once per
# run). The GitHub API allows 60 anonymous requests an hour per IP address, which the users of a
# shared host can use up between them, so when the API gives no answer the tag is read from where
# the releases/latest page redirects to, which has no such limit.
_resolve_latest_tag() {
    if [[ -n "$LATEST_RELEASE_TAG" ]]; then
        return 0
    fi
    local tag="" url=""
    tag="$(curl -fsSL --proto '=https' --tlsv1.2 --max-time 20 \
        "https://api.github.com/repos/${SEERR_REPO}/releases/latest" 2>/dev/null \
        | jq -r '.tag_name // empty' 2>/dev/null)"
    if [[ -z "$tag" ]]; then
        url="$(curl -fsSL --proto '=https' --tlsv1.2 --max-time 20 -o /dev/null -w '%{url_effective}' \
            "https://github.com/${SEERR_REPO}/releases/latest" 2>/dev/null)"
        if [[ "$url" == */releases/tag/* ]]; then
            tag="${url##*/releases/tag/}"
        fi
    fi
    if [[ ! "$tag" =~ ^[A-Za-z0-9._+-]+$ ]]; then
        return 1
    fi
    LATEST_RELEASE_TAG="$tag"
}

# A build that was killed outright (kill -9, out of memory, reboot) cannot clean up after itself:
# the unfinished build stays in $SEERR_DIR and the last working install in $SEERR_PREVIOUS_DIR.
# committag.json is the last file a build writes, so without it $SEERR_DIR is unfinished and the
# previous install is put back, and its services started, before anything else is done. With it,
# $SEERR_PREVIOUS_DIR is only an old copy that the next install removes.
_recover_interrupted_install() {
    if [[ ! -d "$SEERR_PREVIOUS_DIR" || -f "$SEERR_DIR/committag.json" ]]; then
        return 0
    fi
    _warn "An earlier install was interrupted — putting the previous Seerr install back first"
    rm -rf "$SEERR_DIR"
    mv "$SEERR_PREVIOUS_DIR" "$SEERR_DIR" || _fail "Could not restore the previous install from $SEERR_PREVIOUS_DIR"
    if systemctl --user is-enabled --quiet seerr 2>/dev/null; then
        systemctl --user start seerr 2>/dev/null || true
    fi
    if systemctl --user is-enabled --quiet seerr-proxy 2>/dev/null; then
        systemctl --user start seerr-proxy 2>/dev/null || true
    fi
    _ok "Previous Seerr install restored"
}

_seerr_install() {
    _recover_interrupted_install

    _step "Finding the latest Seerr release..."
    local dlurl tag
    _resolve_latest_tag || _fail "Could not find the latest Seerr release (GitHub API and releases page gave no answer)"
    tag="$LATEST_RELEASE_TAG"
    # The tag archive is served by github.com itself, so the download does not use the API either
    dlurl="https://github.com/${SEERR_REPO}/archive/refs/tags/${tag}.tar.gz"

    TMP_TARBALL="$(mktemp "${TMPDIR:-/tmp}/seerr.XXXXXX.tar.gz")"
    _step "Downloading Seerr ${tag}..."
    curl -fsSL --proto '=https' --tlsv1.2 "$dlurl" -o "$TMP_TARBALL" >> "$log" 2>&1 || _fail "Download failed"

    # The release is downloaded, so only now touch the existing install. It is moved aside rather
    # than deleted, and _cleanup puts it back if anything below fails or the script is interrupted.
    _step "Stopping Seerr services..."
    if systemctl --user is-active --quiet seerr 2>/dev/null; then
        SEERR_WAS_ACTIVE=1
    fi
    if systemctl --user is-active --quiet seerr-proxy 2>/dev/null; then
        PROXY_WAS_ACTIVE=1
    fi
    systemctl --user stop seerr-proxy seerr 2>/dev/null || true
    sleep 1

    if [[ -d "$SEERR_DIR" ]]; then
        rm -rf "$SEERR_PREVIOUS_DIR"
        mv "$SEERR_DIR" "$SEERR_PREVIOUS_DIR" || _fail "Could not move the existing install aside"
        SEERR_BACKUP_DIR="$SEERR_PREVIOUS_DIR"
    fi

    mkdir -p "$SEERR_DIR" || _fail "Could not create $SEERR_DIR"
    tar --no-same-owner --strip-components=1 -C "$SEERR_DIR" -xzf "$TMP_TARBALL" >> "$log" 2>&1 || _fail "Extraction failed"
    rm -f "$TMP_TARBALL"
    TMP_TARBALL=""
    _ok "Extracted Seerr ${tag}"

    _step "Installing dependencies via pnpm (this may take a minute)..."
    CYPRESS_INSTALL_BINARY=0 pnpm --dir "$SEERR_DIR" install --frozen-lockfile < /dev/null >> "$log" 2>&1 || \
        _fail "Failed to install dependencies"
    _ok "Dependencies installed"

    # Verify sqlite3 native addon loads (rebuilds from source on older glibc systems)
    if ! (cd "$SEERR_DIR" && node -e "require('sqlite3')") >/dev/null 2>&1; then
        _step "Rebuilding sqlite3 native bindings from source..."
        npm_config_build_from_source=true pnpm --dir "$SEERR_DIR" rebuild sqlite3 < /dev/null >> "$log" 2>&1 || \
            _fail "Failed to rebuild sqlite3 from source"
        (cd "$SEERR_DIR" && node -e "require('sqlite3')") >> "$log" 2>&1 || \
            _fail "sqlite3 still failed to load after rebuild"
        _ok "sqlite3 native addon rebuilt"
    fi

    _step "Building Seerr ${tag} (Next.js + server, please wait)..."
    if [[ -f "$SEERR_DIR/next.config.mjs" ]] && ! grep -q "cpus:" "$SEERR_DIR/next.config.mjs"; then
        sed -i "s|experimental:[[:space:]]*{|experimental: {\n    cpus: ${SEERR_BUILD_CPUS},|" "$SEERR_DIR/next.config.mjs"
    fi

    COMMIT_TAG="$tag" pnpm --dir "$SEERR_DIR" build < /dev/null >> "$log" 2>&1 || _fail "Failed to build Seerr"

    jq -n --arg tag "$tag" '{commitTag: $tag}' > "$SEERR_DIR/committag.json"

    # The new build is complete, so the previous install is no longer needed
    SEERR_BACKUP_DIR=""
    rm -rf "$SEERR_PREVIOUS_DIR"
    _ok "Built Seerr ${tag} successfully"
}

_port() {
    local low_bound="$1"
    local upper_bound="$2"
    local exclude_port="${3:-}"
    local candidate=""

    while [[ -z "$candidate" || "$candidate" == "$exclude_port" ]]; do
        candidate="$(
            LC_ALL=C comm -23 \
                <(seq "$low_bound" "$upper_bound" | LC_ALL=C sort) \
                <(ss -Htan | awk '{print $4}' | awk -F':' '{print $NF}' | LC_ALL=C sort -u) \
            | shuf -n 1
        )"
        # Called inside $(...), where exit would only end the subshell: report failure to the caller
        if [[ -z "$candidate" ]]; then
            return 1
        fi
    done
    printf '%s\n' "$candidate"
}

_detect_ombi_port() {
    local port=""
    if [[ -f "$INSTALL_DIR/.ombi.lock" ]]; then
        port="$(grep -m1 -oP '^OMBIPORT=\K[0-9]+' "$INSTALL_DIR/.ombi.lock" 2>/dev/null || true)"
    fi
    if [[ -z "$port" && -f "$LEDGER_FILE" ]]; then
        port="$(grep -E '^PROXY_PORT=' "$LEDGER_FILE" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
    fi
    if [[ -z "$port" && -f "$SYSTEMD_DIR/seerr-proxy.service" ]]; then
        port="$(grep -E '^Environment=PROXY_PORT=' "$SYSTEMD_DIR/seerr-proxy.service" | head -n1 | cut -d'=' -f3 | tr -d '[:space:]')"
    fi
    if [[ -z "$port" ]]; then
        port="$(pgrep -u "$(whoami)" -fa 'Ombi' 2>/dev/null | grep -oE 'http://[^: ]+:[0-9]+' | head -n1 | awk -F':' '{print $NF}')"
    fi
    printf '%s\n' "$port"
}

_stop_and_disable_ombi() {
    local ombi_port="$1"
    _step "Stopping and disabling Ombi to free port ${ombi_port}..."
    sudo box stop ombi 2>/dev/null || true
    sudo box disable ombi || _fail "'sudo box disable ombi' failed"

    local waited=0
    while pgrep -u "$(whoami)" -f 'Apps/Ombi/Ombi' >/dev/null 2>&1 && ((waited < 10)); do
        sleep 1
        ((waited++))
    done

    if pgrep -u "$(whoami)" -f 'Apps/Ombi/Ombi' >/dev/null 2>&1; then
        pkill -TERM -u "$(whoami)" -f 'Apps/Ombi/Ombi' 2>/dev/null || true
        sleep 2
    fi

    if pgrep -u "$(whoami)" -f 'Apps/Ombi/Ombi' >/dev/null 2>&1; then
        _fail "Ombi is still running on port ${ombi_port}. Stop Ombi in your Swizzin panel and re-run."
    fi
    _ok "Ombi stopped and disabled (port ${ombi_port} is free)"
}

_ensure_ombi_route() {
    if [[ ! -f "$INSTALL_DIR/.ombi.lock" ]]; then
        _step "Provisioning ${OMBI_BASE_PATH} Nginx route via 'sudo box install ombi'..."
        sudo box install ombi || _fail "'sudo box install ombi' failed"
    fi

    if [[ ! -f "$INSTALL_DIR/.ombi.lock" ]]; then
        _fail "$INSTALL_DIR/.ombi.lock not found after 'sudo box install ombi'"
    fi

    local ombi_port
    ombi_port="$(_detect_ombi_port)"
    if [[ -z "$ombi_port" || ! "$ombi_port" =~ ^[0-9]+$ ]]; then
        _fail "Could not read numeric OMBIPORT from $INSTALL_DIR/.ombi.lock"
    fi
    _ok "Detected Ombi port ${ombi_port}"

    _stop_and_disable_ombi "$ombi_port"
}

_write_proxy_script() {
    cat > "$SEERR_DIR/proxy.mjs" << 'EOF'
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';

const LISTEN_PORT = Number(process.env.PROXY_PORT || 5054);
const TARGET_PORT = Number(process.env.TARGET_PORT || 5055);
const BASE_PATH = (process.env.BASE_PATH || `/${os.userInfo().username}/ombi`).replace(/\/+$/, '');
const ESC_BASE = BASE_PATH.replaceAll('/', '\\/');

// Negative lookbehind (?<![\\/\w.-]) ensures we ONLY rewrite true root-relative paths
// (e.g. "/_next", '/api/v1') and NEVER corrupt:
//   - escaped JS regex literals (\/_next)
//   - external URLs (https://plex.tv/images/..., //cdn/images/...)
//   - already-prefixed paths (/<user>/ombi/_next)
const REGEX_REPLACEMENTS = [
  [/(?<![/\w.-])\\\/_next/g, `${ESC_BASE}\\/_next`],
  [/(?<![\\/\w.-])\/_next/g, `${BASE_PATH}/_next`],
  [/href="\/"/g, `href="${BASE_PATH}"`],
  [/href="\/login"/g, `href="${BASE_PATH}/login"`],
  [/href:"\/"/g, `href:"${BASE_PATH}"`],
  [/(?<![\\/\w.-])\/api\/v1/g, `${BASE_PATH}/api/v1`],
  [/(?<![\\/\w.-])\/login\/plex\/loading/g, `${BASE_PATH}/login/plex/loading`],
  [/(?<![\\/\w.-])\/images\//g, `${BASE_PATH}/images/`],
  [/(?<![\\/\w.-])\/imageproxy\//g, `${BASE_PATH}/imageproxy/`],
  [/(?<![\\/\w.-])\/avatarproxy\//g, `${BASE_PATH}/avatarproxy/`],
  [/(?<![\\/\w.-])\/android-/g, `${BASE_PATH}/android-`],
  [/(?<![\\/\w.-])\/apple-/g, `${BASE_PATH}/apple-`],
  [/(?<![\\/\w.-])\/favicon/g, `${BASE_PATH}/favicon`],
  [/(?<![\\/\w.-])\/logo_/g, `${BASE_PATH}/logo_`],
  [/(?<![\\/\w.-])\/sw\.js/g, `${BASE_PATH}/sw.js`],
  [/(?<![\\/\w.-])\/offline\.html/g, `${BASE_PATH}/offline.html`], // cached by sw.js when it installs
  [/(?<![\\/\w.-])\/site\.webmanifest/g, `${BASE_PATH}/site.webmanifest`],
];

// API responses (/api/...) carry user data. Prefix a JSON string only when the whole value starts
// with one of the root-relative paths above (e.g. "avatar":"/avatarproxy/..."), so text that merely
// mentions a path, such as a description or comment, is passed through unchanged.
const API_REPLACEMENTS = [
  [/(?<!\\)"(\/(?:_next|api\/v1|login\/plex\/loading|images\/|imageproxy\/|avatarproxy\/|android-|apple-|favicon|logo_|sw\.js|site\.webmanifest))/g, `"${BASE_PATH}$1`],
];

const HISTORY_SHIM = `<script>(function(){const B=${JSON.stringify(BASE_PATH)};const fix=u=>{if(u==null)return u;const s=typeof u==="string"?u:(u instanceof URL&&u.origin===location.origin?u.pathname+u.search+u.hash:null);if(s&&s.startsWith("/")&&!s.startsWith("//")&&s!==B&&!s.startsWith(B+"/"))return s==="/"?B:B+s;return u;};const ps=history.pushState.bind(history);history.pushState=(s,t,u)=>ps(s,t,fix(u));const rs=history.replaceState.bind(history);history.replaceState=(s,t,u)=>rs(s,t,fix(u));})();</script>`;

function isText(ct = '') {
  return /text\/|javascript|json|xml|svg/i.test(ct);
}

function stripBase(rawUrl = '/') {
  if (rawUrl === BASE_PATH || rawUrl.startsWith(BASE_PATH + '/')) {
    return rawUrl.slice(BASE_PATH.length) || '/';
  }
  if (rawUrl.startsWith(BASE_PATH + '?')) {
    return '/' + rawUrl.slice(BASE_PATH.length); // "/<user>/ombi?x=1" -> "/?x=1"
  }
  return rawUrl;
}

const agent = new http.Agent({ keepAlive: true, maxSockets: 64 });

const server = http.createServer((req, res) => {
  const url = stripBase(req.url || '/');
  const headers = { ...req.headers };
  delete headers['accept-encoding']; // prevent upstream compression so text paths can be rewritten

  const proxyReq = http.request(
    { hostname: '127.0.0.1', port: TARGET_PORT, path: url, method: req.method, headers, agent },
    (proxyRes) => {
      const outHeaders = { ...proxyRes.headers };

      // Rewrite Location redirects (/setup -> <BASE_PATH>/setup, etc.)
      if (
        typeof outHeaders.location === 'string' &&
        outHeaders.location.startsWith('/') &&
        !outHeaders.location.startsWith('//') &&
        outHeaders.location !== BASE_PATH &&
        !outHeaders.location.startsWith(BASE_PATH + '/')
      ) {
        outHeaders.location = outHeaders.location === '/' ? `${BASE_PATH}/` : `${BASE_PATH}${outHeaders.location}`;
      }

      proxyRes.on('error', (err) => {
        if (!res.headersSent) {
          res.writeHead(502, { 'content-type': 'text/plain; charset=utf-8' });
        }
        res.end(`Upstream response error: ${err.message}`);
      });

      if (!isText(outHeaders['content-type'])) {
        res.writeHead(proxyRes.statusCode || 502, outHeaders);
        proxyRes.pipe(res);
        return;
      }

      const chunks = [];
      proxyRes.on('data', (c) => chunks.push(c));
      proxyRes.on('end', () => {
        let body = Buffer.concat(chunks).toString('utf8');
        const replacements = url.startsWith('/api/') ? API_REPLACEMENTS : REGEX_REPLACEMENTS;
        for (const [pattern, replacement] of replacements) {
          body = body.replace(pattern, replacement);
        }
        if (/text\/html/i.test(outHeaders['content-type'] || '')) {
          body = body.replace(/<head([^>]*)>/i, `<head$1>${HISTORY_SHIM}`);
        }
        const buf = Buffer.from(body, 'utf8');
        delete outHeaders['transfer-encoding'];
        delete outHeaders['content-encoding'];
        delete outHeaders['etag'];
        delete outHeaders['last-modified'];
        outHeaders['content-length'] = String(buf.length);
        // Cache content-hashed /_next/static/ chunks to avoid tripping host Nginx burst rate limits
        if (url.startsWith('/_next/static/')) {
          outHeaders['cache-control'] = 'public, max-age=86400';
        } else {
          outHeaders['cache-control'] = 'no-cache';
        }
        if (!res.headersSent) {
          res.writeHead(proxyRes.statusCode || 502, outHeaders);
        }
        res.end(buf);
      });
    }
  );

  proxyReq.on('error', (err) => {
    if (!res.headersSent) {
      res.writeHead(502, { 'content-type': 'text/plain; charset=utf-8' });
    }
    // Seerr listens only once it has finished starting, so a refused connection usually means "not yet"
    res.end(
      err.code === 'ECONNREFUSED'
        ? `Seerr is not answering on 127.0.0.1:${TARGET_PORT} yet. A start takes up to a minute: reload this page shortly.\n` +
          `If this does not clear, check "systemctl --user status seerr" and ~/.logs/seerr-runtime.log (${err.message})`
        : `Proxy error: ${err.message}`
    );
  });

  req.on('error', () => proxyReq.destroy());
  res.on('close', () => {
    if (!res.writableEnded) proxyReq.destroy();
  });

  req.pipe(proxyReq);
});

// Forward WebSocket / HTTP upgrade requests transparently
server.on('upgrade', (req, clientSocket, head) => {
  clientSocket.on('error', () => {});
  const upstream = net.connect(TARGET_PORT, '127.0.0.1', () => {
    const reqLine = `${req.method} ${stripBase(req.url || '/')} HTTP/${req.httpVersion}\r\n`;
    const hdrLines = Object.entries(req.headers)
      .map(([k, v]) => `${k}: ${Array.isArray(v) ? v.join(', ') : v}\r\n`)
      .join('');
    upstream.write(`${reqLine}${hdrLines}\r\n`);
    if (head && head.length) upstream.write(head);
    upstream.pipe(clientSocket);
    clientSocket.pipe(upstream);
  });
  upstream.on('error', () => clientSocket.destroy());
  clientSocket.on('close', () => upstream.destroy());
});

for (const sig of ['SIGTERM', 'SIGINT']) {
  process.on(sig, () => server.close(() => process.exit(0)));
}

server.listen(LISTEN_PORT, '127.0.0.1', () => {
  console.log(`Seerr subpath proxy listening on http://127.0.0.1:${LISTEN_PORT} -> :${TARGET_PORT} (base: ${BASE_PATH})`);
});
EOF
}

_write_env_conf() {
    local port="$1"
    local host="${2:-}"

    cat > "$SEERR_DIR/env.conf" << EOF
# Specify on which port to listen
PORT=${port}
CONFIG_DIRECTORY=${CONFIG_DIR}
EOF
    if [[ -n "$host" ]]; then
        echo "HOST=${host}" >> "$SEERR_DIR/env.conf"
    fi
    chmod 600 "$SEERR_DIR/env.conf" 2>/dev/null || true
}

# Wait until Seerr answers HTTP on the address in env.conf. systemd reports the service as active
# the moment its process starts, but Seerr only listens once its database and Next.js are up,
# which takes from a few seconds to over a minute on a busy host; until then the subpath proxy
# can only answer "connect ECONNREFUSED". Returns 1 when the service has stopped, keeps crashing
# and being restarted, or does not answer within the timeout.  $1 = timeout in seconds
_wait_for_seerr() {
    local timeout="${1:-180}"
    local port="" host="" state="" restarts="" first_restarts="" waited=0

    if [[ -f "$SEERR_DIR/env.conf" ]]; then
        port="$(grep -E '^PORT=' "$SEERR_DIR/env.conf" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
        host="$(grep -E '^HOST=' "$SEERR_DIR/env.conf" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
    fi
    if [[ ! "$port" =~ ^[0-9]+$ ]]; then
        return 1
    fi
    host="${host:-127.0.0.1}"

    while ((waited < timeout)); do
        # Any HTTP answer counts, whatever its status: it proves Seerr is listening
        if curl -s -o /dev/null --noproxy '*' --max-time 3 "http://${host}:${port}/api/v1/status" 2>/dev/null; then
            return 0
        fi
        state="$(systemctl --user is-active seerr 2>/dev/null || true)"
        if [[ "$state" == "failed" || "$state" == "inactive" ]]; then
            return 1
        fi
        # Restart=on-failure hides a crash loop behind an "active" state: count the restarts
        restarts="$(systemctl --user show seerr --property=NRestarts 2>/dev/null | cut -d'=' -f2 | tr -d '[:space:]')"
        if [[ "$restarts" =~ ^[0-9]+$ ]]; then
            first_restarts="${first_restarts:-$restarts}"
            if ((restarts - first_restarts >= 3)); then
                return 1
            fi
        fi
        sleep 1
        waited=$((waited + 1))
    done
    return 1
}

_proxy_setup() {
    local non_interactive="${1:-0}"
    _load_nvm
    nvm use "$SEERR_NODE_MAJOR" >/dev/null 2>&1 || true

    local node_bin
    node_bin="$(command -v node 2>/dev/null || true)"
    if [[ -z "$node_bin" || ! -d "$SEERR_DIR" ]]; then
        _fail "Node.js or $SEERR_DIR not found. Install Seerr first."
    fi

    local detected_port base_path proxy_port target_port
    _load_ledger
    base_path="$OMBI_BASE_PATH"

    # "Configure Subpath Proxy" action: give the same Ombi warning and route setup as Install does
    # before Ombi is touched. Skipped when the route exists and Ombi is already stopped.
    if [[ "$non_interactive" -eq 0 ]]; then
        if [[ ! -f "$INSTALL_DIR/.ombi.lock" ]] || pgrep -u "$(whoami)" -f 'Apps/Ombi/Ombi' >/dev/null 2>&1; then
            _confirm_ombi_disable
            _ensure_ombi_route
        fi
    fi

    detected_port="$(_detect_ombi_port)"

    if [[ ! -f "$INSTALL_DIR/.ombi.lock" && -z "$detected_port" ]]; then
        _warn "$INSTALL_DIR/.ombi.lock not found — install Ombi first or re-run Install with the Ombi toggle enabled."
    fi

    if [[ "$non_interactive" -eq 1 && -n "$detected_port" ]]; then
        proxy_port="$detected_port"
    else
        printf '\n  %b%s  Subpath Reverse Proxy Setup%b\n' "$C_ACCENT" "$G_DIAMOND" "$C_RESET"
        _info "Subpath: ${base_path}"

        if [[ -n "$detected_port" ]]; then
            read -r -p "     Ombi proxy port [${detected_port}]: " proxy_port
            proxy_port="${proxy_port:-$detected_port}"
        else
            read -r -p "     Ombi proxy port (e.g. 5054): " proxy_port
        fi

        if [[ -z "$proxy_port" || ! "$proxy_port" =~ ^[0-9]+$ ]] || ((proxy_port < 1024 || proxy_port > 65535)); then
            _fail "Valid unprivileged numeric proxy port (1024-65535) is required."
        fi
    fi

    if pgrep -u "$(whoami)" -f 'Apps/Ombi/Ombi' >/dev/null 2>&1; then
        _stop_and_disable_ombi "$proxy_port"
    fi

    target_port=""
    if [[ -f "$SEERR_DIR/env.conf" ]]; then
        target_port="$(grep -E '^PORT=' "$SEERR_DIR/env.conf" | head -n1 | cut -d'=' -f2 | tr -d '[:space:]')"
    fi
    if [[ -z "$target_port" || "$target_port" == "$proxy_port" ]]; then
        target_port="$(_port 10000 18000 "$proxy_port")" || _fail "Could not find an available port in 10000-18000"
    fi

    # Update env.conf only if port/host actually changed (avoids ~60s Seerr reboot on proxy-only updates)
    local prev_env=""
    [[ -f "$SEERR_DIR/env.conf" ]] && prev_env="$(cat "$SEERR_DIR/env.conf")"
    _write_env_conf "$target_port" "127.0.0.1"
    local need_seerr_restart=0
    if [[ "$prev_env" != "$(cat "$SEERR_DIR/env.conf")" ]]; then
        need_seerr_restart=1
    fi

    _write_proxy_script

    mkdir -p "$SYSTEMD_DIR" || _fail "Could not create $SYSTEMD_DIR"
    cat > "$SYSTEMD_DIR/seerr-proxy.service" << EOF
[Unit]
Description=Seerr Subpath Proxy
After=seerr.service
Wants=seerr.service

[Service]
Environment=PROXY_PORT=${proxy_port}
Environment=TARGET_PORT=${target_port}
Environment=BASE_PATH=${base_path}
Type=exec
Restart=on-failure
ExecStart=${node_bin} ${SEERR_DIR}/proxy.mjs
StandardOutput=append:${LOG_DIR}/seerr-proxy.log
StandardError=append:${LOG_DIR}/seerr-proxy.log

[Install]
WantedBy=default.target
EOF

    systemctl --user daemon-reload || _fail "systemctl --user daemon-reload failed — is the systemd user session available?"

    # Run from the "Configure Subpath Proxy" action: install/reinstall already wrote these while
    # Seerr was stopped. Only stop and restart Seerr here when settings.json actually has to change.
    if [[ "$non_interactive" -eq 0 ]] && _base_settings_need_update 1; then
        systemctl --user stop seerr 2>/dev/null || true
        _apply_base_settings 1 0 || _warn "Could not update trustProxy/applicationUrl in settings.json"
        need_seerr_restart=1
    fi

    if [[ $need_seerr_restart -eq 1 ]] || ! systemctl --user is-active --quiet seerr; then
        systemctl --user restart seerr
        sleep 2
    fi
    systemctl --user enable seerr-proxy >/dev/null 2>&1 || _warn "Could not enable seerr-proxy.service to start automatically"
    systemctl --user restart seerr-proxy
    sleep 1

    _save_ledger "1" "$target_port" "127.0.0.1" "$proxy_port" "$base_path"

    if systemctl --user is-active --quiet seerr-proxy; then
        _ok "Subpath proxy active: 127.0.0.1:${proxy_port} -> 127.0.0.1:${target_port}"
        _step "Waiting for Seerr to answer on 127.0.0.1:${target_port} (a start can take a minute)..."
        if _wait_for_seerr; then
            printf '\n  %b%s  Ready:%b %bhttps://%s%s%b\n\n' \
                "$C_GREEN" "$G_CHECK" "$C_RESET" "$C_CYAN" "$(hostname -f)" "$base_path" "$C_RESET"
        else
            _warn "Seerr is not answering on 127.0.0.1:${target_port}, so ${base_path} shows a proxy error until it does"
            _warn "Last lines of $LOG_DIR/seerr-runtime.log:"
            tail -n 20 "$LOG_DIR/seerr-runtime.log" 2>/dev/null || true
        fi
    else
        _warn "seerr-proxy failed to start. Last proxy log lines:"
        tail -n 10 "$LOG_DIR/seerr-proxy.log" 2>/dev/null || true
    fi
}

_disable_proxy_service() {
    if [[ -f "$SYSTEMD_DIR/seerr-proxy.service" ]] || systemctl --user is-active --quiet seerr-proxy 2>/dev/null; then
        _step "Disabling subpath proxy service..."
        systemctl --user disable --now seerr-proxy 2>/dev/null || true
        rm -f "$SYSTEMD_DIR/seerr-proxy.service" "$SEERR_DIR/proxy.mjs"
        systemctl --user daemon-reload
    fi
}

_find_first_file() {
    local f
    for f in "$@"; do
        if [[ -f "$f" ]]; then
            printf '%s\n' "$f"
            return 0
        fi
    done
    return 1
}

_xml_tag() {
    local tag="$1" file="$2"
    sed -n "s|.*<${tag}>\(.*\)</${tag}>.*|\1|p" "$file" 2>/dev/null | head -n 1 | tr -d '\r'
}

_ini_val() {
    local key="$1" file="$2"
    grep -m1 -E "^[[:space:]]*${key}[[:space:]]*=" "$file" 2>/dev/null \
        | cut -d'=' -f2- | sed -E 's/^[[:space:]"'\'']+|[[:space:]"'\''\r]+$//g'
}

_normalize_bind_host() {
    local raw="${1:-}"
    case "$raw" in
        ""|"*"|"0.0.0.0"|"::"|"[::]") printf '127.0.0.1\n' ;;
        *) printf '%s\n' "$raw" ;;
    esac
}

_normalize_url_base() {
    local raw="${1:-}"
    raw="${raw#"${raw%%[![:space:]]*}"}"
    raw="${raw%"${raw##*[![:space:]]}"}"
    raw="${raw%/}"
    if [[ -z "$raw" || "$raw" == "/" ]]; then
        printf '\n'
    elif [[ "$raw" == /* ]]; then
        printf '%s\n' "$raw"
    else
        printf '/%s\n' "$raw"
    fi
}

_find_radarr_xml() {
    local u
    u="$(whoami)"
    _find_first_file \
        "$HOME/.config/radarr/config.xml" \
        "$HOME/.config/Radarr/config.xml" \
        "/opt/appdata/${u}/radarr/config.xml"
}

_find_sonarr_xml() {
    local u
    u="$(whoami)"
    _find_first_file \
        "$HOME/.config/sonarr/config.xml" \
        "$HOME/.config/Sonarr/config.xml" \
        "$HOME/.config/NzbDrone/config.xml" \
        "/opt/appdata/${u}/sonarr/config.xml"
}

_find_tautulli_ini() {
    local u
    u="$(whoami)"
    _find_first_file \
        "$HOME/.config/tautulli/config.ini" \
        "$HOME/.config/Tautulli/config.ini" \
        "$HOME/Apps/Tautulli/config.ini" \
        "/opt/appdata/${u}/tautulli/config.ini"
}

# Print every IPv4 address assigned to this machine, one per line, read from the kernel's address
# table. `ip addr` is not used because it is permission-denied on the shared hosts. In the table
# each local address is a line ending in the IP, followed by a "/32 host LOCAL" line.
# Returns 1 when the table cannot be read.  $1 = table (defaults to /proc/net/fib_trie)
_local_ipv4_addresses() {
    local table="${1:-/proc/net/fib_trie}"
    if [[ ! -r "$table" ]]; then
        return 1
    fi
    awk '/32 host LOCAL/ && prev ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { print prev } { prev = $NF }' "$table" 2>/dev/null \
        | sort -u
}

# True when the IPv4 address can be bound for standalone use: a specific, non-loopback address
# that is assigned to this machine. If the address table cannot be read there is nothing to check
# against, so the address is accepted rather than rejected.
_is_usable_bind_ipv4() {
    local addr="$1"
    if [[ ! "$addr" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ || "$addr" == "0.0.0.0" || "$addr" == 127.* ]]; then
        return 1
    fi
    local locals
    locals="$(_local_ipv4_addresses)" || return 0
    if [[ -z "$locals" ]]; then
        return 0
    fi
    grep -qxF "$addr" <<< "$locals"
}

# Find this user's subnet IP when subnet.lock is gone. On the shared hosts each user owns the
# address 10.<uid / 10>.<uid % 10>.<n>, so pick the local address that starts with that prefix.
# Local addresses come from the kernel table and, as a second source, `hostname -I`.
_subnet_ip_from_uid() {
    local uid prefix
    uid="$(id -u)"
    prefix="10.$((uid / 10)).$((uid % 10))."
    {
        _local_ipv4_addresses
        hostname -I 2>/dev/null | tr ' ' '\n'
    } | awk -v prefix="$prefix" 'index($0, prefix) == 1 && $0 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/' \
        | sort -t. -k4,4n -u | head -n 1
}

# Print the IPv4 addresses this user's listening TCP sockets are bound to, most used first, read
# from /proc/net/tcp (state 0A = listening, column 8 = owning uid). The local address is 8 hex
# digits in the machine's byte order, little-endian on x86, so the bytes are read back to front.
# Only finds an address while one of the user's apps is running and bound to it.
# Returns 1 when the table cannot be read.  $1 = table (defaults to /proc/net/tcp)
_listening_ipv4_addresses() {
    local table="${1:-/proc/net/tcp}"
    if [[ ! -r "$table" ]]; then
        return 1
    fi
    awk -v uid="$(id -u)" '
        function hex(h,    i, n) {
            n = 0
            h = toupper(h)
            for (i = 1; i <= length(h); i++) {
                n = n * 16 + index("0123456789ABCDEF", substr(h, i, 1)) - 1
            }
            return n
        }
        NR > 1 && $4 == "0A" && $8 == uid && length($2) == 13 {
            print hex(substr($2, 7, 2)) "." hex(substr($2, 5, 2)) "." hex(substr($2, 3, 2)) "." hex(substr($2, 1, 2))
        }
    ' "$table" 2>/dev/null | sort | uniq -c | sort -k1,1nr -k2,2 | awk '{ print $2 }'
}

# The 10.x address most of this user's listening sockets are bound to, if any
_subnet_ip_from_sockets() {
    _listening_ipv4_addresses | awk '/^10\./ { print; exit }'
}

# Work out this user's subnet IP: the address Radarr/Sonarr bind to, and the one Seerr binds to
# in standalone mode. Every source that can know it is read and compared:
#   1. ~/.install/subnet.lock (sometimes deleted and never regenerated)
#   2. the user id lookup in the kernel's address table
#   3. the address the user's running apps are listening on
#   4. the BindAddress in the Radarr config, then the Sonarr config
#   5. the address saved in the ledger by an earlier run
# The first source in that order whose address is really assigned to this machine wins; sources
# that agree are named, and any that disagree are warned about. Sets SUBNET_IP (empty when no
# source gives a usable address); _save_ledger then records it so it survives a lost subnet.lock.
_resolve_subnet_ip() {
    SUBNET_IP=""
    local lock="$INSTALL_DIR/subnet.lock"
    local names=() values=()
    local addr="" xml="" i chosen=-1

    if [[ -f "$lock" ]]; then
        addr="$(grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' "$lock" 2>/dev/null | head -n 1)"
        if [[ -n "$addr" ]]; then
            names+=("subnet.lock")
            values+=("$addr")
        fi
    fi

    addr="$(_subnet_ip_from_uid)"
    if [[ -n "$addr" ]]; then
        names+=("the user id lookup")
        values+=("$addr")
    fi

    addr="$(_subnet_ip_from_sockets)"
    if [[ -n "$addr" ]]; then
        names+=("your apps' listening sockets")
        values+=("$addr")
    fi

    if xml="$(_find_radarr_xml)"; then
        addr="$(_xml_tag BindAddress "$xml")"
        if [[ "$addr" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
            names+=("the Radarr config")
            values+=("$addr")
        fi
    fi
    if xml="$(_find_sonarr_xml)"; then
        addr="$(_xml_tag BindAddress "$xml")"
        if [[ "$addr" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
            names+=("the Sonarr config")
            values+=("$addr")
        fi
    fi

    _load_ledger
    if [[ -n "$LEDGER_SUBNET_IP" ]]; then
        names+=("the ledger")
        values+=("$LEDGER_SUBNET_IP")
    fi

    if ((${#values[@]} > 0)); then
        for i in "${!values[@]}"; do
            if _is_usable_bind_ipv4 "${values[$i]}"; then
                chosen=$i
                break
            fi
        done
    fi

    if [[ ! -f "$lock" ]]; then
        _warn "$lock not found — checking the other sources"
    fi
    if ((chosen < 0)); then
        _warn "Could not determine your subnet IP (subnet.lock, user id lookup, listening sockets, Radarr/Sonarr config, ledger)"
        return 0
    fi

    SUBNET_IP="${values[$chosen]}"
    local agree="" differ=()
    for i in "${!values[@]}"; do
        if ((i == chosen)); then
            continue
        fi
        if [[ "${values[$i]}" == "$SUBNET_IP" ]]; then
            agree+="${agree:+, }${names[$i]}"
        else
            differ+=("${names[$i]} has ${values[$i]}")
        fi
    done

    _ok "Subnet IP ${SUBNET_IP} (from ${names[$chosen]}${agree:+; confirmed by ${agree}})"
    if ((${#differ[@]} > 0)); then
        for addr in "${differ[@]}"; do
            _warn "${addr} instead — using ${SUBNET_IP}, check which is right"
        done
    fi
}

_is_radarr_installed() {
    local xml
    xml="$(_find_radarr_xml)" || return 1
    [[ -n "$(_xml_tag Port "$xml")" && -n "$(_xml_tag ApiKey "$xml")" ]]
}

_is_sonarr_installed() {
    local xml
    xml="$(_find_sonarr_xml)" || return 1
    [[ -n "$(_xml_tag Port "$xml")" && -n "$(_xml_tag ApiKey "$xml")" ]]
}

_is_tautulli_installed() {
    local ini
    ini="$(_find_tautulli_ini)" || return 1
    [[ -n "$(_ini_val http_port "$ini")" && -n "$(_ini_val api_key "$ini")" ]]
}

_detect_installed_apps_label() {
    local found=()
    if _is_radarr_installed; then
        found+=("Radarr")
    fi
    if _is_sonarr_installed; then
        found+=("Sonarr")
    fi
    if _is_tautulli_installed; then
        found+=("Tautulli")
    fi

    if ((${#found[@]} > 0)); then
        local joined=""
        printf -v joined '%s, ' "${found[@]}"
        printf '%s' "${joined%, }"
    fi
}

# GET a Radarr/Sonarr API endpoint. The key goes to curl on stdin (-H @-), never on its command
# line, so other users on the host cannot read it from the process list.
_arr_api_get() {
    local host="$1" url="$2" key="$3"
    local opts=(-fsSL --max-time 5)
    # A loopback instance normally has a self-signed certificate; verify any other host
    case "$host" in
        127.0.0.1|localhost|::1|"[::1]") opts+=(-k) ;;
    esac
    printf 'X-Api-Key: %s\n' "$key" | curl "${opts[@]}" -H @- "$url" 2>/dev/null
}

# Which mode the current install runs in: 1 = behind the Ombi subpath proxy, 0 = standalone
_installed_proxy_mode() {
    _load_ledger
    if [[ -n "$LEDGER_USE_OMBI_PROXY" ]]; then
        printf '%s\n' "$LEDGER_USE_OMBI_PROXY"
    elif [[ -f "$SYSTEMD_DIR/seerr-proxy.service" ]]; then
        printf '1\n'
    else
        printf '0\n'
    fi
}

# Print settings.json with the proxy settings for the given mode applied.
#   proxy mode: trustProxy on; applicationUrl set unless the user chose their own
#   standalone: undo only what this script set earlier (its own .../ombi applicationUrl + trustProxy)
# An applicationUrl counts as the script's own when it is on this host and ends in /ombi, which
# also covers one written for a different subpath, so it is brought in line with OMBI_BASE_PATH.
#   login defaults (Plex-only sign-in) are written only when asked for, i.e. to a brand-new file
_base_settings_filter() {
    local use_proxy="$1" login_defaults="$2" settings_file="$3"
    local origin proxy="false" login="false"
    origin="https://$(hostname -f)"
    if [[ "$use_proxy" -eq 1 ]]; then
        proxy="true"
    fi
    if [[ "$login_defaults" -eq 1 ]]; then
        login="true"
    fi

    jq \
        --arg origin "$origin" \
        --arg base "$OMBI_BASE_PATH" \
        --argjson proxy "$proxy" \
        --argjson login "$login" \
        '
        ((.main.applicationUrl // "") | (startswith($origin + "/") and endswith("/ombi"))) as $ours |
        if $proxy then
          .network.trustProxy = true |
          if (.main.applicationUrl // "") == "" or $ours then .main.applicationUrl = ($origin + $base) else . end
        elif $ours then
          .network.trustProxy = false |
          .main.applicationUrl = ""
        else . end |
        if $login then
          .main.localLogin = false |
          .main.mediaServerLogin = true |
          .main.newPlexLogin = false
        else . end
        ' "$settings_file"
}

# True when settings.json does not yet hold the proxy settings for the given mode
_base_settings_need_update() {
    local use_proxy="$1"
    local settings_file="$CONFIG_DIR/settings.json"
    local current wanted
    if [[ ! -f "$settings_file" ]]; then
        [[ "$use_proxy" -eq 1 ]]
        return
    fi
    current="$(jq -cS . "$settings_file" 2>/dev/null)" || return 0
    wanted="$(_base_settings_filter "$use_proxy" 0 "$settings_file" 2>/dev/null | jq -cS . 2>/dev/null)" || return 0
    [[ "$current" != "$wanted" ]]
}

# Write the proxy settings for the given mode into settings.json. Seerr must be stopped.
# Runs on every install, reinstall and proxy setup, whether or not app auto-config is enabled.
# With login_defaults=1, a settings.json created here also gets the Plex-only login defaults;
# an existing file keeps whatever login options were chosen in Seerr.
_apply_base_settings() {
    local use_proxy="${1:-0}"
    local login_defaults="${2:-0}"
    local settings_file="$CONFIG_DIR/settings.json"
    local fresh=0

    # Standalone with no settings yet: nothing to set or undo, Seerr creates the file on first start
    if [[ ! -f "$settings_file" && "$use_proxy" -ne 1 && "$login_defaults" -ne 1 ]]; then
        return 0
    fi

    mkdir -p "$CONFIG_DIR" || return 1
    chmod 700 "$CONFIG_DIR" 2>/dev/null || true

    if [[ ! -f "$settings_file" ]]; then
        _step "Initializing baseline Seerr settings.json..."
        (
            cd "$SEERR_DIR" && \
            CONFIG_DIRECTORY="$CONFIG_DIR" NODE_ENV=production \
            node -e "const s = require('./dist/lib/settings'); s.getSettings().load().then(() => process.exit(0)).catch((e) => { console.error(e); process.exit(1); });"
        ) >> "$log" 2>&1 || return 1
        fresh=1
    fi

    local apply_login=0
    if [[ "$fresh" -eq 1 && "$login_defaults" -eq 1 ]]; then
        apply_login=1
    fi

    local tmp_json
    tmp_json="$(mktemp "${CONFIG_DIR}/settings.XXXXXX.json")" || return 1
    if _base_settings_filter "$use_proxy" "$apply_login" "$settings_file" > "$tmp_json" && mv "$tmp_json" "$settings_file"; then
        chmod 600 "$settings_file" 2>/dev/null || true
    else
        rm -f "$tmp_json"
        return 1
    fi

    if [[ "$use_proxy" -eq 1 ]]; then
        _ok "Applied proxy settings (trustProxy=true, applicationUrl set for ${OMBI_BASE_PATH})"
    else
        _ok "Applied standalone settings (no subpath proxy settings left behind)"
    fi
    if [[ "$apply_login" -eq 1 ]]; then
        _ok "Applied login defaults to the new settings.json (Plex-only login, newPlexLogin=false)"
    fi
}

# Link Radarr or Sonarr into settings.json from its config.xml.  $1 = radarr|sonarr  $2 = config.xml
_configure_arr_app() {
    local app="$1" xml="$2"
    local settings_file="$CONFIG_DIR/settings.json"
    local label="Radarr" media_dir="$HOME/media/Movies"
    if [[ "$app" == "sonarr" ]]; then
        label="Sonarr"
        media_dir="$HOME/media/TV Shows"
    fi

    local host port key base ssl_raw ssl="false" scheme="http"
    host="$(_normalize_bind_host "$(_xml_tag BindAddress "$xml")")"
    port="$(_xml_tag Port "$xml")"
    key="$(_xml_tag ApiKey "$xml")"
    base="$(_normalize_url_base "$(_xml_tag UrlBase "$xml")")"
    ssl_raw="$(_xml_tag EnableSsl "$xml")"
    if [[ "${ssl_raw,,}" == "true" ]]; then
        ssl="true"
        scheme="https"
    fi

    if [[ -z "$key" || ! "$port" =~ ^[0-9]+$ ]]; then
        return 0
    fi

    local url="${scheme}://${host}:${port}${base}"
    local profiles dirs fallback_dir="" pid pname dir
    profiles="$(_arr_api_get "$host" "${url}/api/v3/qualityprofile" "$key" || echo '[]')"
    dirs="$(_arr_api_get "$host" "${url}/api/v3/rootfolder" "$key" || echo '[]')"
    # Anything that is not a JSON list (app down, login page, error body) counts as "no answer"
    if ! jq -e 'type == "array"' <<< "$profiles" >/dev/null 2>&1; then
        _warn "Could not read quality profiles from ${label} at ${url} — using fallback defaults"
        profiles='[]'
    fi
    if ! jq -e 'type == "array"' <<< "$dirs" >/dev/null 2>&1; then
        dirs='[]'
    fi
    if [[ -d "$media_dir" ]]; then
        fallback_dir="$media_dir"
    fi

    pid="$(jq -r '(map(select(.name == "HD-1080p"))[0] // map(select(.name | test("1080p"; "i")))[0] // .[0] // {id: 1}).id' <<< "$profiles")"
    pname="$(jq -r '(map(select(.name == "HD-1080p"))[0] // map(select(.name | test("1080p"; "i")))[0] // .[0] // {name: "Any"}).name' <<< "$profiles")"
    dir="$(jq -r --arg fb "$fallback_dir" '(.[0].path // "") | if . == "" then $fb else . end' <<< "$dirs")"

    local tmp_json count_before count_after
    count_before="$(jq -r --arg app "$app" '.[$app] | if type == "array" then length else 0 end' "$settings_file" 2>/dev/null)"
    tmp_json="$(mktemp "${CONFIG_DIR}/settings.XXXXXX.json")"
    if jq \
        --arg app "$app" \
        --arg app_label "$label" \
        --arg host "$host" \
        --argjson port "$port" \
        --arg key "$key" \
        --argjson ssl "$ssl" \
        --arg base "$base" \
        --argjson pid "${pid:-1}" \
        --arg pname "$pname" \
        --arg dir "$dir" \
        '
        # Variable names must not be jq keywords ($label, $and, $if ...): jq before 1.7 rejects them
        def at_local_host: . == $host or . == "127.0.0.1" or . == "localhost" or . == "::1";
        (if $base != "" then {baseUrl: $base} else {} end) as $base_url |
        ({
          id: 0,
          name: $app_label,
          hostname: $host,
          port: $port,
          apiKey: $key,
          useSsl: $ssl,
          activeProfileId: $pid,
          activeProfileName: $pname,
          activeDirectory: $dir,
          is4k: false,
          tags: [],
          isDefault: true,
          syncEnabled: false,
          preventSearch: false,
          tagRequests: false
        } + (if $app == "sonarr" then {
          seriesType: "standard",
          animeSeriesType: "anime",
          activeAnimeProfileId: $pid,
          activeAnimeProfileName: $pname,
          activeAnimeDirectory: $dir,
          animeTags: [],
          enableSeasonFolders: true,
          monitorNewItems: "all"
        } else {
          minimumAvailability: "released"
        } end) + $base_url) as $defaults |
        ({
          hostname: $host,
          port: $port,
          apiKey: $key,
          useSsl: $ssl
        } + $base_url) as $conn |
        (if (.[$app] | type) == "array" then .[$app] else [] end) as $list |
        # The entry that belongs to this app: the one holding its API key, else one on its port at
        # a local address. Any other entry is a server that was added by hand and is left alone.
        ([$list | keys[] as $i | .[$i] | select(type == "object" and .apiKey == $key) | $i][0]) as $by_key |
        ([$list | keys[] as $i | .[$i]
          | select(type == "object" and .port == $port and ((.hostname // "") | at_local_host)) | $i][0]) as $by_port |
        (if $by_key != null then $by_key else $by_port end) as $idx |
        .[$app] = (
          if $idx != null then
            # An empty URL base has to remove the old one, not keep it
            $list | .[$idx] = (($defaults * .[$idx] * $conn) | if $base == "" then del(.baseUrl) else . end)
          else
            $list + [$defaults + {
              id: (([$list[] | objects | .id // 0] | max // -1) + 1),
              isDefault: ([$list[] | objects | select((.is4k // false) | not) | select(.isDefault // false)] | length == 0)
            }]
          end
        )
        ' "$settings_file" > "$tmp_json" && mv "$tmp_json" "$settings_file"; then
        count_after="$(jq -r --arg app "$app" '.[$app] | length' "$settings_file" 2>/dev/null)"
        if [[ "${count_before:-0}" -gt 0 && "${count_after:-0}" -gt "${count_before:-0}" ]]; then
            _ok "Added ${label} (${host}:${port}${base}, profile: ${pname}, dir: ${dir:-unset}) as a new server"
            _info "The ${label} server(s) already in Seerr belong to another instance and were left unchanged"
        else
            _ok "Configured ${label} (${host}:${port}${base}, profile: ${pname}, dir: ${dir:-unset})"
        fi
    else
        rm -f "$tmp_json"
        _warn "Could not write the ${label} settings — settings.json left unchanged"
    fi
}

_apply_auto_config() {
    local use_proxy="${1:-0}"
    local restart_seerr="${2:-0}"

    _load_nvm
    nvm use "$SEERR_NODE_MAJOR" >/dev/null 2>&1 || true

    if [[ ! -d "$SEERR_DIR/dist" ]]; then
        _fail "Seerr build ($SEERR_DIR/dist) not found. Install Seerr first."
    fi

    if [[ "$restart_seerr" -eq 1 ]]; then
        _step "Stopping Seerr briefly to update settings.json safely..."
        systemctl --user stop seerr 2>/dev/null || true
        RESTART_SEERR_ON_EXIT=1 # _cleanup starts it again if anything below fails
        sleep 1
    fi

    local settings_file="$CONFIG_DIR/settings.json"
    local tmp_json

    # 1. Proxy settings for this mode, plus login defaults when settings.json is brand new
    _apply_base_settings "$use_proxy" 1 || _fail "Failed to update main/network settings in settings.json"

    # 2-3. Link Radarr and Sonarr if installed
    local arr_xml=""
    if arr_xml="$(_find_radarr_xml)"; then
        _configure_arr_app radarr "$arr_xml"
    fi
    if arr_xml="$(_find_sonarr_xml)"; then
        _configure_arr_app sonarr "$arr_xml"
    fi

    # 4. Auto-configure Tautulli if installed
    local tautulli_ini=""
    if tautulli_ini="$(_find_tautulli_ini)"; then
        local t_host t_port t_key t_base t_ssl_raw t_ssl
        t_host="$(_normalize_bind_host "$(_ini_val http_host "$tautulli_ini")")"
        t_port="$(_ini_val http_port "$tautulli_ini")"
        t_key="$(_ini_val api_key "$tautulli_ini")"
        t_base="$(_normalize_url_base "$(_ini_val http_root "$tautulli_ini")")"
        t_ssl_raw="$(_ini_val enable_https "$tautulli_ini")"
        t_ssl="false"
        [[ "$t_ssl_raw" == "1" || "${t_ssl_raw,,}" == "true" ]] && t_ssl="true"

        if [[ -n "$t_port" && "$t_port" =~ ^[0-9]+$ && -n "$t_key" ]]; then
            # Fill in an empty entry or refresh the one for this Tautulli (same API key, or same
            # port at a local address). An entry for another Tautulli was set by hand: leave it.
            if ! jq -e \
                --arg host "$t_host" \
                --argjson port "$t_port" \
                --arg key "$t_key" \
                '
                def at_local_host: . == $host or . == "127.0.0.1" or . == "localhost" or . == "::1";
                (.tautulli // {}) as $t |
                ($t | type) != "object"
                or ($t.hostname // "") == "" or ($t.apiKey // "") == ""
                or $t.apiKey == $key
                or ($t.port == $port and ($t.hostname | at_local_host))
                ' "$settings_file" >/dev/null 2>&1; then
                _warn "Seerr is linked to a different Tautulli server — left unchanged"
            else
                tmp_json="$(mktemp "${CONFIG_DIR}/settings.XXXXXX.json")"
                if jq \
                    --arg host "$t_host" \
                    --argjson port "$t_port" \
                    --arg key "$t_key" \
                    --argjson ssl "$t_ssl" \
                    --arg base "$t_base" \
                    '
                    .tautulli = ((if (.tautulli | type) == "object" then .tautulli else {} end) * {
                      hostname: $host,
                      port: $port,
                      useSsl: $ssl,
                      urlBase: $base,
                      apiKey: $key
                    })
                    ' "$settings_file" > "$tmp_json" && mv "$tmp_json" "$settings_file"; then
                    _ok "Configured Tautulli (${t_host}:${t_port}${t_base})"
                else
                    rm -f "$tmp_json"
                    _warn "Could not write the Tautulli settings — settings.json left unchanged"
                fi
            fi
        fi
    fi

    chmod 600 "$settings_file" 2>/dev/null || true

    if [[ "$restart_seerr" -eq 1 ]]; then
        _step "Restarting Seerr service to load updated settings..."
        RESTART_SEERR_ON_EXIT=0
        systemctl --user restart seerr
        if _wait_for_seerr; then
            _ok "Seerr restarted with auto-configured settings"
        else
            _warn "Seerr is not answering after the restart — check $LOG_DIR/seerr-runtime.log"
        fi
    fi
}

# Warn when systemd lingering is off: user services then stop at logout and do not start at boot
_check_linger() {
    if ! command -v loginctl >/dev/null 2>&1; then
        return 0
    fi
    local linger
    linger="$(loginctl show-user "$(id -un)" --property=Linger 2>/dev/null || true)"
    if [[ "$linger" == "Linger=no" ]]; then
        _warn "systemd lingering is off for $(id -un): Seerr will stop when you log out and not start at boot"
        _info "Enable it with: loginctl enable-linger $(id -un)   (may need your host's admin)"
    fi
}

_service() {
    local port="${1:-}"
    local host="${2:-}"
    local exclude_port="${3:-}"

    mkdir -p "$SYSTEMD_DIR" "$INSTALL_DIR" "$CONFIG_DIR" || _fail "Could not create the service/config directories"
    chmod 700 "$CONFIG_DIR" 2>/dev/null || true

    local node_bin
    node_bin="$(command -v node)" || _fail "Node.js not found. Install Seerr first."

    cat > "$SYSTEMD_DIR/seerr.service" << EOF
[Unit]
Description=Seerr Service
Wants=network-online.target
After=network-online.target

[Service]
EnvironmentFile=${SEERR_DIR}/env.conf
Environment=NODE_ENV=production
Type=exec
Restart=on-failure
WorkingDirectory=${SEERR_DIR}
ExecStart=${node_bin} dist/index.js
StandardOutput=append:${LOG_DIR}/seerr-runtime.log
StandardError=append:${LOG_DIR}/seerr-runtime.log

[Install]
WantedBy=default.target
EOF

    if [[ -z "$port" ]]; then
        port="$(_port 10000 18000 "$exclude_port")" || _fail "Could not find an available port in 10000-18000"
    fi

    _write_env_conf "$port" "$host"

    _step "Starting Seerr systemd service..."
    systemctl --user daemon-reload || _fail "systemctl --user daemon-reload failed — is the systemd user session available?"
    systemctl --user enable seerr >/dev/null 2>&1 || _warn "Could not enable seerr.service to start automatically"
    systemctl --user restart seerr
    touch "$INSTALL_DIR/.seerr.lock"
    LAST_SEERR_PORT="$port"
    LAST_SEERR_HOST="$host"

    _step "Waiting for Seerr to answer on ${host:-127.0.0.1}:${port} (a start can take a minute)..."
    if _wait_for_seerr; then
        if [[ "$host" != "127.0.0.1" ]]; then
            _ok "Seerr is running"
            printf '\n  %b%s  Ready:%b %bhttp://%s:%s%b\n\n' \
                "$C_GREEN" "$G_CHECK" "$C_RESET" "$C_CYAN" "${host:-$(hostname -f)}" "$port" "$C_RESET"
        else
            _ok "Seerr backend running on http://${host}:${port}"
        fi
        _check_linger
    else
        _warn "Seerr did not start answering on ${host:-127.0.0.1}:${port}. Last runtime log lines:"
        tail -n 20 "$LOG_DIR/seerr-runtime.log" 2>/dev/null || true
        exit 1
    fi
}

_draw_card() {
    local border_color="$1"
    local title_color="$2"
    local title="$3"
    shift 3
    local lines=("$@")
    local rail
    rail="$(_repeat_char "$G_HZ" 68)"

    printf '  %b%s%s%b %b%s%b\033[K\n' \
        "$border_color" "$G_TL" "$G_HZ" "$C_RESET" \
        "$title_color" "$title" "$C_RESET"

    local line
    for line in "${lines[@]}"; do
        printf '  %b%s%b  %s\033[K\n' \
            "$border_color" "$G_VT" "$C_RESET" "$line"
    done

    printf '  %b%s%s%b\033[K\n' \
        "$border_color" "$G_BL" "$rail" "$C_RESET"
}

_confirm_ombi_disable() {
    echo ""
    _draw_card "$C_WARN_BORDER" "$C_AMBER" "${G_WARN}  OMBI PROXY CONFIRMATION" \
        "${C_TEXT}To serve Seerr at ${OMBI_BASE_PATH}, this installer will${C_RESET}" \
        "${C_TEXT}automatically stop and disable Ombi (it will show as${C_RESET}" \
        "${C_TEXT}disabled in your Swizzin panel while Seerr uses it).${C_RESET}"
    echo ""
    local confirm_ombi=""
    read -r -n 1 -p "  Accept that Ombi will be disabled and proceed? [y/N]: " confirm_ombi
    echo ""
    if [[ ! "$confirm_ombi" =~ ^[yY]$ ]]; then
        _warn "Aborted. Ombi was not modified."
        exit 1
    fi
    echo ""
}

_confirm_uninstall() {
    echo ""
    _draw_card "$C_RED" "$C_RED" "${G_WARN}  UNINSTALL SEERR" \
        "${C_TEXT}This removes Seerr together with its settings and database:${C_RESET}" \
        "${C_MUTED}${G_BULLET} ~/seerr + ~/.config/seerr + systemd units + lock/runtime logs${C_RESET}"
    echo ""
    local confirm_remove=""
    read -r -n 1 -p "  Uninstall Seerr and delete its settings? [y/N]: " confirm_remove
    echo ""
    [[ "$confirm_remove" =~ ^[yY]$ ]]
}

_reinstall() {
    local requested_proxy="${1:-}"
    local requested_auto="${2:-}"
    local preserved_port=""
    local preserved_host=""
    local use_proxy=0
    local auto_apps=0
    local current_tag=""
    local latest_tag=""

    _recover_interrupted_install

    if [[ -f "$SEERR_DIR/committag.json" ]]; then
        current_tag="$(jq -r '.commitTag // empty' "$SEERR_DIR/committag.json" 2>/dev/null || true)"
    fi
    _resolve_latest_tag || true
    latest_tag="$LATEST_RELEASE_TAG"

    _load_ledger
    if [[ -n "$LEDGER_USE_OMBI_PROXY" ]]; then
        use_proxy="$LEDGER_USE_OMBI_PROXY"
        preserved_port="$LEDGER_SEERR_PORT"
        preserved_host="$LEDGER_SEERR_HOST"
    else
        if [[ -f "$SEERR_DIR/env.conf" ]]; then
            preserved_port="$(grep -E '^PORT=' "$SEERR_DIR/env.conf" | head -n 1 | cut -d'=' -f2 | tr -d '[:space:]')"
            preserved_host="$(grep -E '^HOST=' "$SEERR_DIR/env.conf" | head -n 1 | cut -d'=' -f2 | tr -d '[:space:]')"
        fi
        if [[ -f "$SYSTEMD_DIR/seerr-proxy.service" ]]; then
            use_proxy=1
        fi
    fi
    if [[ -n "$LEDGER_AUTO_CONFIG_APPS" ]]; then
        auto_apps="$LEDGER_AUTO_CONFIG_APPS"
    fi
    if [[ -n "$requested_auto" ]]; then
        auto_apps="$requested_auto"
    fi
    AUTO_CONFIG_APPS="$auto_apps"

    local mode_changed=0
    if [[ -n "$requested_proxy" && "$requested_proxy" != "$use_proxy" ]]; then
        use_proxy="$requested_proxy"
        mode_changed=1
    fi

    if [[ $mode_changed -eq 0 && -n "$current_tag" && -n "$latest_tag" ]]; then
        _info "Installed: ${current_tag}  |  Latest release: ${latest_tag}"
        if [[ "$current_tag" == "$latest_tag" ]]; then
            local force_reinstall=""
            read -r -n 1 -p "  Already on latest release (${latest_tag}). Reinstall anyway? [y/N]: " force_reinstall
            echo ""
            if [[ ! "$force_reinstall" =~ ^[yY]$ ]]; then
                _info "Skipping reinstall."
                return 0
            fi
        fi
    fi

    local ombi_port=""
    if [[ "$use_proxy" -eq 1 ]]; then
        if [[ $mode_changed -eq 1 ]]; then
            _confirm_ombi_disable
        fi
        _ensure_ombi_route
        ombi_port="$(_detect_ombi_port)"
        if [[ -n "$ombi_port" && "$preserved_port" == "$ombi_port" ]]; then
            preserved_port=""
        fi
        preserved_host="127.0.0.1"
        _resolve_subnet_ip >/dev/null 2>&1 # not used in proxy mode, only recorded in the ledger
    else
        _resolve_subnet_ip
        if [[ -z "$SUBNET_IP" ]]; then
            _warn "Seerr will listen on all interfaces"
        fi
        preserved_host="$SUBNET_IP"
    fi

    _deps
    _seerr_install
    if [[ "$auto_apps" -eq 1 ]]; then
        _apply_auto_config "$use_proxy" 0
    else
        _apply_base_settings "$use_proxy" 0 || _fail "Failed to update proxy settings in settings.json"
    fi
    _service "$preserved_port" "$preserved_host" "$ombi_port"

    if [[ "$use_proxy" -eq 1 ]]; then
        _step "Repairing proxy.mjs and seerr-proxy.service..."
        _proxy_setup 1
    else
        _disable_proxy_service
        _save_ledger "0" "$LAST_SEERR_PORT" "$LAST_SEERR_HOST" "" "" "$auto_apps"
    fi
}

_remove() {
    _step "Stopping and disabling Seerr services..."
    systemctl --user disable --now seerr-proxy 2>/dev/null || true
    systemctl --user disable --now seerr 2>/dev/null || true
    sleep 2

    local seerr_paths=(
        "$SEERR_DIR"
        "$SEERR_PREVIOUS_DIR"
        "$CONFIG_DIR"
        "$SYSTEMD_DIR/seerr.service"
        "$SYSTEMD_DIR/seerr-proxy.service"
        "$INSTALL_DIR/.seerr.lock"
        "$LOG_DIR/seerr-runtime.log"
        "$LOG_DIR/seerr-proxy.log"
    )
    local p
    for p in "${seerr_paths[@]}"; do
        if [[ -e "$p" || -L "$p" ]]; then
            rm -rf "$p" 2>/dev/null || true
        fi
        if [[ -e "$p" || -L "$p" ]]; then
            _warn "Could not remove $p (check permissions)"
        fi
    done

    systemctl --user daemon-reload
    systemctl --user reset-failed seerr seerr-proxy 2>/dev/null || true
    _ok "Seerr uninstalled"
}

_clean_start() {
    local purge_ombi="${1:-0}"
    echo ""
    if [[ "$purge_ombi" -eq 1 ]]; then
        _draw_card "$C_RED" "$C_RED" "${G_WARN}  CLEAN START — PURGE OMBI & SEERR" \
            "${C_TEXT}This will completely remove BOTH Ombi AND Seerr:${C_RESET}" \
            "${C_MUTED}${G_BULLET} sudo box remove ombi + ~/Apps/Ombi + ~/.config/ombi${C_RESET}" \
            "${C_MUTED}${G_BULLET} ~/seerr + ~/.config/seerr + systemd units + locks/logs${C_RESET}"
        echo ""
        local confirm_clean=""
        read -r -n 1 -p "  Purge both Ombi and Seerr permanently? [y/N]: " confirm_clean
    else
        _draw_card "$C_RED" "$C_RED" "${G_WARN}  CLEAN START — PURGE SEERR" \
            "${C_TEXT}This will completely purge all Seerr files & logs (Ombi untouched):${C_RESET}" \
            "${C_MUTED}${G_BULLET} ~/seerr + ~/.config/seerr + systemd units + locks/logs${C_RESET}"
        echo ""
        local confirm_clean=""
        read -r -n 1 -p "  Purge all Seerr files and logs permanently? [y/N]: " confirm_clean
    fi
    echo ""
    if [[ ! "$confirm_clean" =~ ^[yY]$ ]]; then
        _info "Aborted. Nothing was removed."
        return 0
    fi
    echo ""

    if [[ "$purge_ombi" -eq 1 ]]; then
        _step "Running 'sudo box remove ombi'..."
        if ! sudo box remove ombi; then
            _info "'sudo box remove ombi' returned an error (or Ombi was not installed) — continuing cleanup"
        fi

        pkill -TERM -u "$(whoami)" -f 'Apps/Ombi/Ombi' 2>/dev/null || true
        sleep 1

        local ombi_paths=(
            "$HOME/Apps/Ombi"
            "$HOME/.config/ombi"
            "$INSTALL_DIR/.ombi.lock"
        )
        local p
        for p in "${ombi_paths[@]}"; do
            if [[ -e "$p" || -L "$p" ]]; then
                _step "Removing leftover Ombi path: $p"
                rm -rf "$p" 2>/dev/null || true
            fi
            if [[ -e "$p" || -L "$p" ]]; then
                _warn "Could not remove $p (check permissions)"
            fi
        done
    fi

    _remove
    rm -f "$LOG_DIR/seerr.log" "$LOG_DIR/seerr.log.1" 2>/dev/null || true
    if [[ "$purge_ombi" -eq 1 ]]; then
        _ok "Clean start complete: both Ombi and Seerr have been purged"
    else
        _ok "Clean start complete: all Seerr files and logs have been purged"
    fi
}

_status_summary() {
    local ver=""
    if [[ -f "$SEERR_DIR/committag.json" ]]; then
        ver="$(jq -r '.commitTag // empty' "$SEERR_DIR/committag.json" 2>/dev/null || true)"
    fi

    if systemctl --user is-active --quiet seerr 2>/dev/null; then
        STATUS_SEERR="${C_GREEN}${G_DOT} Running${C_RESET}${C_MUTED}${ver:+ ($ver)}${C_RESET}"
    elif [[ -d "$SEERR_DIR" ]]; then
        STATUS_SEERR="${C_AMBER}${G_RING} Stopped${C_RESET}${C_MUTED}${ver:+ ($ver)}${C_RESET}"
    else
        STATUS_SEERR="${C_MUTED}${G_RING} Not installed${C_RESET}"
    fi

    if systemctl --user is-active --quiet seerr-proxy 2>/dev/null; then
        STATUS_PROXY="${C_CYAN}${G_DOT} ${OMBI_BASE_PATH}${C_RESET}"
    else
        STATUS_PROXY="${C_MUTED}${G_RING} Inactive${C_RESET}"
    fi
}

_menu() {
    local selected=0
    local user_name
    user_name="$(whoami)"

    _load_ledger
    local checked=0
    if [[ "$(_installed_proxy_mode)" == "1" ]]; then
        checked=1
    fi

    local apps_label
    apps_label="$(_detect_installed_apps_label)"
    local has_detected_apps=0
    [[ -n "$apps_label" ]] && has_detected_apps=1

    local auto_checked=0
    if [[ $has_detected_apps -eq 1 ]]; then
        if [[ -n "$LEDGER_AUTO_CONFIG_APPS" ]]; then
            [[ "$LEDGER_AUTO_CONFIG_APPS" == "1" ]] && auto_checked=1
        else
            auto_checked=1
        fi
    fi

    local seerr_installed=0
    [[ -d "$SEERR_DIR/dist" ]] && seerr_installed=1

    _status_summary

    tput civis 2>/dev/null || true
    printf '\033[2J\033[H'

    while true; do
        local titles=()
        local descs=()
        local actions=()

        if [[ $checked -eq 1 ]]; then
            titles+=("Install Seerr" "Reinstall / Update" "Configure Subpath Proxy")
            descs+=(
                "Build latest release + proxy ${OMBI_BASE_PATH}"
                "Update to latest release, keep settings & repair units"
                "Refresh proxy.mjs & port mapping without rebuilding"
            )
            actions+=("install" "reinstall" "proxy")
        else
            titles+=("Install Seerr" "Reinstall / Update")
            descs+=(
                "Build latest release on standalone URL:port"
                "Update to latest release, keep settings & repair units"
            )
            actions+=("install" "reinstall")
        fi

        if [[ $has_detected_apps -eq 1 && $auto_checked -eq 1 && $seerr_installed -eq 1 ]]; then
            titles+=("Auto-Configure Apps Now")
            descs+=("Sync ${apps_label} into settings.json")
            actions+=("auto_config")
        fi

        if [[ $checked -eq 1 ]]; then
            titles+=("Uninstall Seerr" "Clean Start" "Exit")
            descs+=(
                "Remove Seerr services, app files & config"
                "Purge both Ombi and Seerr completely"
                "Quit installer"
            )
            actions+=("uninstall" "clean_start" "exit")
        else
            titles+=("Uninstall Seerr" "Clean Start" "Exit")
            descs+=(
                "Remove Seerr services, app files & config"
                "Purge all Seerr services, configs, locks & logs"
                "Quit installer"
            )
            actions+=("uninstall" "clean_start" "exit")
        fi

        local count=${#titles[@]}
        if ((selected >= count)); then
            selected=$((count - 1))
        fi

        # Move cursor home without screen-flash clear (every newline clears to EOL with \033[K)
        printf '\033[H\033[K\n'

        # 1. Header Card with live service telemetry
        _draw_card "$C_BORDER" "$C_ACCENT" "${G_DIAMOND}  SEERR INSTALLER" \
            "${C_TEXT}Seerr:${C_RESET} ${STATUS_SEERR}     ${C_TEXT}Proxy:${C_RESET} ${STATUS_PROXY}     ${C_MUTED}User: ${user_name}${C_RESET}"
        printf '\033[K\n'

        # 2. Disclaimer / Warning Card (adapts dynamically to Ombi toggle)
        if [[ $checked -eq 1 ]]; then
            _draw_card "$C_WARN_BORDER" "$C_AMBER" "${G_WARN}  DISCLAIMER & OMBI NOTICE" \
                "${C_TEXT}${G_BULLET} Community script — unsupported by official Seerr / Swizzin teams.${C_RESET}" \
                "${C_TEXT}${G_BULLET} Ombi proxy will auto-install Ombi (if missing) and stop/disable${C_RESET}" \
                "${C_TEXT}  it so Seerr takes Ombi's port (shows disabled in Swizzin panel).${C_RESET}"
        else
            _draw_card "$C_WARN_BORDER" "$C_AMBER" "${G_WARN}  DISCLAIMER" \
                "${C_TEXT}${G_BULLET} Community script — unsupported by official Seerr / Swizzin teams.${C_RESET}" \
                "${C_MUTED}${G_BULLET} Standalone mode active: no Ombi or reverse-proxy changes occur.${C_RESET}" \
                "${C_MUTED}${G_BULLET} Press [Space] below to enable the ${OMBI_BASE_PATH} subpath proxy.${C_RESET}"
        fi
        printf '\033[K\n'

        # 3. Interactive Checkboxes (Ombi Proxy + Installed Apps Auto-Config when apps exist)
        printf '  %bOPTIONS%b\033[K\n' "$C_MUTED" "$C_RESET"
        if [[ $checked -eq 1 ]]; then
            printf '    %b[%s]%b %b%bUse Ombi Subpath Proxy%b       %b(%s)%b   %b ON %b  %b Space %b\033[K\n' \
                "$C_GREEN" "$G_CHECK" "$C_RESET" "$C_BOLD" "$C_TEXT" "$C_RESET" \
                "$C_CYAN" "$OMBI_BASE_PATH" "$C_RESET" "$C_BADGE_ON" "$C_RESET" "$C_KEY" "$C_RESET"
        else
            printf '    %b[ ]%b %bUse Ombi Subpath Proxy%b       %b(%s)%b   %b OFF %b %b Space %b\033[K\n' \
                "$C_MUTED" "$C_RESET" "$C_TEXT" "$C_RESET" \
                "$C_MUTED" "$OMBI_BASE_PATH" "$C_RESET" "$C_BADGE_OFF" "$C_RESET" "$C_KEY" "$C_RESET"
        fi
        if [[ $has_detected_apps -eq 1 ]]; then
            if [[ $auto_checked -eq 1 ]]; then
                printf '    %b[%s]%b %b%bAuto-Configure Apps%b          %b(%s)%b   %b ON %b  %b a %b\033[K\n' \
                    "$C_GREEN" "$G_CHECK" "$C_RESET" "$C_BOLD" "$C_TEXT" "$C_RESET" \
                    "$C_CYAN" "$apps_label" "$C_RESET" "$C_BADGE_ON" "$C_RESET" "$C_KEY" "$C_RESET"
            else
                printf '    %b[ ]%b %bAuto-Configure Apps%b          %b(%s)%b   %b OFF %b %b a %b\033[K\n' \
                    "$C_MUTED" "$C_RESET" "$C_TEXT" "$C_RESET" \
                    "$C_MUTED" "$apps_label" "$C_RESET" "$C_BADGE_OFF" "$C_RESET" "$C_KEY" "$C_RESET"
            fi
        fi
        printf '\033[K\n'

        # 4. Dynamic Actions List (two-column modern layout)
        printf '  %bACTIONS%b\033[K\n' "$C_MUTED" "$C_RESET"
        local i
        for i in "${!titles[@]}"; do
            if [[ $i -eq $selected ]]; then
                printf '  %b %b%s%b %b%d%b  %b%-24s%b %b%-41s%b \033[K\n' \
                    "$C_ROW_BG" "$C_CYAN" "$G_PTR" "$C_ROW_BG" \
                    "$C_CYAN" "$((i + 1))" "$C_ROW_BG" \
                    "$C_BOLD$C_TEXT" "${titles[$i]}" "$C_ROW_BG" \
                    "$C_TEXT" "${descs[$i]}" "$C_RESET"
            else
                printf '     %b%d%b  %b%-24s%b %b%s%b\033[K\n' \
                    "$C_MUTED" "$((i + 1))" "$C_RESET" \
                    "$C_TEXT" "${titles[$i]}" "$C_RESET" \
                    "$C_MUTED" "${descs[$i]}" "$C_RESET"
            fi
        done

        # 5. Footer Keycap Bar
        printf '\033[K\n  %b%s%b\033[K\n' "$C_BORDER" "$(_repeat_char "$G_HZ" 72)" "$C_RESET"
        if [[ $has_detected_apps -eq 1 ]]; then
            printf '  %b %s %b %bMove%b  %b Space %b %bProxy%b  %b a %b %bAuto-Config%b  %b Enter %b %bRun%b  %b 1-%d %b %bJump%b  %b q %b %bQuit%b\033[K\n' \
                "$C_KEY" "$G_UD" "$C_RESET" "$C_MUTED" "$C_RESET" \
                "$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET" \
                "$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET" \
                "$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET" \
                "$C_KEY" "$count" "$C_RESET" "$C_MUTED" "$C_RESET" \
                "$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET"
        else
            printf '  %b %s %b %bMove%b   %b Space %b %bProxy%b   %b Enter %b %bRun%b   %b 1-%d %b %bJump%b   %b q %b %bQuit%b\033[K\n' \
                "$C_KEY" "$G_UD" "$C_RESET" "$C_MUTED" "$C_RESET" \
                "$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET" \
                "$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET" \
                "$C_KEY" "$count" "$C_RESET" "$C_MUTED" "$C_RESET" \
                "$C_KEY" "$C_RESET" "$C_MUTED" "$C_RESET"
        fi
        printf '\033[J'

        local key="" seq=""
        # Input closed (dropped session, no terminal): leave via Exit, never run an action
        IFS= read -rsn1 key || { selected=$((count - 1)); break; }
        if [[ "$key" == $'\x1b' ]]; then
            read -rsn2 -t 0.05 seq || seq=""
            case "$seq" in
                "[A") ((selected = (selected - 1 + count) % count)) ;;
                "[B") ((selected = (selected + 1) % count)) ;;
                "")   selected=$((count - 1)); break ;; # Esc
            esac
        elif [[ "$key" == " " || "$key" == "o" || "$key" == "O" ]]; then
            ((checked = 1 - checked))
        elif [[ ($has_detected_apps -eq 1) && ("$key" == "a" || "$key" == "A") ]]; then
            ((auto_checked = 1 - auto_checked))
        elif [[ "$key" == "k" ]]; then
            ((selected = (selected - 1 + count) % count))
        elif [[ "$key" == "j" ]]; then
            ((selected = (selected + 1) % count))
        elif [[ "$key" == "" ]]; then
            break # Enter
        elif [[ "$key" =~ ^[1-9]$ ]] && ((key <= count)); then
            selected=$((key - 1)) # Jump only: Enter runs the highlighted action
        elif [[ "$key" == "q" || "$key" == "Q" ]]; then
            selected=$((count - 1)); break
        fi
    done

    tput cnorm 2>/dev/null || true
    echo ""
    USE_OMBI_PROXY=$checked
    AUTO_CONFIG_APPS=$auto_checked
    MENU_ACTION="${actions[$selected]}"
}

_main() {
    local ombi_port

    if [[ ! -t 0 ]]; then
        printf '%s\n' "seerr.sh is interactive and needs a terminal on stdin. Run it directly: ./seerr.sh" >&2
        exit 1
    fi

    _preflight
    _menu

    case "$MENU_ACTION" in
        "install")
            printf '\033[2J\033[H'
            _start_log
            if [[ "$USE_OMBI_PROXY" -eq 1 ]]; then
                _confirm_ombi_disable
                _ensure_ombi_route
                ombi_port="$(_detect_ombi_port)"
                _deps
                _seerr_install
                if [[ "$AUTO_CONFIG_APPS" -eq 1 ]]; then
                    _apply_auto_config 1 0
                else
                    _apply_base_settings 1 0 || _fail "Failed to update proxy settings in settings.json"
                fi
                _service "" "127.0.0.1" "$ombi_port"
                _resolve_subnet_ip >/dev/null 2>&1 # not used in proxy mode, only recorded in the ledger
                _proxy_setup 1
            else
                echo ""
                _step "Installing Seerr standalone (direct URL:port, no Ombi/proxy steps)..."
                _deps
                _seerr_install
                if [[ "$AUTO_CONFIG_APPS" -eq 1 ]]; then
                    _apply_auto_config 0 0
                else
                    _apply_base_settings 0 0 || _fail "Failed to update proxy settings in settings.json"
                fi
                _resolve_subnet_ip
                if [[ -z "$SUBNET_IP" ]]; then
                    _warn "Seerr will listen on all interfaces"
                fi
                _service "" "$SUBNET_IP"
                _disable_proxy_service
                _save_ledger "0" "$LAST_SEERR_PORT" "$LAST_SEERR_HOST" "" "" "$AUTO_CONFIG_APPS"
            fi
            ;;
        "reinstall")
            printf '\033[2J\033[H\n'
            _start_log
            _reinstall "$USE_OMBI_PROXY" "$AUTO_CONFIG_APPS"
            ;;
        "proxy")
            printf '\033[2J\033[H\n'
            _start_log
            _proxy_setup 0
            ;;
        "auto_config")
            printf '\033[2J\033[H\n'
            _start_log
            # Use the mode Seerr is actually installed in, not the on-screen proxy toggle
            _apply_auto_config "$(_installed_proxy_mode)" 1
            ;;
        "uninstall")
            printf '\033[2J\033[H'
            if _confirm_uninstall; then
                echo ""
                _remove
            else
                _info "Aborted. Nothing was removed."
            fi
            ;;
        "clean_start")
            printf '\033[2J\033[H'
            _clean_start "$USE_OMBI_PROXY"
            ;;
        "exit")
            _info "Bye!"
            ;;
    esac
    exit 0
}

# Run only when executed, so that the functions can be loaded without running anything
if ! (return 0 2>/dev/null); then _main "$@"; fi
