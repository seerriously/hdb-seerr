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
    export HOME="$T_TMP"
    # Every temporary file of a test lies in its sandbox and goes with it: what seerr.sh and the
    # programs it starts make with mktemp, or under ${TMPDIR:-/tmp}
    export TMPDIR="$HOME/.fake/tmp"

    unset XDG_CONFIG_HOME NVM_DIR
    # shellcheck disable=SC2034 # read by seerr.sh in place of /proc
    SEERR_PROC_ROOT="$HOME/.fake/proc"
    mkdir -p "$HOME/.fake/units" "$HOME/.fake/http" "$SEERR_PROC_ROOT" "$TMPDIR"
    # The kernel's lists of sockets can be read and hold no listener
    fake_listen_none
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
        builtin kill "$pid" 2>/dev/null || continue
        for ((i = 0; i < 60; i++)); do
            builtin kill -0 "$pid" 2>/dev/null || break
            command sleep 0.05
        done
        builtin kill -KILL "$pid" 2>/dev/null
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
    # The real one is run, as what the script asks of a process is real, and what it asks is
    # recorded: a test can say that nothing was sent a signal
    kill() { _t_record "kill $*"; builtin kill "$@"; }
    # The real one too. Its command line is recorded where seerr.sh calls it, and not where a test
    # does: what is on a command line can be read by every account of a host, so no secret may be
    # there. A filter of several lines is one line of the record.
    jq() {
        [[ "${BASH_SOURCE[1]:-}" != */seerr.sh ]] || _t_record "jq ${*//$'\n'/ }"
        command jq "$@"
    }
    ss() { _t_ss "$@"; }
    sqlite3() { _t_sqlite3 "$@"; }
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

# What this stand-in for systemctl does not do, so that no test is taken to show it: it reads no
# unit file, so a "Wants=" or "After=" starts and orders nothing; it never starts a unit again by
# itself, whatever "Restart=" says, and counts no start limit; and it does not look whether the
# program of "ExecStart=" is there, so a unit starts without its script. What a unit's text has
# systemd do is pinned by tests of that text alone.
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
        _t_system_ombi "$cmd" "$quiet" "${units[0]:-}" "$property" "$value"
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

# A media server of the host (plex, jellyfin or emby): its lock file and the state of its system-wide
# unit, which box and systemctl both answer from. An empty port leaves the lock file out, and an empty
# state leaves the unit unknown to both.
# $1 = app  $2 = the port in its lock file, "" for no lock file
# $3 = active | inactive | activating, "" for no unit  $4 = enabled | disabled
fake_media() {
    local app="$1" port="$2" active="${3:-}" enabled="${4:-disabled}"
    if [[ -n "$port" ]]; then
        mkdir -p "$HOME/.install"
        printf '%s\n' "$port" > "$HOME/.install/.$app.lock"
    fi
    if [[ -n "$active" ]]; then
        printf '%s %s\n' "$active" "$enabled" > "$HOME/.fake/media_$app"
    fi
}

# A Plex that the host confirms and whose settings hold the token of an account: once _media_detect
# has run, a sign-in with it is ready  $1 = the token
fake_plex_signed_in() {
    fake_media plex 9030 active enabled
    mkdir -p "$HOME/.plex/config"
    printf '<?xml version="1.0" encoding="utf-8"?>\n<Preferences MachineIdentifier="abc-123" PlexOnlineToken="%s" AcceptedEULA="1"/>\n' \
        "${1:-plextoken0123456789a}" > "$HOME/.plex/config/Preferences.xml"
}

# Set M_ACTIVE and M_ENABLED from what fake_media recorded. Status 1 for an app without a state.
_t_media_read() {
    M_ACTIVE="" M_ENABLED=""
    case "$1" in
        plex | jellyfin | emby) ;;
        *) return 1 ;;
    esac
    [[ -f "$HOME/.fake/media_$1" ]] || return 1
    read -r M_ACTIVE M_ENABLED < "$HOME/.fake/media_$1"
}

# systemd does not know the units of the media servers, as on a host that does not run them as
# <app>@<user>: systemctl says "inactive" of each and names its load state "not-found". box goes on
# answering from what fake_media recorded.
fake_media_units_unknown() {
    : > "$HOME/.fake/media_units_unknown"
}

# Every `sudo -n box status` prints nothing and fails, as where sudo wants a password
fake_box_silent() {
    : > "$HOME/.fake/box_silent"
}

