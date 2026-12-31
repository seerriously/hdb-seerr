#!/bin/bash
# Test support: a sandbox HOME, fakes for system commands, fixtures and assertions.
# Sourced by tests/run.sh, which runs each test in its own subshell.

# --- Sandbox -----------------------------------------------------------------

# A misspelled assertion or a missing function must fail the test. Bash runs this in a subshell,
# so it cannot stop the test itself: it leaves a marker that tests/run.sh looks for.
command_not_found_handle() {
    printf 'command not found: %s\n' "$1" >&2
    if [[ -n "${T_TMP:-}" ]]; then
        printf 'command not found: %s\n' "$1" >> "$T_TMP/not_found"
    fi
    return 127
}

t_sandbox() {
    T_TMP="$(mktemp -d)" || exit 1
    # The home folder the tests were started from, where a real Node may be installed (t_real_node)
    T_REAL_HOME="${T_REAL_HOME:-$HOME}"
    T_STARTED=()
    local home="$T_TMP"
    # jq.exe on Git Bash cannot open /tmp/... paths, so use the C:/... form there
    if command -v cygpath >/dev/null 2>&1; then
        home="$(cygpath -m "$T_TMP")"
        # The native jq.exe writes CRLF unless told to write binary
        jq() { command jq -b "$@"; }
    fi
    export HOME="$home"
    export MSYS2_ARG_CONV_EXCL='*'
    export MSYS_NO_PATHCONV=1
    unset XDG_CONFIG_HOME NVM_DIR
    # shellcheck disable=SC2034 # read by seerr.sh in place of /proc
    SEERR_PROC_ROOT="$HOME/.fake/proc"
    mkdir -p "$HOME/.fake/units" "$HOME/.fake/http" "$SEERR_PROC_ROOT"
    # The run lock holds the pid of the run and when that process started
    fake_proc_stat "$$" 1000
    trap 'rm -rf "$T_TMP"' EXIT
    # The clock seerr.sh reads stands still: once unset, SECONDS is a variable like any other, and
    # only a fake that takes time moves it (_t_pass)
    unset SECONDS
    SECONDS=0

    # Defined before sourcing too, so that a command run while sourcing is recorded, not run
    _t_fakes
    # shellcheck source=seerr.sh
    source "$T_ROOT/seerr.sh" || { printf 'cannot source %s\n' "$T_ROOT/seerr.sh"; exit 1; }
    _t_fakes
    # seerr.sh set its own EXIT trap: run that first, then remove the sandbox
    trap '_t_stop_started; _cleanup; rm -rf "$T_TMP"' EXIT
}

# --- Real programs -----------------------------------------------------------

