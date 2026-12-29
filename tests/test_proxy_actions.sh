#!/bin/bash
# Configure Subpath Proxy and Auto-Configure Apps each run as one change: what they rewrite is backed
# up first, data kept in the app folder is carried over without a build, and a change that leaves
# Seerr worse is undone. Ombi is turned off only after a yes at a terminal.
# shellcheck source=tests/lib.sh
# shellcheck disable=SC2317,SC2329 # tests and their stubs are called by tests/run.sh and seerr.sh
# shellcheck disable=SC2034 # the variables the stubs set are read by seerr.sh

P_ARR=127.0.0.1:7878/u/radarr/api/v3
# The user's own link to Radarr, through its public address and with choices of their own
P_LINK='{"id":0,"name":"My Radarr","hostname":"host.test","port":443,"apiKey":"KEY1","useSsl":true,"baseUrl":"/u/radarr","activeProfileId":7,"activeProfileName":"Ultra","activeDirectory":"/data/m","is4k":false,"tags":[3],"isDefault":true,"syncEnabled":true,"minimumAvailability":"announced","preventSearch":true,"tagRequests":true}'

# Seerr answers, on its own port and through the proxy
p_answers() {
    fake_http /api/v1/status 200 '{"version":"3.5.2"}'
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
}
# The host's route for Ombi, which names its port
p_route() {
    mkdir -p "$HOME/.install"; echo 'OMBIPORT=5054' > "$HOME/.install/.ombi.lock"
}
# A running install made by the original script: its data is in the app folder
p_running_base() {
    fx_base; fake_unit seerr.service active enabled 4242 0; fake_proc_env 4242 PORT=2725
    p_route; p_answers
}
# A running install of this script  $1 = proxy|standalone
p_running_ours() {
    fx_ours "$1"; fake_unit seerr.service active enabled 4242 0; p_answers
    [[ "$1" != "proxy" ]] || fake_unit seerr-proxy.service active enabled 4300 0
}
# The questions are asked, as at a terminal
p_terminal() {
    _can_ask() { return 0; }
}
p_ombi_on() {
    fake_ombi 1; fake_ombi_unit active enabled
}
p_settings() {
    printf '%s\n' "$HOME/.config/seerr/settings.json"
}
p_sum() {
    cksum < "$1"
}
# Every file of the app folder and the units, with its checksum
p_tree() {
    (cd "$HOME" && find seerr .config/systemd -type f | sort | xargs cksum)
}
p_ledger() {
    grep -c "^$1\$" "$HOME/.config/seerr/install.conf"
}
p_count() {
    grep -cE -- "$1" "$HOME/.fake/calls"
}
p_proxy_unit() {
    grep -oE "$1=[0-9]+" "$HOME/.config/systemd/user/seerr-proxy.service"
}
# No backup, nothing stopped or started, Ombi left alone, no record of a change and no lock
p_nothing_changed() {
    t_eq "" "$(_backup_list)"
    t_not_called '^systemctl --user (stop|start|restart|enable|disable|daemon-reload)'
    t_not_called '^sudo box (stop|disable|install|enable|start)'; t_not_called '^pkill'
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    t_eq "" "$(find "$HOME/.config/seerr" -name '.seerr-work.*' 2>/dev/null)"
}
# Radarr runs beside Seerr and answers with a profile and a folder
p_radarr() {
    printf '<Config>\n  <BindAddress>*</BindAddress>\n  <Port>7878</Port>\n  <ApiKey>KEY1</ApiKey>\n  <UrlBase>/u/radarr</UrlBase>\n  <EnableSsl>False</EnableSsl>\n</Config>\n' > "$HOME/radarr.xml"
    _find_radarr_xml() { echo "$HOME/radarr.xml"; }
    _find_sonarr_xml() { return 1; }
    _find_tautulli_ini() { return 1; }
    fake_http "$P_ARR/qualityprofile" 200 '[{"id":4,"name":"HD-1080p"}]'
    fake_http "$P_ARR/rootfolder" 200 '[{"path":"/m"}]'
    fake_http "$P_ARR/system/status" 200 '{"version":"5"}'
}
p_no_apps() {
    _find_radarr_xml() { return 1; }
    _find_sonarr_xml() { return 1; }
    _find_tautulli_ini() { return 1; }
}
# Edit settings.json the way a user or Seerr would  $@ = jq arguments
p_edit() {
    jq "$@" "$(p_settings)" > "$HOME/t" && mv "$HOME/t" "$(p_settings)"
}