# box prints the lines it prints on the host without a terminal around the status of a media server
fake_box_noise() {
    : > "$HOME/.fake/box_noise"
}

_t_system_ombi() {
    local cmd="$1" quiet="$2" unit="$3" property="${4:-}" value="${5:-0}" out=""
    _t_ombi_unit_read
    if [[ "$unit" == *"@$(whoami)" && ! -e "$HOME/.fake/media_units_unknown" ]] && _t_media_read "${unit%@*}"; then
        O_ACTIVE="$M_ACTIVE" O_ENABLED="$M_ENABLED"
    elif [[ "$unit" != "ombi@$(whoami)" ]]; then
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
        show)
            # systemd answers for a unit it does not know as well, and names it "not-found"
            if [[ "$property" == "LoadState" ]]; then
                out=loaded
                [[ "$O_ENABLED" != "missing" ]] || out=not-found
            fi
            if [[ "$value" -eq 1 ]]; then
                printf '%s\n' "$out"
            else
                printf '%s=%s\n' "$property" "$out"
            fi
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
    if [[ "${1:-}" == "box" && "${2:-}" == "status" && -e "$HOME/.fake/box_silent" ]]; then
        return 1
    fi
    if [[ "${1:-}" == "box" && "${2:-}" == "status" ]] && _t_media_read "${3:-}"; then
        _t_box_media_status "$3"
        return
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

# What `box status <app>` prints for a media server, from M_ACTIVE and M_ENABLED. Like box it exits 3
# for one that is not running.  $1 = app
_t_box_media_status() {
    local app="$1" state="inactive (dead)" noise=0
    # shellcheck disable=SC2016 # box prints the name of the variable, not what it holds
    local tput_line='tput: No value for $TERM and no -T specified'
    [[ ! -e "$HOME/.fake/box_noise" ]] || noise=1
    if [[ "$M_ACTIVE" == "active" ]]; then
        state="active (running) since Wed 2026-12-30 09:00:00 UTC; 3h ago"
    elif [[ "$M_ACTIVE" == "activating" ]]; then
        state="activating (auto-restart) (Result: exit-code) since Wed 2026-12-30 09:00:00 UTC; 2s ago"
    fi
    if [[ "$noise" -eq 1 ]]; then
        printf '%s\n' "$tput_line"
        printf "fold: invalid number of columns: ''\n"
        printf '* %s@%s.service - %s\n' "$app" "$(whoami)" "$app"
    fi
    printf '     Loaded: loaded (/etc/systemd/system/%s@.service; %s; vendor preset: enabled)\n' "$app" "$M_ENABLED"
    if [[ "$noise" -eq 1 ]]; then
        printf '%s\n' "$tput_line"
    fi
    printf '     Active: %s\n' "$state"
    if [[ "$noise" -eq 1 ]]; then
        printf '   Main PID: 4242 (%s)\n' "$app"
        printf "fold: invalid number of columns: ''\n"
    fi
    [[ "$M_ACTIVE" == "active" ]] || return 3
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

# The account that the listeners of another account belong to in these tests
T_OTHER_UID=65534

# A listener, as ss shows it and as the kernel's lists of sockets hold it (/proc/net/tcp and tcp6,
# which are files of the sandbox).
# $1 = port  $2 = process name, - for a listener ss shows no process of  $3 = pid
# $4 = the address it listens on, written as ss writes it (default 127.0.0.1)
# $5 = the account the kernel's lists name as its owner, or "unlisted" for a listener that they do
#      not hold. Without it: this account where ss shows a process, and another account
#      (T_OTHER_UID) where it shows none, as ss names a process only to the account that owns it.
fake_listen() {
    local uid="${5:-}" where at
    printf '%s %s %s %s\n' "$1" "$2" "${3:-1}" "${4:-127.0.0.1}" >> "$HOME/.fake/listen"
    if [[ -z "$uid" ]]; then
        uid="$(command id -u)"
        [[ "$2" != "-" ]] || uid="$T_OTHER_UID"
    fi
    [[ "$uid" != "unlisted" ]] || return 0
    where="$(_t_kernel_address "${4:-127.0.0.1}")" || return 0
    [[ -d "$SEERR_PROC_ROOT/net" ]] || return 0
    at="${where#* }"
    printf '%4d: %s:%04X %0*d:0000 0A 00000000:00000000 00:00000000 00000000 %5s        0 5000 1 0000000000000000 100 0 0 10 0\n' \
        0 "$at" "$1" "${#at}" 0 "$uid" >> "$SEERR_PROC_ROOT/net/${where%% *}"
}

# No listener at all: ss shows none, and the kernel's lists can be read and hold none
fake_listen_none() {
    rm -f "$HOME/.fake/listen"
    mkdir -p "$SEERR_PROC_ROOT/net"
    printf '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n' \
        > "$SEERR_PROC_ROOT/net/tcp"
    printf '  sl  local_address                         remote_address                        st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n' \
        > "$SEERR_PROC_ROOT/net/tcp6"
}

# The kernel's lists of sockets cannot be read: what ss shows is left as it is
fake_socket_lists_unreadable() {
    rm -rf "$SEERR_PROC_ROOT/net"
}

# Print the list that holds a listener on an address and the address as the kernel prints it there:
# "tcp <8 digits>" or "tcp6 <32 digits>", an IPv4 address back to front, as on x86. Status 1 for an
# address that is not written in one of the ways the tests use.  $1 = the address as ss writes it
_t_kernel_address() {
    local address="${1%%\%*}" a b c d
    address="${address//[\[\]]/}"
    case "$address" in
        '*' | '::') printf 'tcp6 %032d\n' 0 ;;
        '::1') printf 'tcp6 %024d01000000\n' 0 ;;
        ::ffff:*.*.*.*)
            IFS=. read -r a b c d <<< "${address#::ffff:}"
            printf 'tcp6 0000000000000000FFFF0000%02X%02X%02X%02X\n' "$d" "$c" "$b" "$a"
            ;;
        *.*.*.*)
            IFS=. read -r a b c d <<< "$address"
            printf 'tcp %02X%02X%02X%02X\n' "$d" "$c" "$b" "$a"
            ;;
        *) return 1 ;;
    esac
}

