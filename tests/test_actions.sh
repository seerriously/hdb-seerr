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
        if [[ -d "$SEERR_DIR" ]]; then
            rm -rf "$SEERR_PREVIOUS_DIR"
            mv -T "$SEERR_DIR" "$SEERR_PREVIOUS_DIR"
        fi
        mkdir -p "$SEERR_DIR/dist" "$SEERR_DIR/config/db" "$SEERR_DIR/config/logs"
        echo '{"commitTag":"v9.9.9"}' > "$SEERR_DIR/committag.json"
    }
    _resolve_subnet_ip() { SUBNET_IP=10.0.0.5; }
    fake_http /api/v1/status 200 '{"version":"9.9.9"}'
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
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
    fake_http "127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status" 200 '{"version":"9.9.9"}'
}

# At a terminal, with Ombi installed, enabled and running. Nothing of Ombi is replaced: the action
# really turns it off.
s_ombi_on() {
    s_actions
    _can_ask() { return 0; }
    _confirm_ombi_disable() { _t_record "confirm ombi"; }
    mkdir -p "$HOME/.install"; echo 'OMBIPORT=5054' > "$HOME/.install/.ombi.lock"
    fake_ombi_unit active enabled; fake_ombi 1
    fake_http "127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status" 200 '{"version":"9.9.9"}'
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
    s_actions; _t_running_ours; echo 'LOG_LEVEL=debug' >> "$HOME/seerr/env.conf"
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
    _action_update 0 0 1 >/dev/null 2>&1; t_eq "10.0.0.5" "$(_env_conf_get HOST)"   # back to standalone: the subnet IP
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
    fake_http "127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status" 200 '{"version":"9.9.9"}'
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
# that cannot be used ends it: before anything is asked or changed. What is said names both ways on.
_t_nothing_shows_the_port() {
    mkdir -p "$HOME/.install"; echo 'OMBI=installed' > "$HOME/.install/.ombi.lock"
    fake_ombi_unit inactive disabled; fake_ombi 0
    t_eq "" "$(_detect_ombi_port)" "no port is known"
}
# $1 = the second way on, as it is named
_t_the_unknown_port_was_refused_before_anything_else() {
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "The host's route for Ombi ($HOME/.install/.ombi.lock) names no port, and no port is known for the proxy: none is recorded in $HOME/.config/seerr/install.conf or in $HOME/.config/systemd/user/seerr-proxy.service, and no running Ombi process shows one."
    t_contains "$out" "Either turn Ombi on with 'sudo box enable ombi' and 'sudo box start ombi' and run this again, or $1: it asks for the port and records it. Nothing was changed."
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
# A proxy that is slow to let go of its port: once it is stopped, the listening ports still show its
# process the first times they are read, and not after that  $1 = how many times
_t_proxy_holds_its_port_after_the_stop() {
    fake_listen 5054 node 4300; T_HELD_READS="$1"; echo 0 > "$HOME/reads"
    ss() {
        local state="" reads
        read -r state _ < "$HOME/.fake/units/seerr-proxy"
        if [[ "$state" != "active" && -f "$HOME/reads" ]]; then
            reads="$(< "$HOME/reads")"
            if ((reads >= T_HELD_READS)); then
                rm -f "$HOME/.fake/listen" "$HOME/reads"
            else
                echo $((reads + 1)) > "$HOME/reads"
            fi
        fi
        _t_ss "$@"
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
        rm -f "$HOME/unreadable" "$HOME/.fake/listen"; echo 'OMBIPORT=5054' > "$HOME/.install/.ombi.lock"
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
# The proxy's own process is still listed on the route's port for a moment after the proxy is
# stopped. That is not Ombi coming back: the port is read again, and the update goes on once it is free.
test_update_goes_on_when_the_stopped_proxy_lets_go_of_its_port_in_time() {
    s_actions; _t_running_behind_the_proxy; fake_ombi_unit inactive disabled; fake_ombi 0
    _t_proxy_holds_its_port_after_the_stop 2                      # listed twice, gone at the third read
    _action_update 1 0 1 <<< "n" > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Ready:"; t_eq '{"commitTag":"v9.9.9"}' "$(cat "$HOME/seerr/committag.json")"
    t_boxes_stand_alone "$(cat "$HOME/out")"
    t_eq "" "$(grep -E "Ombi's state changed|Undoing|OMBI PROXY CONFIRMATION|Accept that Ombi" "$HOME/out" || true)"
    t_eq 2 "$(grep -c '^sleep 1$' "$HOME/.fake/calls")"; t_nofile "$HOME/reads"
}
# A port that stays held ends the update as before: after 5 more reads, each a second after the last
test_update_ends_when_the_port_of_the_route_is_still_held_after_5_seconds() {
    s_actions; _t_running_behind_the_proxy; fake_ombi_unit inactive disabled; fake_ombi 0
    _t_proxy_holds_its_port_after_the_stop 99; _t_keep_the_record_of_the_change_undone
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
    _t_proxy_holds_its_port_after_the_stop 3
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
    fake_http "127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status" 200 '{"version":"9.9.9"}'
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
    fake_http "127.0.0.1:5000$OMBI_BASE_PATH/api/v1/status" 200 '{"version":"9.9.9"}'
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
    fake_http "127.0.0.1:5000$OMBI_BASE_PATH/api/v1/status" 200 '{"version":"9.9.9"}'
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
    fake_http "127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status" 200 '{"version":"9.9.9"}'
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
    s_actions; fx_none; _action_install 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?"; t_eq "" "$(_backup_list)"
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
test_first_install_whose_proxy_does_not_run_is_not_called_ready() {
    s_proxy; fx_none
    systemctl() { [[ "$*" != "--user restart seerr-proxy" ]] || return 0; t_systemctl "$@"; }    # it never starts
    fake_http "127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status" 502 'Bad Gateway'
    _action_install 1 0 > "$HOME/out" 2>&1; t_eq 1 "$?"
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
    _called_in_order '^systemctl --user stop seerr-proxy.service seerr.service' '^build'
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
