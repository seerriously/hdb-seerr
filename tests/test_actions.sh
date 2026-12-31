#!/bin/bash
# Install and Reinstall / Update run as one change: an existing install keeps its data and its port,
# data in the app folder is carried over before the build, and a new version that does not start is
# undone together with its database.
# shellcheck source=tests/lib.sh
# shellcheck disable=SC2317,SC2329 # tests and their stubs are called by tests/run.sh and seerr.sh
# shellcheck disable=SC2034 # the variables the stubs set are read by seerr.sh

# The download, Node and the build are replaced. The build moves the app folder aside and leaves a
# new one with nothing of the old in it, as the real one does.
s_actions() {
    T_NODE="$HOME/.fake/node22/bin/node"
    mkdir -p "${T_NODE%/*}"
    # A Node that makes the settings.json Seerr would make
    # shellcheck disable=SC2016 # the variables belong to the script being written
    printf '%s\n' '#!/bin/sh' 'if [ "$1" = "-v" ]; then echo v22.24.0; fi' \
        'case "$2" in *getSettings*)' \
        '  [ -f "$CONFIG_DIRECTORY/settings.json" ] ||' \
        '    echo "{\"main\":{\"applicationUrl\":\"\"},\"network\":{\"trustProxy\":false}}" > "$CONFIG_DIRECTORY/settings.json" ;;' \
        'esac' 'exit 0' > "$T_NODE"
    chmod +x "$T_NODE"
    _release_fetch() { _t_record "release fetch"; REL_TAG=v9.9.9; REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0; }
    _deps() { SEERR_NODE_BIN="$T_NODE"; }
    _seerr_build() {
        _t_record "build"
        _build_make_way
        mkdir -p "$SEERR_DIR/dist" "$SEERR_DIR/config/db" "$SEERR_DIR/config/logs"
        echo '{"commitTag":"v9.9.9"}' > "$SEERR_DIR/committag.json"
        rm -f "$BUILD_FLAG"
    }
    _resolve_subnet_ip() { SUBNET_IP=10.0.0.5; }
    # Seerr answers where it listens, and nowhere else: a unit, a check or a proxy with another port
    # or address gets no answer, and the action does not end in "Ready"
    fake_seerr_answers /api/v1/status 200 '{"version":"9.9.9"}'
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
    # While its unit runs, Seerr is the program on its port: only then is its word on its setup taken
    fake_seerr_listens
}

# The same at a terminal, where turning Ombi off is accepted, with Ombi's route in place and the
# proxy answering
s_proxy() {
    s_actions
    _can_ask() { return 0; }
    _confirm_ombi_disable() { _t_record "confirm ombi"; }
    _ensure_ombi_route() {
        _t_record "ombi route"
        mkdir -p "$HOME/.install"; echo 'OMBIPORT=5054' > "$HOME/.install/.ombi.lock"
    }
    s_proxy_answers
}
# The proxy answers at the path of the route, where its unit has it listen and while it has a Seerr
# to send to. The host's web server sends the public address there.
s_proxy_answers() {
    fake_proxy_answers "$OMBI_BASE_PATH/api/v1/status" 200 '{"version":"9.9.9"}'
    fake_http "https://host.test$OMBI_BASE_PATH/api/v1/status" 200 '{"version":"9.9.9"}'
}

# At a terminal, with Ombi installed, enabled and running. Nothing of Ombi is replaced: the action
# really turns it off.
s_ombi_on() {
    s_actions
    _can_ask() { return 0; }
    _confirm_ombi_disable() { _t_record "confirm ombi"; }
    mkdir -p "$HOME/.install"; echo 'OMBIPORT=5054' > "$HOME/.install/.ombi.lock"
    fake_ombi_unit active enabled; fake_ombi 1
    s_proxy_answers
}

_t_running_base() {
    fx_base; fake_unit seerr.service active enabled 4242 0; fake_proc_env 4242 PORT=2725
}
_t_running_ours() {
    fx_ours "${1:-standalone}"; fake_unit seerr.service active enabled 4242 0
}
_t_sum() {
    cksum < "$1"
}
# Every file of the app folder and the units, with its checksum
_t_app_tree() {
    (cd "$HOME" && find seerr .config/systemd -type f | sort | xargs cksum)
}
_t_ledger() {
    grep -c "^$1\$" "$HOME/.config/seerr/install.conf"
}
_t_no_backup_and_nothing_stopped() {
    t_eq "" "$(_backup_list)"; t_not_called '^systemctl --user (stop|restart|disable)'; t_not_called '^build'
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}
# Copies of settings.json under names a user gives them, made now: they are newer than any backup
T_USER_COPIES=(settings.json.backup settings.json.bak123 settings.work.mine)
_t_user_copies() {
    local name
    for name in "${T_USER_COPIES[@]}"; do echo MINE > "$HOME/.config/seerr/$name"; done
}
_t_user_copies_are_kept() {
    local name
    for name in "${T_USER_COPIES[@]}"; do t_eq "MINE" "$(cat "$HOME/.config/seerr/$name" 2>&1)" "$name"; done
}

# --- The parts --------------------------------------------------------------

test_port_free_is_true_only_for_a_port_nobody_holds() {
    _port_free 12345; t_eq 0 "$?"
    fake_listen 12345 qbittorrent; _port_free 12345; t_eq 1 "$?"
    fake_listen 12346 -; _port_free 12346; t_eq 1 "$?"             # held by another account
    ss() { return 1; }
    _port_free 12347; t_eq 1 "$?"                                  # the ports cannot be read
    _port_free ''; t_eq 1 "$?"
}
test_service_writes_and_starts_without_waiting() {
    fx_ours standalone; SEERR_NODE_BIN="$HOME/.fake/bin/node"; echo 'LOG_LEVEL=debug' >> "$HOME/seerr/env.conf"
    _service 12399 10.0.0.9 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "12399 10.0.0.9 debug" "$(_env_conf_get PORT) $(_env_conf_get HOST) $(_env_conf_get LOG_LEVEL)"
    t_eq "active enabled" "$(systemctl --user is-active seerr) $(systemctl --user is-enabled seerr)"
    t_file "$HOME/.install/.seerr.lock"; t_contains "$(cat "$HOME/.config/systemd/user/seerr.service")" "Type=exec"
    t_not_called '^curl'; t_eq "" "$(grep Ready "$HOME/out" || true)"
    _called_in_order '^systemctl --user daemon-reload' '^systemctl --user restart seerr'
}
_called_in_order() {
    local first second
    first="$(grep -nE -m1 -- "$1" "$HOME/.fake/calls" | cut -d: -f1)"
    second="$(grep -nE -m1 -- "$2" "$HOME/.fake/calls" | cut -d: -f1)"
    if [[ -z "$first" || -z "$second" ]] || ((first >= second)); then
        _t_die "expected $1 before $2"
    fi
}
test_service_returns_1_instead_of_ending_the_run() {
    fx_ours standalone; SEERR_NODE_BIN="$HOME/.fake/bin/node"
    local failing
    for failing in "restart seerr" "daemon-reload"; do
        T_FAILING="$failing"
        systemctl() { [[ "$*" != "--user $T_FAILING" ]] || return 1; t_systemctl "$@"; }
        _service 12345 "" > "$HOME/out" 2>&1; t_eq 1 "$?" "$failing"
    done
    _t_fakes
    printf 'EXTRA=one \\\n' >> "$HOME/seerr/env.conf"; rm -f "$HOME/.fake/calls"
    _service 12345 "" > "$HOME/out" 2>&1; t_eq 1 "$?"; t_not_called '^systemctl --user restart'
}
test_service_says_when_its_lock_file_cannot_be_written() {
    fx_ours standalone; SEERR_NODE_BIN="$HOME/.fake/bin/node"
    # shellcheck disable=SC2329 # called by seerr.sh
    touch() { return 1; }
    _service 12345 "" > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Could not write $HOME/.install/.seerr.lock"
}
test_print_ready_names_the_address() {
    fx_ours standalone
    t_contains "$(_print_ready 0)" "http://10.0.0.5:12345"
    _env_conf_set 12345 "" ; t_contains "$(_print_ready 0)" "http://host.test:12345"
    t_contains "$(_print_ready 1)" "https://host.test$OMBI_BASE_PATH"
}
test_proxy_write_writes_the_files_and_starts_nothing() {
    fx_ours standalone
    _proxy_write 5054 12345 /usr/bin/node > "$HOME/out" 2>&1; t_eq 0 "$?"
    local unit; unit="$(cat "$HOME/.config/systemd/user/seerr-proxy.service")"
    t_contains "$unit" "Environment=PROXY_PORT=5054"; t_contains "$unit" "Environment=TARGET_PORT=12345"
    t_contains "$unit" "Environment=BASE_PATH=$OMBI_BASE_PATH"; t_contains "$unit" "ExecStart=/usr/bin/node $HOME/seerr/proxy.mjs"
    t_contains "$(cat "$HOME/seerr/proxy.mjs")" "TARGET_PORT"
    t_called '^systemctl --user daemon-reload'; t_not_called ' (start|restart|enable|stop)( |$)'
    _proxy_write "" 12345 /usr/bin/node > /dev/null 2>&1; t_eq 1 "$?"
    _proxy_write 5054 12345 "" > /dev/null 2>&1; t_eq 1 "$?"
}
# The proxy is told which files say that the script is changing the install: the record of a change
# in progress, the word of a build that is not finished, and the record of what was stopped for the
# backup, which is there from before Seerr is stopped until the record of the change takes over.
# While one of them is there and Seerr does not answer, it says that Seerr is being updated.
test_proxy_write_names_the_files_that_say_a_change_is_in_progress() {
    fx_ours standalone
    _proxy_write 5054 12345 /usr/bin/node > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/.config/systemd/user/seerr-proxy.service")" \
        "$(printf '\nEnvironment=CHANGE_FILES=%s:%s:%s\n' "$MARKER_FILE" "$BUILD_FLAG" "$STOPPED_FILE")"
}
# From the moment Seerr is stopped for the backup of a change until the change is over, one of the
# files that the proxy is told of is there at every step. And once the change is over, with Seerr
# back, none is: a Seerr that is down later is not said to be in the middle of an update.
test_one_of_the_files_the_proxy_is_told_of_is_there_for_as_long_as_seerr_is_stopped_for_a_change() {
    s_actions; _t_running_behind_the_proxy
    # The unit as this script writes it, which the proxy that runs was started from
    _proxy_write 5054 12345 /usr/bin/node > /dev/null 2>&1; t_eq 0 "$?"
    local named file
    local -a files
    named="$(sed -n 's/^Environment=CHANGE_FILES=//p' "$HOME/.config/systemd/user/seerr-proxy.service")"
    IFS=: read -r -a files <<< "$named"
    t_eq 3 "${#files[@]}" "$named"
    # Each step that runs while Seerr is stopped writes down whether one of the files is there
    _t_note() {
        local file found=NO
        [[ "$(systemctl --user is-active seerr)" != "active" ]] || return 0
        for file in "${files[@]}"; do [[ ! -e $file ]] || found=yes; done
        echo "$1 $found" >> "$HOME/steps"
    }
    eval "$(declare -f _backup_create | sed '1s/.*/_t_backup_create()/')"
    _backup_create() { _t_note backup; _t_backup_create "$@"; }
    eval "$(declare -f _marker_write | sed '1s/.*/_t_marker_write()/')"
    _marker_write() { _t_marker_write "$@"; local rc=$?; _t_note "marker $1"; return "$rc"; }
    eval "$(declare -f _seerr_build | sed '1s/.*/_t_seerr_build()/')"
    _seerr_build() { _t_note build; _t_seerr_build; }
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(cat "$HOME/out")"
    t_contains "$(cat "$HOME/steps")" "backup yes"; t_contains "$(cat "$HOME/steps")" "build yes"
    t_eq "" "$(grep ' NO$' "$HOME/steps")" "$(cat "$HOME/steps")"
    # The change is over and Seerr is back: none of them is left
    t_eq "active" "$(systemctl --user is-active seerr)"
    for file in "${files[@]}"; do t_nofile "$file"; done
}

# Seerr writes settings.json anew with whatever mode its umask leaves, and what a service makes it
# makes with the umask of its unit: with the one systemd gives it, others on the host could read the
# API keys in that file.
test_both_units_keep_what_their_service_writes_private() {
    fx_ours standalone; SEERR_NODE_BIN="$HOME/.fake/bin/node"
    _service 12399 10.0.0.9 > /dev/null 2>&1; t_eq 0 "$?"
    _proxy_write 5054 12399 /usr/bin/node > /dev/null 2>&1; t_eq 0 "$?"
    t_unit_setting seerr UMask 0077; t_unit_setting seerr-proxy UMask 0077
}
# systemd starts a service that failed again after a tenth of a second unless told otherwise: a Seerr
# that dies a few seconds into each start would be started without a pause, for good. The proxy
# waits one second only: while it is down, its port is free for another account of the host.
test_both_units_wait_before_they_start_a_service_that_failed_again() {
    fx_ours standalone; SEERR_NODE_BIN="$HOME/.fake/bin/node"
    _service 12399 10.0.0.9 > /dev/null 2>&1; t_eq 0 "$?"
    _proxy_write 5054 12399 /usr/bin/node > /dev/null 2>&1; t_eq 0 "$?"
    t_unit_setting seerr Restart on-failure; t_unit_setting seerr-proxy Restart on-failure
    t_unit_setting seerr RestartSec 5; t_unit_setting seerr-proxy RestartSec 1
}
# With a pause between two starts, systemd's own limit of five starts in ten seconds is never met,
# and a service that fails at every start would be started for ever, each time with its error in the
# log. Each unit names a limit that its pause can meet: such a service ends as "failed".
test_both_units_give_up_on_a_service_that_fails_at_every_start() {
    fx_ours standalone; SEERR_NODE_BIN="$HOME/.fake/bin/node"
    _service 12399 10.0.0.9 > /dev/null 2>&1; t_eq 0 "$?"
    _proxy_write 5054 12399 /usr/bin/node > /dev/null 2>&1; t_eq 0 "$?"
    t_unit_start_limit seerr 60 5; t_unit_start_limit seerr-proxy 30 5
}
# systemd counts every start of a unit, one by this script or by hand as well, and refuses a start
# once there were more than the unit allows in its time. So this script puts the count back
# (reset-failed) before each start of its own: read from the script, for every line that starts or
# restarts a unit.
test_every_start_of_a_unit_puts_its_count_of_starts_back_first() {
    local file="$T_ROOT/seerr.sh" n from missing="" starts=0
    while IFS=: read -r n _; do
        starts=$((starts + 1)); from=$((n > 15 ? n - 15 : 1))
        sed -n "${from},${n}p" "$file" | grep -q 'systemctl --user reset-failed' || missing+="$n "
    done < <(grep -nE '^[[:space:]]*(if ! )?systemctl --user (start|restart) ' "$file")
    ((starts >= 12)) || _t_die "only $starts lines that start a unit were found"
    t_eq "" "$missing" "lines of seerr.sh that start a unit with no reset-failed in the 15 lines above"
}
test_update_gives_the_units_of_an_install_that_is_there_the_umask() {
    s_proxy; _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    t_eq "" "$(cat "$HOME"/.config/systemd/user/seerr*.service | grep '^UMask=' || true)"
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_unit_setting seerr UMask 0077; t_unit_setting seerr-proxy UMask 0077
}
# The unit names an address only when Seerr listens on another one than 127.0.0.1: the proxy then
# connects there and listens there as well. Without one it is the unit as it always was.
test_proxy_write_names_the_address_of_seerr_only_when_it_is_not_loopback() {
    fx_ours standalone
    local unit="$HOME/.config/systemd/user/seerr-proxy.service"
    _proxy_write 5054 12345 /usr/bin/node > "$HOME/out" 2>&1; t_eq 0 "$?"
    cp "$unit" "$HOME/unit.plain"
    t_eq 0 "$(grep -cE 'TARGET_HOST|LISTEN_HOST' "$unit")"
    t_eq "$(printf '%s\n' "Environment=PROXY_PORT=5054" "Environment=TARGET_PORT=12345" "Environment=BASE_PATH=$OMBI_BASE_PATH" "Type=exec")" \
        "$(sed -n '/^\[Service\]$/,/^Type=/p' "$unit" | sed 1d)"
    _proxy_write 5054 12345 /usr/bin/node 127.0.0.1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_same "$HOME/unit.plain" "$unit"
    _proxy_write 5054 12345 /usr/bin/node "" > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_same "$HOME/unit.plain" "$unit"
    _proxy_write 5054 12345 /usr/bin/node 10.0.0.5 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$(printf '%s\n' "Environment=PROXY_PORT=5054" "Environment=TARGET_PORT=12345" "Environment=BASE_PATH=$OMBI_BASE_PATH" \
        "Environment=TARGET_HOST=10.0.0.5" "Environment=LISTEN_HOST=10.0.0.5" "Type=exec")" \
        "$(sed -n '/^\[Service\]$/,/^Type=/p' "$unit" | sed 1d)"
    t_eq "10.0.0.5" "$(_proxy_target_host)"
    # Apart from those two lines it is the same unit
    t_eq "$(cat "$HOME/unit.plain")" "$(grep -vE '^Environment=(TARGET|LISTEN)_HOST=' "$unit")"
}
# An address that stands for every interface is never written, and neither is a name: nothing is
# written at all, and what was there stays
test_proxy_write_refuses_what_is_not_one_address() {
    fx_ours standalone
    local unit="$HOME/.config/systemd/user/seerr-proxy.service" bad
    _proxy_write 5054 12345 /usr/bin/node 10.0.0.5 > /dev/null 2>&1; t_eq 0 "$?"
    cp "$unit" "$HOME/unit.before"; echo KEPT > "$HOME/seerr/proxy.mjs"; rm "$HOME/.fake/calls"
    for bad in 0.0.0.0 '::' '[::]' '*' localhost 00.0.0.0 10.0.0 "10.0.0.5 "; do
        _proxy_write 5054 12345 /usr/bin/node "$bad" > "$HOME/out" 2>&1; t_eq 1 "$?" "[$bad]"
        t_contains "$(cat "$HOME/out")" "is not one address"
        t_same "$HOME/unit.before" "$unit"; t_eq "KEPT" "$(cat "$HOME/seerr/proxy.mjs")"
    done
    t_not_called '^systemctl'
}
test_proxy_target_host_is_loopback_unless_the_unit_names_one_address() {
    fx_ours proxy
    t_eq "127.0.0.1" "$(_proxy_target_host)" "a unit that names none"
    local value
    for value in 0.0.0.0 '::' '[::]' '*' '' localhost 00.0.0.0; do
        printf 'Environment=TARGET_HOST=%s\n' "$value" >> "$HOME/.config/systemd/user/seerr-proxy.service"
        t_eq "127.0.0.1" "$(_proxy_target_host)" "[$value]"
    done
    echo 'Environment=TARGET_HOST=10.0.0.5' >> "$HOME/.config/systemd/user/seerr-proxy.service"
    t_eq "10.0.0.5" "$(_proxy_target_host)"
    rm "$HOME/.config/systemd/user/seerr-proxy.service"
    t_eq "127.0.0.1" "$(_proxy_target_host)" "no unit"
}

# --- Update -----------------------------------------------------------------