_t_ss() {
    _t_record "ss $*"
    local port name pid address
    [[ -f "$HOME/.fake/listen" ]] || return 0
    while read -r port name pid address; do
        address="${address:-127.0.0.1}"
        if [[ "$name" == "-" ]]; then
            printf 'LISTEN 0 511 %s:%s 0.0.0.0:*\n' "$address" "$port"
        else
            printf 'LISTEN 0 511 %s:%s 0.0.0.0:* users:(("%s",pid=%s,fd=3))\n' "$address" "$port" "$name" "$pid"
        fi
    done < "$HOME/.fake/listen"
}

# What ss shows once fake_seerr_listens was called: the listeners of fake_listen, and this user's
# Seerr on the port in its env.conf, while its unit runs, as the process that systemd names for the
# unit. A test that stands in for ss itself calls this to keep Seerr among the listeners.
_t_ss_with_seerr() {
    local port=""
    _t_ss "$@"
    _t_unit_read seerr || return 0
    [[ "$U_ACTIVE" == "active" ]] || return 0
    port="$(grep -m1 -oP '^PORT=\K[0-9]+' "$HOME/seerr/env.conf" 2>/dev/null)" || return 0
    printf 'LISTEN 0 511 *:%s *:* users:(("node",pid=%s,fd=21))\n' "$port" "$U_PID"
}