# --- What replaced the old functions ------------------------------------------

test_the_old_proxy_and_app_functions_are_gone() {
    ! declare -F _proxy_setup > /dev/null || _t_die "_proxy_setup is still there"
    ! declare -F _apply_auto_config > /dev/null || _t_die "_apply_auto_config is still there"
    local main; main="$(declare -f _main)"
    t_contains "$main" "_action_proxy"; t_contains "$main" "_action_auto_config"
    # The proxy's unit is written in one place, and env.conf is read by _env_conf_get alone
    t_eq 1 "$(grep -c '^Description=Seerr Subpath Proxy$' "$T_ROOT/seerr.sh")"
    t_eq 0 "$(grep -cE 'grep .*env\.conf.*\| *head' "$T_ROOT/seerr.sh")"
}

test_stopping_ombi_is_remembered_only_when_it_was_on() {
    fake_ombi 0; fake_ombi_unit inactive disabled
    _stop_and_disable_ombi 5054 > /dev/null; t_eq 0 "$TXN_OMBI_STOPPED" "already off"
    t_called '^sudo box disable ombi'
    fake_ombi_unit inactive enabled
    _stop_and_disable_ombi 5054 > /dev/null; t_eq 1 "$TXN_OMBI_STOPPED" "enabled, not running"
    TXN_OMBI_STOPPED=0; fake_ombi 1; fake_ombi_unit inactive disabled
    _stop_and_disable_ombi 5054 > /dev/null; t_eq 1 "$TXN_OMBI_STOPPED" "running, not enabled"
}

# --- Configure Subpath Proxy ---------------------------------------------------

test_proxy_on_a_base_install_carries_data_without_a_build() {
    p_running_base
    local db; db="$(p_sum "$HOME/seerr/config/db/db.sqlite3")"
    _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$db" "$(p_sum "$HOME/.config/seerr/db/db.sqlite3")"; t_eq "127.0.0.1" "$(_env_conf_get HOST)"; t_eq "2725" "$(_env_conf_get PORT)"
    t_eq "$HOME/.config/seerr" "$(_env_conf_get CONFIG_DIRECTORY)"
    t_eq "true" "$(jq -r '.network.trustProxy' "$(p_settings)")"; t_contains "$(cat "$(p_settings)")" "SEERRKEY"
    t_file "$HOME/.config/systemd/user/seerr-proxy.service"; t_file "$HOME/seerr/dist/index.js"; t_file "$HOME/seerr/proxy.mjs"
    t_eq "PROXY_PORT=5054 TARGET_PORT=2725" "$(p_proxy_unit PROXY_PORT) $(p_proxy_unit TARGET_PORT)"
    t_eq "1" "$(p_ledger LISTEN_ALL=0)"      # behind the proxy: 127.0.0.1, never every interface
    t_eq "1" "$(p_ledger USE_OMBI_PROXY=1)"; t_eq "1" "$(p_ledger SEERR_PORT=2725)"; t_eq "1" "$(p_ledger PROXY_PORT=5054)"
    local b; b="$(_backup_list | head -n1)"
    t_eq "full" "$(_manifest_get "$b" KIND)"; t_eq "proxy" "$(_manifest_get "$b" ACTION)"
    t_eq "$db" "$(p_sum "$b/app-config/db/db.sqlite3")"
    # The data left the app folder only once the change was kept, and nothing was built
    t_eq "$db" "$(p_sum "$HOME"/seerr/config.adopted-*/db/db.sqlite3)"; t_nofile "$HOME/seerr/config/settings.json"
    t_eq '{"commitTag":"v3.5.2"}' "$(cat "$HOME/seerr/committag.json")"; t_not_called '^(pnpm|npm|nvm) '; t_nofile "$HOME/seerr.previous"
    t_eq "active enabled" "$(systemctl --user is-active seerr) $(systemctl --user is-enabled seerr)"
    t_eq "active enabled" "$(systemctl --user is-active seerr-proxy) $(systemctl --user is-enabled seerr-proxy)"
    t_contains "$(cat "$HOME/out")" "Ready:"; t_contains "$(cat "$HOME/out")" "https://host.test$OMBI_BASE_PATH"
    t_not_called '^sudo box'; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    _detect; t_eq "home 0 1" "$DET_DATA_KIND $DET_LEGACY_HAS_DATA $DET_MODE"
}