test_update_keeps_data_port_and_removes_previous() {
    s_actions; USE_SUBNET_ALL=1; _t_running_ours; echo 'LOG_LEVEL=debug' >> "$HOME/seerr/env.conf"
    local db; db="$(_t_sum "$HOME/.config/seerr/db/db.sqlite3")"
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$db" "$(_t_sum "$HOME/.config/seerr/db/db.sqlite3")"; t_eq "12345" "$(_env_conf_get PORT)"
    t_eq "debug" "$(_env_conf_get LOG_LEVEL)"                      # the lines the user added are kept
    t_nofile "$HOME/seerr.previous"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    t_eq "full" "$(_manifest_get "$(_backup_list | head -n1)" KIND)"
    t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"
    t_eq "active" "$(systemctl --user is-active seerr)"
    t_contains "$(cat "$HOME/out")" "Ready:"; t_contains "$(cat "$HOME/out")" "http://10.0.0.5:12345"
    t_boxes_stand_alone "$(cat "$HOME/out")"
    t_contains "$(cat "$HOME/.config/systemd/user/seerr.service")" "ExecStart=$T_NODE dist/index.js"
}
test_update_stops_seerr_only_after_everything_is_prepared() {
    s_actions; _t_running_ours
    _deps() { _t_record "deps"; SEERR_NODE_BIN="$T_NODE"; }
    _action_update 0 0 1 > /dev/null 2>&1
    _called_in_order '^release fetch' '^systemctl --user stop seerr'
    _called_in_order '^deps' '^systemctl --user stop seerr'
    _called_in_order '^systemctl --user stop seerr' '^build'
}
test_a_download_that_fails_leaves_seerr_running() {
    s_actions; _t_running_ours
    _release_fetch() { _fail "Download failed"; }
    ( _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "active" "$(systemctl --user is-active seerr)"; _t_no_backup_and_nothing_stopped
}
test_install_on_an_existing_install_keeps_port_and_data() {
    s_actions; _t_running_ours; local out
    out="$(_action_install 0 0)"; t_contains "$out" "Its settings and database are kept"
    t_eq "12345" "$(_env_conf_get PORT)"; t_contains "$(cat "$HOME/.config/seerr/settings.json")" "SEERRKEY"
    t_eq "fx_ours" "$(cat "$HOME/.config/seerr/db/db.sqlite3")"; t_eq "1" "$(_backup_list | wc -l | tr -d ' ')"
}
test_install_over_data_alone_keeps_the_data() {
    s_actions; fx_data_only
    _action_install 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Its settings and database are kept"; t_contains "$(cat "$HOME/out")" "Ready:"
    t_eq "fx_data_only" "$(cat "$HOME/.config/seerr/db/db.sqlite3")"
    t_contains "$(cat "$HOME/.config/seerr/settings.json")" "SEERRKEY"
    t_eq "active" "$(systemctl --user is-active seerr)"; t_eq "1" "$(_backup_list | wc -l | tr -d ' ')"
    t_eq "fx_data_only" "$(cat "$(_backup_list | head -n1)/config-home/db/db.sqlite3")"
}
test_update_of_a_base_install_carries_its_data() {
    s_actions; _t_running_base; local db; db="$(_t_sum "$HOME/seerr/config/db/db.sqlite3")"
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$db" "$(_t_sum "$HOME/.config/seerr/db/db.sqlite3")"; t_eq "2725" "$(_env_conf_get PORT)"
    t_eq "1" "$(_env_conf_get HOST >/dev/null; echo $?)"; t_eq "1" "$(_t_ledger LISTEN_ALL=1)"
    t_contains "$(cat "$HOME/.config/seerr/settings.json")" "SEERRKEY"
    t_eq "$HOME/.config/seerr" "$(_env_conf_get CONFIG_DIRECTORY)"
}
# The build replaces ~/seerr, so the data has to be carried over before it
test_update_of_a_base_install_carries_the_data_before_the_build() {
    s_actions; _t_running_base; local db; db="$(_t_sum "$HOME/seerr/config/db/db.sqlite3")"
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$db" "$(_t_sum "$HOME/.config/seerr/db/db.sqlite3")"
    local -a adopted=("$HOME"/seerr/config.adopted-*)
    t_eq 1 "${#adopted[@]}"; t_eq "$db" "$(_t_sum "${adopted[0]}/db/db.sqlite3")"; t_file "${adopted[0]}/settings.json"
    t_eq "db logs " "$(cd "$HOME/seerr/config" && find . -mindepth 1 | sort | sed 's|^\./||' | tr '\n' ' ')"
    t_nofile "$HOME/seerr.previous"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"
    t_eq "app-config" "$(_manifest_get "$(_backup_list | head -n1)" DATA_IN_USE)"
    _detect; t_eq "home 0" "$DET_DATA_KIND $DET_LEGACY_HAS_DATA"
}
# Data in the app folder that Seerr was not using is not carried over: it is set aside, and kept
test_update_sets_aside_data_that_was_not_in_use() {
    s_actions; fx_base_after_proxy; fake_unit seerr.service active enabled 4242 0
    local used; used="$(_t_sum "$HOME/.config/seerr/db/db.sqlite3")"
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$used" "$(_t_sum "$HOME/.config/seerr/db/db.sqlite3")"
    t_eq "fx_base_after_proxy" "$(cat "$HOME"/seerr/config.unused-*/db/db.sqlite3)"
    local b; b="$(_backup_list | head -n1)"
    t_eq "fx_base_after_proxy" "$(cat "$b/app-config/db/db.sqlite3")"; t_eq "1" "$(_manifest_get "$b" HAS_UNUSED_DATA)"
    t_nofile "$HOME/seerr.previous"; t_contains "$(cat "$HOME/out")" "was not in use"
    _detect; t_eq "home 0" "$DET_DATA_KIND $DET_LEGACY_HAS_DATA"
}
test_listen_all_install_moved_behind_the_proxy_uses_the_proxy_address() {
    s_proxy; _t_running_base; mkdir -p "$HOME/.install"; echo 'OMBIPORT=5054' > "$HOME/.install/.ombi.lock"
    _action_update 0 0 1 >/dev/null 2>&1; t_eq "1" "$(_t_ledger LISTEN_ALL=1)"     # standalone: every interface
    t_not_called '^confirm ombi'; t_not_called '^ombi route'; rm "$HOME/.fake/calls"
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"                          # now behind the proxy
    t_eq "127.0.0.1" "$(_env_conf_get HOST)"; t_eq "1" "$(_t_ledger LISTEN_ALL=0)"; t_eq "1" "$(_t_ledger USE_OMBI_PROXY=1)"
    t_eq "TARGET_PORT=2725" "$(grep -oE 'TARGET_PORT=[0-9]+' "$HOME/.config/systemd/user/seerr-proxy.service")"
    t_eq "active enabled" "$(systemctl --user is-active seerr-proxy) $(systemctl --user is-enabled seerr-proxy)"
    t_contains "$(cat "$HOME/out")" "https://host.test$OMBI_BASE_PATH"
    t_eq "true" "$(jq -r .network.trustProxy "$HOME/.config/seerr/settings.json")"
    _called_in_order '^confirm ombi' '^systemctl --user stop seerr'
    _called_in_order '^systemctl --user stop seerr' '^ombi route'
    # shellcheck disable=SC2034 # read by seerr.sh
    USE_SUBNET_ALL=1
    _action_update 0 0 1 >/dev/null 2>&1; t_eq "10.0.0.5" "$(_env_conf_get HOST)"   # back to standalone, with the option: the subnet IP
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_eq "1" "$(_t_ledger USE_OMBI_PROXY=0)"
    t_eq "false" "$(jq -r .network.trustProxy "$HOME/.config/seerr/settings.json")"
}
test_update_behind_the_proxy_keeps_the_proxy_and_does_not_ask_again() {
    s_proxy; _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_not_called '^confirm ombi'; t_called '^ombi route'
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_eq "12345 127.0.0.1" "$(_env_conf_get PORT) $(_env_conf_get HOST)"; t_file "$HOME/seerr/proxy.mjs"
    t_eq "TARGET_PORT=12345" "$(grep -oE 'TARGET_PORT=[0-9]+' "$HOME/.config/systemd/user/seerr-proxy.service")"
    t_contains "$(cat "$HOME/out")" "https://host.test$OMBI_BASE_PATH"
}
# The proxy was not answering before the update either, so the update is kept, but nothing is ready
test_update_behind_a_proxy_that_does_not_answer_is_kept_and_not_called_ready() {
    s_actions; _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    _ensure_ombi_route() { :; }
    fake_http "127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status" 502 'Bad Gateway'
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    t_eq "" "$(grep Ready "$HOME/out" || true)"; t_contains "$(cat "$HOME/out")" "does not answer at $OMBI_BASE_PATH"
    t_contains "$(cat "$HOME/out")" 'run "Configure Subpath Proxy"'
}
test_update_to_the_proxy_asks_about_ombi_before_anything_is_stopped() {
    s_actions; _t_running_ours
    # Not a terminal: nothing is asked, whatever stdin holds, and nothing is accepted
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "has to be accepted at a terminal"
    t_eq "" "$(grep 'Accept that Ombi' "$HOME/out" || true)"; t_not_called '^sudo box (stop|disable|install)'
    t_not_called '^release fetch'; _t_no_backup_and_nothing_stopped
    _can_ask() { return 0; }
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "n" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Ombi was not modified"; t_not_called '^sudo box (stop|disable|install)'
    t_not_called '^release fetch'; _t_no_backup_and_nothing_stopped
}
# An install.conf left by an earlier proxy install says "behind the proxy" of an install that is not.
# What counts is Ombi itself: while it is on, turning it off is asked.
test_update_asks_before_turning_ombi_off_whatever_mode_is_recorded() {
    s_actions; _t_running_base
    printf 'USE_OMBI_PROXY=1\nPROXY_PORT=5054\n' > "$HOME/.config/seerr/install.conf"
    mkdir -p "$HOME/.install"; echo 'OMBIPORT=5054' > "$HOME/.install/.ombi.lock"
    fake_ombi_unit active enabled; fake_ombi 1
    local before; before="$(_t_app_tree)"
    # Not a terminal: nothing is asked, Ombi stays on and nothing is changed
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "has to be accepted at a terminal"; t_contains "$(cat "$HOME/out")" "./seerr.sh"
    t_contains "$(cat "$HOME/out")" "Nothing was changed"
    t_not_called '^sudo box (stop|disable|install)'; t_not_called '^release fetch'; _t_no_backup_and_nothing_stopped
    t_eq "$before" "$(_t_app_tree)"; t_eq "active" "$(systemctl --user is-active seerr)"
    # At a terminal it is asked, and a no ends the action
    _can_ask() { return 0; }
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "n" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Ombi was not modified"; t_not_called '^sudo box (stop|disable|install)'
    _t_no_backup_and_nothing_stopped
}
test_update_behind_the_proxy_asks_again_when_ombi_is_back_on() {
    s_ombi_on; _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    _called_in_order '^confirm ombi' '^systemctl --user stop seerr'
    _called_in_order '^systemctl --user stop seerr' '^sudo box disable ombi'
}
_t_running_behind_the_proxy() {
    _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    s_proxy_answers
}
# An install recorded as behind the proxy whose route for Ombi is gone, for instance because Ombi was
# removed in the host's panel. The update would have Ombi installed again and then turn it off, so
# it asks first, and says so.
test_update_behind_the_proxy_asks_before_it_installs_ombi_for_a_missing_route() {
    s_actions; _t_running_behind_the_proxy
    rm "$HOME/.install/.ombi.lock"
    sudo() {
        [[ "$*" != "box install ombi" ]] || { echo 'OMBIPORT=5054' > "$HOME/.install/.ombi.lock"; fake_ombi_unit active enabled; fake_ombi 1; }
        _t_sudo "$@"
    }
    local before; before="$(_t_app_tree)"
    # Not a terminal: nothing is asked, whatever stdin holds, and nothing is changed
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "installs Ombi"; t_contains "$(cat "$HOME/out")" "has to be accepted at a terminal"
    t_contains "$(cat "$HOME/out")" "Nothing was changed"; t_eq "" "$(grep 'Accept that Ombi' "$HOME/out" || true)"
    t_not_called '^sudo box (stop|disable|install)'; t_not_called '^release fetch'; _t_no_backup_and_nothing_stopped
    t_eq "$before" "$(_t_app_tree)"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    # At a terminal the card says that Ombi will be installed, and a no ends the action
    _can_ask() { return 0; }
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "n" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "OMBI PROXY CONFIRMATION"; t_contains "$(cat "$HOME/out")" "sudo box install ombi"
    t_contains "$(cat "$HOME/out")" "Accept that Ombi will be installed and then disabled, and proceed? [y/N]: "
    t_contains "$(cat "$HOME/out")" "Ombi was not modified"
    t_not_called '^sudo box (stop|disable|install)'; t_not_called '^release fetch'; _t_no_backup_and_nothing_stopped
    t_eq "$before" "$(_t_app_tree)"
    # A yes goes on: the route is made, and Ombi is turned off, only once Seerr is backed up
    _action_update 1 0 1 < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Ready:"
    _called_in_order '^release fetch' '^sudo box install ombi'
    _called_in_order '^systemctl --user stop seerr' '^sudo box install ombi'
    _called_in_order '^sudo box install ombi' '^sudo box disable ombi'
    t_eq "1" "$(_backup_list | wc -l | tr -d ' ')"
}
# With the route in place the card says nothing of an install
test_the_ombi_card_names_an_install_only_when_the_route_is_missing() {
    s_actions; _t_running_behind_the_proxy; fake_ombi_unit active enabled; fake_ombi 1
    _can_ask() { return 0; }
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "n" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Accept that Ombi will be disabled and proceed? [y/N]: "
    t_eq "" "$(grep -E 'install Ombi|box install' "$HOME/out" || true)"
}
# Whether Ombi is enabled cannot be read. The update turns it off all the same, so it asks.
test_update_behind_the_proxy_asks_when_ombis_state_cannot_be_read() {
    s_actions; _t_running_behind_the_proxy
    systemctl() { [[ "$1" == "--user" ]] || return 1; t_systemctl "$@"; }
    sudo() { [[ "$*" != "-n box status ombi" ]] || return 1; _t_sudo "$@"; }
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "has to be accepted at a terminal"
    t_not_called '^sudo box (stop|disable|install)'; t_not_called '^release fetch'; _t_no_backup_and_nothing_stopped
    _can_ask() { return 0; }
    _confirm_ombi_disable() { _t_record "confirm ombi"; }
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    _called_in_order '^confirm ombi' '^systemctl --user stop seerr'
    _called_in_order '^systemctl --user stop seerr' '^sudo box disable ombi'
}
# Ombi enabled again but not running, and Ombi running though not enabled: each alone is asked about
test_update_behind_the_proxy_asks_when_ombi_is_only_enabled_or_only_running() {
    s_actions; _t_running_behind_the_proxy
    fake_ombi_unit inactive enabled; fake_ombi 0
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?" "enabled, not running"
    t_contains "$(cat "$HOME/out")" "has to be accepted at a terminal"
    t_not_called '^sudo box (stop|disable|install)'; t_not_called '^release fetch'; _t_no_backup_and_nothing_stopped
    fake_ombi_unit inactive disabled; fake_ombi 1
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?" "running, not enabled"
    t_contains "$(cat "$HOME/out")" "has to be accepted at a terminal"
    t_not_called '^sudo box (stop|disable|install)'; t_not_called '^release fetch'; _t_no_backup_and_nothing_stopped
}
# Ombi's service is off, yet something that is not the proxy listens on the port of its route
test_update_behind_the_proxy_asks_when_the_port_of_the_route_is_held() {
    s_actions; _t_running_behind_the_proxy; fake_listen 5054 Ombi 999
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "has to be accepted at a terminal"
    t_not_called '^sudo box (stop|disable|install)'; t_not_called '^release fetch'; _t_no_backup_and_nothing_stopped
}
# Only with the route in place and Ombi known to be off and disabled is nothing asked, at a terminal
# or without one
test_update_behind_the_proxy_asks_nothing_while_ombi_is_off_and_its_route_is_there() {
    s_actions; _t_running_behind_the_proxy; fake_ombi_unit inactive disabled
    _action_update 1 0 1 <<< "n" > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Ready:"
    t_eq "" "$(grep -E 'OMBI PROXY CONFIRMATION|Accept that Ombi|accepted at a terminal' "$HOME/out" || true)"
    _can_ask() { return 0; }
    _action_update 1 0 1 <<< "n" > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Ready:"
    t_eq "" "$(grep -E 'OMBI PROXY CONFIRMATION|Accept that Ombi|accepted at a terminal' "$HOME/out" || true)"
}
# An install that is not recorded as behind the proxy is asked whatever Ombi's state is: with the
# route in place and Ombi known to be off and disabled too, as serving Seerr there is new to it
test_update_of_a_standalone_install_to_the_proxy_asks_also_when_ombi_is_off() {
    s_actions; _t_running_ours
    mkdir -p "$HOME/.install"; echo 'OMBIPORT=5054' > "$HOME/.install/.ombi.lock"; fake_ombi_unit inactive disabled; fake_ombi 0
    local before; before="$(_t_app_tree)"
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "has to be accepted at a terminal"; t_contains "$(cat "$HOME/out")" "Nothing was changed"
    t_not_called '^sudo box (stop|disable|install)'; t_not_called '^release fetch'; _t_no_backup_and_nothing_stopped
    _can_ask() { return 0; }
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "n" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Accept that Ombi will be disabled and proceed? [y/N]: "
    t_contains "$(cat "$HOME/out")" "Ombi was not modified"
    t_not_called '^sudo box (stop|disable|install)'; t_not_called '^release fetch'; _t_no_backup_and_nothing_stopped
    t_eq "$before" "$(_t_app_tree)"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_eq "1" "$(_t_ledger USE_OMBI_PROXY=0)"; t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"
}

# --- A route whose port cannot be used --------------------------------------

# The host's web server sends the route to the port it names, and to no other. A port that no
# ordinary user can listen on leaves nothing to serve Seerr at, so a yes about Ombi would be of no
# use: the action ends before the question, and before anything is changed.
_t_update_refuses_the_unusable_route() {
    echo 'OMBIPORT=80' > "$HOME/.install/.ombi.lock"
    local before; before="$(_t_app_tree)"
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "names port 80"; t_contains "$(cat "$HOME/out")" "Nothing was changed"
    t_contains "$(cat "$HOME/out")" "The route has to be made again: remove Ombi and install it again in your host's panel"
    t_not_called '^confirm ombi'; t_not_called '^sudo box (install|stop|disable)'; t_not_called '^release fetch'
    _t_no_backup_and_nothing_stopped
    t_eq "$before" "$(_t_app_tree)"; t_eq "active" "$(systemctl --user is-active seerr)"
    _ombi_state; t_eq "1 1" "$OMBI_ENABLED $OMBI_ACTIVE"
}
test_update_refuses_a_route_with_an_unusable_port_before_ombi_is_asked_about() {
    s_ombi_on; _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    _t_update_refuses_the_unusable_route
}
test_update_to_the_proxy_refuses_a_route_with_an_unusable_port_before_ombi_is_asked_about() {
    s_ombi_on; _t_running_ours standalone
    _t_update_refuses_the_unusable_route
}
# Before the question whether to build the release that is installed, too: its answer would not matter
test_update_refuses_an_unusable_route_before_it_asks_anything() {
    s_ombi_on; _t_running_ours proxy; echo 'OMBIPORT=80' > "$HOME/.install/.ombi.lock"; LATEST_RELEASE_TAG=v3.5.2
    ( trap _cleanup EXIT; _action_update 1 0 0 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "names port 80"; t_eq "" "$(grep -E 'Reinstall anyway|Skipping' "$HOME/out" || true)"
    _t_no_backup_and_nothing_stopped
    # Not when the install is to end without the proxy: the route is then of no concern
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Ready:"; t_eq "" "$(grep 'names port 80' "$HOME/out" || true)"
}
test_first_install_refuses_a_route_with_an_unusable_port_before_ombi_is_asked_about() {
    s_ombi_on; fx_none; echo 'OMBIPORT=80' > "$HOME/.install/.ombi.lock"
    ( trap _cleanup EXIT; _action_install 1 0 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "names port 80"; t_contains "$(cat "$HOME/out")" "Nothing was changed"
    t_not_called '^confirm ombi'; t_not_called '^sudo box (install|stop|disable)'; t_not_called '^release fetch'
    _t_no_backup_and_nothing_stopped; t_nofile "$HOME/seerr"
    _ombi_state; t_eq "1 1" "$OMBI_ENABLED $OMBI_ACTIVE"
    t_eq "" "$(grep -E 'sudo box|Ombi off' "$HOME/out" || true)"
}
# A route that names no port leaves the proxy the port that is known otherwise: the one recorded in
# install.conf, else in the proxy's unit, else the one the running Ombi process shows. That port is
# known before Ombi is asked about, so one that cannot be used is refused there as well, and not only
# once Ombi is off. What is said names where the port was read, and the way on that works.
# $1 = install.conf|unit, where the port is recorded  $2 = what is recorded as the port
_t_port_is_recorded_in() {
    local ledger="$HOME/.config/seerr/install.conf" unit="$HOME/.config/systemd/user/seerr-proxy.service"
    mkdir -p "${ledger%/*}" "${unit%/*}" "$HOME/.install"; echo 'OMBI=installed' > "$HOME/.install/.ombi.lock"
    [[ ! -f "$ledger" ]] || sed -i '/^PROXY_PORT=/d' "$ledger"
    if [[ "$1" == "unit" ]]; then
        # Read only when install.conf names no port
        [[ ! -f "$unit" ]] || sed -i '/^Environment=PROXY_PORT=/d' "$unit"
        printf '[Service]\nEnvironment=PROXY_PORT=%s\n' "$2" >> "$unit"
    else
        printf 'PROXY_PORT=%s\n' "$2" >> "$ledger"
    fi
}
# What is said of a port that is recorded  $1 = install.conf|unit  $2 = what is recorded as the port
_t_said_of_the_recorded_port() {
    local file="$HOME/.config/seerr/install.conf"
    [[ "$1" != "unit" ]] || file="$HOME/.config/systemd/user/seerr-proxy.service"
    if [[ "$2" =~ ^[0-9]+$ ]]; then
        printf 'The port recorded for the proxy in %s is %s, which is not a port an ordinary user can listen on (1024-65535),' "$file" "$2"
    else
        printf 'The port recorded for the proxy in %s is "%s", which is not a number,' "$file" "$2"
    fi
}
# The way on for a recorded port, where Seerr is built
T_ASK_FOR_THE_PORT='Run "Configure Subpath Proxy" at a terminal: it asks for the port and writes the record anew.'
# $1 = what is said of the port, with where it was read  $2 = the way on that is named
_t_the_known_port_was_refused_before_anything_else() {
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "$1 and the host's route for Ombi ($HOME/.install/.ombi.lock) names none. $2 Nothing was changed."
    # Neither the route nor its file is blamed for a port that was read elsewhere
    t_eq "" "$(grep -E "has to be made again|Could not read Ombi's port|names port" "$HOME/out" || true)"
    t_eq "" "$(grep -E 'OMBI PROXY CONFIRMATION|Accept that Ombi|Undoing|undone|Ombi off|Ready' "$HOME/out" || true)"
    t_not_called '^confirm ombi'; t_not_called '^sudo box (install|stop|disable)'; t_not_called '^pkill'
    t_not_called '^release fetch'; _t_no_backup_and_nothing_stopped
    _ombi_state; t_eq "1 1" "$OMBI_ENABLED $OMBI_ACTIVE"
}
test_update_refuses_a_recorded_port_that_cannot_be_used_before_ombi_is_asked_about() {
    local where port before
    for where in install.conf unit; do
        # A port no ordinary user can listen on, and a record that is not a number at all
        for port in 80 5o54; do
            s_ombi_on; _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
            _t_port_is_recorded_in "$where" "$port"; : > "$HOME/.fake/calls"; before="$(_t_app_tree)"
            ( trap _cleanup EXIT; _action_update 1 0 1 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?" "$where $port"
            _t_the_known_port_was_refused_before_anything_else "$(_t_said_of_the_recorded_port "$where" "$port")" "$T_ASK_FOR_THE_PORT"
            t_eq "$before" "$(_t_app_tree)" "$where $port"
            t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
        done
    done
    # Not when the install is to end without the proxy: its port is then of no concern
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Ready:"; t_eq "" "$(grep 'recorded for the proxy' "$HOME/out" || true)"
}
# A recorded port that can be used is no reason to end: the update goes on as before
test_update_goes_on_with_a_recorded_port_that_can_be_used() {
    s_ombi_on; _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    echo 'OMBI=installed' > "$HOME/.install/.ombi.lock"
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_called '^confirm ombi'; t_called '^sudo box disable ombi'; t_contains "$(cat "$HOME/out")" "Ready:"
    t_eq "PROXY_PORT=5054" "$(grep -oE 'PROXY_PORT=[0-9]+' "$HOME/.config/systemd/user/seerr-proxy.service")"
}
# Nothing is installed, yet an earlier install can have left its install.conf or its proxy unit.
# "Configure Subpath Proxy" needs a build, which is not there: the way to one is named first.
test_first_install_refuses_a_recorded_port_that_cannot_be_used_before_ombi_is_asked_about() {
    local where
    for where in install.conf unit; do
        s_ombi_on; fx_none; rm -f "$HOME/.config/seerr/install.conf" "$HOME/.config/systemd/user/seerr-proxy.service"
        _t_port_is_recorded_in "$where" 80; : > "$HOME/.fake/calls"
        ( trap _cleanup EXIT; _action_install 1 0 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?" "$where"
        _t_the_known_port_was_refused_before_anything_else "$(_t_said_of_the_recorded_port "$where" 80)" \
            'Install Seerr with "Use Ombi Subpath Proxy" turned off, then run "Configure Subpath Proxy" at a terminal: it asks for the port and writes the record anew.'
        t_nofile "$HOME/seerr"; t_eq "" "$(grep -E 'sudo box' "$HOME/out" || true)"
    done
}
# Nothing is recorded: the port is then the one the running Ombi process shows, and is named as that
test_update_refuses_a_port_shown_by_the_ombi_process_that_cannot_be_used() {
    s_ombi_on; _t_running_ours standalone; echo 'OMBI=installed' > "$HOME/.install/.ombi.lock"; fake_ombi_port 80
    local before; before="$(_t_app_tree)"
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    _t_the_known_port_was_refused_before_anything_else \
        "The port that the running Ombi process shows is 80, which is not a port an ordinary user can listen on (1024-65535)," \
        'Run "Configure Subpath Proxy" at a terminal: it asks for the port and records it.'
    t_eq "$before" "$(_t_app_tree)"; t_eq "active" "$(systemctl --user is-active seerr)"
}
# A route that names no port, Ombi off, and no port recorded: nothing shows the port the proxy would
# need, and turning Ombi off once more would not show it either. So the action ends where a port
# that cannot be used ends it: before anything is asked or changed. What is said names where the
# port is found and the way on, and that turning Ombi on is enough only where its process then shows
# the port.
_t_nothing_shows_the_port() {
    mkdir -p "$HOME/.install"; echo 'OMBI=installed' > "$HOME/.install/.ombi.lock"
    fake_ombi_unit inactive disabled; fake_ombi 0
    t_eq "" "$(_detect_ombi_port)" "no port is known"
}
# $1 = the second way on, as it is named
_t_the_unknown_port_was_refused_before_anything_else() {
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "The host's route for Ombi ($HOME/.install/.ombi.lock) names no port, and no port is known for the proxy: none is recorded in $HOME/.config/seerr/install.conf or in $HOME/.config/systemd/user/seerr-proxy.service, and no running Ombi process shows one."
    # shellcheck disable=SC2154 # set by seerr.sh
    t_contains "$out" "The port is the one the host sends $OMBI_BASE_PATH to. The host writes it into $HOME/.install/.ombi.lock as a line OMBIPORT=<port>, which is missing there: your host's panel may show Ombi's port, and your host's support knows it."
    t_contains "$out" "Then $1: it asks for the port and records it."
    t_contains "$out" "Turning Ombi on and running this again ('sudo box enable ombi', then 'sudo box start ombi') is enough only where Ombi's process then shows the port on its command line: where it shows none, only \"Configure Subpath Proxy\" helps. Nothing was changed."
    t_eq "" "$(grep -F 'Either turn Ombi on' "$HOME/out" || true)"
    t_eq "" "$(grep -E "has to be made again|Could not read|names port" "$HOME/out" || true)"
    t_eq "" "$(grep -E 'OMBI PROXY CONFIRMATION|Accept that Ombi|Reinstall anyway|\[y/N\]|Undoing|undone|Ombi off|Ready' "$HOME/out" || true)"
    t_not_called '^confirm ombi'; t_not_called '^sudo box (install|stop|disable|enable|start)'; t_not_called '^pkill'
    t_not_called '^release fetch'; _t_no_backup_and_nothing_stopped
    _ombi_state; t_eq "0 0" "$OMBI_ENABLED $OMBI_ACTIVE"
}
test_update_refuses_a_route_without_a_port_when_no_port_is_known_before_ombi_is_asked_about() {
    s_ombi_on; _t_running_ours standalone; _t_nothing_shows_the_port
    local before; before="$(_t_app_tree)"
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    _t_the_unknown_port_was_refused_before_anything_else 'run "Configure Subpath Proxy" at a terminal'
    t_eq "$before" "$(_t_app_tree)"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_eq "1" "$(_t_ledger USE_OMBI_PROXY=0)"; t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"
    # Not when the install is to end without the proxy: the route is then of no concern
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Ready:"; t_eq "" "$(grep 'names no port' "$HOME/out" || true)"
}
# Before the question whether to build the release that is installed, too: its answer would not matter
test_update_refuses_a_route_without_a_port_when_no_port_is_known_before_it_asks_anything() {
    s_ombi_on; _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0; LATEST_RELEASE_TAG=v3.5.2
    sed -i '/^PROXY_PORT=/d' "$HOME/.config/seerr/install.conf"
    sed -i '/^Environment=PROXY_PORT=/d' "$HOME/.config/systemd/user/seerr-proxy.service"
    _t_nothing_shows_the_port
    local before; before="$(_t_app_tree)"
    ( trap _cleanup EXIT; _action_update 1 0 0 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    _t_the_unknown_port_was_refused_before_anything_else 'run "Configure Subpath Proxy" at a terminal'
    t_eq "$before" "$(_t_app_tree)"; t_eq "active" "$(systemctl --user is-active seerr)"
}
# "Configure Subpath Proxy" needs a build, which is not there: the way to one is named first
test_first_install_refuses_a_route_without_a_port_when_no_port_is_known_before_ombi_is_asked_about() {
    s_ombi_on; fx_none; _t_nothing_shows_the_port
    ( trap _cleanup EXIT; _action_install 1 0 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    _t_the_unknown_port_was_refused_before_anything_else \
        'install Seerr with "Use Ombi Subpath Proxy" turned off, then run "Configure Subpath Proxy" at a terminal'
    t_nofile "$HOME/seerr"; t_nofile "$HOME/.config/seerr/install.conf"
}
# While the existing setup is to be set aside, "Configure Subpath Proxy" is not on the menu. The way
# on that is named then begins with the build that sets the setup aside, made without the proxy.
test_update_names_a_build_without_the_proxy_first_while_the_existing_setup_is_set_aside() {
    s_ombi_on; _t_running_base; _t_nothing_shows_the_port; MEDIA_USE_EXISTING=0
    local before action; before="$(_t_app_tree)"
    for action in "_action_update 1 0 1" "_action_install 1 0"; do
        : > "$HOME/.fake/calls"
        # shellcheck disable=SC2086 # the action and its arguments
        ( trap _cleanup EXIT; $action <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?" "$action"
        _t_the_unknown_port_was_refused_before_anything_else \
            'run this again with "Use Ombi Subpath Proxy" turned off, then run "Configure Subpath Proxy" at a terminal'
        t_eq "" "$(grep -F ', or run "Configure Subpath Proxy"' "$HOME/out" || true)" "$action"
        t_eq "$before" "$(_t_app_tree)" "$action"; t_eq "active" "$(systemctl --user is-active seerr)"
    done
    # A port that is recorded and cannot be used
    _t_port_is_recorded_in install.conf 80; : > "$HOME/.fake/calls"
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "$(_t_said_of_the_recorded_port install.conf 80) and the host's route for Ombi ($HOME/.install/.ombi.lock) names none. Run this again with \"Use Ombi Subpath Proxy\" turned off, then run \"Configure Subpath Proxy\" at a terminal: it asks for the port and writes the record anew. Nothing was changed."
    _t_no_backup_and_nothing_stopped
    # With the existing setup in use the action is on the menu, and is named as it was
    MEDIA_USE_EXISTING=1
    ( trap _cleanup EXIT; _action_update 1 0 1 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "names none. $T_ASK_FOR_THE_PORT Nothing was changed."
}
test_the_proxy_port_check_names_a_build_without_the_proxy_first_while_the_existing_setup_is_set_aside() {
    _t_running_base; _detect
    mkdir -p "$HOME/.install"; echo 'OMBI=installed' > "$HOME/.install/.ombi.lock"
    MEDIA_USE_EXISTING=0
    ( _action_proxy_port_usable 70000 process ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" 'names none. Run this again with "Use Ombi Subpath Proxy" turned off, then run "Configure Subpath Proxy" at a terminal: it asks for the port and records it.'
    # Not where no setup is in use in the app folder, whatever the tick was left as
    rm -rf "$HOME/seerr/config"; _detect
    ( _action_proxy_port_usable 70000 process ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" 'names none. Run "Configure Subpath Proxy" at a terminal: it asks for the port and records it.'
}
# The port is read together with where it was read, in the order the sources are read: the route,
# install.conf, the proxy's unit, the running Ombi process
test_the_known_port_is_read_with_where_it_was_read() {
    local ledger="$HOME/.config/seerr/install.conf" unit="$HOME/.config/systemd/user/seerr-proxy.service"
    mkdir -p "${ledger%/*}" "${unit%/*}" "$HOME/.install"; echo 'OMBI=installed' > "$HOME/.install/.ombi.lock"
    ACTION_KNOWN_PORT=1 ACTION_KNOWN_PORT_SOURCE=route
    _action_read_known_port; t_eq "|" "$ACTION_KNOWN_PORT|$ACTION_KNOWN_PORT_SOURCE" "nothing known"
    fake_ombi 1
    _action_read_known_port; t_eq "5000|process" "$ACTION_KNOWN_PORT|$ACTION_KNOWN_PORT_SOURCE"
    printf '[Service]\nEnvironment=PROXY_PORT=6001\n' > "$unit"
    _action_read_known_port; t_eq "6001|unit" "$ACTION_KNOWN_PORT|$ACTION_KNOWN_PORT_SOURCE"
    # A line that names nothing is passed over
    printf 'PROXY_PORT=\n' > "$ledger"
    _action_read_known_port; t_eq "6001|unit" "$ACTION_KNOWN_PORT|$ACTION_KNOWN_PORT_SOURCE"
    printf 'PROXY_PORT=6002\n' > "$ledger"
    _action_read_known_port; t_eq "6002|ledger" "$ACTION_KNOWN_PORT|$ACTION_KNOWN_PORT_SOURCE"
    echo 'OMBIPORT=5054' > "$HOME/.install/.ombi.lock"
    _action_read_known_port; t_eq "5054|route" "$ACTION_KNOWN_PORT|$ACTION_KNOWN_PORT_SOURCE"
    # Whatever is read is the port _detect_ombi_port prints
    t_eq "$(_detect_ombi_port)" "$ACTION_KNOWN_PORT"
}
# One check, made before anything is changed and again once Ombi has made way. What is said names
# where the port was read, and blames the route only for a port the route names. Only before
# anything is changed is that said: once Ombi has made way a change is in progress, which is undone.
test_the_proxy_port_check_says_where_the_port_was_read() {
    local lock="$HOME/.install/.ombi.lock" source from
    mkdir -p "$HOME/.install" "$HOME/seerr/dist"; echo 'OMBIPORT=5054' > "$lock"
    _action_proxy_port_usable 5054 route > "$HOME/out" 2>&1; t_eq 0 "$?"; t_eq "" "$(cat "$HOME/out")"
    _action_proxy_port_usable 65535 ledger 1 > "$HOME/out" 2>&1; t_eq 0 "$?"; t_eq "" "$(cat "$HOME/out")"
    # No port anywhere
    echo 'OMBI=installed' > "$lock"
    ( _action_proxy_port_usable "" "" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Could not read Ombi's port from $lock"
    t_eq "" "$(grep 'Nothing was changed' "$HOME/out" || true)"
    # The port the route names: only the host can make the route anew
    echo 'OMBIPORT=80' > "$lock"
    ( _action_proxy_port_usable 80 route ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "The host's route for Ombi ($lock) names port 80"
    t_contains "$(cat "$HOME/out")" "The route has to be made again"
    t_eq "" "$(grep -E 'Nothing was changed|Configure Subpath Proxy' "$HOME/out" || true)"
    # A route that names no port: the port was read elsewhere, and that place is named
    echo 'OMBI=installed' > "$lock"
    for source in ledger unit process; do
        case "$source" in
            ledger) from="The port recorded for the proxy in $HOME/.config/seerr/install.conf is" ;;
            unit) from="The port recorded for the proxy in $HOME/.config/systemd/user/seerr-proxy.service is" ;;
            *) from="The port that the running Ombi process shows is" ;;
        esac
        ( _action_proxy_port_usable 70000 "$source" ) > "$HOME/out" 2>&1; t_eq 1 "$?" "$source"
        t_contains "$(cat "$HOME/out")" "$from 70000, which is not a port an ordinary user can listen on (1024-65535), and the host's route for Ombi ($lock) names none. Run \"Configure Subpath Proxy\" at a terminal: it asks for the port and"
        t_eq "" "$(grep -E "Nothing was changed|has to be made again|names port|Could not read Ombi's port" "$HOME/out" || true)" "$source"
        ( _action_proxy_port_usable 70000 "$source" 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?" "$source"
        t_contains "$(cat "$HOME/out")" "$from 70000"; t_contains "$(cat "$HOME/out")" " Nothing was changed."
    done
    ( _action_proxy_port_usable 5o54 unit ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "seerr-proxy.service is \"5o54\", which is not a number, and the host's route for Ombi ($lock) names none."
    t_eq "" "$(grep -E "Nothing was changed|has to be made again|Could not read Ombi's port" "$HOME/out" || true)"
    # Without a build "Configure Subpath Proxy" does not run: the way to one is named first
    rmdir "$HOME/seerr/dist"
    ( _action_proxy_port_usable 80 ledger 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" 'names none. Install Seerr with "Use Ombi Subpath Proxy" turned off, then run "Configure Subpath Proxy" at a terminal: it asks for the port and writes the record anew. Nothing was changed.'
}
# box makes the route and leaves Ombi installed and running  $1 = what the route says
_t_box_makes_the_route() {
    T_ROUTE_MADE="$1"
    sudo() {
        [[ "$*" != "box install ombi" ]] ||
            { mkdir -p "$HOME/.install"; echo "$T_ROUTE_MADE" > "$HOME/.install/.ombi.lock"; fake_ombi_unit active enabled; fake_ombi 1; }
        _t_sudo "$@"
    }
}
# The route this update has had made names no port, so the port recorded before is all there is. One
# that cannot be used ends the update in the middle of the change: what is said names where the port
# was read and that the change was undone, not that nothing was changed.
test_update_is_undone_when_the_route_it_had_made_names_no_port_and_the_recorded_one_cannot_be_used() {
    s_actions; _t_running_ours; _can_ask() { return 0; }; _t_box_makes_the_route 'OMBI=installed'
    sed -i 's/^PROXY_PORT=.*/PROXY_PORT=80/' "$HOME/.config/seerr/install.conf"
    ( _action_update 1 0 1 < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_called '^sudo box install ombi'; t_called '^sudo box disable ombi'; t_not_called '^build'
    t_contains "$(cat "$HOME/out")" "$(_t_said_of_the_recorded_port install.conf 80) and the host's route for Ombi ($HOME/.install/.ombi.lock) names none. $T_ASK_FOR_THE_PORT"
    t_contains "$(cat "$HOME/out")" "The change was undone"
    # The error, that the change is being undone and that it was undone are three boxes, each alone
    t_boxes_stand_alone "$(cat "$HOME/out")"
    t_eq "" "$(grep -E 'Ready|Nothing was changed|has to be made again' "$HOME/out" || true)"
    t_eq '{"commitTag":"v3.5.2"}' "$(cat "$HOME/seerr/committag.json")"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_eq "1" "$(_t_ledger USE_OMBI_PROXY=0)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}
# box makes the route, with a port no ordinary user can listen on, and leaves Ombi installed and running
_t_box_makes_an_unusable_route() {
    _t_box_makes_the_route 'OMBIPORT=80'
}
# Fails unless what was printed says, once, that this action had Ombi installed, that it was left
# that way, in what state, and how it is removed  $1 = the state, as the end of "Ombi is ..."
_t_said_that_ombi_was_installed_and_left() {
    local out; out="$(t_shown < "$HOME/out")"
    t_eq 1 "$(grep -c 'This action had the host install Ombi' <<< "$out")" "times it was said in [$out]"
    t_contains "$out" "This action had the host install Ombi, which made the route $OMBI_BASE_PATH ($HOME/.install/.ombi.lock). Both were left in place: Ombi is $1."
    t_contains "$out" "To remove Ombi, use your host's panel, or run: sudo box remove ombi"
}
# An update that had Ombi installed for its route and is undone leaves that Ombi, and says so
test_update_that_is_undone_says_that_the_ombi_it_had_installed_was_left() {
    s_actions; _t_running_ours; _can_ask() { return 0; }; _t_box_makes_an_unusable_route
    ( _action_update 1 0 1 < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_called '^sudo box install ombi'; t_contains "$(cat "$HOME/out")" "The change was undone"
    _t_said_that_ombi_was_installed_and_left "installed and disabled"
    t_file "$HOME/.install/.ombi.lock"; t_boxes_stand_alone "$(cat "$HOME/out")"
}
# Nothing is said of an Ombi that was installed before: the update had nothing installed
test_update_that_is_undone_says_nothing_of_an_ombi_that_was_installed_before() {
    s_actions; _t_running_ours; _can_ask() { return 0; }
    mkdir -p "$HOME/.install"; echo 'OMBIPORT=5054' > "$HOME/.install/.ombi.lock"; fake_ombi_unit active enabled; fake_ombi 1
    ( _seerr_build() { _fail "Failed to build Seerr"; }; _action_update 1 0 1 < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_not_called '^sudo box install ombi'; t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq "" "$(grep -E 'had the host install Ombi|sudo box remove ombi' "$HOME/out" || true)"
}
# A first install has no change to undo, and says the same as it ends
test_first_install_that_ends_says_that_the_ombi_it_had_installed_was_left() {
    s_actions; fx_none; _can_ask() { return 0; }; _t_box_makes_an_unusable_route
    ( trap _cleanup EXIT; _action_install 1 0 < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_called '^sudo box install ombi'; t_not_called '^build'
    _t_said_that_ombi_was_installed_and_left "installed and disabled"
    t_file "$HOME/.install/.ombi.lock"
}
# One that ends in place, behind the proxy, uses the route: nothing is said of a leftover
test_first_install_that_is_in_place_says_nothing_of_the_ombi_it_had_installed() {
    s_actions; fx_none; _can_ask() { return 0; }; _t_box_makes_the_route 'OMBIPORT=5054'; s_proxy_answers
    ( trap _cleanup EXIT; _action_install 1 0 < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    t_called '^sudo box install ombi'; t_contains "$(cat "$HOME/out")" "Ready:"
    t_eq "" "$(grep -E 'had the host install Ombi|sudo box remove ombi' "$HOME/out" || true)"
}
# The port of a route that the update has just had made is checked like one that was there before:
# for the range, not only for being a number. Nothing is built for it, and the update is undone.
test_update_is_undone_when_the_route_it_had_made_names_an_unusable_port() {
    s_actions; _t_running_ours; _can_ask() { return 0; }; _t_box_makes_an_unusable_route
    ( _action_update 1 0 1 < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_called '^sudo box install ombi'; t_not_called '^build'
    t_contains "$(cat "$HOME/out")" "names port 80"; t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq "" "$(grep -E 'Ready|Nothing was changed' "$HOME/out" || true)"
    t_eq '{"commitTag":"v3.5.2"}' "$(cat "$HOME/seerr/committag.json")"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_eq "1" "$(_t_ledger USE_OMBI_PROXY=0)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}
# A first install has nothing to undo: it ends there, and says that it left Ombi off
test_first_install_ends_when_the_route_it_had_made_names_an_unusable_port() {
    s_actions; fx_none; _can_ask() { return 0; }; _t_box_makes_an_unusable_route
    ( trap _cleanup EXIT; _action_install 1 0 < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_called '^sudo box install ombi'; t_not_called '^build'; t_eq "" "$(grep Ready "$HOME/out" || true)"
    _t_error_is_followed_by_the_ombi_commands "names port 80"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_nofile "$LOCK_FILE"
}

# --- Ombi changes while an action runs --------------------------------------
# A download, a backup and a build lie between the question about Ombi and the first command that
# changes it. Ombi's state and its route are read again there. An action that would now do more to
# Ombi than was accepted ends: Ombi is not touched, what was changed is undone, nothing is asked anew.

# What changes while the release is downloaded  $@ = the commands that change it
_t_while_downloading() {
    T_MEANWHILE="$*"
    _deps() { SEERR_NODE_BIN="$T_NODE"; eval "$T_MEANWHILE"; }
}
_t_ombi_changed_and_was_left_alone() {
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "Ombi's state changed while this action ran"; t_contains "$out" "Ombi was not touched. Run this again"
    t_not_called '^sudo box (install|stop|disable|enable|start)'; t_not_called '^pkill'; t_not_called '^build'
    # No question in the middle of a change, and nothing about an Ombi that this run turned off
    t_eq "" "$(grep -iE '\[y/n\]|OMBI PROXY CONFIRMATION|Ombi was on before|turned Ombi off|Ready' "$HOME/out" || true)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}
# Keeps the record of the change as it is while the change is undone, in ~/marker-then, and notes
# among the calls where the undoing began
_t_keep_the_record_of_the_change_undone() {
    eval "t_real_rollback() $(declare -f _rollback | tail -n +2)"
    _rollback() { _t_record "undoing"; t_real_rollback "$@"; }
    eval "t_real_restore_backup() $(declare -f _txn_restore_backup | tail -n +2)"
    _txn_restore_backup() { cp "$MARKER_FILE" "$HOME/marker-then"; t_real_restore_backup "$@"; }
}
# A process of the proxy from before it was last started again, slow to let go of the port. Until
# Seerr is stopped the listening ports show the proxy as systemd knows it. From then they show that
# older process the first times they are read, and nothing after that.  $1 = how many times
_t_an_earlier_proxy_process_holds_the_port() {
    fake_listen 5054 node 4300; T_HELD_READS="$1"; echo 0 > "$HOME/reads"
    ss() {
        local state="" reads
        read -r state _ < "$HOME/.fake/units/seerr"
        if [[ "$state" != "active" && -f "$HOME/reads" ]]; then
            reads="$(< "$HOME/reads")"
            if ((reads >= T_HELD_READS)); then
                fake_listen_none; rm -f "$HOME/reads"
            else
                fake_listen_none; fake_listen 5054 node 4299 127.0.0.1
                echo $((reads + 1)) > "$HOME/reads"
            fi
        fi
        _t_ss_with_seerr "$@"
    }
}
# Nothing was asked, as Ombi was off and disabled and its route was there. By the time Ombi is reached
# it is enabled, running, on the route's port or unreadable, or the route is gone.
test_update_that_asked_nothing_ends_when_ombi_is_no_longer_off() {
    local change i
    # What changes, and what is said of it
    local -a changes=('fake_ombi_unit inactive enabled' 'fake_ombi 1' 'fake_listen 5054 Ombi 999'
        "touch $HOME/unreadable" "rm $HOME/.install/.ombi.lock")
    local -a said=('is now enabled or running' 'is now enabled or running' 'now Ombi listens on the port of its route'
        'whether it is enabled can no longer be read' "($HOME/.install/.ombi.lock) is no longer there")
    # Only a port that is held is read again, 5 times, each a second after the last. Everything else
    # ends the update on the read that finds it: nothing is waited for
    local -a waited=(0 0 5 0 0)
    s_actions; _t_running_behind_the_proxy; fake_ombi_unit inactive disabled; fake_ombi 0; _can_ask() { return 0; }
    systemctl() { [[ "$1" == "--user" || ! -e "$HOME/unreadable" ]] || return 1; t_systemctl "$@"; }
    sudo() { [[ "$*" != "-n box status ombi" || ! -e "$HOME/unreadable" ]] || return 1; _t_sudo "$@"; }
    # A yes given to an earlier action of the same run does not count for this one
    ACTION_OMBI_ACCEPTED=1 ACTION_OMBI_INSTALL_ACCEPTED=1
    for i in "${!changes[@]}"; do
        change="${changes[i]}"
        _t_while_downloading "$change"; : > "$HOME/.fake/calls"
        ( _action_update 1 0 1 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?" "$change"
        t_called '^release fetch'; _t_ombi_changed_and_was_left_alone
        t_contains "$(cat "$HOME/out")" "${said[i]}"; t_contains "$(cat "$HOME/out")" "The change was undone"
        t_eq "${waited[i]}" "$(grep -c '^sleep ' "$HOME/.fake/calls")" "seconds waited: $change"
        t_eq '{"commitTag":"v3.5.2"}' "$(cat "$HOME/seerr/committag.json")"; t_eq "1" "$(_backup_list | wc -l | tr -d ' ')"
        t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)" "$change"
        # As it was, for the next change
        fake_listen_none; rm -f "$HOME/unreadable"; echo 'OMBIPORT=5054' > "$HOME/.install/.ombi.lock"
        fake_ombi_unit inactive disabled; fake_ombi 0; rm -rf "${BACKUP_ROOT:?}"
    done
}
# The yes was to Ombi being stopped and disabled. Its route is gone by the time Ombi is reached, so
# Ombi would be installed first, which nobody accepted.
test_update_ends_when_the_route_is_gone_after_a_yes_that_named_no_install() {
    s_ombi_on; _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    _t_while_downloading "rm $HOME/.install/.ombi.lock"; _t_keep_the_record_of_the_change_undone
    ( _action_update 1 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_called '^confirm ombi'; _t_ombi_changed_and_was_left_alone
    t_contains "$(cat "$HOME/out")" "$HOME/.install/.ombi.lock"; t_contains "$(cat "$HOME/out")" "The change was undone"
    t_not_called '^sleep'                                             # at once: a route that is gone is not waited for
    t_eq '{"commitTag":"v3.5.2"}' "$(cat "$HOME/seerr/committag.json")"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    _ombi_state; t_eq "1 1" "$OMBI_ENABLED $OMBI_ACTIVE"
    # The action ended before it recorded that Ombi is being turned off: the record of the change
    # that is undone names nothing that would turn on again an Ombi this run never turned off
    t_eq "OMBI_OFF=" "$(grep '^OMBI_OFF=' "$HOME/marker-then")"
}
# A process of the proxy is still listed on the route's port for a moment after the proxy was started
# again or stopped. That is not Ombi coming back: the port is read again, and the update goes on once
# that process is gone.
test_update_goes_on_when_an_earlier_process_of_the_proxy_lets_go_of_its_port_in_time() {
    s_actions; _t_running_behind_the_proxy; fake_ombi_unit inactive disabled; fake_ombi 0
    _t_an_earlier_proxy_process_holds_the_port 2                  # listed twice, gone at the third read
    _action_update 1 0 1 <<< "n" > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Ready:"; t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"
    t_boxes_stand_alone "$(cat "$HOME/out")"
    t_eq "" "$(grep -E "Ombi's state changed|Undoing|OMBI PROXY CONFIRMATION|Accept that Ombi" "$HOME/out" || true)"
    t_eq 2 "$(grep -c '^sleep 1$' "$HOME/.fake/calls")"; t_nofile "$HOME/reads"
}
# A port that stays held ends the update as before: after 5 more reads, each a second after the last
test_update_ends_when_the_port_of_the_route_is_still_held_after_5_seconds() {
    s_actions; _t_running_behind_the_proxy; fake_ombi_unit inactive disabled; fake_ombi 0
    _t_an_earlier_proxy_process_holds_the_port 99; _t_keep_the_record_of_the_change_undone
    ( _action_update 1 0 1 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    _t_ombi_changed_and_was_left_alone
    t_contains "$(cat "$HOME/out")" "now node listens on the port of its route"; t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq 5 "$(grep -c '^sleep 1$' "$HOME/.fake/calls")"; t_eq 5 "$(grep -c '^sleep ' "$HOME/.fake/calls")"
    # The first read and the 5 that followed, from the stop of Seerr to where the undoing began
    t_eq 6 "$(awk '/^systemctl --user stop seerr$/ { on = 1 } /^undoing$/ { exit } on && /^ss / { n++ } END { print n + 0 }' "$HOME/.fake/calls")"
    t_eq '{"commitTag":"v3.5.2"}' "$(cat "$HOME/seerr/committag.json")"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
}
# The wait is for the port alone. An Ombi that is turned on meanwhile ends the update at once.
test_update_ends_at_once_when_ombi_is_turned_on_while_the_port_is_waited_for() {
    s_actions; _t_running_behind_the_proxy; fake_ombi_unit inactive disabled; fake_ombi 0
    _t_an_earlier_proxy_process_holds_the_port 3
    sleep() { _t_record "sleep $*"; _t_pass "${1:-0}"; fake_ombi_unit inactive enabled; }
    ( _action_update 1 0 1 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    _t_ombi_changed_and_was_left_alone
    t_contains "$(cat "$HOME/out")" "is now enabled or running"; t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq 1 "$(grep -c '^sleep 1$' "$HOME/.fake/calls")"
}
test_first_install_ends_when_the_route_is_gone_after_a_yes_that_named_no_install() {
    s_ombi_on; fx_none
    _t_while_downloading "rm $HOME/.install/.ombi.lock"
    ( trap _cleanup EXIT; _action_install 1 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_called '^confirm ombi'; t_called '^release fetch'; _t_ombi_changed_and_was_left_alone
    t_contains "$(cat "$HOME/out")" "$HOME/.install/.ombi.lock"; t_not_called '^sleep'
    t_not_called '^systemctl --user (stop|restart|enable)'; t_nofile "$HOME/seerr"; t_eq "" "$(_backup_list)"
    _ombi_state; t_eq "1 1" "$OMBI_ENABLED $OMBI_ACTIVE"
    t_eq "" "$(grep -E 'sudo box|Ombi off' "$HOME/out" || true)"
}
# A first install that ends there has changed nothing. The app folder an earlier build moved aside
# goes only when the build is about to replace it: it is still there, with everything in it.
_t_previous_tree() {
    (cd "$HOME" && find seerr.previous* | sort && find seerr.previous* -type f | sort | xargs cksum)
}
test_first_install_that_ends_when_ombi_has_changed_has_removed_nothing() {
    s_ombi_on; fx_none
    mkdir -p "$HOME/seerr.previous/dist" "$HOME/seerr.previous/config/logs"
    echo OLD > "$HOME/seerr.previous/dist/index.js"; echo '{"commitTag":"v3.5.2"}' > "$HOME/seerr.previous/committag.json"
    local before; before="$(_t_previous_tree)"
    _t_while_downloading "rm $HOME/.install/.ombi.lock"
    ( trap _cleanup EXIT; _action_install 1 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_called '^confirm ombi'; t_called '^release fetch'; _t_ombi_changed_and_was_left_alone
    t_eq "$before" "$(_t_previous_tree)"; t_eq "OLD" "$(cat "$HOME/seerr.previous/dist/index.js")"
    t_not_called '^systemctl --user (stop|restart|enable)'; t_nofile "$HOME/seerr"; t_eq "" "$(_backup_list)"
    _ombi_state; t_eq "1 1" "$OMBI_ENABLED $OMBI_ACTIVE"
}
# Clearing that folder takes time too, in which Ombi's route can go. So Ombi is read once more when
# the folder is cleared, right before the first command that changes it. An install that ends there
# leaves Ombi alone, and says what it has done already: nothing but that folder.
# What changes while the folder is cleared  $@ = the commands that change it
_t_while_clearing_previous() {
    T_MEANWHILE_CLEARING="$*"
    eval "t_real_clear_previous() $(declare -f _txn_clear_previous | tail -n +2)"
    _txn_clear_previous() { local rc=0; t_real_clear_previous "$@" || rc=$?; eval "$T_MEANWHILE_CLEARING"; return "$rc"; }
}
# $1 = what is said of ~/seerr.previous, "" when nothing is
_t_ombi_changed_once_previous_was_cleared() {
    local out; out="$(cat "$HOME/out")"
    t_called '^confirm ombi'; t_called '^release fetch'
    t_contains "$out" "Ombi's state changed while this action ran"; t_contains "$out" "($HOME/.install/.ombi.lock) is no longer there"
    t_contains "$out" "That was not accepted, so Ombi was not touched.${1:+ $1, and nothing else was changed.} Run this again"
    t_not_called '^sudo box (install|stop|disable|enable|start)'; t_not_called '^pkill'; t_not_called '^build'; t_not_called '^sleep'
    t_not_called '^systemctl --user (stop|restart|enable)'; t_nofile "$HOME/seerr"; t_eq "" "$(_backup_list)"
    # No question in the middle of it, and nothing about an Ombi that this run turned off
    t_eq "" "$(grep -iF '[y/n]' "$HOME/out" || true)"
    t_eq "" "$(grep -E 'OMBI PROXY CONFIRMATION|sudo box|Ombi off|turned Ombi off|Ready' "$HOME/out" || true)"
    _ombi_state; t_eq "1 1" "$OMBI_ENABLED $OMBI_ACTIVE"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}
test_first_install_leaves_ombi_alone_when_its_route_goes_while_the_previous_folder_is_removed() {
    s_ombi_on; fx_none; mkdir -p "$HOME/seerr.previous/dist" "$HOME/seerr.previous.kept-20200101-000000"
    echo OLD > "$HOME/seerr.previous/dist/index.js"
    _t_while_clearing_previous "rm $HOME/.install/.ombi.lock"
    ( trap _cleanup EXIT; _action_install 1 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    _t_ombi_changed_once_previous_was_cleared "The older app folder $HOME/seerr.previous was already removed"
    t_nofile "$HOME/seerr.previous"; t_eq "" "$(grep 'renamed' "$HOME/out" || true)"
}
# What the run installed for the build by then is named with it: that is changed too, and stays
test_first_install_that_ends_after_the_previous_folder_was_removed_names_the_tools_it_installed() {
    s_ombi_on; fx_none; mkdir -p "$HOME/seerr.previous/dist"
    echo OLD > "$HOME/seerr.previous/dist/index.js"
    # shellcheck disable=SC2329 # called by seerr.sh
    _deps() { _t_record "deps"; _build_tool_added "Node v22.24.0"; }
    _t_while_clearing_previous "rm $HOME/.install/.ombi.lock"
    ( trap _cleanup EXIT; _action_install 1 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "That was not accepted, so Ombi was not touched. The older app folder $HOME/seerr.previous was already removed, and nothing else of Seerr was changed. Installed for the build before that, and left in place: Node v22.24.0. Run this again"
}
# An update that cannot make its backup after the tools were installed says so as well
test_update_that_cannot_back_up_names_the_tools_it_installed() {
    s_actions; _t_running_ours standalone
    # shellcheck disable=SC2329 # called by seerr.sh
    _deps() { _t_record "deps"; _build_tool_added "nvm 0.42.0"; }
    # shellcheck disable=SC2329 # called by seerr.sh
    _backup_create() { return 1; }
    ( trap _cleanup EXIT; _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Could not make a backup. Nothing of Seerr was changed. Installed for the build before that, and left in place: nvm 0.42.0."
    t_eq "active" "$(systemctl --user is-active seerr)"; t_not_called '^build'
}
# A folder that holds data is not removed but kept under another name, which is the one named
test_first_install_leaves_ombi_alone_when_its_route_goes_while_the_previous_folder_is_renamed() {
    s_ombi_on; fx_none; mkdir -p "$HOME/seerr.previous/config/db" "$HOME/seerr.previous.kept-20200101-000000"
    echo OLD > "$HOME/seerr.previous/config/db/db.sqlite3"
    _t_while_clearing_previous "rm $HOME/.install/.ombi.lock"
    ( trap _cleanup EXIT; _action_install 1 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local kept; kept="$(find "$HOME" -maxdepth 1 -name 'seerr.previous.kept-*' ! -name '*-20200101-000000')"
    t_eq "OLD" "$(cat "$kept/config/db/db.sqlite3")"; t_nofile "$HOME/seerr.previous"
    _t_ombi_changed_once_previous_was_cleared "The older app folder $HOME/seerr.previous was already renamed to $kept"
}
# A folder kept earlier in the same second has the name already, and the folder is then moved into
# it: neither removed nor renamed, and said as what it is, with the place where it is now
test_first_install_says_where_the_previous_folder_went_when_a_folder_of_the_same_second_was_kept() {
    s_ombi_on; fx_none; fake_clock
    local kept; kept="$HOME/seerr.previous.kept-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$HOME/seerr.previous/config/db" "$kept"; echo EARLIER > "$kept/mine"
    echo OLD > "$HOME/seerr.previous/config/db/db.sqlite3"
    _t_while_clearing_previous "rm $HOME/.install/.ombi.lock"
    ( trap _cleanup EXIT; _action_install 1 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "OLD" "$(cat "$kept/seerr.previous/config/db/db.sqlite3")"; t_eq "EARLIER" "$(cat "$kept/mine")"; t_nofile "$HOME/seerr.previous"
    _t_ombi_changed_once_previous_was_cleared "The older app folder $HOME/seerr.previous was already moved into a folder kept in the same second, to $kept/seerr.previous"
    t_contains "$(cat "$HOME/out")" "An older install with its own settings or database was moved to $kept/seerr.previous"
    t_eq "" "$(grep -E 'was already (removed|renamed)' "$HOME/out" || true)"
}
# With no such folder nothing was removed, and nothing is said of one
test_first_install_leaves_ombi_alone_when_its_route_goes_right_before_ombi_is_reached() {
    s_ombi_on; fx_none; mkdir -p "$HOME/seerr.previous.kept-20200101-000000"
    _t_while_clearing_previous "rm $HOME/.install/.ombi.lock"
    ( trap _cleanup EXIT; _action_install 1 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    _t_ombi_changed_once_previous_was_cleared ""
    t_eq "" "$(grep -E 'older app folder|seerr\.previous' "$HOME/out" || true)"
}
# Ombi as it was accepted: the install goes on over the folder an earlier build left, and says nothing of it
test_first_install_behind_the_proxy_goes_on_once_the_previous_folder_is_cleared() {
    s_ombi_on; fx_none; mkdir -p "$HOME/seerr.previous/dist"; echo OLD > "$HOME/seerr.previous/dist/index.js"
    _action_install 1 0 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_called '^sudo box disable ombi'; t_contains "$(cat "$HOME/out")" "Ready:"; t_nofile "$HOME/seerr.previous"
    t_eq "" "$(grep -E "older app folder|Ombi's state changed" "$HOME/out" || true)"
}
# The yes was to Ombi being installed for its route and then turned off. With the route there by the
# time Ombi is reached it is turned off only, which is less than was accepted: the action goes on.
test_update_goes_on_when_the_route_is_there_after_a_yes_that_named_an_install() {
    s_actions; _t_running_ours; fake_ombi_unit active enabled; fake_ombi 1; _can_ask() { return 0; }
    s_proxy_answers
    _t_while_downloading "mkdir -p $HOME/.install; echo OMBIPORT=5054 > $HOME/.install/.ombi.lock"
    _action_update 1 0 1 < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Accept that Ombi will be installed and then disabled, and proceed? [y/N]: "
    t_not_called '^sudo box install'; t_called '^sudo box disable ombi'; t_contains "$(cat "$HOME/out")" "Ready:"
}

# --- The port Ombi ran on ---------------------------------------------------
# A route that names no port, and no port recorded anywhere: the one place that shows Ombi's port is
# the running Ombi process, which is gone once Ombi is stopped. The port that was read before Ombi
# was touched is the one the proxy is given, and it is recorded, so that the next run finds it.

# Ombi runs on port 5000 and says so on its command line alone; the proxy answers there once it listens
_t_only_the_ombi_process_shows_its_port() {
    echo 'OMBI=installed' > "$HOME/.install/.ombi.lock"
    s_proxy_answers
    t_eq "5000" "$(_detect_ombi_port)" "while Ombi runs"
}
_t_the_proxy_has_the_port_ombi_ran_on() {
    t_called '^sudo box disable ombi'; _ombi_state; t_eq "0 0" "$OMBI_ENABLED $OMBI_ACTIVE"
    t_eq "" "$(pgrep -u "$(whoami)" -fa 'Ombi')" "no process is left to show the port"
    t_contains "$(cat "$HOME/out")" "Ready:"
    t_eq "" "$(grep -E "Could not read Ombi's port|Undoing|turned Ombi off" "$HOME/out" || true)"
    t_eq "PROXY_PORT=5000" "$(grep -oE 'PROXY_PORT=[0-9]+' "$HOME/.config/systemd/user/seerr-proxy.service")"
    t_eq "1" "$(_t_ledger PROXY_PORT=5000)"; t_eq "1" "$(_t_ledger USE_OMBI_PROXY=1)"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}
test_update_gives_the_proxy_the_port_ombi_ran_on_when_nothing_else_names_it() {
    s_ombi_on; _t_running_ours standalone; _t_only_the_ombi_process_shows_its_port
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    _t_the_proxy_has_the_port_ombi_ran_on; t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"
    # The next run finds the port recorded, with Ombi off and nothing left to show it
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Ready:"; t_eq "1" "$(_t_ledger PROXY_PORT=5000)"
    t_eq "PROXY_PORT=5000" "$(grep -oE 'PROXY_PORT=[0-9]+' "$HOME/.config/systemd/user/seerr-proxy.service")"
}
test_first_install_gives_the_proxy_the_port_ombi_ran_on_when_nothing_else_names_it() {
    s_ombi_on; fx_none; _t_only_the_ombi_process_shows_its_port
    _action_install 1 0 > "$HOME/out" 2>&1; t_eq 0 "$?"
    _t_the_proxy_has_the_port_ombi_ran_on; t_eq "" "$(grep -E 'sudo box|Ombi off' "$HOME/out" || true)"
}
# The route is the host's own statement of the port. One that names a port once Ombi has made way is
# used, whatever was known of the port before.
test_update_uses_the_port_of_a_route_that_names_one_once_ombi_has_made_way() {
    s_proxy; _t_running_ours standalone; mkdir -p "$HOME/.install"; echo 'OMBI=installed' > "$HOME/.install/.ombi.lock"
    sed -i 's/^PROXY_PORT=.*/PROXY_PORT=6000/' "$HOME/.config/seerr/install.conf"
    t_eq "6000" "$(_detect_ombi_port)" "known before"
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_called '^ombi route'; t_contains "$(cat "$HOME/out")" "Ready:"
    t_eq "PROXY_PORT=5054" "$(grep -oE 'PROXY_PORT=[0-9]+' "$HOME/.config/systemd/user/seerr-proxy.service")"
    t_eq "1" "$(_t_ledger PROXY_PORT=5054)"
}
test_first_install_uses_the_port_of_a_route_that_names_one_once_ombi_has_made_way() {
    s_proxy; fx_none; mkdir -p "$HOME/.install" "$HOME/.config/seerr"; echo 'OMBI=installed' > "$HOME/.install/.ombi.lock"
    printf 'PROXY_PORT=6000\n' > "$HOME/.config/seerr/install.conf"
    t_eq "6000" "$(_detect_ombi_port)" "known before"
    _action_install 1 0 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_called '^ombi route'; t_contains "$(cat "$HOME/out")" "Ready:"
    t_eq "PROXY_PORT=5054" "$(grep -oE 'PROXY_PORT=[0-9]+' "$HOME/.config/systemd/user/seerr-proxy.service")"
    t_eq "1" "$(_t_ledger PROXY_PORT=5054)"
}
# What one action knew of the port is not the next one's: with no port to be read, the action ends
# as it did, whatever an earlier action of the same run had read
test_update_does_not_use_a_port_that_an_earlier_action_knew() {
    s_proxy; _t_running_ours
    _ensure_ombi_route() { _t_record "ombi route"; }                  # leaves no port to read
    ACTION_KNOWN_PORT=6000 ACTION_KNOWN_PORT_SOURCE=ledger ACTION_OMBI_PORT_READ=6000
    ( _action_update 1 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_called '^ombi route'; t_contains "$(cat "$HOME/out")" "Could not read Ombi's port"; t_not_called '^build'
    t_contains "$(cat "$HOME/out")" "The change was undone"; t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"
}
test_first_install_does_not_use_a_port_that_an_earlier_action_knew() {
    s_proxy; fx_none
    _ensure_ombi_route() { _t_record "ombi route"; }
    ACTION_KNOWN_PORT=6000 ACTION_KNOWN_PORT_SOURCE=ledger ACTION_OMBI_PORT_READ=6000
    ( trap _cleanup EXIT; _action_install 1 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_called '^ombi route'; t_contains "$(cat "$HOME/out")" "Could not read Ombi's port"; t_not_called '^build'
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"
}
# No route at the start, so no port is kept before Ombi is touched. The route that the action then
# has made names no port either: the one place that shows the port is the Ombi process that was
# installed with it, at the moment before it is stopped. The port read there is the proxy's.
_t_the_route_is_made_without_a_port() {
    _can_ask() { return 0; }; _t_box_makes_the_route 'OMBI=installed'
    s_proxy_answers
    t_nofile "$HOME/.install/.ombi.lock"; t_eq "" "$(_detect_ombi_port)" "no port is known at the start"
}
test_update_gives_the_proxy_the_port_ombi_ran_on_when_the_route_it_had_made_names_none() {
    s_actions; _t_running_ours; _t_the_route_is_made_without_a_port
    _action_update 1 0 1 < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_called '^sudo box install ombi'; t_eq "OMBI=installed" "$(cat "$HOME/.install/.ombi.lock")"
    _t_the_proxy_has_the_port_ombi_ran_on; t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"
    # The next run finds the port recorded, with Ombi off and nothing left to show it
    _action_update 1 0 1 < /dev/null > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Ready:"; t_eq "1" "$(_t_ledger PROXY_PORT=5000)"
}
test_first_install_gives_the_proxy_the_port_ombi_ran_on_when_the_route_it_had_made_names_none() {
    s_actions; fx_none; _t_the_route_is_made_without_a_port
    _action_install 1 0 < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_called '^sudo box install ombi'; t_eq "OMBI=installed" "$(cat "$HOME/.install/.ombi.lock")"
    _t_the_proxy_has_the_port_ombi_ran_on
}
# A route that the action has had made and that names a port: that port is the proxy's, not the one
# the Ombi process showed
_t_the_route_is_made_with_a_port() {
    _can_ask() { return 0; }; _t_box_makes_the_route 'OMBIPORT=5054'
    s_proxy_answers
}
_t_the_proxy_has_the_port_of_the_route() {
    t_called '^sudo box install ombi'; t_called '^sudo box disable ombi'; t_contains "$(cat "$HOME/out")" "Ready:"
    t_eq "PROXY_PORT=5054" "$(grep -oE 'PROXY_PORT=[0-9]+' "$HOME/.config/systemd/user/seerr-proxy.service")"
    t_eq "1" "$(_t_ledger PROXY_PORT=5054)"
}
test_update_uses_the_port_of_the_route_it_had_made_when_that_names_one() {
    s_actions; _t_running_ours; _t_the_route_is_made_with_a_port
    _action_update 1 0 1 < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    _t_the_proxy_has_the_port_of_the_route
}
test_first_install_uses_the_port_of_the_route_it_had_made_when_that_names_one() {
    s_actions; fx_none; _t_the_route_is_made_with_a_port
    _action_install 1 0 < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    _t_the_proxy_has_the_port_of_the_route
}
# Once Ombi has made way the port is settled in one order: the port the route names now; the port
# kept before Ombi was touched; the port read right before Ombi was stopped; what can still be read.
# Whichever is used is checked like any other, and named with where it was read.
test_the_proxy_port_is_settled_in_one_order() {
    local ledger="$HOME/.config/seerr/install.conf" lock="$HOME/.install/.ombi.lock"
    mkdir -p "${ledger%/*}" "$HOME/.install" "$HOME/seerr/dist"; fake_ombi 0
    # The route names a port: it wins over everything
    echo 'OMBIPORT=5054' > "$lock"; printf 'PROXY_PORT=6001\n' > "$ledger"
    ACTION_KNOWN_PORT=6000 ACTION_KNOWN_PORT_SOURCE=ledger ACTION_OMBI_PORT_READ=5000
    _action_settle_proxy_port; t_eq "5054|route" "$ACTION_KNOWN_PORT|$ACTION_KNOWN_PORT_SOURCE"
    # It names none: the port kept before Ombi was touched
    echo 'OMBI=installed' > "$lock"
    ACTION_KNOWN_PORT=6000 ACTION_KNOWN_PORT_SOURCE=unit ACTION_OMBI_PORT_READ=5000
    _action_settle_proxy_port; t_eq "6000|unit" "$ACTION_KNOWN_PORT|$ACTION_KNOWN_PORT_SOURCE"
    # Nothing was kept: the port read right before Ombi was stopped, also over what is read now
    ACTION_KNOWN_PORT="" ACTION_KNOWN_PORT_SOURCE="" ACTION_OMBI_PORT_READ=5000
    _action_settle_proxy_port; t_eq "5000|process" "$ACTION_KNOWN_PORT|$ACTION_KNOWN_PORT_SOURCE"
    rm -f "$ledger"
    ACTION_KNOWN_PORT="" ACTION_KNOWN_PORT_SOURCE="" ACTION_OMBI_PORT_READ=5000
    _action_settle_proxy_port; t_eq "5000|process" "$ACTION_KNOWN_PORT|$ACTION_KNOWN_PORT_SOURCE"
    # A port that is still recorded is named as recorded, not as shown by the process
    printf 'PROXY_PORT=6001\n' > "$ledger"
    ACTION_KNOWN_PORT="" ACTION_KNOWN_PORT_SOURCE="" ACTION_OMBI_PORT_READ=6001
    _action_settle_proxy_port; t_eq "6001|ledger" "$ACTION_KNOWN_PORT|$ACTION_KNOWN_PORT_SOURCE"
    # Nothing was read before Ombi was stopped: what can still be read
    ACTION_KNOWN_PORT="" ACTION_KNOWN_PORT_SOURCE="" ACTION_OMBI_PORT_READ=""
    _action_settle_proxy_port; t_eq "6001|ledger" "$ACTION_KNOWN_PORT|$ACTION_KNOWN_PORT_SOURCE"
    # The port read before Ombi was stopped is checked like any other, and named as the process's
    rm -f "$ledger"
    ACTION_KNOWN_PORT="" ACTION_KNOWN_PORT_SOURCE="" ACTION_OMBI_PORT_READ=80
    ( _action_settle_proxy_port ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "The port that the running Ombi process shows is 80, which is not a port an ordinary user can listen on (1024-65535), and the host's route for Ombi ($lock) names none."
    t_eq "" "$(grep 'Nothing was changed' "$HOME/out" || true)"
    # No port anywhere
    ACTION_KNOWN_PORT="" ACTION_KNOWN_PORT_SOURCE="" ACTION_OMBI_PORT_READ=""
    ( _action_settle_proxy_port ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Could not read Ombi's port from $lock"
}
# The route is made for real here: the port it reads before it stops Ombi is there for the action
test_making_way_for_the_proxy_leaves_the_port_it_read() {
    s_ombi_on; echo 'OMBI=installed' > "$HOME/.install/.ombi.lock"; ACTION_OMBI_PORT_READ=""
    _ensure_ombi_route > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "5000" "$ACTION_OMBI_PORT_READ"; t_eq "" "$(_detect_ombi_port)" "nothing shows the port once Ombi is stopped"
}

# --- Ombi is not left off without a word ------------------------------------

# The line of the output that holds the text, empty when there is none  $1 = text
_t_line_of() {
    grep -nF -- "$1" "$HOME/out" | head -n 1 | cut -d: -f1
}
_t_error_is_followed_by_the_ombi_commands() {
    local error enable start
    error="$(_t_line_of "$1")"; enable="$(_t_line_of 'sudo box enable ombi')"; start="$(_t_line_of 'sudo box start ombi')"
    if [[ -z "$error" || -z "$enable" || -z "$start" ]] || ((error >= enable || enable >= start)); then
        _t_die "expected [$1], then the two commands that turn Ombi on again: lines [$error] [$enable] [$start]"
    fi
}
test_a_first_install_whose_build_fails_says_that_ombi_was_left_off() {
    s_ombi_on; fx_none
    ( trap _cleanup EXIT; _seerr_build() { _fail "Failed to build Seerr"; }; _action_install 1 0 ) > "$HOME/out" 2>&1
    t_eq 1 "$?"; t_called '^sudo box disable ombi'
    _t_error_is_followed_by_the_ombi_commands "Failed to build Seerr"; t_nofile "$LOCK_FILE"
    # The same for a run that is interrupted there
    fake_ombi_unit active enabled; fake_ombi 1
    ( trap _cleanup EXIT; _seerr_build() { echo "interrupted here"; exit 143; }; _action_install 1 0 ) > "$HOME/out" 2>&1
    t_eq 143 "$?"; _t_error_is_followed_by_the_ombi_commands "interrupted here"; t_nofile "$LOCK_FILE"
}
test_a_first_install_that_fails_before_ombi_is_touched_says_nothing_about_ombi() {
    s_ombi_on; fx_none
    ( trap _cleanup EXIT; _release_fetch() { _fail "Download failed"; }; _action_install 1 0 ) > "$HOME/out" 2>&1
    t_eq 1 "$?"; t_not_called '^sudo box (stop|disable)'; t_eq "" "$(grep -E 'sudo box|Ombi off' "$HOME/out" || true)"
}
test_a_first_install_that_succeeds_says_nothing_about_ombi() {
    s_ombi_on; fx_none; local before; before="$(trap -p EXIT)"
    _action_install 1 0 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_called '^sudo box disable ombi'; t_contains "$(cat "$HOME/out")" "Ready:"
    t_eq "" "$(grep -E 'sudo box|Ombi off' "$HOME/out" || true)"
    # Whatever ends the run later says nothing either: the exit trap is as it was
    t_eq "$before" "$(trap -p EXIT)"
}
test_the_run_after_one_killed_with_ombi_turned_off_says_so() {
    s_ombi_on; _t_running_ours
    # Killed in the build: nothing of that run cleans up
    ( _seerr_build() { exit 137; }; _action_update 1 0 1 ) > /dev/null 2>&1
    t_file "$MARKER_FILE"; t_called '^sudo box disable ombi'; t_eq "enable start" "$(_marker_get OMBI_OFF)"
    _txn_prepare update 0 > "$HOME/out" 2>&1
    t_contains "$(cat "$HOME/out")" "An earlier run turned Ombi off, and it is still off"
    t_contains "$(cat "$HOME/out")" "sudo box enable ombi"; t_contains "$(cat "$HOME/out")" "sudo box start ombi"
    t_nofile "$MARKER_FILE"; t_eq "active" "$(systemctl --user is-active seerr)"
}

# --- What turns Ombi on again is kept on record -------------------------------
# A run can end with Ombi off and nobody to tell: its terminal is gone, or it was killed. What turns
# Ombi on again is written down before Ombi is touched, and the next run says it.

# How many lines of the output hold the text  $1 = text
_t_lines_with() {
    grep -cF -- "$1" "$HOME/out" || true
}
# The next run says once that an earlier run left Ombi off, with both commands, and runs neither
_t_the_next_run_says_it_once() {
    _txn_prepare "$@" > "$HOME/out" 2>&1
    t_contains "$(cat "$HOME/out")" "An earlier run turned Ombi off and ended before it could say so, and it is still off"
    t_eq "1 1 1" "$(_t_lines_with 'turned Ombi off') $(_t_lines_with 'sudo box enable ombi') $(_t_lines_with 'sudo box start ombi')"
    t_not_called '^sudo box (enable|start) ombi'; t_nofile "$OMBI_OFF_FILE"
    # And the run after that says nothing
    _txn_prepare "$@" > "$HOME/out" 2>&1
    t_eq "" "$(grep -E 'turned Ombi off|sudo box' "$HOME/out" || true)"
}
# The record as it is when the first command reaches Ombi is kept in ~/record-then
_t_keep_the_record_as_ombi_is_reached() {
    sudo() { [[ "${1:-}" != "box" || -e "$HOME/record-then" ]] || cp "$OMBI_OFF_FILE" "$HOME/record-then"; _t_sudo "$@"; }
}

test_a_first_install_records_what_turns_ombi_on_again_before_ombi_is_touched() {
    s_ombi_on; fx_none; _t_keep_the_record_as_ombi_is_reached
    _action_install 1 0 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "box stop ombi" "$(grep -m1 '^sudo box' "$HOME/.fake/calls" | cut -d' ' -f2-)"
    t_eq "enable start" "$(cat "$HOME/record-then")"
    # The install is in place behind the proxy, where Ombi is meant to be off
    t_contains "$(cat "$HOME/out")" "Ready:"; t_nofile "$OMBI_OFF_FILE"
}
test_an_update_records_what_turns_ombi_on_again_before_ombi_is_touched() {
    s_ombi_on; _t_running_ours; _t_keep_the_record_as_ombi_is_reached
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "box stop ombi" "$(grep -m1 '^sudo box' "$HOME/.fake/calls" | cut -d' ' -f2-)"
    t_eq "enable start" "$(cat "$HOME/record-then")"
    t_contains "$(cat "$HOME/out")" "Ready:"; t_nofile "$OMBI_OFF_FILE"
}
# Only what was on is on record, and nothing at all for an Ombi that was off already
test_the_record_names_only_what_was_on() {
    mkdir -p "$BACKUP_ROOT"
    fake_ombi_unit active disabled; fake_ombi 1; TXN_OMBI_WAS_ENABLED=0 TXN_OMBI_WAS_RUNNING=1
    _stop_and_disable_ombi 5054 > /dev/null; t_eq "start" "$(cat "$OMBI_OFF_FILE")"
    rm -f "$OMBI_OFF_FILE"
    fake_ombi_unit inactive disabled; fake_ombi 0; TXN_OMBI_WAS_ENABLED=0 TXN_OMBI_WAS_RUNNING=0
    _stop_and_disable_ombi 5054 > /dev/null; t_nofile "$OMBI_OFF_FILE"
}
test_ombi_is_not_touched_when_the_record_cannot_be_written() {
    fake_ombi_unit active enabled; fake_ombi 1; TXN_OMBI_WAS_ENABLED=1 TXN_OMBI_WAS_RUNNING=1
    mkdir -p "${BACKUP_ROOT%/*}"; echo x > "$BACKUP_ROOT"       # a file where the folder would be
    ( _stop_and_disable_ombi 5054 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Could not write $OMBI_OFF_FILE"; t_not_called '^sudo box'
    _ombi_state; t_eq "1 1" "$OMBI_ENABLED $OMBI_ACTIVE"
}

# The install is in place, but Seerr does not answer: Ombi is off, and that is said there and then
test_a_first_install_whose_seerr_never_answers_says_that_ombi_was_left_off() {
    s_ombi_on; fx_none
    ( trap _cleanup EXIT; _wait_for_seerr() { return 1; }; _action_install 1 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_called '^sudo box disable ombi'
    _t_error_is_followed_by_the_ombi_commands "Seerr did not start answering"
    # Once, at the terminal: not again as the run ends, and not by the next run
    t_eq "1 1" "$(_t_lines_with 'sudo box enable ombi') $(_t_lines_with 'sudo box start ombi')"
    t_nofile "$OMBI_OFF_FILE"; t_nofile "$LOCK_FILE"
}
test_a_first_install_that_does_not_answer_through_the_proxy_says_that_ombi_was_left_off() {
    s_ombi_on; fx_none
    fake_http "127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status" 502 'Bad Gateway'
    ( trap _cleanup EXIT; _action_install 1 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    _t_error_is_followed_by_the_ombi_commands "through the proxy, so that address is not ready"
    t_eq "1 1" "$(_t_lines_with 'sudo box enable ombi') $(_t_lines_with 'sudo box start ombi')"
    t_nofile "$OMBI_OFF_FILE"; t_nofile "$LOCK_FILE"
}
# A step that fails says so at the terminal, and what is said there is not said again
test_a_first_install_whose_step_fails_leaves_no_record() {
    s_ombi_on; fx_none
    ( trap _cleanup EXIT; _seerr_build() { _fail "Failed to build Seerr"; }; _action_install 1 0 ) > "$HOME/out" 2>&1
    t_eq 1 "$?"; _t_error_is_followed_by_the_ombi_commands "Failed to build Seerr"; t_nofile "$OMBI_OFF_FILE"
}
# An interrupt can come from a terminal that is gone, so what it prints may never be read
test_a_first_install_that_is_interrupted_leaves_the_record_for_the_next_run() {
    s_ombi_on; fx_none
    ( trap _cleanup EXIT; _seerr_build() { exit 143; }; _action_install 1 0 ) > "$HOME/out" 2>&1; t_eq 143 "$?"
    t_eq "enable start" "$(cat "$OMBI_OFF_FILE")"
    _t_the_next_run_says_it_once install 1
}
# After a hangup the run ends with the status of whatever command came last, which can be 1 as after
# a step that failed. Only a step that said why it failed counts as said at a terminal.
test_a_first_install_that_ends_with_status_1_without_a_word_leaves_the_record() {
    s_ombi_on; fx_none
    ( trap _cleanup EXIT; _seerr_build() { exit 1; }; _action_install 1 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "enable start" "$(cat "$OMBI_OFF_FILE")"
    _t_the_next_run_says_it_once install 1
}
# Killed outright: nothing of that run says or cleans up anything, and it left no marker
test_a_first_install_that_is_killed_leaves_the_record_for_the_next_run() {
    s_ombi_on; fx_none
    ( _seerr_build() { command kill -KILL "$BASHPID"; }; _action_install 1 0 ) > /dev/null 2>&1; t_eq 137 "$?"
    t_nofile "$MARKER_FILE"; t_eq "enable start" "$(cat "$OMBI_OFF_FILE")"
    _ombi_state; t_eq "0 0" "$OMBI_ENABLED $OMBI_ACTIVE"
    _t_the_next_run_says_it_once install 1
}

# A hangup undoes the change without asking, and names the commands to a terminal that is gone
test_an_update_that_is_interrupted_leaves_the_record_for_the_next_run() {
    s_ombi_on; _t_running_ours
    ( trap _cleanup EXIT; _seerr_build() { exit 129; }; _action_update 1 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Undoing the change: interrupted"; t_contains "$(cat "$HOME/out")" "sudo box enable ombi"
    t_nofile "$MARKER_FILE"; t_eq "enable start" "$(cat "$OMBI_OFF_FILE")"
    _ombi_state; t_eq "0 0" "$OMBI_ENABLED $OMBI_ACTIVE"
    _t_the_next_run_says_it_once update 0
}
# The question about Ombi was answered at a terminal, either way: the user knows
test_an_update_that_is_undone_at_a_terminal_leaves_no_record() {
    s_ombi_on; _t_running_ours
    local answer
    for answer in n y; do
        fake_ombi_unit active enabled; fake_ombi 1
        ( _seerr_build() { _fail "Failed to build Seerr"; }; _action_update 1 0 1 ) <<< "$answer" > "$HOME/out" 2>&1; t_eq 1 "$?"
        t_contains "$(cat "$HOME/out")" "Ombi was on before this action. Turn it on again?"
        t_contains "$(cat "$HOME/out")" "The change was undone"; t_nofile "$OMBI_OFF_FILE"
    done
    _ombi_state; t_eq "1 1" "$OMBI_ENABLED $OMBI_ACTIVE"
}
# The terminal went while the question was open: no answer could be read
test_an_update_that_is_undone_with_nobody_to_answer_leaves_the_record() {
    s_ombi_on; _t_running_ours
    ( _seerr_build() { _fail "Failed to build Seerr"; }; _action_update 1 0 1 ) < /dev/null > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "The change was undone"; t_eq "enable start" "$(cat "$OMBI_OFF_FILE")"
    _t_the_next_run_says_it_once update 0
}
# The marker of a killed run says the same as the record: it is said once
test_the_run_after_one_killed_with_ombi_turned_off_says_so_once() {
    s_ombi_on; _t_running_ours
    ( _seerr_build() { exit 137; }; _action_update 1 0 1 ) > /dev/null 2>&1
    t_file "$MARKER_FILE"; t_eq "enable start" "$(cat "$OMBI_OFF_FILE")"
    _txn_prepare update 0 > "$HOME/out" 2>&1
    t_eq "1 1 1" "$(_t_lines_with 'turned Ombi off') $(_t_lines_with 'sudo box enable ombi') $(_t_lines_with 'sudo box start ombi')"
    t_nofile "$MARKER_FILE"; t_nofile "$OMBI_OFF_FILE"
}
# Only what is still off is named, and nothing once Ombi is on again
test_the_next_run_names_only_what_is_still_off_of_ombi() {
    s_actions; _t_running_ours; mkdir -p "$BACKUP_ROOT"
    echo "enable start" > "$OMBI_OFF_FILE"; fake_ombi_unit inactive enabled; fake_ombi 0
    _txn_prepare update 0 > "$HOME/out" 2>&1
    t_eq "0 1" "$(_t_lines_with 'sudo box enable ombi') $(_t_lines_with 'sudo box start ombi')"; t_nofile "$OMBI_OFF_FILE"
    echo "enable start" > "$OMBI_OFF_FILE"; fake_ombi_unit active enabled; fake_ombi 1
    _txn_prepare update 0 > "$HOME/out" 2>&1
    t_eq "" "$(grep -E 'turned Ombi off|sudo box' "$HOME/out" || true)"; t_nofile "$OMBI_OFF_FILE"
    # A record that names nothing this script would run says nothing, and runs nothing
    printf 'remove; rm -rf /\n' > "$OMBI_OFF_FILE"; fake_ombi_unit inactive disabled; fake_ombi 0
    _txn_prepare update 0 > "$HOME/out" 2>&1
    t_eq "" "$(grep -E 'turned Ombi off|sudo box' "$HOME/out" || true)"; t_nofile "$OMBI_OFF_FILE"; t_not_called '^sudo box'
}

test_first_install_behind_the_proxy_needs_a_yes_at_a_terminal() {
    s_actions; fx_none
    ( trap _cleanup EXIT; _action_install 1 0 <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "has to be accepted at a terminal"
    t_not_called '^sudo box'; t_not_called '^release fetch'; _t_no_backup_and_nothing_stopped
}
test_failed_start_after_build_rolls_back_app_and_database() {
    s_actions; _t_running_ours; local db; db="$(_t_sum "$HOME/.config/seerr/db/db.sqlite3")"
    _service() { echo MIGRATED > "$HOME/.config/seerr/db/db.sqlite3"; fake_unit seerr.service failed enabled; return 0; }
    ( _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "$db" "$(_t_sum "$HOME/.config/seerr/db/db.sqlite3")"; t_eq '{"commitTag":"v3.5.2"}' "$(cat "$HOME/seerr/committag.json")"
    t_eq "active" "$(systemctl --user is-active seerr)"; t_nofile "$HOME/seerr.previous"
    t_contains "$(cat "$HOME/out")" "The change was undone"; t_eq "" "$(grep Ready "$HOME/out" || true)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}
test_a_failed_build_of_a_base_install_ends_as_it_began() {
    s_actions; _t_running_base; local before rel; before="$(_t_app_tree)"
    _seerr_build() { mv "$SEERR_DIR" "$SEERR_PREVIOUS_DIR"; mkdir -p "$SEERR_DIR/config/db"; _fail "Failed to build Seerr"; }
    ( _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "$before" "$(_t_app_tree)"; t_nofile "$HOME/seerr.previous"
    t_eq "fx_base" "$(cat "$HOME/seerr/config/db/db.sqlite3")"
    for rel in "${ADOPT_FILES[@]}"; do t_nofile "$HOME/.config/seerr/$rel"; t_nofile "$HOME/.config/seerr/$rel.adopt-tmp"; done
    t_nofile "$HOME/.config/seerr/install.conf"
    t_eq "active enabled" "$(systemctl --user is-active seerr) $(systemctl --user is-enabled seerr)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_eq "" "$(grep Ready "$HOME/out" || true)"
    t_contains "$(cat "$HOME/out")" "The change was undone: Failed to build Seerr"
    _detect; t_eq "legacy 1 0" "$DET_DATA_KIND $DET_LEGACY_HAS_DATA $DET_HOME_HAS_DATA"
}
test_a_carry_over_that_fails_is_undone() {
    s_actions; _t_running_base; local before; before="$(_t_app_tree)"
    _adopt_place_data() { echo HALF > "$CONFIG_DIR/settings.json"; return 1; }
    ( _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "$before" "$(_t_app_tree)"; t_nofile "$HOME/.config/seerr/settings.json"; t_not_called '^build'
    t_eq "active" "$(systemctl --user is-active seerr)"
}
test_an_interrupt_in_the_settings_step_rolls_back() {
    s_actions; _t_running_base; local before; before="$(_t_app_tree)"
    (
        trap _cleanup EXIT; trap 'exit 143' TERM
        _settings_apply() {
            command sleep 0.05
            # The script's own leftover, and the copies a user makes while the change runs
            echo WORK > "$CONFIG_DIR/.seerr-work.settings.aB3dE6"; _t_user_copies
            echo STAGED > "$CONFIG_DIR/settings.json.adopt-tmp"
            _t_record "settings step"
            kill -TERM "$BASHPID"
            _t_record "went on after the signal"
        }
        _action_update 0 0 1
    ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_called '^settings step'; t_not_called '^went on'
    t_eq "$before" "$(_t_app_tree)"; t_nofile "$HOME/seerr.previous"; t_nofile "$HOME/.config/seerr/settings.json"
    t_eq "active" "$(systemctl --user is-active seerr)"              # the old install runs again
    _t_user_copies_are_kept
    t_nofile "$HOME/.config/seerr/.seerr-work.settings.aB3dE6"; t_nofile "$HOME/.config/seerr/settings.json.adopt-tmp"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_contains "$(cat "$HOME/out")" "Undoing the change: interrupted"
}
test_a_kept_change_leaves_no_working_copies_of_the_settings() {
    s_actions; _t_running_ours
    eval "_t_settings_apply() $(declare -f _settings_apply | tail -n +2)"
    _settings_apply() {
        command sleep 0.05
        echo WORK > "$CONFIG_DIR/.seerr-work.settings.aB3dE6"; _t_user_copies
        _t_settings_apply "$@"
    }
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    _t_user_copies_are_kept; t_nofile "$HOME/.config/seerr/.seerr-work.settings.aB3dE6"
}
test_no_ready_after_a_restore_that_failed() {
    s_actions; _t_running_ours
    _service() { fake_unit seerr.service failed enabled; return 0; }
    _backup_restore_all() { return 1; }
    ( _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "" "$(grep Ready "$HOME/out" || true)"; t_not_called '^systemctl --user start seerr'
    t_file "$MARKER_FILE"; t_contains "$(cat "$HOME/out")" "Seerr and the proxy were not started"
}
# A proxy that ran before the change runs on through a restore: it is not said to be stopped
test_a_restore_that_failed_says_that_the_proxy_still_runs() {
    _t_running_behind_todays_proxy
    _service() { fake_unit seerr.service failed enabled; return 0; }
    _backup_restore_all() { return 1; }
    ( _action_update 1 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "active" "$(systemctl --user is-active seerr-proxy)"
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "Not everything could be put back, so Seerr was not started. The proxy still runs"
    t_eq "" "$(grep 'Seerr and the proxy were not started' <<< "$out" || true)" "$out"
}
# With no app folder before the change there is none to put back, and the build that failed must not
# stay where the next run would take it for the installed version
test_a_rollback_without_an_app_folder_before_moves_the_failed_build_aside() {
    s_actions; fx_data_only
    # A version that does not start, and so does not answer
    _service() { fake_unit seerr.service failed enabled; curl() { _t_record "curl $*"; return 7; }; }
    ( _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_called '^build'; t_nofile "$HOME/seerr"; t_nofile "$HOME/seerr.previous"
    local -a failed=("$HOME"/seerr.failed-*)
    t_eq 1 "${#failed[@]}"; t_eq '{"commitTag":"v9.9.9"}' "$(cat "${failed[0]}/committag.json")"
    t_contains "$(cat "$HOME/out")" "was moved to ${failed[0]}"; t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq "fx_data_only" "$(cat "$HOME/.config/seerr/db/db.sqlite3")"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    _detect; t_eq "" "$DET_VERSION"
}
test_a_rollback_with_an_app_folder_before_sets_nothing_aside() {
    s_actions; _t_running_ours
    _service() { fake_unit seerr.service failed enabled; return 0; }
    ( _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq '{"commitTag":"v3.5.2"}' "$(cat "$HOME/seerr/committag.json")"
    t_eq "" "$(find "$HOME" -maxdepth 1 -name 'seerr.failed-*')"; t_eq "" "$(grep 'was moved to' "$HOME/out" || true)"
    t_eq "" "$(grep 'build that failed' "$HOME/out" || true)"
}
# The app folder that was put back is the install, also while Seerr is down: it is never taken for
# the build that failed
test_a_rollback_never_moves_aside_the_app_folder_it_put_back() {
    s_actions; fx_ours standalone; fake_unit seerr.service inactive enabled
    _service() { fake_unit seerr.service failed enabled; curl() { _t_record "curl $*"; return 7; }; }
    ( _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_called '^build'; t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq '{"commitTag":"v3.5.2"}' "$(cat "$HOME/seerr/committag.json")"; t_file "$HOME/seerr/dist/index.js"
    t_eq "" "$(find "$HOME" -maxdepth 1 -name 'seerr.failed-*')"; t_eq "" "$(grep 'build that failed' "$HOME/out" || true)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}
# A failed build that is still running is not moved from under its process
test_a_failed_build_is_not_moved_aside_while_seerr_runs_from_it() {
    s_actions; fx_data_only
    _txn_prepare update 0 > /dev/null; TXN_APP_BEFORE=0; _txn_begin full 1 > /dev/null
    _seerr_build; fake_unit seerr.service active enabled 4242 0
    _txn_failed_build_aside > "$HOME/out"
    t_file "$HOME/seerr/committag.json"; t_contains "$(cat "$HOME/out")" "Seerr is running"
    systemctl --user stop seerr; _txn_failed_build_aside > "$HOME/out"
    t_nofile "$HOME/seerr"; t_file "$HOME"/seerr.failed-*/committag.json
    _txn_failed_build_aside > "$HOME/out"; t_eq "" "$(cat "$HOME/out")"       # nothing is left to move
    TXN_ACTIVE=0; _marker_clear
}
test_taken_port_is_replaced() {
    s_actions; fx_ours standalone; fake_listen 12345 qbittorrent; _port() { echo 15000; }
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq "15000" "$(_env_conf_get PORT)"
    t_contains "$(cat "$HOME/out")" "12345"; t_eq "1" "$(_t_ledger SEERR_PORT=15000)"
}
# When the listening ports cannot be read, nothing says that the port is taken: it is kept
test_a_port_that_cannot_be_checked_is_kept() {
    s_actions; _t_running_ours
    ss() { return 1; }
    _port() { _t_record "port picked"; echo 15000; }
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "12345" "$(_env_conf_get PORT)"; t_not_called '^port picked'; t_eq "1" "$(_t_ledger SEERR_PORT=12345)"
    t_contains "$(cat "$HOME/out")" "could not be checked"; t_eq "" "$(grep 'is not free' "$HOME/out" || true)"
}

# --- The steps after the build ----------------------------------------------

# Seerr writes settings.json itself, so the file is brought up to date before Seerr is started
test_settings_are_brought_up_to_date_before_seerr_is_started() {
    s_actions; _t_running_ours
    eval "_t_settings_apply() $(declare -f _settings_apply | tail -n +2)"
    _settings_apply() { _t_record "settings step"; _t_settings_apply "$@"; }
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    _called_in_order '^settings step' '^systemctl --user restart seerr$'
}
test_a_ledger_that_cannot_be_written_undoes_the_update() {
    s_actions; _t_running_ours; local ledger; ledger="$(cat "$HOME/.config/seerr/install.conf")"
    ( _save_ledger() { return 1; }; _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "install.conf"; t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq '{"commitTag":"v3.5.2"}' "$(cat "$HOME/seerr/committag.json")"; t_eq "$ledger" "$(cat "$HOME/.config/seerr/install.conf")"
    t_eq "" "$(grep Ready "$HOME/out" || true)"; t_eq "active" "$(systemctl --user is-active seerr)"
}
test_save_ledger_says_when_it_could_not_write() {
    fx_ours standalone
    _save_ledger 0 12345 10.0.0.5 "" "" 0 0; t_eq 0 "$?"
    rm "$HOME/.config/seerr/install.conf"; mkdir "$HOME/.config/seerr/install.conf"       # nothing can be written there
    _save_ledger 0 12345 10.0.0.5 "" "" 0 0 2> /dev/null; t_eq 1 "$?"
    t_eq "" "$(find "$HOME/.config/seerr" -name '.seerr-work.*')"
}
# A write that stops half way, as on a full disk, leaves what the file held
test_save_ledger_keeps_the_old_file_when_the_write_fails() {
    fx_ours standalone; local before; before="$(< "$HOME/.config/seerr/install.conf")"
    # shellcheck disable=SC2329 # called by seerr.sh
    cat() { printf 'USE_OMBI'; return 1; }
    _save_ledger 1 999 127.0.0.1 5054 /x/ombi 0 0 2> /dev/null; t_eq 1 "$?"
    unset -f cat
    t_eq "$before" "$(< "$HOME/.config/seerr/install.conf")"
    t_eq "" "$(find "$HOME/.config/seerr" -name '.seerr-work.*')"
    _save_ledger 1 999 127.0.0.1 5054 /x/ombi 0 0; t_eq 0 "$?"; _load_ledger; t_eq "999" "$LEDGER_SEERR_PORT"
    t_eq "600" "$(stat -c %a "$HOME/.config/seerr/install.conf")"
    t_eq "" "$(find "$HOME/.config/seerr" -name '.seerr-work.*')"
}
test_a_proxy_that_cannot_be_turned_off_undoes_the_update() {
    s_proxy; _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    ( _disable_proxy_service() { return 1; }; _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "could not be turned off"; t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_file "$HOME/.config/systemd/user/seerr-proxy.service"; t_eq "1" "$(_t_ledger USE_OMBI_PROXY=1)"
}
test_disable_proxy_service_says_when_the_proxy_is_still_there() {
    fx_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0; echo js > "$HOME/seerr/proxy.mjs"
    _disable_proxy_service > /dev/null; t_eq 0 "$?"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_nofile "$HOME/seerr/proxy.mjs"
    _disable_proxy_service > "$HOME/out"; t_eq 0 "$?"; t_eq "" "$(cat "$HOME/out")"      # nothing to turn off
    # The unit file cannot be removed
    fx_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    rm() { [[ "$*" != *seerr-proxy.service* ]] || return 1; command rm "$@"; }
    _disable_proxy_service > "$HOME/out" 2>&1; t_eq 1 "$?"; t_contains "$(cat "$HOME/out")" "seerr-proxy.service"
    unset -f rm
    # The proxy does not stop
    fake_unit seerr-proxy.service active enabled 4300 0
    systemctl() { [[ "$*" != "--user disable --now seerr-proxy" ]] || return 1; t_systemctl "$@"; }
    _disable_proxy_service > "$HOME/out" 2>&1; t_eq 1 "$?"; t_contains "$(cat "$HOME/out")" "could not be stopped"
    t_file "$HOME/.config/systemd/user/seerr-proxy.service"
}
test_update_to_the_proxy_stops_when_ombis_port_cannot_be_read() {
    s_proxy; _t_running_ours
    _ensure_ombi_route() { _t_record "ombi route"; }                  # leaves no port to read
    ( _action_update 1 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_called '^ombi route'; t_contains "$(cat "$HOME/out")" "Could not read Ombi's port"; t_not_called '^build'
    t_contains "$(cat "$HOME/out")" "The change was undone"; t_eq "active" "$(systemctl --user is-active seerr)"
}
test_the_proxy_port_is_never_given_to_seerr() {
    s_proxy; _t_running_ours; sed -i 's/^PORT=.*/PORT=5054/' "$HOME/seerr/env.conf"
    _port() { [[ "$3" == "5054" ]] || _t_die "the proxy's port was not excluded"; echo 15000; }
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "15000" "$(_env_conf_get PORT)"
    t_eq "TARGET_PORT=15000" "$(grep -oE 'TARGET_PORT=[0-9]+' "$HOME/.config/systemd/user/seerr-proxy.service")"
}
test_a_second_update_changes_nothing() {
    s_actions; _t_running_base; fake_clock
    _action_update 0 0 1 >/dev/null 2>&1
    _detect; t_eq "0" "$DET_LEGACY_HAS_DATA"; t_eq "home" "$DET_DATA_KIND"
    local s d e; s="$(_t_sum "$HOME/.config/seerr/settings.json")"; d="$(_t_sum "$HOME/.config/seerr/db/db.sqlite3")"
    e="$(_t_sum "$HOME/seerr/env.conf")"
    fake_clock_step 60                                        # backups are listed by the time in their names
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$s" "$(_t_sum "$HOME/.config/seerr/settings.json")"; t_eq "$d" "$(_t_sum "$HOME/.config/seerr/db/db.sqlite3")"
    t_eq "$e" "$(_t_sum "$HOME/seerr/env.conf")"; t_contains "$(cat "$HOME/out")" "settings.json was not changed"
    local -a backups=(); mapfile -t backups < <(_backup_list)
    t_eq 2 "${#backups[@]}" "backups"
    [[ -d "${backups[1]}/app-config" ]] || _t_die "the first run's backup holds no data from the app folder"
    t_nofile "${backups[0]}/app-config"                       # the second run found nothing to carry over
    t_eq "0" "$(find "$HOME/seerr" -maxdepth 1 -name 'config.*' | wc -l | tr -d ' ')"
}
test_a_second_update_behind_the_proxy_changes_nothing_in_the_settings() {
    s_proxy; _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    _action_update 1 1 1 >/dev/null 2>&1
    local s; s="$(_t_sum "$HOME/.config/seerr/settings.json")"
    _action_update 1 1 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$s" "$(_t_sum "$HOME/.config/seerr/settings.json")"; t_contains "$(cat "$HOME/out")" "settings.json was not changed"
}
test_update_after_the_base_script_reinstalled_over_leftovers_loses_no_data() {
    s_actions; _t_running_base; rm "$HOME/seerr/committag.json"       # the base script writes none
    mkdir -p "$HOME/seerr.previous/dist"; echo OLDER > "$HOME/seerr.previous/dist/index.js"
    local db s; db="$(_t_sum "$HOME/seerr/config/db/db.sqlite3")"; s="$(_t_sum "$HOME/seerr/config/settings.json")"
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$db" "$(_t_sum "$HOME/.config/seerr/db/db.sqlite3")"; t_eq "$s" "$(_t_sum "$HOME/.config/seerr/settings.json")"
    t_eq "$db" "$(_t_sum "$HOME"/seerr/config.adopted-*/db/db.sqlite3)"
    t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"; t_nofile "$HOME/seerr.previous"
}
test_update_keeps_data_found_in_an_older_previous_folder() {
    s_actions; _t_running_base; rm "$HOME/seerr/committag.json"
    mkdir -p "$HOME/seerr.previous/config/db"; echo OLDER > "$HOME/seerr.previous/config/db/db.sqlite3"
    local db; db="$(_t_sum "$HOME/seerr/config/db/db.sqlite3")"
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$db" "$(_t_sum "$HOME/.config/seerr/db/db.sqlite3")"
    t_eq "OLDER" "$(cat "$HOME"/seerr.previous.kept-*/config/db/db.sqlite3)"
}
test_update_asks_before_building_the_release_that_is_installed() {
    s_actions; _t_running_ours; LATEST_RELEASE_TAG=v3.5.2
    _action_update 0 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?"             # no terminal: the answer is no
    t_contains "$(cat "$HOME/out")" "Skipping reinstall"; _t_no_backup_and_nothing_stopped
    _can_ask() { return 0; }
    _action_update 0 0 0 < <(printf 'n\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Already on latest release (v3.5.2). Reinstall anyway?"; _t_no_backup_and_nothing_stopped
    _action_update 0 0 0 < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"
}
test_update_does_not_ask_when_data_waits_or_the_mode_changes() {
    s_proxy; _t_running_base; LATEST_RELEASE_TAG=v3.5.2
    _action_update 0 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?"             # data waits in the app folder
    t_eq "" "$(grep 'Already on latest' "$HOME/out" || true)"; t_file "$HOME/.config/seerr/db/db.sqlite3"
    LATEST_RELEASE_TAG=v9.9.9
    _action_update 1 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?"             # the mode changes
    t_eq "" "$(grep 'Already on latest' "$HOME/out" || true)"; t_eq "1" "$(_t_ledger USE_OMBI_PROXY=1)"
}

# --- An invalid settings.json, and an env.conf that cannot be edited --------

test_invalid_settings_can_fall_back_to_the_old_file() {
    s_actions; _t_running_ours
    cp "$HOME/.config/seerr/settings.json" "$HOME/.config/seerr/settings.old.json"; echo '{broken' > "$HOME/.config/seerr/settings.json"
    _can_ask() { return 0; }
    _action_update 0 0 1 < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/.config/seerr/settings.json")" "SEERRKEY"
    t_eq "{broken" "$(cat "$(_backup_list | head -n1)/config-home/settings.json")"      # the broken file is in the backup
    t_contains "$(cat "$HOME/out")" "Use settings.old.json instead? [y/N]"
    t_eq "0" "$SETTINGS_USE_OLD"
}
test_invalid_settings_are_not_replaced_without_a_yes() {
    s_actions; _t_running_ours
    cp "$HOME/.config/seerr/settings.json" "$HOME/.config/seerr/settings.old.json"; echo '{broken' > "$HOME/.config/seerr/settings.json"
    ( yes y | _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"      # not a terminal: nothing is asked
    t_eq "{broken" "$(cat "$HOME/.config/seerr/settings.json")"; t_not_called '^release fetch'
    _t_no_backup_and_nothing_stopped
    _can_ask() { return 0; }
    ( _action_update 0 0 1 < <(printf 'n\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "{broken" "$(cat "$HOME/.config/seerr/settings.json")"; _t_no_backup_and_nothing_stopped
}
test_invalid_settings_stop_before_any_change() {
    s_actions; fx_ours standalone; echo '{broken' > "$HOME/.config/seerr/settings.json"; fake_unit seerr.service active enabled 4242 0
    ( _action_update 0 0 1 < /dev/null ) > "$HOME/out" 2>&1; t_eq 1 "$?"; t_not_called '^systemctl --user stop'; t_file "$HOME/seerr/dist/index.js"
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "$HOME/.config/seerr/settings.json"; t_contains "$out" "Nothing was changed"
    t_eq "" "$(grep 'Restore Backup' <<< "$out" || true)"            # there is no backup to point to
    _t_no_backup_and_nothing_stopped
    _detect; _backup_create update settings > /dev/null
    ( _action_update 0 0 1 < /dev/null ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" '"Restore Backup"'
}
# Restore Backup is refused while Seerr keeps its data in the app folder, so it is not named as a way
# out there. What works is named: the file to repair, with its full path, and the settings.old.json
# question when that file is valid.
test_invalid_settings_in_the_app_folder_name_only_what_works() {
    s_actions; _t_running_base; _detect; _backup_create update settings > /dev/null
    echo '{broken' > "$HOME/seerr/config/settings.json"
    ( _action_update 0 0 1 < /dev/null ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "Repair $HOME/seerr/config/settings.json by hand"; t_contains "$out" "Nothing was changed"
    t_eq "" "$(grep -E 'Restore Backup|settings\.old\.json' <<< "$out" || true)"
    t_not_called '^release fetch'; t_not_called '^systemctl --user (stop|restart|disable)'; t_nofile "$MARKER_FILE"
    # With a valid settings.old.json there is a second way out, which needs a terminal
    echo '{"main":{}}' > "$HOME/seerr/config/settings.old.json"
    ( _action_update 0 0 1 < /dev/null ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    out="$(cat "$HOME/out")"
    t_contains "$out" "Repair $HOME/seerr/config/settings.json by hand"
    t_contains "$out" "run this again at a terminal and accept $HOME/seerr/config/settings.old.json"
    t_eq "" "$(grep 'Restore Backup' <<< "$out" || true)"
}
test_settings_precheck_reads_the_folder_in_use() {
    s_actions; _t_running_base; _detect
    _settings_precheck > "$HOME/out" 2>&1; t_eq 0 "$?"; t_eq "" "$(cat "$HOME/out")"
    : > "$HOME/seerr/config/settings.json"; _detect
    ( _settings_precheck ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "$HOME/seerr/config/settings.json"; t_contains "$(cat "$HOME/out")" "empty"
    echo '[]' > "$HOME/seerr/config/settings.json"
    ( _settings_precheck ) > "$HOME/out" 2>&1; t_eq 1 "$?"; t_contains "$(cat "$HOME/out")" "JSON object"
    rm "$HOME/seerr/config/settings.json"; _detect
    _settings_precheck > "$HOME/out" 2>&1; t_eq 0 "$?"               # Seerr makes a missing one itself
}
test_a_refused_env_conf_stops_the_update_before_anything_is_stopped() {
    s_actions; _t_running_ours; printf 'EXTRA=one \\\n' >> "$HOME/seerr/env.conf"
    local before; before="$(_t_app_tree)"
    ( _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "ends in a backslash"; t_contains "$(cat "$HOME/out")" "Nothing was changed"
    t_not_called '^release fetch'; _t_no_backup_and_nothing_stopped
    t_eq "$before" "$(_t_app_tree)"; t_eq "active" "$(systemctl --user is-active seerr)"
}
test_a_refused_env_conf_stops_a_first_install_before_ombi_is_touched() {
    s_proxy; mkdir -p "$HOME/seerr"; printf 'EXTRA=one \\\n' > "$HOME/seerr/env.conf"
    ( _action_install 1 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "ends in a backslash"
    t_not_called '^confirm ombi'; t_not_called '^release fetch'; t_not_called '^ombi route'
    _t_no_backup_and_nothing_stopped
}

# --- A first install --------------------------------------------------------

test_first_install_takes_no_backup() {
    s_actions; USE_SUBNET_ALL=1; fx_none; _action_install 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?"; t_eq "" "$(_backup_list)"
    t_eq "active enabled" "$(systemctl --user is-active seerr) $(systemctl --user is-enabled seerr)"
    t_eq "10.0.0.5" "$(_env_conf_get HOST)"; t_eq "1" "$(_t_ledger USE_OMBI_PROXY=0)"; t_eq "1" "$(_t_ledger LISTEN_ALL=0)"
    t_eq "1" "$(_t_ledger "SEERR_PORT=$(_env_conf_get PORT)")"
    t_contains "$(cat "$HOME/out")" "Ready:"; t_contains "$(cat "$HOME/out")" "http://10.0.0.5:$(_env_conf_get PORT)"
    t_eq "" "$(grep 'Its settings and database are kept' "$HOME/out" || true)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_nofile "$HOME/seerr.previous"
}
test_first_install_behind_the_proxy() {
    s_proxy; fx_none
    _action_install 1 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    _called_in_order '^confirm ombi' '^release fetch'; _called_in_order '^release fetch' '^ombi route'
    t_eq "127.0.0.1" "$(_env_conf_get HOST)"; t_eq "1" "$(_t_ledger USE_OMBI_PROXY=1)"; t_eq "1" "$(_t_ledger PROXY_PORT=5054)"
    t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=1)"
    t_eq "TARGET_PORT=$(_env_conf_get PORT)" "$(grep -oE 'TARGET_PORT=[0-9]+' "$HOME/.config/systemd/user/seerr-proxy.service")"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    # The settings.json Seerr has not made yet is made by the Node this release needs
    t_eq "true" "$(jq -r .network.trustProxy "$HOME/.config/seerr/settings.json")"
    t_contains "$(cat "$HOME/out")" "https://host.test$OMBI_BASE_PATH"; t_eq "" "$(_backup_list)"; t_nofile "$LOCK_FILE"
}
# A proxy unit that runs is not yet an address that answers: the same check as after an update
test_first_install_behind_a_proxy_that_does_not_answer_is_not_called_ready() {
    s_proxy; fx_none
    fake_http "127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status" 502 'Bad Gateway'
    _action_install 1 0 > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_eq "" "$(grep Ready "$HOME/out" || true)"; t_contains "$(cat "$HOME/out")" "does not answer at $OMBI_BASE_PATH"
    t_nofile "$LOCK_FILE"
}
# The proxy's unit is started and has failed by the time anything looks, as one whose port is taken.
# No rule says what it would answer: only a proxy that runs answers (s_proxy), so that the proxy does
# not run is all that keeps the install from being called ready.
test_first_install_whose_proxy_does_not_run_is_not_called_ready() {
    s_proxy; fx_none
    systemctl() {
        local rc=0
        t_systemctl "$@" || rc=$?
        if [[ " $* " == *" seerr-proxy"* ]] && _t_unit_read seerr-proxy && [[ "$U_ACTIVE" == "active" ]]; then
            _t_record "the proxy started and failed"
            U_ACTIVE=failed U_PID=0
            _t_unit_write seerr-proxy
        fi
        return "$rc"
    }
    _action_install 1 0 > "$HOME/out" 2>&1; t_eq 1 "$?" "$(tail -n 20 "$HOME/out")"
    t_called '^the proxy started and failed$'
    t_eq "" "$(grep Ready "$HOME/out" || true)"; t_contains "$(cat "$HOME/out")" "does not answer at $OMBI_BASE_PATH"
    t_nofile "$LOCK_FILE"
}
# An install on top of an install is an update that builds without asking, whatever is installed
test_install_on_an_existing_install_builds_without_asking() {
    s_actions; _t_running_ours; LATEST_RELEASE_TAG=v3.5.2            # the release that is installed
    _action_install 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_called '^build'; t_eq "" "$(grep -E 'Already on latest|Skipping reinstall' "$HOME/out" || true)"
    t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"
}
# The build moves whatever is in ~/seerr aside. After a first install nothing of it is left.
test_first_install_removes_the_folder_its_build_moved_aside() {
    s_actions; mkdir -p "$HOME/seerr"; echo LEFT > "$HOME/seerr/leftover"
    _action_install 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_called '^build'; t_nofile "$HOME/seerr/leftover"; t_nofile "$HOME/seerr.previous"
    t_eq "" "$(find "$HOME" -maxdepth 1 -name 'seerr.previous*')"
}
test_a_first_install_over_a_build_that_was_not_finished_builds_again() {
    s_actions; mkdir -p "$HOME/seerr"; echo HALF > "$HOME/seerr/half"
    printf 'TAG=v9.9.8\nTIME=20261228-120000\n' > "$HOME/seerr/.seerr-build-unfinished"
    _action_install 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "a build of Seerr v9.9.8 that was not finished"
    t_nofile "$HOME/seerr/half"; t_nofile "$HOME/seerr/.seerr-build-unfinished"; t_nofile "$HOME/seerr.previous"
    t_contains "$(cat "$HOME/out")" "Ready:"
}
# Nothing is installed, but a unit an earlier install left behind may still run from the folder
test_first_install_stops_units_left_running_before_it_builds() {
    s_actions; fx_none
    fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    _action_install 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?"
    _called_in_order '^systemctl --user stop seerr.service' '^build'
    # Without the proxy there is no use for one that was left behind
    _called_in_order '^systemctl --user stop seerr-proxy.service' '^build'
    t_eq "inactive" "$(systemctl --user is-active seerr-proxy)"; t_eq 0 "$(_t_proxy_starts)"
    t_contains "$(cat "$HOME/out")" "Ready:"
}
test_first_install_that_does_not_answer_is_not_ready() {
    s_actions; fx_none
    _wait_for_seerr() { return 1; }
    _action_install 0 0 > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "" "$(grep Ready "$HOME/out" || true)"; t_contains "$(cat "$HOME/out")" "did not start answering"
    t_nofile "$LOCK_FILE"
}
test_first_install_keeps_data_left_in_a_previous_app_folder() {
    s_actions; mkdir -p "$HOME/seerr" "$HOME/seerr.previous/config/db"; echo OLD > "$HOME/seerr.previous/config/db/db.sqlite3"
    _action_install 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "OLD" "$(cat "$HOME"/seerr.previous.kept-*/config/db/db.sqlite3)"
    t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"
}
test_install_refuses_data_kept_elsewhere_when_nothing_is_installed() {
    s_actions; mkdir -p "$HOME/seerr"; printf 'CONFIG_DIRECTORY=%s\n' "$HOME/elsewhere" > "$HOME/seerr/env.conf"
    ( _action_install 0 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "does not manage"; t_not_called '^release fetch'; t_not_called '^build'
}
test_update_with_nothing_installed_is_a_first_install() {
    s_actions; fx_none
    _action_update 0 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "" "$(_backup_list)"; t_eq "active" "$(systemctl --user is-active seerr)"; t_contains "$(cat "$HOME/out")" "Ready:"
}
test_install_stops_while_another_copy_runs() {
    s_actions; fx_none; mkdir -p "$BACKUP_ROOT"; echo "4321 500" > "$LOCK_FILE"
    kill() { [[ "$1" == "-0" ]]; }
    fake_proc_stat 4321 500
    ( _action_install 0 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Another copy of seerr.sh is changing this install"; t_not_called '^build'
}

# --- A first install and Seerr's first sign-in --------------------------------
# The API keys of the apps reach settings.json only once Seerr says that it is set up. A first
# install starts Seerr without them, signs in when a sign-in is ready, and links the apps afterwards.

# Radarr runs beside Seerr and answers with a profile and a folder, at whatever address
_t_radarr() {
    printf '<Config>\n  <BindAddress>*</BindAddress>\n  <Port>7878</Port>\n  <ApiKey>KEY1</ApiKey>\n  <UrlBase>/u/radarr</UrlBase>\n  <EnableSsl>False</EnableSsl>\n</Config>\n' > "$HOME/radarr.xml"
    _find_radarr_xml() { echo "$HOME/radarr.xml"; }
    _find_sonarr_xml() { return 1; }
    _find_tautulli_ini() { return 1; }
    fake_http ":7878/u/radarr/api/v3/qualityprofile" 200 '[{"id":4,"name":"HD-1080p"}]'
    fake_http ":7878/u/radarr/api/v3/rootfolder" 200 '[{"path":"/m"}]'
    fake_http ":7878/u/radarr/api/v3/system/status" 200 '{"version":"5"}'
}
_t_settings() {
    printf '%s\n' "$HOME/.config/seerr/settings.json"
}
# Print the API keys of the apps that a settings file holds, and nothing for none and for no file
# $1 = the file (default settings.json)
_t_app_keys() {
    local file="${1:-$(_t_settings)}"
    [[ ! -f "$file" ]] || jq -r '[(.radarr // [])[].apiKey, (.sonarr // [])[].apiKey, .tautulli.apiKey] | map(select(. != null and . != "")) | join(",")' "$file"
}
# Print the three login options of settings.json, "null" for one that is not there
_t_login_options() {
    jq -r '[.main.localLogin, .main.mediaServerLogin, .main.newPlexLogin] | map(tostring) | join("|")' "$(_t_settings)"
}
# Seerr says that it is not set up, and goes on saying so
_t_not_set_up() {
    fake_http /api/v1/settings/public 200 '{"initialized":false,"mediaServerType":4}'
}
# Plex is found and its token can be read, as the menu learns it: a sign-in is ready
_t_plex_ready() {
    fake_plex_signed_in; _media_detect; t_eq plex "$MEDIA_CHOICE"
}
# In place of the sign-in, one that works. As it is entered it keeps what settings.json holds and
# whether the lock is held, for the test to look at.
_t_signin_works() {
    _media_bootstrap() {
        _t_record "bootstrap"
        [[ ! -f "$(_t_settings)" ]] || cp "$(_t_settings)" "$HOME/settings-at-sign-in.json"
        [[ ! -e "$LOCK_FILE" ]] || : > "$HOME/lock-at-sign-in"
        fake_seerr_set_up
        MEDIA_BOOTSTRAPPED=1
    }
}
# The row of what was printed that holds the text, "" when none does  $1 = the text
_t_row_of() {
    grep -n -m1 -F -- "$1" "$HOME/out" | cut -d: -f1
}
# Nothing of an app was written: no key in settings.json, no backup, no record of a change, no lock
_t_nothing_linked() {
    t_eq "" "$(_t_app_keys)" "the keys of the apps in settings.json"
    t_eq "" "$(_backup_list)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    t_eq "" "$(grep -E 'Radarr: added|Changed in settings.json' "$HOME/out" || true)"
}

test_first_install_signs_in_and_only_then_links_the_apps() {
    s_actions; fx_none; _t_radarr; _t_not_set_up; _t_plex_ready; _t_signin_works
    _action_install 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    # As the sign-in began no key of an app was in the settings, and the lock was held
    t_called '^bootstrap$'; t_eq "" "$(_t_app_keys "$HOME/settings-at-sign-in.json")"; t_file "$HOME/lock-at-sign-in"
    t_eq "KEY1" "$(_t_app_keys)"; t_eq 'false|true|false' "$(_t_login_options)"
    t_contains "$(cat "$HOME/out")" "Radarr: added"
    local linked ready; linked="$(_t_row_of 'Radarr: added')"; ready="$(_t_row_of 'Ready:')"
    [[ -n "$linked" && -n "$ready" && "$linked" -lt "$ready" ]] || _t_die "the apps were linked at row [$linked], and Ready: is at row [$ready]"
    [[ "$(cat "$HOME/out")" != *KEY1* ]] || _t_die "the API key is shown"
    t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=1)"; t_eq "0" "$SETTINGS_LOGIN_DEFAULTS"
    t_eq "active" "$(systemctl --user is-active seerr)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    t_eq "" "$(find "$HOME/.config/seerr" -name '.seerr-work.*')"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

# Behind the proxy the script makes settings.json itself, before Seerr is started: without the keys
test_first_install_behind_the_proxy_starts_seerr_without_the_keys_of_the_apps() {
    s_proxy; fx_none; _t_radarr; _t_not_set_up; _t_plex_ready; _t_signin_works
    _action_install 1 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    t_file "$HOME/settings-at-sign-in.json"; t_eq "" "$(_t_app_keys "$HOME/settings-at-sign-in.json")"
    t_eq "true|false" "$(jq -r '[.network.trustProxy, (.main | has("localLogin"))] | map(tostring) | join("|")' "$HOME/settings-at-sign-in.json")"
    t_eq "KEY1" "$(_t_app_keys)"; t_eq 'false|true|false' "$(_t_login_options)"
    t_eq "true" "$(jq -r .network.trustProxy "$(_t_settings)")"
    t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=1)"; t_eq "1" "$(_t_ledger USE_OMBI_PROXY=1)"
    t_contains "$(cat "$HOME/out")" "https://host.test$OMBI_BASE_PATH"; t_nofile "$LOCK_FILE"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
}

# The whole of it with the sign-in itself, against a Seerr that answers as the real one does
test_first_install_with_the_sign_in_itself() {
    s_actions; USE_SUBNET_ALL=1; fx_none; _t_radarr; fake_seerr_first_signin; fake_seerr_listens; _t_plex_ready
    _action_install 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    local api; api="http://10.0.0.5:$(_env_conf_get PORT)/api/v1"
    t_eq "GET /settings/public,POST /auth/plex,POST /settings/plex,POST /settings/plex/library/sync,PUT /settings/plex/library/1,PUT /settings/plex/library/2,POST /settings/plex/sync,POST /settings/initialize,GET /settings/public,POST /auth/logout" \
        "$(t_sent | sed "s|^\([A-Z]*\) $api|\1 |" | paste -sd,)" "the requests of the sign-in"
    t_eq '{"authToken":"plextoken0123456789a"}' "$(t_sent_body 2)"
    t_contains "$(cat "$HOME/out")" "Seerr is set up with Plex: 2 libraries enabled"
    t_eq "KEY1" "$(_t_app_keys)"; t_eq 'false|true|false' "$(_t_login_options)"
    local set_up linked ready
    set_up="$(_t_row_of 'Seerr is set up with Plex')"; linked="$(_t_row_of 'Radarr: added')"; ready="$(_t_row_of 'Ready:')"
    [[ -n "$set_up" && -n "$linked" && -n "$ready" && "$set_up" -lt "$linked" && "$linked" -lt "$ready" ]] ||
        _t_die "set up at row [$set_up], linked at row [$linked], Ready: at row [$ready]"
    t_eq "" "$(grep -rlF plextoken0123456789a "$HOME" | grep -v -e "^$HOME/.fake/sent/" -e '/Preferences\.xml$')" "files that hold the token"
    t_eq "" "$(find "$HOME/.config/seerr" -name '.seerr-work.*')"; t_nofile "$LOCK_FILE"
}

# Open to the web, a new Seerr that is signed in to at once gets the WARNING, and one that is not the
# DANGER box: the first who signs in to it becomes its administrator
test_first_install_that_is_open_to_the_web_is_signed_in_to_at_once() {
    s_actions; fx_none; fake_seerr_first_signin; fake_seerr_listens; _t_plex_ready
    _action_install 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    t_eq "1" "$(_env_conf_get HOST > /dev/null; echo $?)"; t_eq "1" "$(_t_ledger LISTEN_ALL=1)"
    t_contains "$(cat "$HOME/out")" "Seerr is set up with Plex"
    t_contains "$(t_shown < "$HOME/out")" "Seerr is open to the web: anyone can reach http://host.test:$(_env_conf_get PORT)"
    t_eq 0 "$(t_shown < "$HOME/out" | grep -c DANGER)"
}

test_first_install_that_is_open_to_the_web_without_a_sign_in_is_said_to_be_in_danger() {
    s_actions; fx_none; _t_not_set_up
    _action_install 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    t_eq 1 "$(t_shown < "$HOME/out" | grep -c DANGER)"
    t_contains "$(t_shown < "$HOME/out")" "nobody has signed in to it yet"
}
test_first_install_without_a_sign_in_links_nothing_and_says_what_to_do() {
    s_actions; USE_SUBNET_ALL=1; fx_none; _t_radarr; _t_not_set_up
    _action_install 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    local out; out="$(t_shown < "$HOME/out")"
    # Two notices: this one, and that the standalone address is plain HTTP
    t_eq "2|0|1" "$(grep -c 'NOTICE' <<< "$out")|$(grep -c 'WARNING' <<< "$out")|$(grep -c 'is plain HTTP' <<< "$out")" "notice and warning boxes"
    t_contains "$out" "Seerr is not set up yet"; t_contains "$out" "administrator"
    t_contains "$out" "Radarr"; t_contains "$out" '"Auto-Configure Apps"'
    _t_nothing_linked; t_not_called '/api/v1/auth/'
    # The tick is kept, so the option comes back as it was
    t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=1)"
    t_contains "$out" "Ready:"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_boxes_stand_alone "$(cat "$HOME/out")"
}

# Without the tick, and without an app, the notice has nothing to say of apps
test_first_install_without_a_sign_in_names_no_app_that_was_not_to_be_linked() {
    s_actions; fx_none; _t_radarr; _t_not_set_up
    _action_install 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    t_contains "$(cat "$HOME/out")" "Seerr is not set up yet"
    t_eq "" "$(grep -E 'Radarr|Auto-Configure Apps' "$HOME/out" || true)"; t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=0)"
    _t_nothing_linked
}

test_first_install_whose_sign_in_fails_is_kept_without_the_apps() {
    s_actions; fx_none; _t_radarr; fake_seerr_first_signin; fake_seerr_listens; _t_plex_ready
    fake_http 'POST /api/v1/auth/plex$' 500 '{"message":"boom"}'
    _action_install 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    local out; out="$(t_shown < "$HOME/out")"
    t_eq "1" "$(grep -c 'WARNING' <<< "$out")" "warning boxes"
    t_contains "$out" "Seerr refused the sign-in with Plex (HTTP 500: boom)"
    t_contains "$out" "Seerr was not set up by this script, and the apps were not linked. The install is kept."
    _t_nothing_linked; t_not_called '/api/v1/settings/initialize'
    t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=1)"; t_contains "$out" "Ready:"
    t_eq "active enabled" "$(systemctl --user is-active seerr) $(systemctl --user is-enabled seerr)"
    t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

# The sign-in is made whenever one is ready: a Seerr nobody has signed in to is anybody's to take
test_first_install_signs_in_when_no_app_was_found() {
    s_actions; fx_none; _t_not_set_up; _t_plex_ready; _t_signin_works
    _action_install 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    t_called '^bootstrap$'; _t_nothing_linked; t_contains "$(cat "$HOME/out")" "Ready:"
    # The login options are written with the links, and with nothing else
    t_eq 'null|null|null' "$(_t_login_options)"
}

test_first_install_signs_in_when_the_apps_are_not_to_be_linked() {
    s_actions; fx_none; _t_radarr; _t_not_set_up; _t_plex_ready; _t_signin_works
    _action_install 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    t_called '^bootstrap$'; _t_nothing_linked; t_contains "$(cat "$HOME/out")" "Ready:"
    t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=0)"; t_eq 'null|null|null' "$(_t_login_options)"
}

# Seerr gives no usable answer and its settings cannot be read: nothing says whether it is set up
test_first_install_whose_seerr_does_not_say_whether_it_is_set_up() {
    s_actions; USE_SUBNET_ALL=1; fx_none; _t_radarr; _t_plex_ready; _t_signin_works
    fake_http /api/v1/settings/public 500 '{"message":"boom"}'
    _wait_for_seerr() { echo '{broken' > "$(_t_settings)"; }
    _action_install 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    local out; out="$(t_shown < "$HOME/out")"
    t_eq "1" "$(grep -c 'WARNING' <<< "$out")" "warning boxes"
    t_contains "$out" "Seerr's setup could not be read"
    t_not_called '^bootstrap$'; t_eq "{broken" "$(cat "$(_t_settings)")"
    t_eq "" "$(_backup_list)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=1)"; t_contains "$out" "Ready:"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

# Whoever signs in first is the administrator. A Seerr that somebody else set up while the install
# ran is not given the keys of the apps.
test_first_install_does_not_link_the_apps_to_a_seerr_that_somebody_else_set_up() {
    s_actions; USE_SUBNET_ALL=1; fx_none; _t_radarr
    # Not set up when it is asked first, and set up when it is asked again: no sign-in lay between
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
    fake_http_then 200 '{"initialized":true,"mediaServerType":1}'
    _action_install 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    t_eq 2 "$(grep -c '^curl .*/api/v1/settings/public$' "$HOME/.fake/calls")" "times Seerr was asked whether it is set up"
    local out; out="$(t_shown < "$HOME/out")"
    t_eq "1" "$(grep -c 'WARNING' <<< "$out")" "warning boxes"
    t_contains "$out" "Seerr was set up by someone else while this ran"; t_contains "$out" "the apps were not linked"
    t_contains "$out" "check who its administrator is"; t_contains "$out" '"Auto-Configure Apps Now"'
    _t_nothing_linked; t_contains "$out" "Ready:"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

# The same when the sign-in found Seerr set up as it began: it then changes nothing, and says nothing
test_first_install_does_not_link_the_apps_when_its_sign_in_found_seerr_set_up() {
    s_actions; fx_none; _t_radarr; _t_not_set_up; _t_plex_ready
    _media_bootstrap() { _t_record "bootstrap"; fake_seerr_set_up; MEDIA_BOOTSTRAPPED=0; }
    _action_install 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    t_called '^bootstrap$'; t_contains "$(t_shown < "$HOME/out")" "Seerr was set up by someone else while this ran"
    _t_nothing_linked; t_eq 'null|null|null' "$(_t_login_options)"
}

# A first install has no data, so nobody but this run can have set its Seerr up rightly. One that
# says it is set up when it is first asked was set up by somebody else in the seconds since its
# start, and is not given the keys of the apps.
test_first_install_does_not_link_the_apps_to_a_seerr_that_is_set_up_when_it_is_first_asked() {
    s_actions; USE_SUBNET_ALL=1; fx_none; _t_radarr; _t_plex_ready; _t_signin_works
    # Seerr writes its settings as it starts, and answers that it is set up (s_actions)
    _wait_for_seerr() { [[ -e "$(_t_settings)" ]] || _t_fx_data "$HOME/.config/seerr" made-by-seerr; }
    _action_install 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    local out; out="$(t_shown < "$HOME/out")"
    t_not_called '^bootstrap$'; t_eq "1" "$(grep -c 'WARNING' <<< "$out")" "warning boxes"
    t_contains "$out" "Seerr was set up by someone else while this ran"; t_contains "$out" "the apps were not linked"
    t_contains "$out" "check who its administrator is"
    _t_nothing_linked; t_eq 'null|null|null' "$(_t_login_options)"
    t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=1)"; t_contains "$out" "Ready:"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

# --- The step after a build, with and without the links -------------------------

test_action_configure_with_six_arguments_links_the_apps_as_before() {
    s_actions; _t_running_ours; _t_radarr; SEERR_NODE_BIN="$T_NODE"
    _action_configure 0 1 12345 10.0.0.5 "" 0 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    t_eq "KEY1" "$(_t_app_keys)"; t_contains "$(cat "$HOME/out")" "Radarr: added"; t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=1)"
    # An existing file keeps the login options it has
    t_eq 'null|null|null' "$(_t_login_options)"
}

test_action_configure_can_leave_the_links_out_and_still_records_the_tick() {
    s_actions; _t_running_ours; _t_radarr; SEERR_NODE_BIN="$T_NODE"
    local before; before="$(_t_sum "$(_t_settings)")"
    _action_configure 0 1 12345 10.0.0.5 "" 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    t_eq "$before" "$(_t_sum "$(_t_settings)")"; t_eq "" "$(_t_app_keys)"; t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=1)"
    _action_configure 0 0 12345 10.0.0.5 "" 0 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "" "$(_t_app_keys)"; t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=0)"
}
# --- Reinstall / Update, the first sign-in and an existing setup ----------------
# An update writes the app links inside its change only for a Seerr that was set up before it and
# stays in use. Any other Seerr is started without them, and the sign-in and the links come last. A
# setup in the app folder is carried over, or set aside for an empty Seerr where the user chose that.

# The Seerr in use says that it is not set up, and so do its settings  $1 = its data folder
_t_never_finished() {
    local file="${1:-$HOME/.config/seerr}/settings.json"
    _t_not_set_up
    jq '.public.initialized = false' "$file" > "$HOME/.fake/settings.new" && mv "$HOME/.fake/settings.new" "$file"
}
# Seerr as the update starts it. Which data files lay in ~/.config/seerr by then, and what
# settings.json held, is kept for the test to look at. Like the real one it then makes the database
# and the settings it does not find, and a Seerr that had no database says that it is not set up.
_t_seerr_starts() {
    eval "_t_service_alone() $(declare -f _service | tail -n +2)"
    _service() {
        local rel
        _t_service_alone "$@" || return 1
        : > "$HOME/data-at-start"
        for rel in "${ADOPT_FILES[@]}"; do
            [[ ! -e "$CONFIG_DIR/$rel" ]] || printf '%s\n' "$rel" >> "$HOME/data-at-start"
        done
        [[ ! -f "$(_t_settings)" ]] || cp "$(_t_settings)" "$HOME/settings-at-start.json"
        [[ ! -e "$CONFIG_DIR/db/db.sqlite3" ]] || return 0
        mkdir -p "$CONFIG_DIR/db"; echo NEW > "$CONFIG_DIR/db/db.sqlite3"
        [[ -e "$(_t_settings)" ]] ||
            printf '%s\n' '{"main":{"apiKey":"NEWKEY","applicationUrl":""},"public":{"initialized":false},"network":{"trustProxy":false},"radarr":[],"sonarr":[],"tautulli":{}}' > "$(_t_settings)"
        _t_not_set_up
    }
}
# The links are made by the action as ever, which leaves a note that it was called
_t_note_auto_config() {
    eval "_t_auto_config_alone() $(declare -f _action_auto_config | tail -n +2)"
    _action_auto_config() { _t_record "auto config"; _t_auto_config_alone "$@"; }
}
# Print the backup that an action took  $1 = the action
_t_backup_of() {
    local dir
    while IFS= read -r dir; do
        [[ "$(_manifest_get "$dir" ACTION)" != "$1" ]] || { printf '%s\n' "$dir"; return 0; }
    done < <(_backup_list)
}
# Every data file of a data folder, with its checksum  $1 = the folder (default ~/.config/seerr)
_t_data_of() {
    local dir="${1:-$HOME/.config/seerr}" rel
    for rel in "${ADOPT_FILES[@]}"; do
        [[ ! -e "$dir/$rel" ]] || printf '%s %s\n' "$rel" "$(_t_sum "$dir/$rel")"
    done
}
# How many folders of the app folder match a pattern
_t_app_count() {
    find "$HOME/seerr" -mindepth 1 -maxdepth 1 -name "$1" | wc -l | tr -d ' '
}
# A running install of the original script beside settings and a database that lie unused in
# ~/.config/seerr, as after the original script was run over an install of this one
_t_running_base_over_unused_data() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    echo '{"older":true}' > "$HOME/.config/seerr/settings.old.json"
    echo wal > "$HOME/.config/seerr/db/db.sqlite3-wal"; echo shm > "$HOME/.config/seerr/db/db.sqlite3-shm"
    fake_unit seerr.service active enabled 4242 0; fake_proc_env 4242 PORT=2725
}

test_update_of_a_seerr_that_is_set_up_links_the_apps_inside_its_change() {
    s_actions; USE_SUBNET_ALL=1; _t_running_ours; _t_radarr; _t_plex_ready; _t_signin_works; _t_seerr_starts; _t_note_auto_config
    _action_update 0 1 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    # The keys were there as the new version started, and nothing came after the change
    t_eq "KEY1" "$(_t_app_keys "$HOME/settings-at-start.json")"; t_eq "KEY1" "$(_t_app_keys)"
    t_not_called '^bootstrap$'; t_not_called '^auto config$'; t_eq "1" "$(_backup_list | wc -l | tr -d ' ')" "backups"
    t_eq 'null|null|null' "$(_t_login_options)"; t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=1)"
    local out; out="$(t_shown < "$HOME/out")"
    # The one notice is that the standalone address is plain HTTP
    t_eq "1|1" "$(grep -c 'NOTICE' <<< "$out")|$(grep -c 'is plain HTTP' <<< "$out")" "notice boxes"; t_eq "" "$(grep -F 'set up' <<< "$out" || true)"
    t_contains "$out" "Radarr: added"; t_contains "$out" "Ready:"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

test_update_of_a_seerr_that_is_not_set_up_signs_in_and_only_then_links_the_apps() {
    s_actions; _t_running_ours; _t_never_finished; _t_radarr; _t_plex_ready; _t_signin_works; _t_seerr_starts; _t_note_auto_config
    _action_update 0 1 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    # No key of an app as the new version started, none as the sign-in began, and the lock held there
    t_file "$HOME/settings-at-start.json"; t_eq "" "$(_t_app_keys "$HOME/settings-at-start.json")"
    t_called '^bootstrap$'; t_eq "" "$(_t_app_keys "$HOME/settings-at-sign-in.json")"; t_file "$HOME/lock-at-sign-in"
    _called_in_order '^bootstrap$' '^auto config$'
    t_eq "KEY1" "$(_t_app_keys)"; t_eq 'false|true|false' "$(_t_login_options)"
    local running linked ready
    running="$(_t_row_of 'Seerr is running')"; linked="$(_t_row_of 'Radarr: added')"; ready="$(_t_row_of 'Ready:')"
    [[ -n "$running" && -n "$linked" && -n "$ready" && "$running" -lt "$linked" && "$linked" -lt "$ready" ]] ||
        _t_die "running at row [$running], linked at row [$linked], Ready: at row [$ready]"
    t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=1)"; t_eq "0" "$SETTINGS_LOGIN_DEFAULTS"
    t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

test_update_of_a_seerr_that_is_not_set_up_links_nothing_without_a_sign_in() {
    s_actions; USE_SUBNET_ALL=1; _t_running_ours; _t_never_finished; _t_radarr; _t_seerr_starts; _t_note_auto_config
    _action_update 0 1 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    local out; out="$(t_shown < "$HOME/out")"
    # Two notices: this one, and that the standalone address is plain HTTP
    t_eq "2|1" "$(grep -c 'NOTICE' <<< "$out")|$(grep -c 'is plain HTTP' <<< "$out")" "notice boxes"
    t_contains "$out" "Seerr is not set up yet"; t_contains "$out" "Radarr"; t_contains "$out" '"Auto-Configure Apps"'
    t_eq "" "$(_t_app_keys "$HOME/settings-at-start.json")"; t_eq "" "$(_t_app_keys)"
    t_not_called '^auto config$'; t_not_called '/api/v1/auth/'; t_eq "1" "$(_backup_list | wc -l | tr -d ' ')" "backups"
    t_eq "" "$(grep -F 'Radarr: added' "$HOME/out" || true)"
    # The tick is kept, so the option comes back as it was
    t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=1)"; t_contains "$out" "Ready:"
    t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

# An update that its checks undo ends there: the Seerr that runs again is the one from before
test_an_update_that_is_undone_makes_no_sign_in() {
    s_actions; _t_running_ours; _t_never_finished; _t_radarr; _t_plex_ready; _t_signin_works; _t_note_auto_config
    local settings; settings="$(_t_sum "$(_t_settings)")"
    _service() { fake_unit seerr.service failed enabled; return 0; }
    ( _action_update 0 1 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "The change was undone"; t_not_called '^bootstrap$'; t_not_called '^auto config$'
    t_eq "$settings" "$(_t_sum "$(_t_settings)")"; t_eq '{"commitTag":"v3.5.2"}' "$(cat "$HOME/seerr/committag.json")"
    t_eq "" "$(grep Ready "$HOME/out" || true)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# "Use the existing setup" is ticked until the user says otherwise: carried over byte for byte
test_update_carries_the_existing_setup_over_while_it_is_ticked() {
    s_actions; _t_running_base; _t_seerr_starts
    t_eq "1" "$MEDIA_USE_EXISTING" "the choice a run starts with"
    local before; before="$(_t_data_of "$HOME/seerr/config")"
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    t_eq "$before" "$(_t_data_of)" "the data Seerr uses now"
    t_eq "settings.json db/db.sqlite3" "$(paste -sd' ' "$HOME/data-at-start")" "the data files as Seerr started"
    t_eq "1|0" "$(_t_app_count 'config.adopted-*')|$(_t_app_count 'config.unused-*')" "folders adopted and unused"
    t_eq "$before" "$(_t_data_of "$(_t_backup_of update)/app-config")" "the backup"
    t_eq "" "$(grep -E 'was not used|Media Server' "$HOME/out" || true)"; t_eq "1" "$(_t_ledger LISTEN_ALL=1)"
    t_eq "1" "$MEDIA_USE_EXISTING" "the choice afterwards"
}

# Not ticked: the setup is in the backup, Seerr starts empty in ~/.config/seerr, and the update is
# kept although a Seerr that was set up no longer is, as that is what was asked for
test_update_sets_the_existing_setup_aside_when_it_is_not_ticked() {
    s_actions; USE_SUBNET_ALL=1; _t_running_base; _t_seerr_starts; MEDIA_USE_EXISTING=0
    local before; before="$(_t_data_of "$HOME/seerr/config")"
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    local b out; b="$(_t_backup_of update)"; out="$(t_shown < "$HOME/out")"
    [[ "$out" != *"The change was undone"* ]] || _t_die "the update was undone"
    # The backup holds the setup as it was, and nothing of it lay there as the new Seerr started
    t_eq "$before" "$(_t_data_of "$b/app-config")" "the backup"; t_eq "app-config" "$(_manifest_get "$b" DATA_IN_USE)"
    t_eq "" "$(cat "$HOME/data-at-start")" "the data files as Seerr started"
    t_eq "NEW" "$(cat "$HOME/.config/seerr/db/db.sqlite3")"
    [[ "$(cat "$(_t_settings)")" != *SEERRKEY* ]] || _t_die "the settings that were set aside are in use"
    # Set aside in the app folder, where nothing is left for a later run to find
    local -a unused=("$HOME"/seerr/config.unused-*)
    t_eq "1|0" "$(_t_app_count 'config.unused-*')|$(_t_app_count 'config.adopted-*')" "folders unused and adopted"
    t_eq "$before" "$(_t_data_of "${unused[0]}")" "the folder that was set aside"
    t_eq "db logs " "$(cd "$HOME/seerr/config" && find . -mindepth 1 | sort | sed 's|^\./||' | tr '\n' ' ')"
    # Seerr reads ~/.config/seerr, and listens as a first install with the option does
    t_eq "$HOME/.config/seerr" "$(_env_conf_get CONFIG_DIRECTORY)"
    t_eq "2725 10.0.0.5" "$(_env_conf_get PORT) $(_env_conf_get HOST)"; t_eq "1" "$(_t_ledger LISTEN_ALL=0)"
    t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_nofile "$HOME/seerr.previous"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    # What was done with the setup, where it is, and how to get it back
    t_contains "$out" "The existing setup in $HOME/seerr/config was not used"; t_contains "$out" '"Media Server"'
    t_contains "$out" "$b"; t_contains "$out" "Restore Backup"; t_contains "$out" "${unused[0]}"
    t_eq "" "$(grep -F 'was not in use' "$HOME/out" || true)" "the words for data that was not in use"
    t_contains "$out" "Seerr is not set up yet"; t_contains "$out" "Ready:"; t_boxes_stand_alone "$(cat "$HOME/out")"
    _detect; t_eq "home 0" "$DET_DATA_KIND $DET_LEGACY_HAS_DATA"
}

# Only a setup that is set aside may be set up before and not after. A Seerr that stays in use and
# no longer says that it is set up has lost its settings: that update is undone, whatever was chosen.
test_update_of_a_seerr_that_stays_in_use_and_loses_its_setup_is_undone() {
    s_actions; _t_running_ours; MEDIA_USE_EXISTING=0
    local db; db="$(_t_sum "$HOME/.config/seerr/db/db.sqlite3")"
    eval "_t_service_alone() $(declare -f _service | tail -n +2)"
    _service() { _t_service_alone "$@" || return 1; echo MIGRATED > "$CONFIG_DIR/db/db.sqlite3"; _t_not_set_up; }
    ( _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "these checks failed after the change: initialized"
    t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq "$db" "$(_t_sum "$HOME/.config/seerr/db/db.sqlite3")"; t_eq '{"commitTag":"v3.5.2"}' "$(cat "$HOME/seerr/committag.json")"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# Install over an install that is there is an update, and says what becomes of the setup
test_install_over_an_existing_setup_that_is_set_aside_does_not_say_that_it_is_kept() {
    s_actions; _t_running_base; _t_seerr_starts; MEDIA_USE_EXISTING=0
    _action_install 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    # Said before anything is done, so it says what will be done
    t_contains "$(cat "$HOME/out")" 'Its setup will be set aside, as chosen under "Media Server"'
    t_eq "" "$(grep -F 'is set aside' "$HOME/out" || true)"
    t_eq "" "$(grep -F 'are kept' "$HOME/out" || true)"; t_eq "NEW" "$(cat "$HOME/.config/seerr/db/db.sqlite3")"
    t_eq "1" "$(_t_app_count 'config.unused-*')"
}

# The Seerr that was set aside was set up. The new one is not: it gets no key of an app until this
# run has signed in to it.
test_update_that_sets_the_existing_setup_aside_signs_in_to_the_new_seerr() {
    s_actions; _t_running_base; _t_radarr; _t_plex_ready; _t_signin_works; _t_seerr_starts; _t_note_auto_config
    MEDIA_USE_EXISTING=0
    _action_update 0 1 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "" "$(cat "$HOME/data-at-start")" "the data files as Seerr started"
    t_called '^bootstrap$'; t_eq "" "$(_t_app_keys "$HOME/settings-at-sign-in.json")"; t_file "$HOME/lock-at-sign-in"
    [[ "$(cat "$HOME/settings-at-sign-in.json")" != *SEERRKEY* ]] || _t_die "the sign-in met the settings that were set aside"
    _called_in_order '^bootstrap$' '^auto config$'
    t_eq "KEY1" "$(_t_app_keys)"; t_eq 'false|true|false' "$(_t_login_options)"
    t_contains "$(cat "$HOME/out")" "was not used"; t_contains "$(cat "$HOME/out")" "Ready:"
    t_eq "1" "$(_t_app_count 'config.unused-*')"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# That Seerr is new: nobody but this run can have set it up rightly. One that says it is set up when
# it is first asked was set up by somebody else.
test_update_that_sets_the_existing_setup_aside_does_not_link_a_new_seerr_that_is_set_up_already() {
    s_actions; _t_running_base; _t_radarr; _t_plex_ready; _t_signin_works; _t_note_auto_config; MEDIA_USE_EXISTING=0
    # The new Seerr makes its data and says, as the old one did, that it is set up (s_actions)
    eval "_t_service_alone() $(declare -f _service | tail -n +2)"
    _service() { _t_service_alone "$@" || return 1; _t_fx_data "$HOME/.config/seerr" made-by-seerr; }
    _action_update 0 1 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    local out; out="$(t_shown < "$HOME/out")"
    t_not_called '^bootstrap$'; t_not_called '^auto config$'; t_eq "" "$(_t_app_keys)"
    t_contains "$out" "Seerr was set up by someone else while this ran"; t_contains "$out" "the apps were not linked"
    t_contains "$out" "Ready:"; t_nofile "$LOCK_FILE"
}

# Settings and a database that lay unused in ~/.config/seerr make way for the empty Seerr. Each is
# in the backup before the first of them is removed.
test_update_that_sets_the_existing_setup_aside_removes_unused_data_only_once_it_is_in_the_backup() {
    s_actions; _t_running_base_over_unused_data; _t_seerr_starts; MEDIA_USE_EXISTING=0
    local before rel; before="$(_t_data_of)"
    t_eq 5 "$(wc -l <<< "$before" | tr -d ' ')" "data files in the home folder"
    eval "_t_clear_home_alone() $(declare -f _adopt_clear_home | tail -n +2)"
    _adopt_clear_home() {
        _t_record "home cleared, with [$(_t_data_of)] there and [$(_t_data_of "$BACKUP_DIR/config-home")] in the backup"
        _t_clear_home_alone "$@"
    }
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq 1 "$(grep -c '^home cleared' "$HOME/.fake/calls")" "times the home folder was cleared"
    local b out; b="$(_t_backup_of update)"; out="$(t_shown < "$HOME/out")"
    t_eq "$before" "$(_t_data_of "$b/config-home")" "the backup of the home folder"
    t_eq "1" "$(_manifest_get "$b" HAS_UNUSED_DATA)"
    # Nothing of it was there as Seerr started, and Seerr has made no more than its own two files
    t_eq "" "$(cat "$HOME/data-at-start")" "the data files as Seerr started"
    t_eq "NEW" "$(cat "$HOME/.config/seerr/db/db.sqlite3")"
    for rel in settings.old.json db/db.sqlite3-wal db/db.sqlite3-shm; do t_nofile "$HOME/.config/seerr/$rel"; done
    t_eq "fx_base_after_proxy" "$(cat "$HOME"/seerr/config.unused-*/db/db.sqlite3)"
    t_contains "$out" "in $HOME/.config/seerr that was not in use"; t_contains "$out" "The existing setup in $HOME/seerr/config was not used"
    t_contains "$out" "$b"; t_contains "$out" "Restore Backup"
}

# A step after the set-aside fails: both data folders are as they were, byte for byte
test_a_set_aside_whose_build_fails_is_undone() {
    s_actions; _t_running_base_over_unused_data; MEDIA_USE_EXISTING=0
    local app data; app="$(_t_app_tree)"; data="$(_t_data_of)"
    _seerr_build() {
        _t_data_of > "$HOME/data-at-build"
        mv "$SEERR_DIR" "$SEERR_PREVIOUS_DIR"; mkdir -p "$SEERR_DIR/config/db"; _fail "Failed to build Seerr"
    }
    ( _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "" "$(cat "$HOME/data-at-build")" "the data files of the home folder as the build began"
    t_eq "$app" "$(_t_app_tree)"; t_eq "$data" "$(_t_data_of)"; t_nofile "$HOME/seerr.previous"
    t_eq "fx_base_after_proxy" "$(cat "$HOME/seerr/config/db/db.sqlite3")"; t_eq "0" "$(_t_app_count 'config.*')"
    t_eq "active enabled" "$(systemctl --user is-active seerr) $(systemctl --user is-enabled seerr)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_eq "" "$(grep Ready "$HOME/out" || true)"
    t_contains "$(cat "$HOME/out")" "The change was undone: Failed to build Seerr"
    _detect; t_eq "legacy 1 1" "$DET_DATA_KIND $DET_LEGACY_HAS_DATA $DET_HOME_HAS_DATA"
}

test_a_set_aside_whose_seerr_does_not_start_is_undone_and_makes_no_sign_in() {
    s_actions; _t_running_base; _t_radarr; _t_plex_ready; _t_signin_works; MEDIA_USE_EXISTING=0
    local app; app="$(_t_app_tree)"
    # The new Seerr writes its settings and stops
    _service() { echo '{"half":true}' > "$CONFIG_DIR/settings.json"; fake_unit seerr.service failed enabled; return 0; }
    ( _action_update 0 1 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "The change was undone"; t_not_called '^bootstrap$'
    t_eq "$app" "$(_t_app_tree)"; t_eq "" "$(_t_data_of)" "data files in the home folder"
    t_eq "fx_base" "$(cat "$HOME/seerr/config/db/db.sqlite3")"; t_contains "$(cat "$HOME/seerr/config/settings.json")" "SEERRKEY"
    t_eq "0" "$(_t_app_count 'config.*')"; t_nofile "$HOME/seerr.previous"
    t_eq "active" "$(systemctl --user is-active seerr)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    _detect; t_eq "legacy 1 0" "$DET_DATA_KIND $DET_LEGACY_HAS_DATA $DET_HOME_HAS_DATA"
}

# A setup in the app folder that never got an administrator is carried over like any other, and the
# sign-in of the server that was chosen then completes it
test_update_carries_over_a_setup_that_was_never_finished_and_then_signs_in() {
    s_actions; _t_running_base; _t_never_finished "$HOME/seerr/config"
    _t_radarr; _t_plex_ready; _t_signin_works; _t_seerr_starts; _t_note_auto_config
    local db; db="$(_t_sum "$HOME/seerr/config/db/db.sqlite3")"
    _action_update 0 1 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "$db" "$(_t_sum "$HOME/.config/seerr/db/db.sqlite3")"; t_eq "1" "$(_t_app_count 'config.adopted-*')"
    t_eq "settings.json db/db.sqlite3" "$(paste -sd' ' "$HOME/data-at-start")" "the data files as Seerr started"
    t_eq "" "$(_t_app_keys "$HOME/settings-at-start.json")"
    # The sign-in met the settings that were carried over, without a key of an app in them
    t_called '^bootstrap$'; t_contains "$(cat "$HOME/settings-at-sign-in.json")" "SEERRKEY"
    t_eq "" "$(_t_app_keys "$HOME/settings-at-sign-in.json")"; _called_in_order '^bootstrap$' '^auto config$'
    t_eq "KEY1" "$(_t_app_keys)"; t_contains "$(cat "$(_t_settings)")" "SEERRKEY"
    t_eq "true" "$(jq -r .public.initialized "$(_t_settings)")"; t_eq 'false|true|false' "$(_t_login_options)"
    t_contains "$(cat "$HOME/out")" "Ready:"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# The settings that are set aside are not read again, so a broken file among them stops nothing
test_update_that_sets_the_existing_setup_aside_does_not_stop_at_its_broken_settings() {
    s_actions; _t_running_base; _t_seerr_starts; MEDIA_USE_EXISTING=0
    echo '{broken' > "$HOME/seerr/config/settings.json"
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "{broken" "$(cat "$(_t_backup_of update)/app-config/settings.json")"
    t_eq "{broken" "$(cat "$HOME"/seerr/config.unused-*/settings.json)"
    t_eq "" "$(grep -F 'is not valid' "$HOME/out" || true)"; t_eq "NEW" "$(cat "$HOME/.config/seerr/db/db.sqlite3")"
}

# With the option on, a record that the setup listened on every interface is not kept for the empty
# Seerr that follows it
test_update_that_sets_the_existing_setup_aside_does_not_keep_every_interface() {
    s_actions; USE_SUBNET_ALL=1; _t_running_base; _t_seerr_starts; MEDIA_USE_EXISTING=0
    printf '%s\n' USE_OMBI_PROXY=0 AUTO_CONFIG_APPS=0 SEERR_PORT=2725 SEERR_HOST= LISTEN_ALL=1 > "$HOME/.config/seerr/install.conf"
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "10.0.0.5" "$(_env_conf_get HOST)"; t_eq "1" "$(_t_ledger LISTEN_ALL=0)"
    t_eq "NEW" "$(cat "$HOME/.config/seerr/db/db.sqlite3")"
}

test_update_behind_the_proxy_that_sets_the_existing_setup_aside_starts_an_empty_seerr_on_the_proxy_address() {
    s_proxy; _t_running_base; _t_seerr_starts; MEDIA_USE_EXISTING=0
    mkdir -p "$HOME/.install"; echo 'OMBIPORT=5054' > "$HOME/.install/.ombi.lock"
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    # Behind the proxy the script makes the settings itself: new ones, with nothing of the old in them
    t_eq "settings.json" "$(paste -sd' ' "$HOME/data-at-start")" "the data files as Seerr started"
    t_eq "true" "$(jq -r .network.trustProxy "$HOME/settings-at-start.json")"
    [[ "$(cat "$HOME/settings-at-start.json")" != *SEERRKEY* ]] || _t_die "the settings that were set aside are in use"
    t_eq "127.0.0.1" "$(_env_conf_get HOST)"; t_eq "1" "$(_t_ledger LISTEN_ALL=0)"; t_eq "1" "$(_t_ledger USE_OMBI_PROXY=1)"
    t_eq "NEW" "$(cat "$HOME/.config/seerr/db/db.sqlite3")"; t_eq "1" "$(_t_app_count 'config.unused-*')"
    t_contains "$(cat "$HOME/out")" "was not used"; t_contains "$(cat "$HOME/out")" "https://host.test$OMBI_BASE_PATH"
}

# Data in the app folder that Seerr does not use is no setup to choose about: it is set aside as it
# always was, and the data in use stays
test_update_sets_unused_data_aside_whatever_was_chosen() {
    s_actions; fx_base_after_proxy; fake_unit seerr.service active enabled 4242 0; MEDIA_USE_EXISTING=0
    local used; used="$(_t_data_of)"
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "$used" "$(_t_data_of)" "the data in use"
    t_eq "fx_base_after_proxy" "$(cat "$HOME"/seerr/config.unused-*/db/db.sqlite3)"
    t_contains "$(cat "$HOME/out")" "was not in use"; t_eq "" "$(grep -E 'was not used|Media Server' "$HOME/out" || true)"
    t_eq "1" "$MEDIA_USE_EXISTING" "the choice, with nothing left to choose about"
}

# --- The backup of a setup that was set aside ------------------------------------
# The folder a setup was set aside in goes with the next build. From then on the setup is in the
# backup of that update and nowhere else, so that backup is never removed with the old ones.

test_the_backup_of_a_setup_that_was_set_aside_is_kept_through_later_updates() {
    s_actions; _t_running_base; _t_seerr_starts; fake_clock; MEDIA_USE_EXISTING=0
    local before b n; before="$(_t_data_of "$HOME/seerr/config")"
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    b="$(_t_backup_of update)"; t_eq "$before" "$(_t_data_of "$b/app-config")" "the backup"
    for n in 1 2 3 4; do
        fake_clock_step 60
        _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "update $n after it: $(tail -n 30 "$HOME/out")"
    done
    # The folder went with the first build after it, and the old backups were removed as ever
    t_eq "0" "$(_t_app_count 'config.unused-*')" "folders set aside"
    t_eq "fx_base" "$(cat "$b/app-config/db/db.sqlite3" 2>&1)" "the database of the setup that was set aside"
    t_eq "$before" "$(_t_data_of "$b/app-config")" "the backup after four more updates"
    _restore_usable "$b" || _t_die "the backup of the setup can no longer be restored"
    t_eq "4" "$(_backup_list | wc -l | tr -d ' ')" "backups: the newest three, and that of the setup"
    t_contains "$(_backup_list | tail -n 1)" "$b"
}

# Only a set-aside that was kept makes its backup one to keep for good
test_the_backup_of_a_set_aside_that_was_undone_is_an_ordinary_one() {
    s_actions; _t_running_base; MEDIA_USE_EXISTING=0
    _service() { fake_unit seerr.service failed enabled; return 0; }
    ( _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "The change was undone"
    local b; b="$(_t_backup_of update)"
    t_file "$b/manifest"; t_eq "0" "$(grep -c '^SETUP_SET_ASIDE=' "$b/manifest")" "the mark in the manifest"
    t_eq "fx_base" "$(cat "$HOME/seerr/config/db/db.sqlite3")"
}

test_the_backup_of_a_setup_that_is_carried_over_is_an_ordinary_one() {
    s_actions; _t_running_base; _t_seerr_starts
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    local b; b="$(_t_backup_of update)"
    t_file "$b/manifest"; t_eq "0" "$(grep -c '^SETUP_SET_ASIDE=' "$b/manifest")" "the mark in the manifest"
    # What the update changed in the settings is listed as ever
    t_eq "1" "$(grep -cE 'settings.json was not changed|Changed in settings.json' "$HOME/out")" "rows about the settings"
    t_eq "" "$(grep -F 'settings.json is new' "$HOME/out" || true)"
}

# The settings of the new Seerr have nothing to do with those that were set aside: they are not
# compared with them, and an empty Seerr is not said to have "nothing to change"
test_update_that_sets_the_existing_setup_aside_says_that_the_settings_are_new() {
    s_actions; _t_running_base; _t_seerr_starts; MEDIA_USE_EXISTING=0
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    local b; b="$(_t_backup_of update)"; t_eq "1" "$(_manifest_get "$b" SETUP_SET_ASIDE)" "the mark in the manifest"
    t_eq "" "$(grep -E 'Changed in settings.json|settings.json was not changed' "$HOME/out" || true)" "rows that compare the settings"
    t_contains "$(cat "$HOME/out")" "settings.json is new"
    t_eq "" "$(grep -F 'nothing to change' "$HOME/out" || true)"
    t_boxes_stand_alone "$(cat "$HOME/out")"
}

# The mark is written while the record of the change is still there. A run that is killed between the
# two leaves a change that the next run keeps: its backup then holds the only copy of the setup, and
# has to say so already.
test_the_backup_of_a_setup_that_was_set_aside_is_marked_before_the_record_of_the_change_is_removed() {
    s_actions; _t_running_base; _t_seerr_starts; MEDIA_USE_EXISTING=0
    _marker_clear() {
        [[ ! -f "$MARKER_FILE" ]] ||
            printf '%s %s\n' "$(_marker_get PHASE)" "$(_manifest_get "$BACKUP_ROOT/$(_marker_get BACKUP)" SETUP_SET_ASIDE)" >> "$HOME/mark-at-clear"
        rm -f "$MARKER_FILE" "$MARKER_FILE.tmp"
    }
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "started 1" "$(tail -n 1 "$HOME/mark-at-clear")" "the phase of the change and the mark of its backup as the record was removed"
    t_nofile "$MARKER_FILE"
}

# --- An update of a Seerr that was not set up before it ---------------------------
# Seerr is down while it is built. One that was not set up before and says "set up" when it is first
# asked afterwards was set up by somebody else as it started: it gets no key of an app.

# Somebody completes the setup as the new version starts. Needs _t_seerr_starts before it.
_t_set_up_as_it_starts() {
    eval "_t_service_recording() $(declare -f _service | tail -n +2)"
    _service() { _t_service_recording "$@" || return 1; fake_seerr_set_up; }
}

test_update_of_a_seerr_that_was_not_set_up_does_not_link_one_that_is_set_up_as_it_starts() {
    s_actions; USE_SUBNET_ALL=1; _t_running_ours; _t_never_finished; _t_radarr; _t_seerr_starts; _t_note_auto_config; _t_set_up_as_it_starts
    _action_update 0 1 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    local out; out="$(t_shown < "$HOME/out")"
    t_eq "" "$(_t_app_keys "$HOME/settings-at-start.json")"; t_not_called '^auto config$'; t_eq "" "$(_t_app_keys)"
    # The one notice is that the standalone address is plain HTTP
    t_eq "1|1|1" "$(grep -c 'WARNING' <<< "$out")|$(grep -c 'NOTICE' <<< "$out")|$(grep -c 'is plain HTTP' <<< "$out")" "warning and notice boxes"
    t_contains "$out" "Seerr was set up by someone else while this ran"; t_contains "$out" "the apps were not linked"
    t_contains "$out" "check who its administrator is"; t_eq "" "$(grep -F 'Radarr: added' "$HOME/out" || true)"
    t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=1)"; t_contains "$out" "Ready:"
    t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"; t_eq "1" "$(_backup_list | wc -l | tr -d ' ')" "backups"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

# A sign-in that is ready changes nothing about that: it is not made to a Seerr that is set up
test_update_of_a_seerr_that_was_not_set_up_makes_no_sign_in_to_one_that_is_set_up_as_it_starts() {
    s_actions; _t_running_ours; _t_never_finished; _t_radarr; _t_plex_ready; _t_signin_works
    _t_seerr_starts; _t_note_auto_config; _t_set_up_as_it_starts
    _action_update 0 1 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_not_called '^bootstrap$'; t_not_called '^auto config$'; t_eq "" "$(_t_app_keys)"
    t_contains "$(t_shown < "$HOME/out")" "Seerr was set up by someone else while this ran"
    # Without the tick the same is said, and nothing of apps
    _t_never_finished; : > "$HOME/.fake/calls"
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_contains "$(t_shown < "$HOME/out")" "Seerr was set up by someone else while this ran."
    t_eq "" "$(grep -E 'not linked|Auto-Configure' "$HOME/out" || true)"; t_not_called '^bootstrap$'
}

# Nothing said whether Seerr was set up before the update: its settings were broken and it gave no
# usable answer. That counts as "not set up before": no key of an app is written inside the change,
# and none afterwards to a Seerr that this run did not sign in to.
test_update_of_a_seerr_whose_setup_could_not_be_read_links_nothing() {
    s_actions; _t_running_ours; _t_radarr; _t_seerr_starts; _t_note_auto_config
    cp "$(_t_settings)" "$HOME/.config/seerr/settings.old.json"; echo '{broken' > "$(_t_settings)"
    fake_http /api/v1/settings/public 500 '{"message":"boom"}'
    # The new version reads the older settings, and says as they do that it is set up
    eval "_t_service_recording() $(declare -f _service | tail -n +2)"
    _service() { _t_service_recording "$@" || return 1; fake_http /api/v1/settings/public 200 '{"initialized":true}'; }
    _can_ask() { return 0; }
    _action_update 0 1 1 < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_file "$HOME/settings-at-start.json"; t_contains "$(cat "$HOME/settings-at-start.json")" "SEERRKEY"
    t_eq "" "$(_t_app_keys "$HOME/settings-at-start.json")" "the keys of the apps as the new version started"
    t_not_called '^auto config$'; t_eq "" "$(_t_app_keys)"
    local out; out="$(t_shown < "$HOME/out")"
    # Nothing says that somebody else set it up, so that is not said
    t_contains "$out" "Seerr's setup could not be read before the update, so the apps were not linked."
    t_contains "$out" '"Auto-Configure Apps Now" links them'
    t_eq "" "$(grep -E 'someone else|somebody else' <<< "$out" || true)" "rows about somebody else"
    t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=1)"; t_contains "$(cat "$HOME/out")" "Ready:"; t_nofile "$LOCK_FILE"
}

# A stopped Seerr is not waited for before the update: its settings say whether it is set up
test_update_does_not_wait_for_a_seerr_that_is_stopped_to_say_whether_it_is_set_up() {
    s_actions; fx_ours standalone; fake_unit seerr.service inactive enabled; _t_seerr_starts
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    local fetched; fetched="$(grep -n -m1 '^release fetch$' "$HOME/.fake/calls" | cut -d: -f1)"
    t_eq "" "$(head -n "$fetched" "$HOME/.fake/calls" | grep '^sleep ' || true)" "waits before anything was downloaded"
}

# --- An update whose proxy does not answer -----------------------------------------
# The update is kept and no address is called ready. Seerr runs all the same, and one that is not
# set up is anybody's to take: the sign-in is made, or asked for. The apps are left for later.

_t_updated_behind_a_proxy_that_does_not_answer() {
    s_actions; _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    _ensure_ombi_route() { :; }
    fake_http "127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status" 502 'Bad Gateway'
}

test_update_behind_a_proxy_that_does_not_answer_still_signs_in_to_a_seerr_that_is_not_set_up() {
    _t_updated_behind_a_proxy_that_does_not_answer
    _t_never_finished; _t_radarr; _t_plex_ready; _t_signin_works; _t_seerr_starts; _t_note_auto_config
    _action_update 1 1 1 > "$HOME/out" 2>&1; t_eq 1 "$?" "$(tail -n 30 "$HOME/out")"
    t_called '^bootstrap$'; t_file "$HOME/lock-at-sign-in"
    t_not_called '^auto config$'; t_eq "" "$(_t_app_keys)"; t_eq "" "$(grep -F 'Radarr: added' "$HOME/out" || true)"
    t_contains "$(cat "$HOME/out")" "does not answer at $OMBI_BASE_PATH"; t_eq "" "$(grep Ready "$HOME/out" || true)"
    t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"; t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=1)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

test_update_behind_a_proxy_that_does_not_answer_says_to_sign_in_to_a_seerr_that_is_not_set_up() {
    _t_updated_behind_a_proxy_that_does_not_answer
    _t_never_finished; _t_radarr; _t_seerr_starts; _t_note_auto_config
    _action_update 1 1 1 > "$HOME/out" 2>&1; t_eq 1 "$?" "$(tail -n 30 "$HOME/out")"
    local out; out="$(t_shown < "$HOME/out")"
    t_eq "1" "$(grep -c 'NOTICE' <<< "$out")" "notice boxes"
    t_contains "$out" "Seerr is not set up yet"; t_contains "$out" "sign in now"
    # The links are for later, so nothing is said of them
    t_eq "" "$(grep -E 'Not linked yet|Auto-Configure' <<< "$out" || true)"; t_not_called '^auto config$'; t_eq "" "$(_t_app_keys)"
    t_contains "$out" "does not answer at $OMBI_BASE_PATH"; t_eq "" "$(grep Ready "$HOME/out" || true)"
    t_nofile "$LOCK_FILE"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

# Somebody else set it up as it started: said here too
test_update_behind_a_proxy_that_does_not_answer_says_when_somebody_else_set_seerr_up() {
    _t_updated_behind_a_proxy_that_does_not_answer
    _t_never_finished; _t_radarr; _t_plex_ready; _t_signin_works; _t_seerr_starts; _t_set_up_as_it_starts
    _action_update 1 1 1 > "$HOME/out" 2>&1; t_eq 1 "$?" "$(tail -n 30 "$HOME/out")"
    t_not_called '^bootstrap$'; t_eq "" "$(_t_app_keys)"
    t_contains "$(t_shown < "$HOME/out")" "Seerr was set up by someone else while this ran."
}

# A Seerr that was set up before and stays in use has nothing to be told
test_update_behind_a_proxy_that_does_not_answer_says_nothing_of_a_seerr_that_was_set_up() {
    _t_updated_behind_a_proxy_that_does_not_answer; _t_radarr; _t_plex_ready; _t_signin_works
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 1 "$?" "$(tail -n 30 "$HOME/out")"
    local out; out="$(t_shown < "$HOME/out")"
    t_not_called '^bootstrap$'; t_eq "0" "$(grep -c 'NOTICE' <<< "$out")" "notice boxes"
    t_eq "" "$(grep -F 'set up' <<< "$out" || true)"; t_contains "$out" "does not answer at $OMBI_BASE_PATH"
}

# --- A first install has nothing to bring up to date -------------------------------

test_first_install_does_not_say_that_there_is_nothing_to_change() {
    s_actions; fx_none; _t_radarr; _t_not_set_up
    _action_install 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    t_eq "" "$(grep -F 'nothing to change' "$HOME/out" || true)"; t_contains "$(cat "$HOME/out")" "Ready:"
}

# --- The keys of the apps in a Seerr that is not set up -----------------------------
# An install of an earlier version of this script linked the apps as it installed Seerr, whether or
# not anybody ever signed in to it. Whoever signs in first to a Seerr that is not set up becomes its
# administrator, and would hold those keys. So an update takes the links out of one inside its
# change, and says so. They are made again once Seerr is set up.

T_OLD_KEYS=(RADARRKEY0123456789 SONARRKEY0123456789 TAUTULLIKEY0123456789)
T_OLD_KEYS_JOINED="RADARRKEY0123456789,SONARRKEY0123456789,TAUTULLIKEY0123456789"

# Links to the three apps, with choices of the user's own, and one more setting of theirs
# $1 = the settings file (default settings.json)
_t_linked() {
    local file="${1:-$(_t_settings)}"
    jq --arg r "${T_OLD_KEYS[0]}" --arg s "${T_OLD_KEYS[1]}" --arg t "${T_OLD_KEYS[2]}" '
        .radarr = [{id: 0, name: "Radarr", hostname: "127.0.0.1", port: 7878, apiKey: $r, useSsl: false,
            activeProfileId: 7, activeProfileName: "Ultra", activeDirectory: "/data/m", is4k: false, isDefault: true}]
        | .sonarr = [{id: 0, name: "Sonarr", hostname: "127.0.0.1", port: 8989, apiKey: $s, useSsl: false, is4k: false, isDefault: true}]
        | .tautulli = {hostname: "127.0.0.1", port: 8181, apiKey: $t, useSsl: false, urlBase: "/u/tautulli"}
        | .main.applicationTitle = "Mine"' "$file" > "$HOME/.fake/settings.new" && mv "$HOME/.fake/settings.new" "$file"
}
# Fails when one of those keys is in a file  $@ = the files, of which one that is not there holds none
_t_no_old_key_in() {
    local key file
    for key in "${T_OLD_KEYS[@]}"; do
        for file in "$@"; do
            [[ ! -f "$file" ]] || ! grep -qF -- "$key" "$file" || _t_die "$key is in $file"
        done
    done
}
# The one box that says which links were taken out, why, and where the settings from before are
# $1 = the apps  $2 = the backup
_t_said_that_the_links_were_taken_out() {
    local out; out="$(t_shown < "$HOME/out")"
    t_eq "1" "$(grep -c 'were taken out of its settings' <<< "$out")" "boxes about the links"
    t_contains "$out" "Seerr is not set up, so its links to these apps were taken out of its settings: $1."
    t_contains "$out" "becomes its administrator, and would hold the API keys of the apps"
    t_contains "$out" 'Once Seerr is set up, "Auto-Configure Apps" links them again.'
    t_contains "$out" "The settings as they were are in the backup $2"
}
_t_nothing_said_of_links_taken_out() {
    t_eq "" "$(grep -F 'taken out' "$HOME/out" || true)" "what was said of links that were taken out"
}

test_update_takes_the_links_out_of_a_seerr_that_is_not_set_up() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked; _t_radarr; _t_seerr_starts; _t_note_auto_config
    # shellcheck disable=SC2154 # set by seerr.sh
    printf 'before\n' > "$log"
    _action_update 0 1 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    # No key as the new version started and none now, in no file that was written and in nothing said
    t_file "$HOME/settings-at-start.json"; t_eq "" "$(_t_app_keys "$HOME/settings-at-start.json")"; t_eq "" "$(_t_app_keys)"
    _t_no_old_key_in "$HOME/settings-at-start.json" "$(_t_settings)" "$HOME/out" "$log"
    t_eq '[]|[]|{}' "$(jq -r '[.radarr, .sonarr, .tautulli] | map(tojson) | join("|")' "$(_t_settings)")"
    # Nothing else of the settings is touched, and the backup holds them as they were
    t_eq "Mine|SEERRKEY|false" "$(jq -r '[.main.applicationTitle, .main.apiKey, .public.initialized] | map(tostring) | join("|")' "$(_t_settings)")"
    local b; b="$(_t_backup_of update)"
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$b/config-home/settings.json")" "the keys in the backup"
    t_eq "1" "$(_backup_list | wc -l | tr -d ' ')" "backups"
    _t_said_that_the_links_were_taken_out "Radarr, Sonarr, Tautulli" "$b"
    # Without a sign-in nothing is linked, which is now so
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "Seerr is not set up yet"; t_contains "$out" "Not linked yet: Radarr"
    t_not_called '^auto config$'; t_not_called '/api/v1/auth/'
    # The tick is as it was given
    t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=1)"; t_contains "$out" "Ready:"
    t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_eq "0" "$SETTINGS_UNLINK_APPS"; t_eq "" "$(find "$HOME/.config/seerr" -name '.seerr-work.*')"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

# The backup of that update is the one its box names. It holds the settings with the links, and the
# database of a Seerr that nobody signed in to: restored, it does not bring the keys back.
test_restore_of_the_backup_of_an_update_that_took_the_links_out_does_not_bring_them_back() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked; _t_radarr; _t_seerr_starts; _t_note_auto_config
    _action_update 0 1 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    local b; b="$(_t_backup_of update)"
    _t_said_that_the_links_were_taken_out "Radarr, Sonarr, Tautulli" "$b"
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$b/config-home/settings.json")" "the keys in the backup"
    t_file "$b/config-home/db/db.sqlite3"
    # Its database has no user
    fake_seerr_users 0
    _can_ask() { return 0; }
    # shellcheck disable=SC2154 # set by seerr.sh
    printf 'before\n' > "$log"
    _action_restore "$b" config-home < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_called "^sqlite3 .* -readonly file:$b/config-home/db/db\.sqlite3\?immutable=1 select count"
    t_eq "" "$(_t_app_keys)"; _t_no_old_key_in "$(_t_settings)" "$HOME/out" "$log"
    t_eq '[]|[]|{}|false' "$(jq -r '[.radarr, .sonarr, .tautulli, .public.initialized] | map(tojson) | join("|")' "$(_t_settings)")"
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "Nobody has signed in to this Seerr (the database of the backup has no user), so the settings were restored as those of a Seerr that is not set up: without the media server and without the links to Radarr, Sonarr, Tautulli."
    t_contains "$out" "Seerr is not set up yet"; [[ "$out" != *"Undoing the change"* ]] || _t_die "the restore was undone"
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$b/config-home/settings.json")" "the keys in the backup afterwards"
    t_eq "active" "$(systemctl --user is-active seerr)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# Only the apps that were linked are named
test_update_names_only_the_apps_whose_links_it_took_out() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked; _t_seerr_starts
    jq '.radarr = [] | .tautulli = {}' "$(_t_settings)" > "$HOME/t" && mv "$HOME/t" "$(_t_settings)"
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    _t_said_that_the_links_were_taken_out "Sonarr" "$(_t_backup_of update)"; t_eq "" "$(_t_app_keys)"
    t_eq "1" "$(_t_ledger AUTO_CONFIG_APPS=0)"
}

# With a sign-in ready the order is: the links out, the sign-in, the links anew
test_update_takes_the_links_out_before_it_signs_in_and_links_the_apps_anew_afterwards() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked; _t_radarr; _t_plex_ready; _t_signin_works
    _t_seerr_starts; _t_note_auto_config
    _action_update 0 1 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "" "$(_t_app_keys "$HOME/settings-at-start.json")"; t_called '^bootstrap$'
    t_eq "" "$(_t_app_keys "$HOME/settings-at-sign-in.json")"; _called_in_order '^bootstrap$' '^auto config$'
    # Radarr is linked as it is found now. What is not found now stays out.
    t_eq "KEY1" "$(_t_app_keys)"; _t_no_old_key_in "$(_t_settings)" "$HOME/out"
    _t_said_that_the_links_were_taken_out "Radarr, Sonarr, Tautulli" "$(_t_backup_of update)"
    local taken linked; taken="$(_t_row_of 'were taken out of its settings')"; linked="$(_t_row_of 'Radarr: added')"
    [[ -n "$taken" && -n "$linked" && "$taken" -lt "$linked" ]] || _t_die "taken out at row [$taken], linked at row [$linked]"
    t_contains "$(cat "$HOME/out")" "Ready:"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

test_install_over_an_install_takes_the_links_out_of_a_seerr_that_is_not_set_up() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked; _t_seerr_starts
    _action_install 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "" "$(_t_app_keys "$HOME/settings-at-start.json")"; t_eq "" "$(_t_app_keys)"
    _t_said_that_the_links_were_taken_out "Radarr, Sonarr, Tautulli" "$(_t_backup_of update)"
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$(_t_backup_of update)/config-home/settings.json")" "the keys in the backup"
}

test_install_over_an_install_takes_the_links_out_before_it_signs_in_and_links_the_apps_anew_afterwards() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked; _t_radarr; _t_plex_ready; _t_signin_works
    _t_seerr_starts; _t_note_auto_config
    _action_install 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "" "$(_t_app_keys "$HOME/settings-at-start.json")"; t_eq "" "$(_t_app_keys "$HOME/settings-at-sign-in.json")"
    _called_in_order '^bootstrap$' '^auto config$'; t_eq "KEY1" "$(_t_app_keys)"; _t_no_old_key_in "$(_t_settings)" "$HOME/out"
    _t_said_that_the_links_were_taken_out "Radarr, Sonarr, Tautulli" "$(_t_backup_of update)"
}

# Data that an uninstall left, of a Seerr nobody signed in to: no Seerr runs to be asked, and its
# settings say that it is not set up
test_install_over_data_alone_takes_the_links_out_of_a_seerr_that_is_not_set_up() {
    s_actions; fx_data_only; _t_never_finished; _t_linked; _t_seerr_starts
    _action_install 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "" "$(_t_app_keys "$HOME/settings-at-start.json")"; t_eq "" "$(_t_app_keys)"
    t_eq "fx_data_only|Mine" "$(cat "$HOME/.config/seerr/db/db.sqlite3")|$(jq -r '.main.applicationTitle' "$(_t_settings)")"
    local b; b="$(_t_backup_of update)"
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$b/config-home/settings.json")" "the keys in the backup"
    _t_said_that_the_links_were_taken_out "Radarr, Sonarr, Tautulli" "$b"
}

# Data in the app folder is carried over first, and the links are out before Seerr reads it
test_update_takes_the_links_out_of_a_setup_in_the_app_folder_that_was_never_finished() {
    s_actions; _t_running_base; _t_never_finished "$HOME/seerr/config"; _t_linked "$HOME/seerr/config/settings.json"; _t_seerr_starts
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "" "$(_t_app_keys "$HOME/settings-at-start.json")"; t_eq "" "$(_t_app_keys)"
    t_eq "Mine|fx_base" "$(jq -r '.main.applicationTitle' "$(_t_settings)")|$(cat "$HOME/.config/seerr/db/db.sqlite3")"
    local b; b="$(_t_backup_of update)"
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$b/app-config/settings.json")" "the keys in the backup"
    _t_said_that_the_links_were_taken_out "Radarr, Sonarr, Tautulli" "$b"
}

# A Seerr that is set up has an administrator: its links are its own
test_update_keeps_the_links_of_a_seerr_that_is_set_up() {
    s_actions; _t_running_ours; _t_linked; _t_seerr_starts
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$HOME/settings-at-start.json")"; t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys)"
    _t_nothing_said_of_links_taken_out
}

# Nothing says whether this one is set up: its settings are broken, the older ones are used in their
# place, and Seerr gives no usable answer. Nothing is taken out of a Seerr that may be set up: the
# new version starts with the links, and keeps them when it says that it is set up.
test_update_keeps_the_links_of_a_seerr_whose_setup_could_not_be_read() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked; _t_seerr_starts
    cp "$(_t_settings)" "$HOME/.config/seerr/settings.old.json"; echo '{broken' > "$(_t_settings)"
    fake_http /api/v1/settings/public 500 '{"message":"boom"}'
    eval "_t_service_recording() $(declare -f _service | tail -n +2)"
    _service() { _t_service_recording "$@" || return 1; fake_http /api/v1/settings/public 200 '{"initialized":true}'; }
    _can_ask() { return 0; }
    _action_update 0 0 1 < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$HOME/settings-at-start.json")"; t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys)"
    _t_nothing_said_of_links_taken_out
    t_contains "$(t_shown < "$HOME/out")" "Seerr's setup could not be read before the update."
}

# Seerr gives no usable answer after the update either. The older settings, which are in use by
# then, say that it is not set up, and the user is told to sign in: nothing was taken out inside the
# change, and the links go once that is known.
test_update_takes_the_links_out_afterwards_when_the_settings_in_use_say_not_set_up() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked; _t_seerr_starts
    cp "$(_t_settings)" "$HOME/.config/seerr/settings.old.json"; echo '{broken' > "$(_t_settings)"
    fake_http /api/v1/settings/public 500 '{"message":"boom"}'
    _can_ask() { return 0; }
    _action_update 0 0 1 < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$HOME/settings-at-start.json")" "the keys as the new version started"
    t_eq "" "$(_t_app_keys)"; _t_no_old_key_in "$(_t_settings)" "$HOME/out"
    local b; b="$(_t_backup_of auto-config)"
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$b/config-home/settings.json")" "the keys in the backup"
    _t_said_that_the_links_were_taken_out "Radarr, Sonarr, Tautulli" "$b"
    t_contains "$(t_shown < "$HOME/out")" "Seerr is not set up yet"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# A setup that is set aside is not read again: the new Seerr starts empty, and nothing was taken out
test_update_that_sets_the_existing_setup_aside_says_nothing_of_links_taken_out() {
    s_actions; _t_running_base; _t_never_finished "$HOME/seerr/config"; _t_linked "$HOME/seerr/config/settings.json"
    _t_seerr_starts; MEDIA_USE_EXISTING=0
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "" "$(_t_app_keys)"; _t_no_old_key_in "$(_t_settings)"; _t_nothing_said_of_links_taken_out
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$(_t_backup_of update)/app-config/settings.json")" "the keys in the backup"
}

# A step that fails after the links were taken out undoes that with the rest: the settings are back
test_update_that_fails_after_the_links_were_taken_out_puts_them_back() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked; _t_seerr_starts
    local before; before="$(_t_sum "$(_t_settings)")"
    ( _save_ledger() { return 1; }; _action_update 0 1 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    # They were out as the new version started
    t_file "$HOME/settings-at-start.json"; t_eq "" "$(_t_app_keys "$HOME/settings-at-start.json")"
    t_contains "$(cat "$HOME/out")" "The change was undone"; _t_nothing_said_of_links_taken_out
    t_eq "$before" "$(_t_sum "$(_t_settings)")"; t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys)"
    t_eq '{"commitTag":"v3.5.2"}' "$(cat "$HOME/seerr/committag.json")"; t_eq "active" "$(systemctl --user is-active seerr)"
    _t_no_old_key_in "$HOME/out"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    # That they are back, in a Seerr that is anybody's to take, is said with the undoing
    _t_said_that_the_links_are_back "Radarr, Sonarr, Tautulli"
    # The backup of a change that was undone is an ordinary one
    t_eq "0" "$(grep -c '^LINKS_TAKEN_OUT=' "$(_t_backup_of update)/manifest")" "the mark in the manifest"
}

# An update that its checks undo has put the links back: nothing is said of links taken out
test_update_that_is_undone_by_its_checks_does_not_say_that_the_links_were_taken_out() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked
    local before; before="$(_t_sum "$(_t_settings)")"
    _service() { fake_unit seerr.service failed enabled; return 0; }
    ( _action_update 0 1 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "The change was undone"; _t_nothing_said_of_links_taken_out
    t_eq "$before" "$(_t_sum "$(_t_settings)")"; t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys)"
    _t_no_old_key_in "$HOME/out"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    _t_said_that_the_links_are_back "Radarr, Sonarr, Tautulli"
    t_eq "0" "$(grep -c '^LINKS_TAKEN_OUT=' "$(_t_backup_of update)/manifest")" "the mark in the manifest"
}

# The one row that says so, in the box of the change that was undone  $1 = the apps
_t_said_that_the_links_are_back() {
    local out; out="$(t_shown < "$HOME/out")"
    t_eq "1" "$(grep -c "in Seerr's settings again" <<< "$out")" "rows about the links that are back"
    t_contains "$out" "The links to $1 are in Seerr's settings again, and Seerr is not set up: whoever signs in first becomes its administrator."
    t_boxes_stand_alone "$(cat "$HOME/out")"
}

# Only links that this change had taken out are said to be back: those of a Seerr that is set up
# were never out, and an update that took none out has put none back
test_update_that_is_undone_says_nothing_of_links_it_did_not_take_out() {
    s_actions; _t_running_ours; _t_linked
    _service() { fake_unit seerr.service failed enabled; return 0; }
    ( _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "The change was undone"; t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys)"
    t_eq "" "$(grep -F "settings again" "$HOME/out" || true)" "rows about links that are back"
}
test_update_of_a_seerr_without_a_link_that_is_undone_says_nothing_of_links() {
    s_actions; _t_running_ours; _t_never_finished
    _service() { fake_unit seerr.service failed enabled; return 0; }
    ( _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq "" "$(grep -F "settings again" "$HOME/out" || true)" "rows about links that are back"
}

# --- A setup that is completed while the update runs ---------------------------------
# Whether Seerr is set up is read before the release is downloaded, and the settings are written
# after the build. A setup that its user completes in the browser in between is in the settings by
# then: the links of a Seerr that says "set up" at the time of the write are its administrator's.

test_update_keeps_the_links_of_a_seerr_that_was_set_up_while_the_release_was_fetched() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked; _t_seerr_starts
    # Seerr said "not set up" when it was asked: its user completes the setup during the download
    _deps() { SEERR_NODE_BIN="$T_NODE"; fake_seerr_set_up; }
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$HOME/settings-at-start.json")" "the keys as the new version started"
    t_eq "$T_OLD_KEYS_JOINED|true|Mine" "$(_t_app_keys)|$(jq -r '[.public.initialized, .main.applicationTitle] | map(tostring) | join("|")' "$(_t_settings)")"
    _t_nothing_said_of_links_taken_out
    # No backup is one to keep for good for links that were never out
    local b; b="$(_t_backup_of update)"; t_eq "0" "$(grep -c '^LINKS_TAKEN_OUT=' "$b/manifest")" "the mark in the manifest"
    t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"; t_contains "$(cat "$HOME/out")" "Ready:"
    t_eq "0" "$SETTINGS_UNLINK_APPS"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

# --- An update that is not made after all ---------------------------------------------
# "Reinstall anyway?" answered with no builds nothing, so no change of the update takes the links
# out. A Seerr that is not set up holds no key of an app all the same: they are taken out as
# "Auto-Configure Apps Now" does it, as a change of their own.

test_update_that_is_not_made_takes_the_links_out_of_a_seerr_that_is_not_set_up() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked; _t_radarr; LATEST_RELEASE_TAG=v3.5.2
    _can_ask() { return 0; }
    _action_update 0 1 0 < <(printf 'n\n') > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    local out b; out="$(t_shown < "$HOME/out")"; b="$(_t_backup_of auto-config)"
    t_contains "$out" "Skipping reinstall"; t_not_called '^build'; t_not_called '^release fetch$'
    t_eq '{"commitTag":"v3.5.2"}' "$(cat "$HOME/seerr/committag.json")"
    # Out of the settings, and nothing else of them touched: backed up first, Seerr stopped for the write
    t_eq "" "$(_t_app_keys)"; _t_no_old_key_in "$(_t_settings)" "$HOME/out"
    t_eq "Mine|SEERRKEY|false" "$(jq -r '[.main.applicationTitle, .main.apiKey, .public.initialized] | map(tostring) | join("|")' "$(_t_settings)")"
    t_eq "1" "$(_backup_list | wc -l | tr -d ' ')" "backups"
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$b/config-home/settings.json")" "the keys in the backup"
    t_called '^systemctl --user stop seerr$'; t_eq "active" "$(systemctl --user is-active seerr)"
    _t_said_that_the_links_were_taken_out "Radarr, Sonarr, Tautulli" "$b"
    local skipped taken; skipped="$(_t_row_of 'Skipping reinstall')"; taken="$(_t_row_of 'were taken out of its settings')"
    [[ -n "$skipped" && -n "$taken" && "$skipped" -lt "$taken" ]] || _t_die "skipped at row [$skipped], taken out at row [$taken]"
    # Nothing is signed in to and nothing linked: the update was not made
    t_not_called '/api/v1/auth/'; t_eq "" "$(grep -F 'Radarr: added' "$HOME/out" || true)"
    t_eq "0||0" "$SETTINGS_UNLINK_APPS|$FAIL_KEPT_CHANGE|$SETTINGS_LOGIN_DEFAULTS"
    t_eq "" "$(find "$HOME/.config/seerr" -name '.seerr-work.*')"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

# A Seerr that was not running is left stopped: started, it would be one that is not set up, with
# nobody signed in to it and nobody told to
test_update_that_is_not_made_leaves_a_stopped_seerr_that_is_not_set_up_stopped() {
    s_actions; fx_ours standalone; fake_unit seerr.service inactive enabled; _t_never_finished; _t_linked; LATEST_RELEASE_TAG=v3.5.2
    _can_ask() { return 0; }
    _action_update 0 1 0 < <(printf 'n\n') > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    local out b; out="$(t_shown < "$HOME/out")"; b="$(_t_backup_of auto-config)"
    t_contains "$out" "Skipping reinstall"; t_not_called '^build'
    # The links are out all the same, and the backup from before is the one that is kept for good
    t_eq "" "$(_t_app_keys)"; _t_no_old_key_in "$(_t_settings)" "$HOME/out"
    t_eq "Mine|SEERRKEY|false" "$(jq -r '[.main.applicationTitle, .main.apiKey, .public.initialized] | map(tostring) | join("|")' "$(_t_settings)")"
    t_eq "1" "$(_backup_list | wc -l | tr -d ' ')" "backups"
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$b/config-home/settings.json")" "the keys in the backup"
    t_eq "1" "$(grep -c '^LINKS_TAKEN_OUT=1$' "$b/manifest")" "the mark in the manifest"
    _t_said_that_the_links_were_taken_out "Radarr, Sonarr, Tautulli" "$b"
    # Not started, which is said, and no reason to undo the change
    t_not_called '^systemctl --user (start|restart) seerr'; t_eq "inactive" "$(systemctl --user is-active seerr)"
    t_contains "$out" "Seerr was not running, so it was left stopped."
    t_eq "" "$(grep -E 'Starting Seerr|Undoing the change|Seerr is running' <<< "$out" || true)"
    t_eq "0||0" "$SETTINGS_UNLINK_APPS|$FAIL_KEPT_CHANGE|$SETTINGS_LOGIN_DEFAULTS"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

# While the existing setup is to be set aside, the update is never "not made after all": data in the
# app folder is a reason to build whatever the version, so "Reinstall anyway?" is not asked, and no
# "no" can leave the links in a Seerr that is not set up. The build sets that setup aside, links and
# all, and the new Seerr starts without one.
test_update_of_the_installed_release_is_made_unasked_while_the_existing_setup_is_set_aside() {
    s_actions; _t_running_base; _t_never_finished "$HOME/seerr/config"; _t_linked "$HOME/seerr/config/settings.json"
    _t_seerr_starts; MEDIA_USE_EXISTING=0; LATEST_RELEASE_TAG=v3.5.2
    _can_ask() { return 0; }
    _action_update 0 0 0 < <(printf 'n\n') > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    local out b; out="$(t_shown < "$HOME/out")"; b="$(_t_backup_of update)"
    t_eq "" "$(grep -E 'Reinstall anyway|Skipping reinstall' <<< "$out" || true)"; t_called '^build'
    # No key of an app is in the Seerr that runs now, and the setup with its links is in the backup
    t_eq "" "$(_t_app_keys)"; _t_no_old_key_in "$(_t_settings)"
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$b/app-config/settings.json")" "the keys in the backup"
    t_contains "$out" "The existing setup in $HOME/seerr/config was not used"
    t_eq "1" "$(_t_app_count 'config.unused-*')"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}
# The same holds for every setup in the app folder, also one that is carried over: the links of a
# Seerr that is not set up are taken out by the update itself
test_update_of_the_installed_release_is_made_unasked_while_the_existing_setup_is_carried_over() {
    s_actions; _t_running_base; _t_never_finished "$HOME/seerr/config"; _t_linked "$HOME/seerr/config/settings.json"
    _t_seerr_starts; LATEST_RELEASE_TAG=v3.5.2
    _can_ask() { return 0; }
    _action_update 0 0 0 < <(printf 'n\n') > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    local out; out="$(t_shown < "$HOME/out")"
    t_eq "" "$(grep -E 'Reinstall anyway|Skipping reinstall' <<< "$out" || true)"; t_called '^build'
    t_eq "" "$(_t_app_keys)"; _t_no_old_key_in "$(_t_settings)"
    t_eq "1" "$(_t_app_count 'config.adopted-*')"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# Without a terminal the answer is no as well
test_update_that_is_not_made_without_a_terminal_takes_the_links_out_too() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked; LATEST_RELEASE_TAG=v3.5.2
    _action_update 0 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_contains "$(cat "$HOME/out")" "Skipping reinstall"; t_eq "" "$(_t_app_keys)"
    _t_said_that_the_links_were_taken_out "Radarr, Sonarr, Tautulli" "$(_t_backup_of auto-config)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# A Seerr that is set up has an administrator, and one without a link has nothing to take out:
# nothing is backed up, stopped or said
test_update_that_is_not_made_leaves_every_other_seerr_as_it_is() {
    s_actions; _t_running_ours; _t_linked; LATEST_RELEASE_TAG=v3.5.2
    local before; before="$(_t_sum "$(_t_settings)")"
    _action_update 0 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_contains "$(cat "$HOME/out")" "Skipping reinstall"; t_eq "$before" "$(_t_sum "$(_t_settings)")"
    _t_nothing_said_of_links_taken_out; _t_no_backup_and_nothing_stopped
    # Not set up, and without a link
    fx_ours standalone; _t_never_finished; before="$(_t_sum "$(_t_settings)")"; : > "$HOME/.fake/calls"
    _action_update 0 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "$before" "$(_t_sum "$(_t_settings)")"; _t_nothing_said_of_links_taken_out; _t_no_backup_and_nothing_stopped
}

# --- "Not set up" only after the update -----------------------------------------------
# Nothing said whether Seerr was set up before the update, so nothing was taken out of it. Updated,
# it says that it is not set up: the links go then, before the user is told to sign in, and what
# the notice says of the apps is so.

test_update_takes_the_links_out_afterwards_of_a_seerr_whose_setup_could_not_be_read_before() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked; _t_radarr; _t_seerr_starts; _t_note_auto_config
    cp "$(_t_settings)" "$HOME/.config/seerr/settings.old.json"; echo '{broken' > "$(_t_settings)"
    fake_http /api/v1/settings/public 500 '{"message":"boom"}'
    # The new version reads the older settings, and says as they do that it is not set up
    eval "_t_service_recording() $(declare -f _service | tail -n +2)"
    _service() { _t_service_recording "$@" || return 1; _t_not_set_up; }
    _can_ask() { return 0; }
    _action_update 0 1 1 < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    # In as the new version started, as nothing said that it was not set up: and out now
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$HOME/settings-at-start.json")" "the keys as the new version started"
    t_eq "" "$(_t_app_keys)"; _t_no_old_key_in "$(_t_settings)" "$HOME/out"
    t_eq "Mine|false" "$(jq -r '[.main.applicationTitle, .public.initialized] | map(tostring) | join("|")' "$(_t_settings)")"
    local out b; out="$(t_shown < "$HOME/out")"; b="$(_t_backup_of auto-config)"
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$b/config-home/settings.json")" "the keys in the backup"
    t_eq "2" "$(_backup_list | wc -l | tr -d ' ')" "backups"
    _t_said_that_the_links_were_taken_out "Radarr, Sonarr, Tautulli" "$b"
    # Then the notice, which is now so
    t_contains "$out" "Seerr is not set up yet"; t_contains "$out" "Not linked yet: Radarr"
    local taken notice; taken="$(_t_row_of 'were taken out of its settings')"; notice="$(_t_row_of 'Not linked yet')"
    [[ -n "$taken" && -n "$notice" && "$taken" -lt "$notice" ]] || _t_die "taken out at row [$taken], the notice at row [$notice]"
    t_not_called '^auto config$'; t_not_called '/api/v1/auth/'
    t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"; t_contains "$out" "Ready:"
    t_eq "0||0" "$SETTINGS_UNLINK_APPS|$FAIL_KEPT_CHANGE|$SETTINGS_LOGIN_DEFAULTS"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

# With a sign-in ready the order is as in every other place: the links out, the sign-in, the links anew
test_update_takes_the_links_out_afterwards_before_it_signs_in() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked; _t_radarr; _t_plex_ready; _t_signin_works
    _t_seerr_starts; _t_note_auto_config
    cp "$(_t_settings)" "$HOME/.config/seerr/settings.old.json"; echo '{broken' > "$(_t_settings)"
    fake_http /api/v1/settings/public 500 '{"message":"boom"}'
    eval "_t_service_recording() $(declare -f _service | tail -n +2)"
    _service() { _t_service_recording "$@" || return 1; _t_not_set_up; }
    _can_ask() { return 0; }
    _action_update 0 1 1 < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_called '^bootstrap$'; t_eq "" "$(_t_app_keys "$HOME/settings-at-sign-in.json")" "the keys as the sign-in was made"
    _called_in_order '^bootstrap$' '^auto config$'; t_eq "KEY1" "$(_t_app_keys)"; _t_no_old_key_in "$(_t_settings)" "$HOME/out"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# --- The backup from before the links were taken out -----------------------------------
# It alone holds what the user chose for the apps in Seerr, and the box that says the links were
# taken out names it: so it is never removed with the old ones, and the list of backups says what
# it holds.

test_the_backup_from_before_the_links_were_taken_out_is_kept_through_later_updates() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked; _t_seerr_starts; fake_clock
    local b n
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    b="$(_t_backup_of update)"; t_eq "1" "$(_manifest_get "$b" LINKS_TAKEN_OUT)" "the mark in the manifest"
    _t_said_that_the_links_were_taken_out "Radarr, Sonarr, Tautulli" "$b"
    for n in 1 2 3 4; do
        fake_clock_step 60
        _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "update $n after it: $(tail -n 30 "$HOME/out")"
    done
    t_eq "$T_OLD_KEYS_JOINED" "$(_t_app_keys "$b/config-home/settings.json" 2>&1)" "the keys in the backup after four more updates"
    t_eq "7|Ultra|/data/m" "$(jq -r '.radarr[0] | [.activeProfileId, .activeProfileName, .activeDirectory] | map(tostring) | join("|")' "$b/config-home/settings.json")"
    _restore_usable "$b" || _t_die "the backup from before the links were taken out can no longer be restored"
    t_eq "4" "$(_backup_list | wc -l | tr -d ' ')" "backups: the newest three, and that one"
    t_contains "$(_backup_list | tail -n 1)" "$b"
    # Only that one is marked, and the list says what it holds
    t_eq "1" "$(grep -l '^LINKS_TAKEN_OUT=1$' "$BACKUP_ROOT"/*/manifest | wc -l | tr -d ' ')" "backups with the mark"
    t_contains "$(_backup_describe "$b")" "with database  + the links to the apps"
}

# The mark is written while the record of the change is still there, as for a setup that was set aside
test_the_backup_from_before_the_links_were_taken_out_is_marked_before_the_record_of_the_change_is_removed() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked; _t_seerr_starts
    _marker_clear() {
        [[ ! -f "$MARKER_FILE" ]] ||
            printf '%s %s\n' "$(_marker_get PHASE)" "$(_manifest_get "$BACKUP_ROOT/$(_marker_get BACKUP)" LINKS_TAKEN_OUT)" >> "$HOME/mark-at-clear"
        rm -f "$MARKER_FILE" "$MARKER_FILE.tmp"
    }
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "started 1" "$(tail -n 1 "$HOME/mark-at-clear")" "the phase of the change and the mark of its backup as the record was removed"
}

# A mark that cannot be written is said, and the change is kept all the same
test_update_says_when_the_backup_from_before_the_links_were_taken_out_cannot_be_marked() {
    s_actions; _t_running_ours; _t_never_finished; _t_linked; _t_seerr_starts
    _backup_mark() { return 1; }
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    local out b; out="$(t_shown < "$HOME/out")"; b="$(_t_backup_of update)"
    t_contains "$out" "Could not record in $b/manifest that this backup holds the links to the apps that were taken out."
    t_contains "$out" "It is removed like any other backup once three newer ones have been taken: copy the folder elsewhere to keep what was chosen for the apps."
    t_eq "" "$(_t_app_keys)"; t_contains "$out" "Ready:"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

# An update that takes no link out leaves an ordinary backup
test_the_backup_of_an_update_that_took_no_link_out_is_an_ordinary_one() {
    s_actions; _t_running_ours; _t_linked; _t_seerr_starts
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    local b; b="$(_t_backup_of update)"
    t_file "$b/manifest"; t_eq "0" "$(grep -c '^LINKS_TAKEN_OUT=' "$b/manifest")" "the mark in the manifest"
    [[ "$(_backup_describe "$b")" != *"links"* ]] || _t_die "an ordinary backup is said to hold links: [$(_backup_describe "$b")]"
}

# --- An update and a program on Seerr's port that is not known to be Seerr ------------

# The update's own checks ask only this user's Seerr whether it is set up. Where the program on its
# port cannot be confirmed afterwards, the setup could not be told: that alone undoes nothing.
test_update_is_kept_when_the_program_on_the_port_of_seerr_cannot_be_confirmed_afterwards() {
    s_actions; _t_running_ours; _t_seerr_starts
    eval "_t_service_started() $(declare -f _service | tail -n +2)"
    _service() {
        _t_service_started "$@" || return 1
        # From here on ss names another process for the listener on Seerr's port
        ss() { _t_ss "$@"; }
        fake_listen "$(_env_conf_get PORT)" node 999 10.0.0.5
        # What answers there says that Seerr is not set up
        fake_http /api/v1/settings/public 200 '{"initialized":false}'
        : > "$HOME/.fake/calls"
    }
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    local out; out="$(t_shown < "$HOME/out")"
    [[ "$out" != *"Undoing the change"* && "$out" != *"The change was undone"* ]] || _t_die "the update was undone"
    t_not_called '^curl .*/api/v1/settings/public'
    t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"; t_contains "$out" "Ready:"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# --- The proxy stays up through a build ---------------------------------------
# Behind the proxy, the host's web server sends Seerr's address to the proxy's port. While nothing of
# this account listens there, as through a build of several minutes, another account of the host can.
# So the proxy runs through the build and says that Seerr is being updated: it is started before the
# build where it does not run or its files change, and is left alone where they are the same.

_t_pid_of_the_proxy() {
    systemctl --user show --property=MainPID --value seerr-proxy
}
_t_proxy_starts() {
    grep -c '^systemctl --user restart seerr-proxy' "$HOME/.fake/calls" || true
}
_t_the_proxy_was_not_stopped() {
    t_not_called '^systemctl --user (stop|disable)( [^ ]+)* seerr-proxy'
}
# An install behind the proxy, whose proxy runs from the files as this script writes them today
_t_running_behind_todays_proxy() {
    s_proxy; _t_running_ours proxy
    _proxy_write 5054 12345 "$T_NODE" > /dev/null 2>&1 || _t_die "the proxy's files could not be written"
    fake_unit seerr-proxy.service active enabled 4300 0
    : > "$HOME/.fake/calls"
}

test_update_leaves_a_proxy_running_whose_files_stay_the_same() {
    _t_running_behind_todays_proxy
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_called '^build'; t_file "$HOME/seerr/proxy.mjs"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_eq 4300 "$(_t_pid_of_the_proxy)"; t_eq 0 "$(_t_proxy_starts)"; _t_the_proxy_was_not_stopped
    # And it is not said to be started
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "The subpath proxy keeps running: it holds its port through the build"
    t_eq "" "$(grep 'Starting the subpath proxy' <<< "$out" || true)" "$out"
}

# A proxy whose port another program holds runs, waits for the port and does not listen: it is not
# said to hold its port, and who holds it is named. It is not started again for that.
test_before_a_build_a_proxy_that_waits_for_its_port_is_not_said_to_hold_it() {
    _t_running_behind_todays_proxy
    SEERR_NODE_BIN="$T_NODE"
    _proxy_note_running
    fake_listen 5054 Ombi 999
    local out; out="$(_proxy_before_build 5054 12345 127.0.0.1 2>&1 | t_shown)"
    t_contains "$out" "The subpath proxy runs, but another program (Ombi) holds port 5054: the proxy takes the port as soon as it is free."
    [[ "$out" != *"holds its port through the build"* ]] || _t_die "the proxy was said to hold its port: [$out]"
    t_eq 0 "$(_t_proxy_starts)"
}

# The unit of an earlier version of the script: the proxy is started again once, before the build,
# after Seerr was stopped, and not again after the build, which leaves the same files
test_update_starts_a_proxy_whose_files_change_again_before_the_build() {
    s_proxy; _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    _called_in_order '^systemctl --user stop seerr$' '^systemctl --user restart seerr-proxy'
    _called_in_order '^systemctl --user daemon-reload' '^systemctl --user restart seerr-proxy'
    _called_in_order '^systemctl --user restart seerr-proxy' '^build'
    t_eq 1 "$(_t_proxy_starts)"; _t_the_proxy_was_not_stopped
    t_eq "active" "$(systemctl --user is-active seerr-proxy)"
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "Starting the subpath proxy, which holds its port through the build"
    t_eq "" "$(grep 'The subpath proxy keeps running' <<< "$out" || true)" "$out"
}

# Seerr is stopped while the proxy is started: its unit must not have systemd start Seerr with it
test_the_unit_of_the_proxy_does_not_start_seerr_with_it() {
    fx_ours standalone
    _proxy_write 5054 12345 /usr/bin/node > /dev/null 2>&1; t_eq 0 "$?"
    local unit; unit="$(cat "$HOME/.config/systemd/user/seerr-proxy.service")"
    t_contains "$unit" "After=seerr.service"
    [[ "$unit" != *"Wants="* && "$unit" != *"Requires="* && "$unit" != *"BindsTo="* ]] || _t_die "the proxy's unit pulls a unit in: $unit"
}

# A change to the proxy makes the route, which leaves the port free: the proxy takes it before the build
test_update_to_the_proxy_starts_the_proxy_before_the_build() {
    s_proxy; _t_running_ours
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    _called_in_order '^ombi route' '^systemctl --user restart seerr-proxy'
    _called_in_order '^systemctl --user restart seerr-proxy' '^build'
    t_eq 1 "$(_t_proxy_starts)"
    t_eq "$(_env_conf_get PORT)" "$(grep -oP '^Environment=TARGET_PORT=\K[0-9]+' "$HOME/.config/systemd/user/seerr-proxy.service")"
}

# Seerr's port was taken while Seerr was stopped: the proxy is started for the port Seerr moves to,
# and that port is kept after the build while it is still free
test_update_tells_the_proxy_the_port_seerr_moves_to_once() {
    _t_running_behind_todays_proxy; fake_listen 12345 -
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    local port; port="$(_env_conf_get PORT)"
    [[ "$port" =~ ^[0-9]+$ && "$port" != 12345 ]] || _t_die "Seerr kept a port that is taken: [$port]"
    t_eq "$port" "$(grep -oP '^Environment=TARGET_PORT=\K[0-9]+' "$HOME/.config/systemd/user/seerr-proxy.service")"
    t_eq 1 "$(_t_proxy_starts)"; _called_in_order '^systemctl --user restart seerr-proxy' '^build'
    t_eq 1 "$(grep -c "so Seerr moves to port" "$HOME/out")" "$(cat "$HOME/out")"
}

test_update_whose_build_fails_leaves_the_proxy_that_ran_running() {
    _t_running_behind_todays_proxy
    ( _seerr_build() { _fail "Failed to build Seerr"; }; _action_update 1 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_eq 4300 "$(_t_pid_of_the_proxy)"; t_eq 0 "$(_t_proxy_starts)"; _t_the_proxy_was_not_stopped
}

# The same where the update had started the proxy again from new files: the old ones are put back,
# and the proxy runs from them, without having been stopped
test_update_whose_build_fails_starts_the_proxy_again_from_the_files_of_before() {
    s_proxy; _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    local unit="$HOME/.config/systemd/user/seerr-proxy.service" before
    before="$(cat "$unit")"
    ( _seerr_build() { _fail "Failed to build Seerr"; }; _action_update 1 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "$before" "$(cat "$unit")"; t_nofile "$HOME/seerr/proxy.mjs"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_eq 2 "$(_t_proxy_starts)"; _t_the_proxy_was_not_stopped
}

# An update that was to put Seerr behind the proxy: the proxy it had started goes again with its files
test_update_to_the_proxy_whose_build_fails_stops_the_proxy_it_had_started() {
    s_proxy; _t_running_ours
    ( _seerr_build() { _fail "Failed to build Seerr"; }; _action_update 1 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq 1 "$(_t_proxy_starts)"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_nofile "$HOME/seerr/proxy.mjs"
    t_eq "active inactive" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
}

# A first install: from the moment Ombi has made way, its port is free. The proxy takes it before
# the build, for the port that Seerr is then given.
test_a_first_install_starts_the_proxy_as_soon_as_ombi_has_made_way() {
    s_ombi_on; fx_none
    _action_install 1 0 > "$HOME/out" 2>&1; t_eq 0 "$?"
    _called_in_order '^sudo box disable ombi' '^systemctl --user restart seerr-proxy'
    _called_in_order '^systemctl --user restart seerr-proxy' '^build'
    t_eq 1 "$(_t_proxy_starts)"; _t_the_proxy_was_not_stopped
    t_eq "$(_env_conf_get PORT)" "$(grep -oP '^Environment=TARGET_PORT=\K[0-9]+' "$HOME/.config/systemd/user/seerr-proxy.service")"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_nofile "$BUILD_FLAG"; t_nofile "$SEERR_PREVIOUS_DIR"
}

# Nothing is installed for that proxy to serve when the build fails, and Ombi could not be turned
# on again while it held Ombi's port: it goes before the commands for Ombi are named
test_a_first_install_whose_build_fails_takes_its_proxy_away_again() {
    s_ombi_on; fx_none
    ( trap _cleanup EXIT; _seerr_build() { _fail "Failed to build Seerr"; }; _action_install 1 0 ) > "$HOME/out" 2>&1
    t_eq 1 "$?"; t_eq 1 "$(_t_proxy_starts)"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_nofile "$HOME/seerr/proxy.mjs"
    t_eq "inactive" "$(systemctl --user is-active seerr-proxy)"
    # The folder that was made for the proxy alone goes with it: nothing was built in it
    t_nofile "$HOME/seerr"
    _t_error_is_followed_by_the_ombi_commands "Failed to build Seerr"
    # The same for a run that is interrupted there
    fake_ombi_unit active enabled; fake_ombi 1
    ( trap _cleanup EXIT; _seerr_build() { exit 143; }; _action_install 1 0 ) > "$HOME/out" 2>&1; t_eq 143 "$?"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_eq "inactive" "$(systemctl --user is-active seerr-proxy)"
}

# Killed outright, that run takes nothing away. The next run does, before it says how Ombi is
# turned on again.
test_a_first_install_that_was_killed_has_its_proxy_taken_away_by_the_next_run() {
    s_ombi_on; fx_none
    ( _seerr_build() { command kill -KILL "$BASHPID"; }; _action_install 1 0 ) > /dev/null 2>&1; t_eq 137 "$?"
    t_file "$HOME/.config/systemd/user/seerr-proxy.service"; t_eq "active" "$(systemctl --user is-active seerr-proxy)"
    _txn_prepare install 1 > "$HOME/out" 2>&1
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_eq "inactive" "$(systemctl --user is-active seerr-proxy)"
    t_contains "$(cat "$HOME/out")" "The subpath proxy that the unfinished install had started was stopped and removed"
    t_contains "$(cat "$HOME/out")" "sudo box enable ombi"
    # The folder that was made for the proxy alone goes too, and is not called a build
    t_nofile "$HOME/seerr"; t_eq "" "$(grep 'was not finished' "$HOME/out" || true)"
}
# Until that next run the proxy holds Ombi's port and tells a browser that Seerr is being installed.
# Looking does not take it away: Status / Help says what is there and what to run, and the menu
# points to it. Nothing is said while that install still runs, or once the proxy is gone.
test_status_names_the_proxy_that_a_killed_first_install_left() {
    s_ombi_on; fx_none
    ( _seerr_build() { command kill -KILL "$BASHPID"; }; _action_install 1 0 ) > /dev/null 2>&1; t_eq 137 "$?"
    : > "$HOME/.fake/calls"
    local out
    # The lock names the process of this test, which the killed run was a part of: here it is gone
    ( _lock_holder_runs() { return 1; }
      out="$(_action_status | t_shown)"
      t_contains "$out" "An install of Seerr behind the subpath proxy was not finished, and the proxy it had started is still there."
      t_contains "$out" "It holds Ombi's port, and tells a browser that Seerr is being installed or updated."
      t_contains "$out" 'To go on, run "Install Seerr", which takes that proxy away first.'
      t_contains "$out" "To take it away without installing: systemctl --user disable --now seerr-proxy"
      _status_quick_problem; t_eq 0 "$?" "the menu points to Status / Help"
      # The menu's own line: nothing counts as installed here, and it is shown all the same
      _menu < <(printf 'q') > "$HOME/menu"
      t_contains "$(t_shown < "$HOME/menu")" "Problems found: open Status / Help" ) || exit 1
    t_file "$HOME/.config/systemd/user/seerr-proxy.service"; t_eq "active" "$(systemctl --user is-active seerr-proxy)"
    t_not_called '^systemctl --user (stop|disable|start|restart)'
    # While the install still runs, it is not one that was not finished
    ( _lock_holder_runs() { [[ -n "$1" ]]; }
      out="$(_action_status | t_shown)"; t_eq "" "$(grep 'was not finished' <<< "$out" || true)" "$out"
      _first_install_was_left; t_eq 1 "$?"
      _menu < <(printf 'q') > "$HOME/menu"
      t_eq "" "$(t_shown < "$HOME/menu" | grep 'Problems found' || true)" "the menu while the install runs" ) || exit 1
    _txn_prepare install 1 > /dev/null 2>&1
    ( _lock_holder_runs() { return 1; }
      out="$(_action_status | t_shown)"; t_eq "" "$(grep 'was not finished' <<< "$out" || true)" "$out" ) || exit 1
}
# A build that had begun in that folder is left as every unfinished build is
test_a_first_install_that_was_killed_in_its_build_keeps_what_was_built() {
    s_ombi_on; fx_none
    ( _seerr_build() { _build_make_way; echo half > "$SEERR_DIR/package.json"; command kill -KILL "$BASHPID"; }
      _action_install 1 0 ) > /dev/null 2>&1; t_eq 137 "$?"
    _txn_prepare install 1 > "$HOME/out" 2>&1
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_eq "inactive" "$(systemctl --user is-active seerr-proxy)"
    t_file "$HOME/seerr/package.json"; t_contains "$(cat "$HOME/out")" "that was not finished"
}
# A proxy that could not be turned off is still enabled, and systemd starts it again from its
# script: the script and the folder it is in stay, for the failed install and for the next run
# after a killed one. Without the script the unit would fail at every start, every few seconds.
_t_the_proxy_cannot_be_turned_off() {
    # shellcheck disable=SC2329 # called by seerr.sh
    systemctl() { [[ "$*" != "--user disable --now seerr-proxy" ]] || return 1; t_systemctl "$@"; }
}
_t_the_proxy_kept_its_script() {
    t_file "$HOME/.config/systemd/user/seerr-proxy.service"; t_eq "active" "$(systemctl --user is-active seerr-proxy)"
    t_file "$HOME/seerr/proxy.mjs"
}
test_a_first_install_whose_proxy_cannot_be_turned_off_leaves_it_the_script_it_runs_from() {
    s_ombi_on; fx_none; _t_the_proxy_cannot_be_turned_off
    ( trap _cleanup EXIT; _seerr_build() { _fail "Failed to build Seerr"; }; _action_install 1 0 ) > "$HOME/out" 2>&1
    t_eq 1 "$?"
    t_contains "$(t_shown < "$HOME/out")" "The subpath proxy that this install had started could not be removed."
    _t_the_proxy_kept_its_script
}
test_a_killed_first_install_whose_proxy_cannot_be_turned_off_leaves_it_the_script_it_runs_from() {
    s_ombi_on; fx_none
    ( _seerr_build() { command kill -KILL "$BASHPID"; }; _action_install 1 0 ) > /dev/null 2>&1; t_eq 137 "$?"
    _t_the_proxy_cannot_be_turned_off
    _txn_prepare install 1 > "$HOME/out" 2>&1
    t_contains "$(t_shown < "$HOME/out")" "The subpath proxy that the unfinished install had started could not be removed."
    _t_the_proxy_kept_its_script
    # The folder holds nothing but that script, and is not called a build
    t_eq "" "$(grep 'was not finished' "$HOME/out" || true)" "$(cat "$HOME/out")"
}

# An app folder that is there and is no install, as one with an env.conf written by hand: the build
# moves it to ~/seerr.previous. Where the build then ends before anything is in the new folder, the
# new folder stays, with its word that a build was not finished. Without it the next run would not
# put ~/seerr.previous back, and the install after that would remove it with what the user had there.
_t_a_folder_that_is_no_install() {
    s_ombi_on; fx_none
    mkdir -p "$HOME/seerr"; echo 'PORT=12001' > "$HOME/seerr/env.conf"; echo mine > "$HOME/seerr/notes.txt"
}
_t_the_folder_was_put_back() {
    t_eq "PORT=12001" "$(cat "$HOME/seerr/env.conf")"; t_eq "mine" "$(cat "$HOME/seerr/notes.txt")"
    t_nofile "$SEERR_PREVIOUS_DIR"; t_nofile "$BUILD_FLAG"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_eq "inactive" "$(systemctl --user is-active seerr-proxy)"
}
test_a_first_install_whose_build_fails_leaves_the_folder_that_was_there_to_be_put_back() {
    _t_a_folder_that_is_no_install
    ( trap _cleanup EXIT; _seerr_build() { _build_make_way; _fail "Extraction failed"; }; _action_install 1 0 ) > "$HOME/out" 2>&1
    t_eq 1 "$?" "$(cat "$HOME/out")"
    # The proxy is gone, and the folder is where the build moved it, beside the unfinished one
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_eq "inactive" "$(systemctl --user is-active seerr-proxy)"
    t_eq "mine" "$(cat "$SEERR_PREVIOUS_DIR/notes.txt")"; t_file "$BUILD_FLAG"
    _txn_prepare install 1 > "$HOME/out" 2>&1
    t_contains "$(cat "$HOME/out")" "Previous Seerr install restored"
    _t_the_folder_was_put_back
    # And the install after that finds it in its place
    _install_clear_previous > /dev/null 2>&1; t_eq 0 "$?"; t_eq "mine" "$(cat "$HOME/seerr/notes.txt")"
}
test_a_first_install_that_was_killed_leaves_the_folder_that_was_there_to_be_put_back() {
    _t_a_folder_that_is_no_install
    ( _seerr_build() { _build_make_way; command kill -KILL "$BASHPID"; }; _action_install 1 0 ) > /dev/null 2>&1; t_eq 137 "$?"
    t_eq "active" "$(systemctl --user is-active seerr-proxy)"
    t_eq "mine" "$(cat "$SEERR_PREVIOUS_DIR/notes.txt")"; t_file "$BUILD_FLAG"
    _txn_prepare install 1 > "$HOME/out" 2>&1
    t_contains "$(cat "$HOME/out")" "The subpath proxy that the unfinished install had started was stopped and removed"
    t_contains "$(cat "$HOME/out")" "Previous Seerr install restored"
    _t_the_folder_was_put_back
}

# A folder that holds anything else is never removed for holding little
test_only_a_folder_made_for_the_proxy_alone_is_removed() {
    mkdir -p "$SEERR_DIR"; : > "$BUILD_FLAG"; echo x > "$SEERR_DIR/proxy.mjs"; echo x > "$SEERR_DIR/env.conf"
    _app_drop_if_only_the_proxy; t_eq 0 "$?"; t_file "$SEERR_DIR/env.conf"; t_file "$SEERR_DIR/proxy.mjs"
    rm "$SEERR_DIR/env.conf"; rm "$BUILD_FLAG"
    # Without the word that a build is not finished it is an app folder like any other
    _app_drop_if_only_the_proxy; t_eq 0 "$?"; t_file "$SEERR_DIR/proxy.mjs"
    : > "$BUILD_FLAG"
    _app_drop_if_only_the_proxy; t_eq 0 "$?"; t_nofile "$SEERR_DIR"
}

# A folder whose names cannot be listed is not known to hold only the proxy: it may hold a build. It
# is not removed, and a build moves it aside as any other folder. (Root lists every folder, so this
# is not run as root.)
test_a_folder_that_cannot_be_listed_is_not_taken_for_one_made_for_the_proxy_alone() {
    [[ "$(command id -u)" -ne 0 ]] || { echo "skip: root can list every folder"; return 0; }
    mkdir -p "$SEERR_DIR"; : > "$BUILD_FLAG"; echo x > "$SEERR_DIR/proxy.mjs"; echo half > "$SEERR_DIR/package.json"
    # Nothing is asserted while the folder cannot be listed: the sandbox could not be removed then
    local only dropped built log="$HOME/build.log" REL_TAG=v9.9.9
    chmod 300 "$SEERR_DIR"
    _app_holds_only_the_proxy; only=$?
    _app_drop_if_only_the_proxy; dropped=$?
    chmod 700 "$SEERR_DIR"
    t_eq 1 "$only" "a folder that cannot be listed"; t_eq 0 "$dropped"
    t_file "$BUILD_FLAG"; t_file "$SEERR_DIR/proxy.mjs"; t_file "$SEERR_DIR/package.json"
    # A build does not build in it: it moves it aside
    chmod 300 "$SEERR_DIR"
    ( _build_make_way ) > "$HOME/out" 2>&1; built=$?
    chmod 700 "$SEERR_DIR" "$SEERR_PREVIOUS_DIR" 2> /dev/null
    t_eq 0 "$built" "$(cat "$HOME/out" "$log" 2> /dev/null)"
    t_eq "half" "$(cat "$SEERR_PREVIOUS_DIR/package.json")"; t_nofile "$SEERR_DIR/package.json"
    t_file "$BUILD_FLAG"
    # One that can be listed and holds no more than the proxy is built in as it is
    rm -rf "$SEERR_PREVIOUS_DIR" "$SEERR_DIR"; mkdir -p "$SEERR_DIR"; : > "$BUILD_FLAG"; echo x > "$SEERR_DIR/proxy.mjs"
    _app_holds_only_the_proxy; t_eq 0 "$?"
    ( _build_make_way ) > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_nofile "$SEERR_PREVIOUS_DIR"; t_file "$SEERR_DIR/proxy.mjs"
}

# An install that is there keeps its proxy when a build of it was killed: only where nothing is
# installed is the proxy of an unfinished build taken away
test_an_unfinished_build_of_an_install_that_is_there_keeps_its_proxy() {
    _t_running_behind_todays_proxy; : > "$BUILD_FLAG"
    _recover_interrupted_install > "$HOME/out" 2>&1
    t_file "$HOME/.config/systemd/user/seerr-proxy.service"; _t_the_proxy_was_not_stopped
}


# The first step of a build. An install is moved aside, and the proxy's script goes into the new
# folder with it, where systemd finds it should the proxy stop during the build.
test_a_build_takes_the_script_of_the_proxy_into_the_new_folder() {
    fx_ours proxy; echo '// the proxy' > "$HOME/seerr/proxy.mjs"; REL_TAG=v9.9.9
    _build_make_way > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_file "$SEERR_PREVIOUS_DIR/env.conf"; t_eq '// the proxy' "$(cat "$SEERR_DIR/proxy.mjs")"
    t_contains "$(cat "$BUILD_FLAG")" "TAG=v9.9.9"
    t_eq "$(printf '%s\n' "${BUILD_FLAG##*/}" proxy.mjs)" "$(cd "$SEERR_DIR" && find . -mindepth 1 -printf '%P\n' | sort)"
}
test_a_build_of_an_install_without_a_proxy_starts_with_an_empty_folder() {
    fx_ours standalone; REL_TAG=v9.9.9
    _build_make_way > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "${BUILD_FLAG##*/}" "$(cd "$SEERR_DIR" && find . -mindepth 1 -printf '%P\n')"
}
# A folder that was made for the proxy alone, as before a first install, is not an install to keep:
# the build is made in it
test_a_build_is_made_in_a_folder_that_holds_only_the_script_of_the_proxy() {
    mkdir -p "$SEERR_DIR"; : > "$BUILD_FLAG"; echo '// the proxy' > "$SEERR_DIR/proxy.mjs"; REL_TAG=v9.9.9
    _build_make_way > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_nofile "$SEERR_PREVIOUS_DIR"; t_eq '// the proxy' "$(cat "$SEERR_DIR/proxy.mjs")"
    t_contains "$(cat "$BUILD_FLAG")" "TAG=v9.9.9"
    # Anything else in it makes it a folder to keep
    echo x > "$SEERR_DIR/package.json"
    _build_make_way > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_file "$SEERR_PREVIOUS_DIR/package.json"; t_nofile "$SEERR_DIR/package.json"
}

# The port that was chosen before the build is kept after it while it is free
test_pick_port_keeps_the_port_chosen_before_the_build() {
    fx_ours standalone; _detect
    _action_pick_port 5054 15000 > "$HOME/out" 2>&1; t_eq 0 "$?"; t_eq 15000 "$ACTION_PORT"; t_eq "" "$(cat "$HOME/out")"
    # Taken meanwhile: the port Seerr had is looked at again
    fake_listen 15000 -
    _action_pick_port 5054 15000 > "$HOME/out" 2>&1; t_eq 0 "$?"; t_eq 12345 "$ACTION_PORT"
    # Never the proxy's own
    _action_pick_port 5054 5054 > "$HOME/out" 2>&1; t_eq 0 "$?"; t_eq 12345 "$ACTION_PORT"
}

# --- The route for Ombi after Seerr has left the proxy ------------------------
# An update that takes Seerr from behind the proxy to standalone removes the proxy. The host's route
# for Ombi stays, and leads to a port on which nothing of this account listens any more.

test_update_from_the_proxy_to_standalone_says_where_the_route_for_ombi_still_leads() {
    s_actions; _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    fake_ombi_unit inactive disabled; fake_ombi 0
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    local out; out="$(cat "$HOME/out")"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_contains "$out" "Seerr is running"
    t_contains "$out" "The host still sends $OMBI_BASE_PATH to port 5054, where nothing of yours listens now"
    t_contains "$out" "Ombi is still disabled: this script does not turn it on again when Seerr leaves its route."
    t_contains "$out" "sudo box enable ombi"; t_contains "$out" "sudo box start ombi"
    # Seerr stays, so the uninstall is not the way to have Ombi removed
    t_contains "$out" "sudo box remove ombi"; t_eq "" "$(grep 'Uninstall Seerr' <<< "$out" || true)"
    t_boxes_stand_alone "$out"; t_not_called '^sudo '
}
# What is said of Ombi is what was read of it: disabled, enabled without running, or not known
test_the_note_about_the_route_says_how_ombi_was_left() {
    s_actions; fx_ours standalone; mkdir -p "$HOME/.install"; printf 'OMBIPORT=5054\n' > "$HOME/.install/.ombi.lock"
    local out
    fake_ombi_unit inactive disabled; fake_ombi 0
    out="$(_route_left_note 5054 "sudo box remove ombi" | t_shown)"
    t_contains "$out" "Ombi is still disabled: this script does not turn it on again when Seerr leaves its route."
    t_contains "$out" "sudo box enable ombi"; t_contains "$out" "and then: sudo box start ombi"
    fake_ombi_unit inactive enabled; fake_ombi 0
    out="$(_route_left_note 5054 "sudo box remove ombi" | t_shown)"
    t_contains "$out" "Ombi is enabled, and is not running."
    [[ "$out" != *"still disabled"* && "$out" != *"sudo box enable ombi"* ]] || _t_die "an Ombi that is enabled was called disabled: $out"
    t_contains "$out" "To close it, start Ombi in the Swizzin panel, or run: sudo box start ombi"
    # shellcheck disable=SC2329 # called by seerr.sh
    _ombi_state() { OMBI_ENABLED=unknown OMBI_ACTIVE=0; }
    out="$(_route_left_note 5054 "sudo box remove ombi" | t_shown)"
    t_contains "$out" "Ombi is not running, and whether it is enabled could not be read."
    t_contains "$out" "sudo box enable ombi"; t_contains "$out" "and then: sudo box start ombi"
}
test_update_says_nothing_of_the_route_where_it_does_not_lead_to_a_free_port() {
    # Ombi was turned on again meanwhile, and holds its port
    s_actions; _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    fake_ombi_unit active enabled; fake_ombi 1
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "" "$(grep 'still sends' "$HOME/out" || true)" "Ombi runs"
}
test_update_that_stays_standalone_says_nothing_of_a_route_for_ombi() {
    s_actions; _t_running_ours; printf 'OMBIPORT=5054\n' > "$HOME/.install/.ombi.lock"
    fake_ombi_unit inactive disabled; fake_ombi 0
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "" "$(grep 'still sends' "$HOME/out" || true)"
}
test_update_that_stays_behind_the_proxy_says_nothing_of_the_route() {
    _t_running_behind_todays_proxy; fake_ombi_unit inactive disabled; fake_ombi 0
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "" "$(grep 'still sends' "$HOME/out" || true)"
}
# An update to standalone that is undone has put the proxy back
test_update_to_standalone_that_is_undone_says_nothing_of_the_route() {
    s_actions; _t_running_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    fake_ombi_unit inactive disabled; fake_ombi 0
    ( _seerr_build() { _fail "Failed to build Seerr"; }; _action_update 0 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "The change was undone"; t_eq "" "$(grep 'still sends' "$HOME/out" || true)"
    t_eq "active" "$(systemctl --user is-active seerr-proxy)"
}