# From here on ss also shows this user's Seerr, beside the listeners of fake_listen. Seerr's word on
# its setup is taken, and a sign-in is sent, only while it is the program on its port.
# shellcheck disable=SC2329 # ss is called by seerr.sh
fake_seerr_listens() {
    ss() { _t_ss_with_seerr "$@"; }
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

# --- sqlite3 -----------------------------------------------------------------

# What the sqlite3 program answers when it is asked how many users Seerr's database has. Until this
# is called it answers as it does of a file that is no database, which the databases of the fixtures
# are: with an error. An answer for one database counts before the answer for all of them, and of
# those the last one given.  $1 = the number of users, or "error"  $2 = text in the name of the
# database this is the answer for (default: every database without an answer of its own)
fake_seerr_users() {
    if [[ -n "${2:-}" ]]; then
        printf '%s\t%s\n' "$2" "$1" >> "$HOME/.fake/seerr_users_of"
    else
        printf '%s\n' "$1" > "$HOME/.fake/seerr_users"
    fi
}

# The host has no sqlite3 program, also where the machine of the tests has one
# shellcheck disable=SC2329 # command is called by seerr.sh
fake_no_sqlite3() {
    command() {
        [[ "${1:-} ${2:-}" != "-v sqlite3" ]] || return 1
        builtin command "$@"
    }
}

# It answers one question, the one Seerr's users are counted with, and fails for any other
_t_sqlite3() {
    _t_record "sqlite3 $*"
    local users="" text answer database=""
    (($# < 2)) || database="${*: -2:1}"
    [[ ! -f "$HOME/.fake/seerr_users" ]] || users="$(< "$HOME/.fake/seerr_users")"
    if [[ -f "$HOME/.fake/seerr_users_of" ]]; then
        while IFS=$'\t' read -r text answer; do
            [[ "$database" != *"$text"* ]] || users="$answer"
        done < "$HOME/.fake/seerr_users_of"
    fi
    if [[ "${!#}" != 'select count(*) from "user"' || ! "$users" =~ ^[0-9]+$ ]]; then
        printf 'Error: in prepare, file is not a database (26)\n' >&2
        return 1
    fi
    printf '%s\n' "$users"
}

# --- curl --------------------------------------------------------------------

# An address that answers, whoever listens there: for what is not this user's Seerr or proxy, and
# for a test of one request. The last rule whose text is in the address counts. For the Seerr and
# the proxy of an action that is run whole, see fake_seerr_answers and fake_proxy_answers.
# $1 = text in the address. Behind "GET ", "POST ", "PUT " or "DELETE " it counts for requests of
#      that method only, and with "$" at its end the address has to end with it.
# $2 = status, 000 for no answer  $3 = body; for a redirect (301, 302, 303, 307, 308) the address it
#      sends to, which curl gives as %{redirect_url}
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

# The rule made last stands for a program of this user, and answers only where that program listens
# $1 = seerr | proxy
_t_http_stands_for() {
    local n=1
    [[ -d "$HOME/.fake/http/1" ]] || _t_die "there is no rule yet"
    while [[ -d "$HOME/.fake/http/$((n + 1))" ]]; do
        n=$((n + 1))
    done
    printf '%s' "$1" > "$HOME/.fake/http/$n/stands_for"
}

# An address at which this user's Seerr answers: a rule as fake_http makes it, which answers only
# where that Seerr listens. That is while its unit runs, on the port its process was started with,
# and at the address it was given, or at every address when it was given none: what the fake
# systemctl wrote into the environment of the process from env.conf as it started the unit, or what
# fake_proc_env says of it. For a unit that a fixture declared running without either, it is what
# env.conf says now. A request to another port or address gets no answer from this rule, as on a
# host: a unit, a check or a link with the wrong port does not end well.
# $1, $2, $3 as fake_http
fake_seerr_answers() {
    fake_http "$@"
    _t_http_stands_for seerr
}

# The same for the subpath proxy: the rule answers only while the proxy's unit runs, on the port its
# unit names (PROXY_PORT), at 127.0.0.1 and at the address the unit has it listen on beside that
# (LISTEN_HOST), and only while the address the unit sends to (TARGET_HOST, TARGET_PORT) is one at
# which this user's Seerr listens. Without that the real proxy has nothing of Seerr's to pass on.
# $1, $2, $3 as fake_http
fake_proxy_answers() {
    fake_http "$@"
    _t_http_stands_for proxy
}

# Print the value a unit file gives a variable in an Environment= line  $1 = unit file  $2 = name
_t_unit_env() {
    grep -m1 -oP "^Environment=$2=\\K.*" "$1" 2>/dev/null
}

# True when this user's Seerr listens at an address  $1 = host  $2 = port
_t_seerr_listens_at() {
    local host="$1" port="$2" at_port="" at_host="" line environ
    _t_unit_read seerr || return 1
    [[ "$U_ACTIVE" == "active" ]] || return 1
    environ="$SEERR_PROC_ROOT/$U_PID/environ"
    if [[ -f "$environ" ]]; then
        while IFS= read -r -d '' line; do
            case "$line" in
                PORT=*) at_port="${line#PORT=}" ;;
                HOST=*) at_host="${line#HOST=}" ;;
            esac
        done < "$environ"
    else
        at_port="$(grep -m1 -oP '^PORT=\K[0-9]+' "$HOME/seerr/env.conf" 2>/dev/null)"
        at_host="$(grep -m1 -oP '^HOST=\K\S+' "$HOME/seerr/env.conf" 2>/dev/null)"
    fi
    [[ "$port" == "${at_port:-5055}" ]] || return 1
    [[ -z "$at_host" || "$at_host" == "0.0.0.0" || "$at_host" == "::" || "$host" == "$at_host" ]]
}

# True when this user's proxy listens at an address and has a Seerr to send to  $1 = host  $2 = port
_t_proxy_listens_at() {
    local host="$1" port="$2" unit="$HOME/.config/systemd/user/seerr-proxy.service"
    local at_port listen target_host target_port
    _t_unit_read seerr-proxy || return 1
    [[ "$U_ACTIVE" == "active" && -f "$unit" ]] || return 1
    at_port="$(_t_unit_env "$unit" PROXY_PORT)"
    listen="$(_t_unit_env "$unit" LISTEN_HOST)"
    target_host="$(_t_unit_env "$unit" TARGET_HOST)"
    target_port="$(_t_unit_env "$unit" TARGET_PORT)"
    [[ "$port" == "${at_port:-5054}" ]] || return 1
    [[ "$host" == "127.0.0.1" || ( -n "$listen" && "$host" == "$listen" ) ]] || return 1
    _t_seerr_listens_at "${target_host:-127.0.0.1}" "${target_port:-5055}"
}

# True when the program a rule stands for listens where a request goes. An address without a port
# is not one of theirs.  $1 = seerr | proxy  $2 = the address asked
_t_listens_at() {
    local host port
    [[ "$2" =~ ^http://(\[[^]]+\]|[^/:]+):([0-9]+)(/|$) ]] || return 1
    host="${BASH_REMATCH[1]}" port="${BASH_REMATCH[2]}"
    host="${host#[}"
    host="${host%]}"
    case "$1" in
        seerr) _t_seerr_listens_at "$host" "$port" ;;
        proxy) _t_proxy_listens_at "$host" "$port" ;;
        *) _t_die "a rule stands for [$1]" ;;
    esac
}