test_proxy_that_fails_its_check_on_a_base_install_puts_everything_back() {
    p_running_base; p_terminal; p_ombi_on
    fake_http "127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status" 502 'Bad Gateway'
    local before rel; before="$(p_tree)"
    # Yes to Ombi, Enter for the port, and no to turning Ombi on again
    ( _action_proxy < <(printf 'y\n\nn\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "these checks failed after the change: proxy_answers"; t_contains "$out" "The change was undone"
    t_eq "$before" "$(p_tree)"                 # env.conf and the unit as before, and no file of the proxy
    t_eq "fx_base" "$(cat "$HOME/seerr/config/db/db.sqlite3")"; t_contains "$(cat "$HOME/seerr/config/settings.json")" "SEERRKEY"
    for rel in "${ADOPT_FILES[@]}"; do t_nofile "$HOME/.config/seerr/$rel"; t_nofile "$HOME/.config/seerr/$rel.adopt-tmp"; done
    t_nofile "$HOME/.config/seerr/install.conf"; t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"
    t_eq "active enabled" "$(systemctl --user is-active seerr) $(systemctl --user is-enabled seerr)"
    t_eq "inactive" "$(systemctl --user is-active seerr-proxy)"
    # Ombi was on before and is off now: said, with the commands, and not turned on without a yes
    t_called '^sudo box disable ombi'
    t_contains "$out" "Ombi was on before this action"; t_contains "$out" "sudo box enable ombi"; t_contains "$out" "sudo box start ombi"
    t_not_called '^sudo box (enable|start) ombi'
    t_eq "" "$(grep Ready "$HOME/out" || true)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    _detect; t_eq "legacy 1 0" "$DET_DATA_KIND $DET_LEGACY_HAS_DATA $DET_HOME_HAS_DATA"
}

test_proxy_sets_aside_data_in_the_app_folder_that_was_not_in_use() {
    fx_base_after_proxy; fake_unit seerr.service active enabled 4242 0; p_route; p_answers
    local used; used="$(p_sum "$HOME/.config/seerr/db/db.sqlite3")"
    _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$used" "$(p_sum "$HOME/.config/seerr/db/db.sqlite3")"
    t_eq "fx_base_after_proxy" "$(cat "$HOME"/seerr/config.unused-*/db/db.sqlite3)"
    local b; b="$(_backup_list | head -n1)"
    t_eq "full 1" "$(_manifest_get "$b" KIND) $(_manifest_get "$b" HAS_UNUSED_DATA)"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_contains "$(cat "$HOME/out")" "was not in use"
}

test_proxy_stops_ombi_when_it_holds_the_port_without_its_usual_process() {
    p_running_ours proxy; fake_unit seerr-proxy.service failed enabled; p_terminal
    fake_ombi 0; fake_listen 5054 Ombi; _confirm_ombi_disable() { echo CONFIRMED; }
    local out; out="$(_action_proxy 2>&1 < <(printf '\n'))"; t_contains "$out" "CONFIRMED"; t_called '^sudo box disable ombi'
    # Ombi was off as far as the host knows, so nothing is said about turning it on again
    [[ "$out" != *"Ombi was on before"* && "$out" != *"turned Ombi off"* ]] || _t_die "Ombi was reported as turned off by this run"
}

test_proxy_twice_restarts_nothing_the_second_time() {
    p_running_ours proxy
    fake_http "127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status" 200 '{"version":"3.5.2"}'
    _action_proxy > /dev/null 2>&1; t_eq 0 "$?"
    local s e; s="$(p_sum "$(p_settings)")"; e="$(p_sum "$HOME/seerr/env.conf")"
    : > "$HOME/.fake/calls"; _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_not_called '^systemctl --user (stop|start|restart) seerr$'; t_not_called '^sudo box'
    t_eq "$s" "$(p_sum "$(p_settings)")"; t_eq "$e" "$(p_sum "$HOME/seerr/env.conf")"
    t_contains "$(cat "$HOME/out")" "settings.json was not changed"; t_contains "$(cat "$HOME/out")" "Ready:"
    t_eq "settings" "$(_manifest_get "$(_backup_list | head -n1)" KIND)"
}

# A new address and new settings together cost one restart, not one for each
test_proxy_on_a_standalone_install_restarts_seerr_once() {
    p_running_ours standalone; p_route
    _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "127.0.0.1 12345" "$(_env_conf_get HOST) $(_env_conf_get PORT)"
    t_eq "true" "$(jq -r '.network.trustProxy' "$(p_settings)")"
    t_contains "$(cat "$HOME/out")" "network.trustProxy: false → true"
    t_eq 1 "$(p_count '^systemctl --user stop seerr$')"; t_eq 1 "$(p_count '^systemctl --user (start|restart) seerr$')"
    t_eq "settings" "$(_manifest_get "$(_backup_list | head -n1)" KIND)"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_eq "1" "$(p_ledger USE_OMBI_PROXY=1)"; t_contains "$(cat "$HOME/out")" "https://host.test$OMBI_BASE_PATH"
    # Settings are written while Seerr is down, and it is started after the proxy's files are in place
    local stop write start
    stop="$(grep -nE -m1 '^systemctl --user stop seerr$' "$HOME/.fake/calls" | cut -d: -f1)"
    write="$(grep -nE -m1 '^systemctl --user daemon-reload' "$HOME/.fake/calls" | cut -d: -f1)"
    start="$(grep -nE -m1 '^systemctl --user restart seerr$' "$HOME/.fake/calls" | cut -d: -f1)"
    ((stop < write && write < start)) || _t_die "expected stop ($stop), the proxy's files ($write), start ($start) in that order"
}

test_proxy_turns_ombi_off_only_after_a_yes_at_a_terminal() {
    p_running_ours standalone; p_route; p_ombi_on
    # Not a terminal: nothing is asked, whatever stdin holds, and nothing is turned off
    ( trap _cleanup EXIT; _action_proxy < <(printf 'y\n\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "has to be accepted at a terminal"; t_contains "$(cat "$HOME/out")" "Nothing was changed"
    t_eq "" "$(grep 'Accept that Ombi' "$HOME/out" || true)"; p_nothing_changed
    p_terminal
    ( trap _cleanup EXIT; _action_proxy < <(printf 'n\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Ombi was not modified"; p_nothing_changed
    _action_proxy < <(printf 'y\n\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_called '^sudo box stop ombi'; t_called '^sudo box disable ombi'
    _ombi_state; t_eq "0 0" "$OMBI_ENABLED $OMBI_ACTIVE"
    t_eq "1 1" "$(_manifest_get "$(_backup_list | head -n1)" OMBI_ENABLED) $(_manifest_get "$(_backup_list | head -n1)" OMBI_RUNNING)"
    t_contains "$(cat "$HOME/out")" "Ready:"
}

# Whatever mode is recorded: Ombi that was enabled again is asked about, running or not
test_proxy_asks_about_ombi_that_is_only_enabled_on_an_install_behind_the_proxy() {
    p_running_ours proxy; fake_ombi 0; fake_ombi_unit inactive enabled
    ( trap _cleanup EXIT; _action_proxy < /dev/null ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "has to be accepted at a terminal"; p_nothing_changed
    p_terminal
    _action_proxy < <(printf 'y\n\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "OMBI PROXY CONFIRMATION"; t_called '^sudo box disable ombi'
    _ombi_state; t_eq "0 0" "$OMBI_ENABLED $OMBI_ACTIVE"
}

# Nothing that can still stop the action comes after Ombi is turned off
test_proxy_checks_and_asks_everything_before_ombi_is_touched() {
    p_running_ours standalone; p_route; p_ombi_on; p_terminal
    # A port that is none
    ( trap _cleanup EXIT; _action_proxy < <(printf 'y\nabc\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Valid unprivileged numeric proxy port (1024-65535) is required"; p_nothing_changed
    ( trap _cleanup EXIT; _action_proxy < <(printf 'y\n80\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"; p_nothing_changed
    ( trap _cleanup EXIT; _action_proxy < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"      # the input ends at the port
    t_contains "$(cat "$HOME/out")" "Nothing was changed"; p_nothing_changed
    # A settings.json that is not valid
    echo '{broken' > "$(p_settings)"
    ( trap _cleanup EXIT; _action_proxy < <(printf 'y\n\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "settings.json is not valid"; p_nothing_changed
    t_eq "{broken" "$(cat "$(p_settings)")"
}

test_proxy_refuses_a_misread_env_conf_before_ombi_is_asked_about() {
    p_running_ours proxy; p_ombi_on; p_terminal
    printf '%s\n' "OPTS=a \\" >> "$HOME/seerr/env.conf"
    local out; out="$( (_action_proxy < <(printf 'y\n\n')) 2>&1 )"; t_eq 1 "$?"
    t_contains "$out" "Line 4 of $HOME/seerr/env.conf"; t_contains "$out" "Nothing was changed."
    [[ "$out" != *"OMBI PROXY CONFIRMATION"* ]] || _t_die "asked about Ombi first: $out"
    p_nothing_changed
}

test_proxy_port_is_asked_at_a_terminal_only() {
    p_running_ours proxy
    _action_proxy < <(printf '5099\n') > "$HOME/out" 2>&1; t_eq 0 "$?"       # not a terminal: not asked, not read
    t_eq "" "$(grep 'Ombi proxy port' "$HOME/out" || true)"; t_eq "PROXY_PORT=5054" "$(p_proxy_unit PROXY_PORT)"
    p_terminal
    _action_proxy < <(printf '\n') > "$HOME/out" 2>&1; t_eq 0 "$?"           # Enter keeps the route's port
    t_contains "$(cat "$HOME/out")" "Ombi proxy port [5054]: "; t_eq "PROXY_PORT=5054" "$(p_proxy_unit PROXY_PORT)"
    _action_proxy < <(printf '5099\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "PROXY_PORT=5099" "$(p_proxy_unit PROXY_PORT)"; t_eq "1" "$(p_ledger PROXY_PORT=5099)"
}

test_proxy_makes_the_route_when_the_host_has_none() {
    p_running_ours standalone; p_terminal
    # box makes the route, and leaves Ombi installed and running
    sudo() { [[ "$*" != "box install ombi" ]] || { p_route; p_ombi_on; }; _t_sudo "$@"; }
    ( trap _cleanup EXIT; _action_proxy < <(printf 'n\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Ombi was not modified"; p_nothing_changed
    _action_proxy < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "" "$(grep 'Ombi proxy port' "$HOME/out" || true)"                  # the route names the port
    t_called '^sudo box install ombi'; t_called '^sudo box disable ombi'
    _ombi_state; t_eq "0 0" "$OMBI_ENABLED $OMBI_ACTIVE"
    t_eq "PROXY_PORT=5054" "$(p_proxy_unit PROXY_PORT)"; t_eq "1" "$(p_ledger PROXY_PORT=5054)"
    t_contains "$(cat "$HOME/out")" "Ready:"
}

test_proxy_is_undone_when_ombi_does_not_turn_off() {
    p_running_ours standalone; p_route; p_ombi_on; p_terminal
    sudo() { _t_record "sudo $*"; }                          # box says yes and does nothing
    local s e; s="$(p_sum "$(p_settings)")"; e="$(p_sum "$HOME/seerr/env.conf")"
    ( _action_proxy < <(printf 'y\n\nn\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "Ombi is still enabled or running"; t_contains "$out" "The change was undone"
    t_eq "$s" "$(p_sum "$(p_settings)")"; t_eq "$e" "$(p_sum "$HOME/seerr/env.conf")"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_nofile "$HOME/seerr/proxy.mjs"
    t_eq "active" "$(systemctl --user is-active seerr)"; t_eq "" "$(grep Ready "$HOME/out" || true)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

test_proxy_that_cannot_be_started_is_undone() {
    p_running_ours standalone; p_route
    local s e; s="$(p_sum "$(p_settings)")"; e="$(p_sum "$HOME/seerr/env.conf")"
    systemctl() { [[ "$*" != "--user restart seerr-proxy" ]] || return 1; t_systemctl "$@"; }
    ( _action_proxy ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "seerr-proxy.service could not be started"; t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq "$s" "$(p_sum "$(p_settings)")"; t_eq "$e" "$(p_sum "$HOME/seerr/env.conf")"; t_eq "10.0.0.5" "$(_env_conf_get HOST)"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_nofile "$HOME/seerr/proxy.mjs"
    t_eq "0" "$(p_ledger USE_OMBI_PROXY=1)"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

test_proxy_with_a_seerr_that_cannot_be_started_is_undone() {
    p_running_ours standalone; p_route
    local e; e="$(p_sum "$HOME/seerr/env.conf")"
    systemctl() { [[ "$*" != "--user restart seerr" ]] || return 1; t_systemctl "$@"; }
    ( _action_proxy ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "seerr.service could not be started"; t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq "$e" "$(p_sum "$HOME/seerr/env.conf")"; t_eq "false" "$(jq -r '.network.trustProxy' "$(p_settings)")"
    t_eq "active" "$(systemctl --user is-active seerr)"       # started again by the rollback, as it ran before
}

test_proxy_never_gives_seerr_the_port_it_listens_on_itself() {
    p_running_ours standalone; p_route; sed -i 's/^PORT=.*/PORT=5054/' "$HOME/seerr/env.conf"
    _port() { [[ "$3" == "5054" ]] || _t_die "the proxy's port was not excluded"; echo 15000; }
    _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "15000" "$(_env_conf_get PORT)"; t_eq "TARGET_PORT=15000" "$(p_proxy_unit TARGET_PORT)"; t_eq "1" "$(p_ledger SEERR_PORT=15000)"
}

# The proxy was not answering before either, so the change is kept, but nothing is called ready
test_proxy_that_did_not_answer_before_either_is_kept_and_not_called_ready() {
    p_running_ours proxy
    fake_http "127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status" 502 'Bad Gateway'
    _action_proxy > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "true" "$(jq -r '.network.trustProxy' "$(p_settings)")"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    t_eq "" "$(grep Ready "$HOME/out" || true)"; t_contains "$(cat "$HOME/out")" "does not answer at $OMBI_BASE_PATH"
}

test_proxy_needs_a_build() {
    fx_data_only; p_route
    ( _action_proxy ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Install Seerr first."; p_nothing_changed
    t_nofile "$HOME/seerr/env.conf"; t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"
}

# --- Auto-Configure Apps -------------------------------------------------------

test_auto_config_with_nothing_to_do_takes_no_backup() {
    p_running_ours standalone; p_no_apps
    local before; before="$(p_sum "$(p_settings)")"
    local out; out="$(_action_auto_config)"; t_eq 0 "$?"; t_contains "$out" "nothing to change"
    t_eq "$before" "$(p_sum "$(p_settings)")"; p_nothing_changed
}

test_auto_config_links_an_app_and_changes_nothing_the_second_time() {
    p_running_ours standalone; p_radarr
    _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "KEY1|4|/m" "$(jq -r '.radarr[0] | [.apiKey, .activeProfileId, .activeDirectory] | map(tostring) | join("|")' "$(p_settings)")"
    t_contains "$(cat "$HOME/out")" "Radarr: added"; t_contains "$(cat "$HOME/out")" "Changed in settings.json: radarr"
    [[ "$(cat "$HOME/out")" != *KEY1* ]] || _t_die "the API key is shown"
    local b; b="$(_backup_list | head -n1)"
    t_eq "settings auto-config" "$(_manifest_get "$b" KIND) $(_manifest_get "$b" ACTION)"
    t_eq "[]" "$(jq -c '.radarr' "$b/config-home/settings.json")"
    # Seerr was stopped for the write and started again, once
    t_eq 1 "$(p_count '^systemctl --user stop seerr$')"; t_eq 1 "$(p_count '^systemctl --user (start|restart) seerr$')"
    t_eq "active" "$(systemctl --user is-active seerr)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_eq "false" "$(jq -r '.network.trustProxy' "$(p_settings)")"
    local s; s="$(p_sum "$(p_settings)")"
    : > "$HOME/.fake/calls"; _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "nothing to change"; t_contains "$(cat "$HOME/out")" "Radarr: already linked, left unchanged"
    t_eq "$s" "$(p_sum "$(p_settings)")"; t_eq 1 "$(_backup_list | wc -l | tr -d ' ')"
    t_not_called '^systemctl --user (stop|start|restart)'
}

test_auto_config_never_rewrites_a_working_link() {
    p_running_ours standalone; p_radarr
    # shellcheck disable=SC2016 # $r is a jq variable
    p_edit --argjson r "[$P_LINK]" '.radarr = $r'
    fake_http https://host.test:443/u/radarr/api/v3/system/status 200 '{"version":"5"}'
    local before; before="$(p_sum "$(p_settings)")"
    local out; out="$(_action_auto_config 2>&1)"; t_eq 0 "$?"
    t_eq "$before" "$(p_sum "$(p_settings)")"
    t_contains "$out" "Radarr: already linked, left unchanged"; t_contains "$out" "nothing to change"; p_nothing_changed
}

test_auto_config_fills_what_a_link_lacks_and_leaves_its_active_keys_alone() {
    p_running_ours standalone; p_radarr
    # A working link that lacks an option, and has no folder chosen
    # shellcheck disable=SC2016 # $r is a jq variable
    p_edit --argjson r "[$(jq -c 'del(.tagRequests, .activeDirectory)' <<< "$P_LINK")]" '.radarr = $r'
    fake_http https://host.test:443/u/radarr/api/v3/system/status 200 '{"version":"5"}'
    local keys='.radarr[0] | with_entries(select(.key | startswith("active")))' active
    active="$(jq -cS "$keys" "$(p_settings)")"
    _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "false" "$(jq -r '.radarr[0].tagRequests' "$(p_settings)")"
    t_eq "$active" "$(jq -cS "$keys" "$(p_settings)")"
    t_eq 'host.test|443|true|/u/radarr|7' "$(jq -r '.radarr[0] | [.hostname, .port, .useSsl, .baseUrl, .activeProfileId] | map(tostring) | join("|")' "$(p_settings)")"
    t_eq 1 "$(jq -r '.radarr | length' "$(p_settings)")"
}

test_auto_config_on_a_base_install_edits_the_right_file() {
    p_running_base; p_radarr
    local db; db="$(p_sum "$HOME/seerr/config/db/db.sqlite3")"
    _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "KEY1" "$(jq -r '.radarr[0].apiKey' "$(p_settings)")"; t_nofile "$HOME/seerr/config/settings.json"
    t_contains "$(cat "$(p_settings)")" "SEERRKEY"; t_eq "$db" "$(p_sum "$HOME/.config/seerr/db/db.sqlite3")"
    t_eq "[]" "$(jq -c '.radarr' "$HOME"/seerr/config.adopted-*/settings.json)"
    t_eq "$HOME/.config/seerr" "$(_env_conf_get CONFIG_DIRECTORY)"; t_eq "2725" "$(_env_conf_get PORT)"
    # It listened on every interface, and an update will keep it so
    t_eq "1" "$(_env_conf_get HOST > /dev/null; echo $?)"; t_eq "1" "$(p_ledger LISTEN_ALL=1)"; t_eq "1" "$(p_ledger USE_OMBI_PROXY=0)"
    t_eq "full" "$(_manifest_get "$(_backup_list | head -n1)" KIND)"
    t_eq "active" "$(systemctl --user is-active seerr)"; t_file "$HOME/seerr/dist/index.js"; t_not_called '^(pnpm|npm|nvm) '
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    _detect; t_eq "home 0" "$DET_DATA_KIND $DET_LEGACY_HAS_DATA"
}

test_auto_config_failure_restores_settings() {
    p_running_ours standalone; p_radarr
    local before; before="$(p_sum "$(p_settings)")"
    systemctl() { if [[ "$*" == "--user start seerr" ]]; then fake_unit seerr.service failed enabled; return 1; fi; t_systemctl "$@"; }
    ( _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"; t_eq "$before" "$(p_sum "$(p_settings)")"
    t_contains "$(cat "$HOME/out")" "seerr.service could not be started"; t_contains "$(cat "$HOME/out")" "The change was undone"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

test_auto_config_that_leaves_seerr_down_is_undone() {
    p_running_ours standalone; p_radarr
    local before; before="$(p_sum "$(p_settings)")"
    # Seerr starts, and crashes on what it reads
    systemctl() {
        if [[ "$*" == "--user start seerr" && ! -e "$HOME/undoing" ]]; then fake_unit seerr.service failed enabled; return 0; fi
        t_systemctl "$@"
    }
    eval "p_real_rollback() $(declare -f _rollback | tail -n +2)"
    _rollback() { : > "$HOME/undoing"; p_real_rollback "$@"; }
    ( _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"; t_eq "$before" "$(p_sum "$(p_settings)")"
    t_contains "$(cat "$HOME/out")" "these checks failed after the change: service"
    t_eq "active" "$(systemctl --user is-active seerr)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# A Seerr that was down reads the new settings only when it starts, so it is started for them
test_auto_config_starts_a_seerr_that_was_down_for_new_settings() {
    fx_ours standalone; fake_unit seerr.service inactive enabled; p_answers; p_radarr
    _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "KEY1" "$(jq -r '.radarr[0].apiKey' "$(p_settings)")"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_not_called '^systemctl --user stop seerr$'; t_eq 1 "$(p_count '^systemctl --user start seerr$')"
    t_contains "$(cat "$HOME/out")" "Seerr is running"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# A full backup stops Seerr and the proxy: both run again afterwards
test_auto_config_starts_again_what_a_full_backup_stopped() {
    p_running_ours proxy; p_radarr; p_edit '.network.trustProxy = true'
    _t_fx_data "$HOME/seerr/config" unused                    # data in the app folder that Seerr does not use
    _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "KEY1" "$(jq -r '.radarr[0].apiKey' "$(p_settings)")"; t_eq "true" "$(jq -r '.network.trustProxy' "$(p_settings)")"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_eq "full" "$(_manifest_get "$(_backup_list | head -n1)" KIND)"
    t_eq "unused" "$(cat "$HOME"/seerr/config.unused-*/db/db.sqlite3)"; t_eq "fx_ours" "$(cat "$HOME/.config/seerr/db/db.sqlite3")"
}

test_auto_config_stops_at_settings_that_are_not_valid_and_can_use_the_old_file() {
    p_running_ours standalone; p_radarr
    cp "$(p_settings)" "$HOME/.config/seerr/settings.old.json"; echo '{broken' > "$(p_settings)"
    ( _action_auto_config < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"      # not a terminal: nothing is asked
    t_contains "$(cat "$HOME/out")" "settings.json is not valid"; t_eq "{broken" "$(cat "$(p_settings)")"; p_nothing_changed
    p_terminal
    _action_auto_config < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$(p_settings)")" "SEERRKEY"; t_eq "KEY1" "$(jq -r '.radarr[0].apiKey' "$(p_settings)")"
    t_eq "{broken" "$(cat "$(_backup_list | head -n1)/config-home/settings.json")"      # the broken file is in the backup
}

test_auto_config_refuses_a_misread_env_conf_before_a_base_install_is_stopped() {
    p_running_base; p_radarr; printf '%s\n' "OPTS=a \\" >> "$HOME/seerr/env.conf"
    local before; before="$(p_tree)"
    ( _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "ends in a backslash"; t_contains "$(cat "$HOME/out")" "Nothing was changed"
    t_eq "$before" "$(p_tree)"; p_nothing_changed; t_nofile "$(p_settings)"
}

# Seerr reads its settings from the app folder and has made none yet: nothing can be linked there,
# and a file written to ~/.config/seerr would not be read
test_auto_config_refuses_an_original_install_that_has_no_settings_yet() {
    fx_base; rm "$HOME/seerr/config/settings.json" "$HOME/seerr/config/db/db.sqlite3"; p_radarr
    ( _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" 'Run "Reinstall / Update" first'; t_contains "$(cat "$HOME/out")" "Nothing was changed"
    p_nothing_changed; t_nofile "$(p_settings)"
}

test_auto_config_needs_a_build() {
    fx_data_only; p_radarr
    local before; before="$(p_sum "$(p_settings)")"
    ( _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Install Seerr first."; t_eq "$before" "$(p_sum "$(p_settings)")"; p_nothing_changed
}