# Print the path of a real Node, for the tests that run what the script writes: the one on PATH, else
# the newest that nvm installed in the home folder the tests were started from. Status 1 without one.
t_real_node() {
    local real_node="" dir
    if real_node="$(type -P node)" && [[ -x "$real_node" ]]; then
        printf '%s\n' "$real_node"
        return 0
    fi
    real_node=""
    while IFS= read -r dir; do
        [[ ! -x "$dir/node" ]] || real_node="$dir/node"
    done < <(printf '%s\n' "$T_REAL_HOME"/.nvm/versions/node/*/bin | sort -V)
    [[ -n "$real_node" ]] || return 1
    printf '%s\n' "$real_node"
}

# Run a real command in the background until the test ends, however it ends, and for a minute at the
# most. Not for a subshell: the test itself has to own the process.
# $1 = the file its output goes to  $2... = the command
t_background() {
    local log="$1"
    shift
    command timeout -k 2 60 "$@" > "$log" 2>&1 &
    T_STARTED+=("$!")
}

# Stop what t_background started: asked first, killed when that does not end it
_t_stop_started() {
    local pid i
    for pid in ${T_STARTED[@]+"${T_STARTED[@]}"}; do
        kill "$pid" 2>/dev/null || continue
        for ((i = 0; i < 60; i++)); do
            kill -0 "$pid" 2>/dev/null || break
            command sleep 0.05
        done
        kill -KILL "$pid" 2>/dev/null
        wait "$pid" 2>/dev/null
    done
    T_STARTED=()
}

_t_record() {
    printf '%s\n' "$*" >> "$HOME/.fake/calls"
}

# Move the clock on, as a command that takes time does  $1 = seconds, of which a fraction is dropped
_t_pass() {
    [[ ! "$1" =~ ^[0-9]+ ]] || SECONDS=$((SECONDS + 10#${BASH_REMATCH[0]}))
}

# The time that `date` gives stands still at $1, in seconds since 1970 (noon UTC on 2026-01-01 when
# not given), until the test moves it. Without this a test reads the real clock, which can also step
# back. A call that names a time itself (-d) does not read the clock and is answered as it is.
# shellcheck disable=SC2329 # date is called by seerr.sh and by the tests
fake_clock() {
    T_NOW="${1:-1767268800}"
    date() {
        local arg
        for arg in "$@"; do
            case "$arg" in
                -d | -d?* | --date | --date=*) command date "$@"; return ;;
            esac
        done
        command date -d "@$T_NOW" "$@"
    }
}

# Move that clock on, or back with a negative number. Not in a subshell: the time would not last.
# $1 = seconds
fake_clock_step() {
    T_NOW=$((T_NOW + $1))
}

# --- Fakes -------------------------------------------------------------------

# shellcheck disable=SC2329 # the fakes are called by seerr.sh and by the tests
_t_fakes() {
    systemctl() { t_systemctl "$@"; }
    sudo() { _t_sudo "$@"; }
    pgrep() { _t_pgrep "$@"; }
    pkill() { _t_pkill "$@"; }
    ss() { _t_ss "$@"; }
    curl() { _t_curl "$@"; }
    hostname() { _t_record "hostname $*"; printf 'host.test\n'; }
    loginctl() { _t_record "loginctl $*"; }
    sleep() { _t_record "sleep $*"; _t_pass "${1:-0}"; }
    tput() { _t_record "tput $*"; }
    node() {
        _t_record "node $*"
        if [[ "${1:-}" == "-v" ]]; then
            printf 'v22.24.0\n'
        fi
    }
    pnpm() { _t_record "pnpm $*"; }
    npm() { _t_record "npm $*"; }
    nvm() { _t_record "nvm $*"; }
}

# --- systemctl ---------------------------------------------------------------

# State of a user unit is kept in $HOME/.fake/units/<name>: "active enabled pid restarts"
fake_unit() {
    local unit="${1%.service}" active="$2" enabled="$3" pid="${4:-}" restarts="${5:-0}"
    if [[ -z "$pid" ]]; then
        pid=0
        if [[ "$active" == "active" ]]; then
            pid="$(_t_new_pid)"
        fi
    fi
    printf '%s %s %s %s\n' "$active" "$enabled" "$pid" "$restarts" > "$HOME/.fake/units/$unit"
}

# How long a unit has been running since it last became active  $1 = unit  $2 = seconds
fake_unit_active_for() {
    fake_unit_since "$1" "$(($(date +%s) - $2))"
}

# What systemd says about when a unit last became active: seconds since 1970, which are printed the
# way systemd prints a time, or any other text, which is printed as it is  $1 = unit  $2 = the answer
fake_unit_since() {
    mkdir -p "$HOME/.fake/since"
    printf '%s\n' "$2" > "$HOME/.fake/since/${1%.service}"
}

# A unit that was not given a time has been running since 2020. The time is printed in the time zone
# of the caller, as systemd prints it.
_t_unit_since() {
    local since=""
    if [[ -f "$HOME/.fake/since/$1" ]]; then
        since="$(< "$HOME/.fake/since/$1")"
    elif [[ "$U_ACTIVE" == "active" ]]; then
        since=1577934245
    fi
    if [[ "$since" =~ ^[0-9]+$ ]]; then
        since="$(date -d "@$since" '+%a %Y-%m-%d %H:%M:%S %Z')"
    fi
    printf '%s\n' "$since"
}

_t_new_pid() {
    local pid=1000
    if [[ -f "$HOME/.fake/last_pid" ]]; then
        pid="$(< "$HOME/.fake/last_pid")"
    fi
    pid=$((pid + 1))
    printf '%s\n' "$pid" > "$HOME/.fake/last_pid"
    printf '%s\n' "$pid"
}

# Sets U_ACTIVE, U_ENABLED, U_PID, U_RESTARTS. Returns 1 when the unit does not exist.
_t_unit_read() {
    U_ACTIVE=inactive U_ENABLED=disabled U_PID=0 U_RESTARTS=0
    if [[ -f "$HOME/.fake/units/$1" ]]; then
        read -r U_ACTIVE U_ENABLED U_PID U_RESTARTS < "$HOME/.fake/units/$1"
        return 0
    fi
    [[ -f "$HOME/.config/systemd/user/$1.service" ]]
}

_t_unit_write() {
    printf '%s %s %s %s\n' "$U_ACTIVE" "$U_ENABLED" "$U_PID" "$U_RESTARTS" > "$HOME/.fake/units/$1"
}

# The environment of a new Seerr process, read from env.conf the way systemd reads EnvironmentFile
_t_seerr_environ() {
    local pid="$1" line key value
    local -a vars=()
    if [[ -f "$HOME/seerr/env.conf" ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
            line="${line%$'\r'}"
            line="${line#"${line%%[![:space:]]*}"}"
            if [[ -z "$line" || "$line" == [#\;]* || "$line" != *=* ]]; then
                continue
            fi
            key="${line%%=*}"
            value="${line#*=}"
            key="${key%"${key##*[![:space:]]}"}"
            value="${value#"${value%%[![:space:]]*}"}"
            value="${value%"${value##*[![:space:]]}"}"
            if [[ "$value" == \"*\" || "$value" == \'*\' ]]; then
                value="${value:1:${#value}-2}"
            fi
            vars+=("$key=$value")
        done < "$HOME/seerr/env.conf"
    fi
    fake_proc_env "$pid" ${vars[@]+"${vars[@]}"}
}

# start/restart of one unit that exists; U_* already read
_t_unit_start() {
    U_ACTIVE=active
    U_PID="$(_t_new_pid)"
    _t_unit_write "$1"
    if [[ "$1" == "seerr" ]]; then
        _t_seerr_environ "$U_PID"
    fi
}

_t_unit_stop() {
    U_ACTIVE=inactive
    U_PID=0
    _t_unit_write "$1"
}

t_systemctl() {
    _t_record "systemctl $*"
    local user=0 quiet=0 now=0 value=0 property="" cmd="" arg unit rc=0
    local -a units=()
    for arg in "$@"; do
        case "$arg" in
            --user) user=1 ;;
            --quiet | -q) quiet=1 ;;
            --now) now=1 ;;
            --value) value=1 ;;
            --property=*) property="${arg#--property=}" ;;
            -*) printf 'fake systemctl: unknown option %s\n' "$arg" >&2; return 1 ;;
            *)
                if [[ -z "$cmd" ]]; then
                    cmd="$arg"
                else
                    units+=("${arg%.service}")
                fi
                ;;
        esac
    done

    if [[ "$user" -eq 0 ]]; then
        _t_system_ombi "$cmd" "$quiet" "${units[0]:-}"
        return
    fi

    case "$cmd" in
        daemon-reload) return 0 ;;
        reset-failed)
            for unit in ${units[@]+"${units[@]}"}; do
                if _t_unit_read "$unit" && [[ "$U_ACTIVE" == "failed" ]]; then
                    _t_unit_stop "$unit"
                fi
            done
            return 0
            ;;
    esac

    for unit in ${units[@]+"${units[@]}"}; do
        if ! _t_unit_read "$unit"; then
            case "$cmd" in
                is-active) [[ "$quiet" -eq 1 ]] || printf 'inactive\n'; rc=3 ;;
                show) ;;
                *) printf 'Unit %s.service could not be found.\n' "$unit" >&2; rc=1; continue ;;
            esac
            [[ "$cmd" == "show" ]] || continue
        fi
        case "$cmd" in
            is-active)
                [[ "$quiet" -eq 1 ]] || printf '%s\n' "$U_ACTIVE"
                [[ "$U_ACTIVE" == "active" ]] || rc=3
                ;;
            is-enabled)
                [[ "$quiet" -eq 1 ]] || printf '%s\n' "$U_ENABLED"
                [[ "$U_ENABLED" == "enabled" ]] || rc=1
                ;;
            start)
                [[ "$U_ACTIVE" == "active" ]] || _t_unit_start "$unit"
                ;;
            restart) _t_unit_start "$unit" ;;
            stop) _t_unit_stop "$unit" ;;
            enable)
                U_ENABLED=enabled
                _t_unit_write "$unit"
                if [[ "$now" -eq 1 && "$U_ACTIVE" != "active" ]]; then
                    _t_unit_start "$unit"
                fi
                ;;
            disable)
                U_ENABLED=disabled
                _t_unit_write "$unit"
                if [[ "$now" -eq 1 ]]; then
                    _t_unit_stop "$unit"
                fi
                ;;
            show)
                local out=""
                case "$property" in
                    MainPID) out="$U_PID" ;;
                    NRestarts) out="$U_RESTARTS" ;;
                    ActiveEnterTimestamp) out="$(_t_unit_since "$unit")" ;;
                esac
                if [[ "$value" -eq 1 ]]; then
                    printf '%s\n' "$out"
                else
                    printf '%s=%s\n' "$property" "$out"
                fi
                ;;
            *) printf 'fake systemctl: unknown command %s\n' "$cmd" >&2; return 1 ;;
        esac
    done
    return "$rc"
}

# The system-wide Ombi unit, which a user may only query
fake_ombi_unit() {
    printf '%s %s\n' "$1" "$2" > "$HOME/.fake/ombi_unit"
}

_t_ombi_unit_read() {
    O_ACTIVE=inactive O_ENABLED=disabled
    if [[ -f "$HOME/.fake/ombi_unit" ]]; then
        read -r O_ACTIVE O_ENABLED < "$HOME/.fake/ombi_unit"
    fi
}

_t_system_ombi() {
    local cmd="$1" quiet="$2" unit="$3"
    _t_ombi_unit_read
    if [[ "$unit" != "ombi@$(whoami)" ]]; then
        O_ENABLED=missing
    fi
    case "$cmd" in
        is-active)
            [[ "$O_ENABLED" != "missing" ]] || O_ACTIVE=inactive
            [[ "$quiet" -eq 1 ]] || printf '%s\n' "$O_ACTIVE"
            [[ "$O_ACTIVE" == "active" ]] || return 3
            ;;
        is-enabled)
            if [[ "$O_ENABLED" == "missing" ]]; then
                printf 'Failed to get unit file state for %s.service: No such file or directory\n' "$unit" >&2
                return 1
            fi
            [[ "$quiet" -eq 1 ]] || printf '%s\n' "$O_ENABLED"
            [[ "$O_ENABLED" == "enabled" ]] || return 1
            ;;
        *) printf 'fake systemctl: %s without --user is not allowed\n' "$cmd" >&2; return 1 ;;
    esac
}

# --- sudo box ----------------------------------------------------------------

_t_sudo() {
    _t_record "sudo $*"
    if [[ "${1:-}" == "-n" ]]; then
        shift
    fi
    if [[ "${1:-}" != "box" || "${3:-}" != "ombi" ]]; then
        return 0
    fi
    _t_ombi_unit_read
    case "$2" in
        stop) fake_ombi 0; fake_ombi_unit inactive "$O_ENABLED" ;;
        start) fake_ombi 1; fake_ombi_unit active "$O_ENABLED" ;;
        disable) fake_ombi_unit "$O_ACTIVE" disabled ;;
        enable) fake_ombi_unit "$O_ACTIVE" enabled ;;
        status)
            if [[ "$O_ENABLED" == "missing" ]]; then
                printf 'Unit ombi@%s.service could not be found.\n' "$(whoami)" >&2
                return 4
            fi
            local state="inactive (dead)"
            if [[ "$O_ACTIVE" == "active" ]]; then
                state="active (running)"
            fi
            printf '     Loaded: loaded (/etc/systemd/system/ombi@.service; %s; vendor preset: enabled)\n' "$O_ENABLED"
            printf '     Active: %s\n' "$state"
            ;;
    esac
}

# --- Processes and sockets ---------------------------------------------------

# Whether the Ombi process is running
fake_ombi() {
    printf '%s\n' "$1" > "$HOME/.fake/ombi"
}

_t_ombi_running() {
    [[ -f "$HOME/.fake/ombi" && "$(< "$HOME/.fake/ombi")" == "1" ]]
}

# The port the Ombi process shows on its command line, which is 5000 unless set here. It shows one
# only while it runs: once Ombi is stopped there is no process, and no port to be seen.
fake_ombi_port() {
    printf '%s\n' "$1" > "$HOME/.fake/ombi_port"
}

_t_pgrep() {
    _t_record "pgrep $*"
    local arg full=0 port=5000
    for arg in "$@"; do
        [[ "$arg" != -*a* ]] || full=1
    done
    if [[ "${!#}" != *Ombi* ]] || ! _t_ombi_running; then
        return 1
    fi
    if [[ "$full" -eq 1 ]]; then
        [[ ! -f "$HOME/.fake/ombi_port" ]] || port="$(< "$HOME/.fake/ombi_port")"
        printf '4242 %s/Apps/Ombi/Ombi --host http://0.0.0.0:%s\n' "$HOME" "$port"
    else
        printf '4242\n'
    fi
}

_t_pkill() {
    _t_record "pkill $*"
    if [[ "${!#}" != *Ombi* ]] || ! _t_ombi_running; then
        return 1
    fi
    fake_ombi 0
}

# $1 = port  $2 = process name, - for a listener ss shows no process of  $3 = pid
fake_listen() {
    printf '%s %s %s\n' "$1" "$2" "${3:-1}" >> "$HOME/.fake/listen"
}

_t_ss() {
    _t_record "ss $*"
    local port name pid
    [[ -f "$HOME/.fake/listen" ]] || return 0
    while read -r port name pid; do
        if [[ "$name" == "-" ]]; then
            printf 'LISTEN 0 511 127.0.0.1:%s 0.0.0.0:*\n' "$port"
        else
            printf 'LISTEN 0 511 127.0.0.1:%s 0.0.0.0:* users:(("%s",pid=%s,fd=3))\n' "$port" "$name" "$pid"
        fi
    done < "$HOME/.fake/listen"
}

fake_proc_env() {
    local dir="$SEERR_PROC_ROOT/$1"
    shift
    mkdir -p "$dir"
    : > "$dir/environ"
    if (($# > 0)); then
        printf '%s\0' "$@" > "$dir/environ"
    fi
}

# What /proc/<pid>/stat says of a process: field 22 is when it started, in clock ticks since boot
# $1 = pid  $2 = start time  $3 = the name of its program (default bash)
fake_proc_stat() {
    mkdir -p "$SEERR_PROC_ROOT/$1"
    printf '%s (%s) S 1 %s %s 0 -1 4194560 100 0 0 0 1 1 0 0 20 0 1 0 %s 1000000 100\n' \
        "$1" "${3:-bash}" "$1" "$1" "$2" > "$SEERR_PROC_ROOT/$1/stat"
}

# --- curl --------------------------------------------------------------------

fake_http() {
    local n=1
    while [[ -d "$HOME/.fake/http/$n" ]]; do
        n=$((n + 1))
    done
    mkdir -p "$HOME/.fake/http/$n"
    printf '%s' "$1" > "$HOME/.fake/http/$n/match"
    printf '%s' "$2" > "$HOME/.fake/http/$n/status"
    printf '%s' "$3" > "$HOME/.fake/http/$n/body"
}

_t_curl() {
    _t_record "curl $*"
    local url="" out="" format="" fail=0 stdin_header=0
    local arg opt val cluster
    while (($# > 0)); do
        arg="$1"
        shift
        opt="" val=""
        case "$arg" in
            --fail) fail=1 ;;
            --output | --write-out | --header | --max-time | --connect-timeout | --noproxy | --proto | --proto-redir | \
            --data | --data-raw | --data-binary | --request | --retry | --retry-delay | --user-agent)
                opt="$arg" val="${1:-}"
                shift
                ;;
            --*) ;;
            -?*)
                # A cluster such as -fsSL; a letter that takes a value ends it
                cluster="${arg#-}"
                while [[ -n "$cluster" ]]; do
                    opt="-${cluster:0:1}"
                    cluster="${cluster:1}"
                    case "$opt" in
                        -f) fail=1 ;;
                        -o | -w | -H | -X | -d | -m | -u | -A)
                            if [[ -n "$cluster" ]]; then
                                val="$cluster"
                            else
                                val="${1:-}"
                                shift
                            fi
                            break
                            ;;
                    esac
                done
                ;;
            *) url="$arg" ;;
        esac
        case "$opt" in
            -o | --output) out="$val" ;;
            -w | --write-out) format="$val" ;;
            -H | --header) [[ "$val" != "@-" ]] || stdin_header=1 ;;
        esac
    done
    if [[ "$stdin_header" -eq 1 ]]; then
        cat >> "$HOME/.fake/curl_stdin"
    fi

    local n=1 rule="" match
    while [[ -d "$HOME/.fake/http/$n" ]]; do
        match="$(< "$HOME/.fake/http/$n/match")"
        if [[ "$url" == *"$match"* ]]; then
            rule="$HOME/.fake/http/$n"
        fi
        n=$((n + 1))
    done

    local status="000" rc=0
    if [[ -z "$rule" ]]; then
        rc=7
    else
        status="$(< "$rule/status")"
        if [[ "$fail" -eq 1 ]] && ((10#$status >= 400)); then
            rc=22
        elif [[ -n "$out" ]]; then
            cat "$rule/body" > "$out"
        else
            cat "$rule/body"
        fi
    fi
    if [[ -n "$format" ]]; then
        format="${format//'%{http_code}'/$status}"
        format="${format//'%{url_effective}'/$url}"
        printf '%b' "$format"
    fi
    return "$rc"
}

# --- Fixtures ----------------------------------------------------------------

_t_fx_data() {
    local dir="$1" name="$2"
    mkdir -p "$dir/db"
    printf '%s\n' '{"main":{"apiKey":"SEERRKEY","applicationUrl":""},"public":{"initialized":true},"network":{"trustProxy":false},"radarr":[],"sonarr":[],"tautulli":{}}' > "$dir/settings.json"
    printf '%s\n' "$name" > "$dir/db/db.sqlite3"
}

# The built app, its service and the Node it names. env.conf is left to the caller.
_t_fx_app() {
    mkdir -p "$HOME/seerr/dist" "$HOME/seerr/config/db" "$HOME/seerr/config/logs" \
        "$HOME/.config/systemd/user" "$HOME/.fake/bin"
    printf '// fake build\n' > "$HOME/seerr/dist/index.js"
    printf '%s\n' '{"commitTag":"v3.5.2"}' > "$HOME/seerr/committag.json"
    printf '%s\n' '{"engines":{"node":"^22.19.0"},"packageManager":"pnpm@10.24.0"}' > "$HOME/seerr/package.json"
    : > "$HOME/seerr/config/db/.gitkeep"
    : > "$HOME/seerr/config/logs/.gitkeep"
    # shellcheck disable=SC2016 # $1 belongs to the script being written
    printf '%s\n' '#!/bin/sh' 'if [ "$1" = "-v" ]; then echo v22.24.0; fi' 'exit 0' > "$HOME/.fake/bin/node"
    chmod +x "$HOME/.fake/bin/node"
    cat > "$HOME/.config/systemd/user/seerr.service" << EOF
[Unit]
Description=Seerr

[Service]
EnvironmentFile=$HOME/seerr/env.conf
Type=exec
Restart=on-failure
WorkingDirectory=$HOME/seerr
ExecStart=$HOME/.fake/bin/node dist/index.js

[Install]
WantedBy=default.target
EOF
}

fx_none() {
    :
}

fx_ours() {
    local mode="$1" host proxy=0 proxy_port="" base_path="" subnet_ip=""
    case "$mode" in
        proxy) host=127.0.0.1 proxy=1 proxy_port=5054 base_path="$OMBI_BASE_PATH" ;;
        standalone) host=10.0.0.5 subnet_ip=10.0.0.5 ;;
        *) printf 'fx_ours: unknown mode %s\n' "$mode"; exit 1 ;;
    esac
    _t_fx_app
    _t_fx_data "$HOME/.config/seerr" fx_ours
    printf '%s\n' PORT=12345 "CONFIG_DIRECTORY=$HOME/.config/seerr" "HOST=$host" > "$HOME/seerr/env.conf"
    cat > "$HOME/.config/seerr/install.conf" << EOF
# Seerr installer choices ledger (used by update/reinstall)
USE_OMBI_PROXY=${proxy}
AUTO_CONFIG_APPS=0
SEERR_PORT=12345
SEERR_HOST=${host}
PROXY_PORT=${proxy_port}
BASE_PATH=${base_path}
SUBNET_IP=${subnet_ip}
EOF
    if [[ "$proxy" -eq 1 ]]; then
        cat > "$HOME/.config/systemd/user/seerr-proxy.service" << EOF
[Unit]
Description=Seerr Subpath Proxy

[Service]
Environment=PROXY_PORT=5054
Environment=TARGET_PORT=12345
Environment=BASE_PATH=${OMBI_BASE_PATH}
ExecStart=$HOME/.fake/bin/node $HOME/seerr/proxy.mjs

[Install]
WantedBy=default.target
EOF
        mkdir -p "$HOME/.install"
        printf 'OMBIPORT=5054\n' > "$HOME/.install/.ombi.lock"
    fi
}

_t_fx_base_as() {
    _t_fx_app
    _t_fx_data "$HOME/seerr/config" "$1"
    mkdir -p "$HOME/.config/seerr"
    printf 'PORT=2725\n' > "$HOME/seerr/env.conf"
}

# An install made by the base script: its data is inside the app folder
fx_base() {
    _t_fx_base_as fx_base
}

# A base install that later had the proxy set up, leaving a second data set in ~/.config/seerr
fx_base_after_proxy() {
    _t_fx_base_as fx_base_after_proxy
    _t_fx_data "$HOME/.config/seerr" fx_base_after_proxy-second
    printf 'CONFIG_DIRECTORY=%s\n' "$HOME/.config/seerr" >> "$HOME/seerr/env.conf"
}

fx_data_only() {
    _t_fx_data "$HOME/.config/seerr" fx_data_only
}

# --- Assertions --------------------------------------------------------------

_t_die() {
    printf '  assertion failed: %s\n' "$1"
    exit 1
}

t_eq() {
    [[ "$1" == "$2" ]] || _t_die "${3:-values differ}: expected [$1], got [$2]"
}

t_file() {
    [[ -f "$1" ]] || _t_die "expected a file at $1"
}

t_nofile() {
    [[ ! -e "$1" ]] || _t_die "expected nothing at $1"
}

t_same() {
    cmp -s "$1" "$2" || _t_die "expected $1 and $2 to be the same"
}

t_contains() {
    [[ "$1" == *"$2"* ]] || _t_die "expected [$2] in [$1]"
}

t_called() {
    grep -Eq -- "$1" "$HOME/.fake/calls" 2>/dev/null || _t_die "expected a call matching $1"
}

# Print what was printed as a terminal shows it: without a row that was taken away again (the row
# that asks for a key, once a key came), without the colours and without a switch to the alternate
# screen, which prints nothing in a row.  stdin = what was printed
t_shown() {
    sed -z -e 's/[^\n]*\n\x1b\[1A\x1b\[2K//g' -e 's/\x1b\[[?0-9;]*[A-Za-z]//g'
}

# Fails unless every box in what was printed stands alone, with one blank row above it and one below
# it, and unless no two blank rows follow each other. Read as a terminal shows it. The Enter that
# ends an answer is not in what was printed: there the row of the question, which ends in a space,
# runs on into the blank row.  $1 = what was printed
t_boxes_stand_alone() {
    local row above="-" n=0 under_a_box=0
    while IFS= read -r row; do
        n=$((n + 1))
        [[ -n "$row" || -n "$above" ]] || _t_die "two blank rows, the second is row $n of [$1]"
        [[ "$row" != "  "$'\xe2\x95\xad'* || -z "$above" || "$above" == *"]: " || "$above" == *"] " ]] ||
            _t_die "a box sits tight under [$above]"
        [[ "$under_a_box" -eq 0 || -z "$row" ]] || _t_die "[$row] sits tight under a box"
        under_a_box=0
        [[ "$row" != "  "$'\xe2\x95\xb0'* ]] || under_a_box=1
        above="$row"
    done < <(printf '%s\n' "$1" | t_shown)
}

# Passes only when nothing was recorded or grep finds no match; a grep error is a failure
t_not_called() {
    [[ -e "$HOME/.fake/calls" ]] || return 0
    local rc=0
    grep -Eq -- "$1" "$HOME/.fake/calls" || rc=$?
    case "$rc" in
        1) return 0 ;;
        0) _t_die "unexpected call matching $1" ;;
        *) _t_die "grep failed with status $rc for pattern $1" ;;
    esac
}