# One more reply of the rule made last, for the replies of a sequence: the first request the rule
# answers gets its first reply, the next request the next one, and the last reply stays.
# $1 = status  $2 = body
fake_http_then() {
    local n=1 k=1
    [[ -d "$HOME/.fake/http/1" ]] || _t_die "fake_http_then needs a rule"
    while [[ -d "$HOME/.fake/http/$((n + 1))" ]]; do
        n=$((n + 1))
    done
    while [[ -d "$HOME/.fake/http/$n/then/$k" ]]; do
        k=$((k + 1))
    done
    mkdir -p "$HOME/.fake/http/$n/then/$k"
    printf '%s' "$1" > "$HOME/.fake/http/$n/then/$k/status"
    printf '%s' "$2" > "$HOME/.fake/http/$n/then/$k/body"
}

# Seerr's setup is complete: Seerr says so from here on, and has written it into its settings, which
# it makes as the real one does when it has none
fake_seerr_set_up() {
    local file="$HOME/.config/seerr/settings.json"
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":true,"mediaServerType":1}'
    mkdir -p "${file%/*}" "$HOME/.fake"
    [[ -f "$file" ]] ||
        printf '%s\n' '{"main":{"apiKey":"SEERRKEY","applicationUrl":""},"public":{"initialized":false},"network":{"trustProxy":false},"radarr":[],"sonarr":[],"tautulli":{}}' > "$file"
    jq '.public.initialized = true | .main.mediaServerType = 1' "$file" > "$HOME/.fake/settings.new" &&
        mv "$HOME/.fake/settings.new" "$file"
}

