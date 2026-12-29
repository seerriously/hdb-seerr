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
    s_actions; _t_running_base
    _action_update 0 0 1 >/dev/null 2>&1
    _detect; t_eq "0" "$DET_LEGACY_HAS_DATA"; t_eq "home" "$DET_DATA_KIND"
    local s d e; s="$(_t_sum "$HOME/.config/seerr/settings.json")"; d="$(_t_sum "$HOME/.config/seerr/db/db.sqlite3")"
    e="$(_t_sum "$HOME/seerr/env.conf")"
    _action_update 0 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$s" "$(_t_sum "$HOME/.config/seerr/settings.json")"; t_eq "$d" "$(_t_sum "$HOME/.config/seerr/db/db.sqlite3")"
    t_eq "$e" "$(_t_sum "$HOME/seerr/env.conf")"; t_contains "$(cat "$HOME/out")" "settings.json was not changed"
    t_nofile "$(_backup_list | head -n1)/app-config"          # the second run found nothing to carry over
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
    s_actions; fx_none; mkdir -p "$BACKUP_ROOT"; echo 4321 > "$LOCK_FILE"
    kill() { [[ "$1" == "-0" ]]; }
    ps() { printf 'bash ./seerr.sh\n'; }
    ( _action_install 0 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Another copy of seerr.sh is changing this install"; t_not_called '^build'
}