# A Seerr that is not set up and takes a first sign-in with Plex: every request of one is answered,
# with two libraries, and the request that completes the setup does what fake_seerr_set_up says.
# Whatever stands in for curl by now is kept and asked first.
# shellcheck disable=SC2329 # curl is called by seerr.sh
fake_seerr_first_signin() {
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
    fake_http 'POST /api/v1/auth/plex$' 200 '{"id":1,"permissions":2,"userType":1,"displayName":"someone"}'
    fake_http 'POST /api/v1/settings/plex$' 200 '{"name":"Home","machineId":"abc123","ip":"127.0.0.1","port":9030,"useSsl":false,"libraries":[]}'
    fake_http 'POST /api/v1/settings/plex/library/sync$' 200 \
        '[{"id":"1","name":"Movies","enabled":false,"type":"movie"},{"id":"2","name":"TV Shows","enabled":false,"type":"show"}]'
    fake_http 'PUT /api/v1/settings/plex/library/' 200 '{"id":"1","name":"Movies","enabled":true,"type":"movie"}'
    fake_http 'POST /api/v1/settings/plex/sync$' 200 '{"running":true,"progress":0,"total":2,"libraries":[]}'
    fake_http 'POST /api/v1/settings/initialize$' 200 '{"initialized":true}'
    fake_http 'POST /api/v1/auth/logout$' 200 '{"status":"ok"}'
    eval "_t_curl_before_signin() $(declare -f curl | tail -n +2)"
    curl() {
        local rc=0
        _t_curl_before_signin "$@" || rc=$?
        [[ "${!#}" != */api/v1/settings/initialize ]] || fake_seerr_set_up
        return "$rc"
    }
}

# The session that the fake curl writes into a cookie jar: a secret, like the real one
T_SESSION="s%3Afake-session-0a1b2c3d"

# Print the requests whose body curl read from standard input, in the order they were made, as one
# "<method> <address>" a line
t_sent() {
    local n=1
    while [[ -d "$HOME/.fake/sent/$n" ]]; do
        printf '%s %s\n' "$(< "$HOME/.fake/sent/$n/method")" "$(< "$HOME/.fake/sent/$n/url")"
        n=$((n + 1))
    done
}

# Print the body of one of those requests, as curl was given it  $1 = which, from 1
t_sent_body() {
    [[ -f "$HOME/.fake/sent/$1/body" ]] || _t_die "there is no request $1"
    cat "$HOME/.fake/sent/$1/body"
}

# Print, on one line, the names of the variables in the environment of the command that runs now
# which can hold a secret of the sign-in: JQ_... and MEDIA_... A program that is started is given
# all of them, and whoever may read its environment reads them there.
_t_secret_env() {
    local name secret_names=""
    for name in $(compgen -e); do
        [[ "$name" != JQ_* && "$name" != MEDIA_* ]] || secret_names+="${secret_names:+ }$name"
    done
    printf '%s\n' "$secret_names"
}

_t_curl() {
    _t_record "curl $*"
    local url="" out="" format="" fail=0 follow=0 stdin_header=0 stdin_data=0 method="GET" jar=""
    local arg opt val cluster
    # What curl was given in its environment that it must never have, as "curl:<names>" in
    # $HOME/.fake/env. Nothing is written for a call without one.
    val="$(_t_secret_env)"
    [[ -z "$val" ]] || printf 'curl:%s\n' "$val" >> "$HOME/.fake/env"
    while (($# > 0)); do
        arg="$1"
        shift
        opt="" val=""
        case "$arg" in
            --fail) fail=1 ;;
            --location) follow=1 ;;
            --output | --write-out | --header | --max-time | --connect-timeout | --noproxy | --proto | --proto-redir | \
            --data | --data-raw | --data-binary | --request | --retry | --retry-delay | --user-agent | \
            --cookie | --cookie-jar)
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
                        -L) follow=1 ;;
                        -o | -w | -H | -X | -d | -m | -u | -A | -b | -c)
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
            -X | --request) method="$val" ;;
            -d | --data | --data-raw | --data-binary) [[ "$val" != "@-" ]] || stdin_data=1 ;;
            -c | --cookie-jar) jar="$val" ;;
        esac
    done
    if [[ "$stdin_header" -eq 1 ]]; then
        cat >> "$HOME/.fake/curl_stdin"
    fi
    # A body read from standard input is kept in a file of its own for each request
    if [[ "$stdin_data" -eq 1 ]]; then
        local sent=1
        while [[ -d "$HOME/.fake/sent/$sent" ]]; do
            sent=$((sent + 1))
        done
        mkdir -p "$HOME/.fake/sent/$sent"
        printf '%s' "$method" > "$HOME/.fake/sent/$sent/method"
        printf '%s' "$url" > "$HOME/.fake/sent/$sent/url"
        cat > "$HOME/.fake/sent/$sent/body"
    fi

    local n rule match turn hops=0 status rc=0
    while :; do
        n=1 rule=""
        while [[ -d "$HOME/.fake/http/$n" ]]; do
            match="$(< "$HOME/.fake/http/$n/match")"
            n=$((n + 1))
            if [[ "$match" =~ ^(GET|POST|PUT|DELETE)\ (.*)$ ]]; then
                [[ "${BASH_REMATCH[1]}" == "$method" ]] || continue
                match="${BASH_REMATCH[2]}"
            fi
            if [[ "$match" == *'$' ]]; then
                [[ "$url" == *"${match%?}" ]] || continue
            elif [[ "$url" != *"$match"* ]]; then
                continue
            fi
            # A rule that stands for Seerr or the proxy answers only where that one listens
            if [[ -f "$HOME/.fake/http/$((n - 1))/stands_for" ]]; then
                _t_listens_at "$(< "$HOME/.fake/http/$((n - 1))/stands_for")" "$url" || continue
            fi
            rule="$HOME/.fake/http/$((n - 1))"
        done
        # A rule with more replies than one gives them in turn
        if [[ -n "$rule" && -d "$rule/then" ]]; then
            turn=0
            [[ ! -f "$rule/turn" ]] || turn="$(< "$rule/turn")"
            printf '%s' "$((turn + 1))" > "$rule/turn"
            while ((turn > 0)) && [[ ! -d "$rule/then/$turn" ]]; do
                turn=$((turn - 1))
            done
            ((turn == 0)) || rule="$rule/then/$turn"
        fi
        status="000"
        [[ -z "$rule" ]] || status="$(< "$rule/status")"
        # Told to follow redirects (-L), curl asks the address a redirect names next, and repeats to
        # it the headers it was given, a key among them. That request is recorded as one of its own,
        # and its answer is the answer.
        [[ "$follow" -eq 1 && "$status" == 30[12378] && "$hops" -lt 5 ]] || break
        url="$(< "$rule/body")"
        hops=$((hops + 1))
        _t_record "curl followed a redirect to $url"
    done

    if [[ "$status" == "000" ]]; then
        rule="" rc=7
    else
        # An answer comes with the session, as Seerr's does
        [[ -z "$jar" ]] || printf 'host.test\tFALSE\t/\tFALSE\t0\tconnect.sid\t%s\n' "$T_SESSION" > "$jar"
        if [[ "$fail" -eq 1 ]] && ((10#$status >= 400)); then
            rc=22
        elif [[ -n "$out" ]]; then
            cat "$rule/body" > "$out"
        else
            cat "$rule/body"
        fi
    fi
    if [[ -n "$format" ]]; then
        # A rule whose status is a redirect holds the address it sends to as its body
        local redirect=""
        if [[ -n "$rule" && "$status" == 30[12378] ]]; then
            redirect="$(< "$rule/body")"
        fi
        format="${format//'%{redirect_url}'/$redirect}"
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
    # The Node the unit names is a file, which the script runs by its path: it records each run as
    # the function node does, so that a test can say that Node was not run
    # shellcheck disable=SC2016 # the variables belong to the script being written
    printf '%s\n' '#!/bin/sh' 'echo "node $*" >> "$HOME/.fake/calls"' 'if [ "$1" = "-v" ]; then echo v22.24.0; fi' 'exit 0' > "$HOME/.fake/bin/node"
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

# Fails unless the [Service] section of a user unit holds the setting once, with this value
# $1 = unit name without .service  $2 = the setting  $3 = its value
t_unit_setting() {
    t_eq "$2=$3" "$(sed -n '/^\[Service\]$/,/^\[Install\]$/p' "$HOME/.config/systemd/user/$1.service" | grep "^$2=")" \
        "$2 in $1.service"
}

# Fails unless the [Unit] section of a user unit, where systemd reads them, holds these limits on
# its starts once each, and its [Service] section none  $1 = unit name without .service
# $2 = the seconds counted over  $3 = the starts allowed in them
t_unit_start_limit() {
    local file="$HOME/.config/systemd/user/$1.service"
    t_eq "StartLimitIntervalSec=$2 StartLimitBurst=$3" \
        "$(sed -n '/^\[Unit\]$/,/^\[Service\]$/p' "$file" | grep '^StartLimit' | paste -sd' ')" "the start limit of $1.service"
    t_eq "" "$(sed -n '/^\[Service\]$/,$p' "$file" | grep '^StartLimit' || true)" "a start limit outside [Unit] in $1.service"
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
