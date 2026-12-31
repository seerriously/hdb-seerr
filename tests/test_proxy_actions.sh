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

# Seerr answers on the port given, at whatever address, and on no other. While its unit runs it is
# the program on the port in its env.conf: only then is its word on its setup taken.  $1 = Seerr's port
p_seerr_answers() {
    fake_http ":$1/api/v1/status" 200 '{"version":"3.5.2"}'
    fake_http ":$1/api/v1/settings/public" 200 '{"initialized":true}'
    fake_seerr_listens
}
# The proxy as it is on a host: an answer comes through it only on the port seerr-proxy.service
# listens on, and only while that unit runs. Brought up to date before every request, so a proxy that
# is given a port the route does not name fails its check.
p_proxy_rule() {
    local unit="$HOME/.config/systemd/user/seerr-proxy.service" state="" port=""
    [[ ! -f "$HOME/.fake/units/seerr-proxy" ]] || read -r state _ < "$HOME/.fake/units/seerr-proxy"
    [[ "$state" != "active" || ! -f "$unit" ]] || port="$(grep -m1 -oP '^Environment=PROXY_PORT=\K[0-9]+' "$unit")"
    printf '%s' "http://127.0.0.1:${port:-none}$OMBI_BASE_PATH/api/v1/status" > "$P_PROXY_RULE/match"
}
# Seerr answers on its own port, through the proxy where that listens, and at the public address
# $1 = Seerr's port
p_answers() {
    p_seerr_answers "$1"
    fake_http "https://host.test$OMBI_BASE_PATH/api/v1/status" 200 '{"version":"3.5.2"}'
    fake_http "no proxy listens yet" 200 '{"version":"3.5.2"}'
    P_PROXY_RULE="$(grep -lxF "no proxy listens yet" "$HOME"/.fake/http/*/match)"; P_PROXY_RULE="${P_PROXY_RULE%/match}"
    curl() { p_proxy_rule; _t_curl "$@"; }
}
# The host's route for Ombi, which names its port
p_route() {
    mkdir -p "$HOME/.install"; echo 'OMBIPORT=5054' > "$HOME/.install/.ombi.lock"
}
# A route that names no port
p_route_without_a_port() {
    mkdir -p "$HOME/.install"; echo 'OMBI=installed' > "$HOME/.install/.ombi.lock"
}
# A running install made by the original script: its data is in the app folder
p_running_base() {
    fx_base; fake_unit seerr.service active enabled 4242 0; fake_proc_env 4242 PORT=2725
    p_route; p_answers 2725
}
# A running install of this script  $1 = proxy|standalone
p_running_ours() {
    fx_ours "$1"; fake_unit seerr.service active enabled 4242 0; p_answers 12345
    [[ "$1" != "proxy" ]] || fake_unit seerr-proxy.service active enabled 4300 0
}
# A base install after a change was undone: the app folder and the units as they were, nothing
# carried to ~/.config/seerr, Seerr running, no proxy, and no record of a change  $1 = p_tree before
p_base_is_as_before() {
    local rel
    t_eq "$1" "$(p_tree)"
    t_eq "fx_base" "$(cat "$HOME/seerr/config/db/db.sqlite3")"; t_contains "$(cat "$HOME/seerr/config/settings.json")" "SEERRKEY"
    for rel in "${ADOPT_FILES[@]}"; do t_nofile "$HOME/.config/seerr/$rel"; t_nofile "$HOME/.config/seerr/$rel.adopt-tmp"; done
    t_nofile "$HOME/.config/seerr/install.conf"; t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"
    t_eq "active enabled" "$(systemctl --user is-active seerr) $(systemctl --user is-enabled seerr)"
    t_eq "inactive" "$(systemctl --user is-active seerr-proxy)"
    t_contains "$(cat "$HOME/out")" "The change was undone"; t_eq "" "$(grep Ready "$HOME/out" || true)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    _detect; t_eq "legacy 1 0" "$DET_DATA_KIND $DET_LEGACY_HAS_DATA $DET_HOME_HAS_DATA"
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
    local run; run="$(declare -f _action_process)"
    t_contains "$run" "_action_proxy"; t_contains "$run" "_action_auto_config"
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
    # Yes to Ombi, and no to turning Ombi on again: the port is the route's and is not asked for
    ( _action_proxy < <(printf 'y\nn\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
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
    fx_base_after_proxy; fake_unit seerr.service active enabled 4242 0; p_route; p_answers 2725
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
    local out; out="$(_action_proxy 2>&1)"; t_contains "$out" "CONFIRMED"; t_called '^sudo box disable ombi'
    t_contains "$out" "Ready:"
    # Ombi was off as far as the host knows, so nothing is said about turning it on again
    [[ "$out" != *"Ombi was on before"* && "$out" != *"turned Ombi off"* ]] || _t_die "Ombi was reported as turned off by this run"
}

test_proxy_twice_restarts_nothing_the_second_time() {
    p_running_ours proxy
    _action_proxy > /dev/null 2>&1; t_eq 0 "$?"
    local s e u; s="$(p_sum "$(p_settings)")"; e="$(p_sum "$HOME/seerr/env.conf")"
    u="$(p_sum "$HOME/.config/systemd/user/seerr.service")"
    : > "$HOME/.fake/calls"; _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_not_called '^systemctl --user (stop|start|restart) seerr$'; t_not_called '^sudo box'
    t_eq "$s" "$(p_sum "$(p_settings)")"; t_eq "$e" "$(p_sum "$HOME/seerr/env.conf")"
    t_eq "$u" "$(p_sum "$HOME/.config/systemd/user/seerr.service")"
    t_contains "$(cat "$HOME/out")" "settings.json was not changed"; t_contains "$(cat "$HOME/out")" "Ready:"
    t_eq "settings" "$(_manifest_get "$(_backup_list | head -n1)" KIND)"
    # A unit that stays as it is is not said to be written anew
    t_eq "" "$(grep 'written anew' "$HOME/out" || true)"
}

# Seerr's unit is written anew in this script's form, whatever was in it: a line that the user added
# by hand goes. That is said, with where the unit as it was is kept.
test_proxy_says_that_seerrs_unit_was_written_anew_and_where_the_old_one_is() {
    p_running_ours proxy
    local unit="$HOME/.config/systemd/user/seerr.service" out backup
    sed -i 's|^\[Service\]$|&\nMemoryMax=2G|' "$unit"; grep -qx 'MemoryMax=2G' "$unit" || _t_die "the line was not added"
    _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    out="$(t_shown < "$HOME/out")"; backup="$(_backup_list | head -n1)"
    t_eq "" "$(grep '^MemoryMax=' "$unit" || true)"
    t_contains "$out" "seerr.service was written anew in the form this script gives it. Lines that were added to it by hand, if there were any, are no longer in it."
    t_contains "$out" "The unit as it was is kept in $backup/units/seerr.service"
    t_eq 1 "$(grep -cx 'MemoryMax=2G' "$backup/units/seerr.service")"
}

# Configure Subpath Proxy builds nothing, and still brings both units to the form the script writes
# today: what a later version of the script adds to a unit reaches an install without a build. Seerr
# is given its unit by a start, so it is restarted for that, once.
test_proxy_gives_the_units_of_an_install_that_is_there_the_umask() {
    p_running_ours proxy
    t_eq "" "$(cat "$HOME"/.config/systemd/user/seerr*.service | grep '^UMask=' || true)"
    _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_unit_setting seerr UMask 0077; t_unit_setting seerr-proxy UMask 0077
    t_contains "$(cat "$HOME/.config/systemd/user/seerr.service")" "ExecStart=$HOME/.fake/bin/node dist/index.js"
    # Again with nothing else left to change: the units of an earlier version alone are the reason
    sed -i '/^UMask=/d' "$HOME"/.config/systemd/user/seerr*.service; : > "$HOME/.fake/calls"
    _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_unit_setting seerr UMask 0077; t_unit_setting seerr-proxy UMask 0077
    t_contains "$(cat "$HOME/out")" "settings.json was not changed"
    t_eq 1 "$(p_count '^systemctl --user stop seerr$')"; t_eq 1 "$(p_count '^systemctl --user (start|restart) seerr$')"
    # systemd reads the units before Seerr is started with them
    local reload start
    reload="$(grep -nE '^systemctl --user daemon-reload' "$HOME/.fake/calls" | tail -n 1 | cut -d: -f1)"
    start="$(grep -nE -m1 '^systemctl --user restart seerr$' "$HOME/.fake/calls" | cut -d: -f1)"
    ((reload < start)) || _t_die "expected the units to be read ($reload) before Seerr is started ($start)"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
}
# A change that is undone puts the unit back as it was
test_proxy_that_is_undone_puts_seerrs_unit_back() {
    p_running_ours proxy
    local unit; unit="$(p_sum "$HOME/.config/systemd/user/seerr.service")"
    systemctl() { [[ "$*" != "--user restart seerr-proxy" ]] || return 1; t_systemctl "$@"; }
    ( _action_proxy ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "seerr-proxy.service could not be started"
    t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq "$unit" "$(p_sum "$HOME/.config/systemd/user/seerr.service")"
    t_eq "active" "$(systemctl --user is-active seerr)"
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
    ( trap _cleanup EXIT; _action_proxy < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "has to be accepted at a terminal"; t_contains "$(cat "$HOME/out")" "Nothing was changed"
    t_eq "" "$(grep 'Accept that Ombi' "$HOME/out" || true)"; p_nothing_changed
    p_terminal
    ( trap _cleanup EXIT; _action_proxy < <(printf 'n\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Ombi was not modified"; p_nothing_changed
    _action_proxy < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_called '^sudo box stop ombi'; t_called '^sudo box disable ombi'
    _ombi_state; t_eq "0 0" "$OMBI_ENABLED $OMBI_ACTIVE"
    t_eq "1 1" "$(_manifest_get "$(_backup_list | head -n1)" OMBI_ENABLED) $(_manifest_get "$(_backup_list | head -n1)" OMBI_RUNNING)"
    # The port named is the one Ombi held, which is the route's
    t_contains "$(cat "$HOME/out")" "Stopping and disabling Ombi to free port 5054..."
    t_contains "$(cat "$HOME/out")" "Ready:"
}

# Whatever mode is recorded: Ombi that was enabled again is asked about, running or not
test_proxy_asks_about_ombi_that_is_only_enabled_on_an_install_behind_the_proxy() {
    p_running_ours proxy; fake_ombi 0; fake_ombi_unit inactive enabled
    ( trap _cleanup EXIT; _action_proxy < /dev/null ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "has to be accepted at a terminal"; p_nothing_changed
    p_terminal
    _action_proxy < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "OMBI PROXY CONFIRMATION"; t_called '^sudo box disable ombi'
    t_boxes_stand_alone "$(cat "$HOME/out")"
    _ombi_state; t_eq "0 0" "$OMBI_ENABLED $OMBI_ACTIVE"
}

# Nothing that can still stop the action comes after Ombi is turned off
test_proxy_checks_and_asks_everything_before_ombi_is_touched() {
    p_running_ours standalone; p_route_without_a_port; p_ombi_on; p_terminal
    # The route names no port, so one is asked for: an answer that is none
    ( trap _cleanup EXIT; _action_proxy < <(printf 'y\nabc\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Valid unprivileged numeric proxy port (1024-65535) is required"; p_nothing_changed
    ( trap _cleanup EXIT; _action_proxy < <(printf 'y\n80\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"; p_nothing_changed
    ( trap _cleanup EXIT; _action_proxy < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"      # the input ends at the port
    t_contains "$(cat "$HOME/out")" "No proxy port was given. Nothing was changed"; p_nothing_changed
    # A route that names a port no ordinary user can listen on: no other port would be reached, and
    # only the host can make the route anew. That is said before anything is asked.
    echo 'OMBIPORT=80' > "$HOME/.install/.ombi.lock"
    ( trap _cleanup EXIT; _action_proxy < <(printf 'y\n5099\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "names port 80"; t_contains "$(cat "$HOME/out")" "Nothing was changed"; p_nothing_changed
    t_contains "$(cat "$HOME/out")" "The route has to be made again: remove Ombi and install it again in your host's panel, or ask your host's support."
    t_eq "" "$(grep -E 'Ombi proxy port|OMBI PROXY CONFIRMATION|Accept that Ombi' "$HOME/out" || true)"
    # Without a terminal it is the route that is named, not the question that was not asked
    ( trap _cleanup EXIT; _can_ask() { return 1; }; _action_proxy < /dev/null ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "names port 80"; p_nothing_changed
    t_eq "" "$(grep 'accepted at a terminal' "$HOME/out" || true)"
    # A settings.json that is not valid
    p_route; echo '{broken' > "$(p_settings)"
    ( trap _cleanup EXIT; _action_proxy < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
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

# The host's web server sends the route to the port in .ombi.lock, so the proxy can use no other
test_proxy_uses_the_port_the_route_names_and_asks_for_none() {
    p_running_ours proxy
    _action_proxy < <(printf '5099\n') > "$HOME/out" 2>&1; t_eq 0 "$?"       # not a terminal
    t_eq "" "$(grep 'Ombi proxy port' "$HOME/out" || true)"; t_eq "PROXY_PORT=5054" "$(p_proxy_unit PROXY_PORT)"
    t_contains "$(cat "$HOME/out")" "Proxy port: 5054"
    # At a terminal too: a port that is typed is not read, as there is no question to answer
    p_terminal
    _action_proxy < <(printf '5099\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "" "$(grep 'Ombi proxy port' "$HOME/out" || true)"; t_contains "$(cat "$HOME/out")" "Proxy port: 5054"
    t_eq "PROXY_PORT=5054" "$(p_proxy_unit PROXY_PORT)"; t_eq "1" "$(p_ledger PROXY_PORT=5054)"
    t_contains "$(cat "$HOME/out")" "Ready:"
}

# Only a route that names no port leaves the port to be asked for, and never without a terminal
test_proxy_asks_for_a_port_only_when_the_route_names_none() {
    p_running_ours standalone; p_route_without_a_port
    ( trap _cleanup EXIT; _action_proxy < <(printf '5099\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "" "$(grep 'Ombi proxy port' "$HOME/out" || true)"; t_contains "$(cat "$HOME/out")" "Run this at a terminal to enter it"
    p_nothing_changed
    p_terminal
    _action_proxy < <(printf '5099\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Ombi proxy port (e.g. 5054): "
    t_eq "PROXY_PORT=5099" "$(p_proxy_unit PROXY_PORT)"; t_eq "1" "$(p_ledger PROXY_PORT=5099)"
    t_contains "$(cat "$HOME/out")" "Ready:"
    # What was recorded then is offered the next time, and Enter keeps it
    _action_proxy < <(printf '\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Ombi proxy port [5099]: "; t_eq "PROXY_PORT=5099" "$(p_proxy_unit PROXY_PORT)"
    # Without a terminal what was recorded is used, and nothing is asked
    _can_ask() { return 1; }
    _action_proxy < <(printf '5100\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "" "$(grep 'Ombi proxy port' "$HOME/out" || true)"; t_eq "PROXY_PORT=5099" "$(p_proxy_unit PROXY_PORT)"
}

# The line about stopping Ombi names the port Ombi holds, not one that was typed
test_proxy_names_the_port_ombi_holds_when_it_stops_it() {
    p_running_ours standalone; p_route_without_a_port; p_ombi_on; p_terminal
    _action_proxy < <(printf 'y\n5099\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    # The fake Ombi's command line says --host http://0.0.0.0:5000
    t_contains "$(cat "$HOME/out")" "Stopping and disabling Ombi to free port 5000..."
    t_eq "" "$(grep -E 'free port 5099|port 5099 is free' "$HOME/out" || true)"
    t_eq "PROXY_PORT=5099" "$(p_proxy_unit PROXY_PORT)"; t_contains "$(cat "$HOME/out")" "Ready:"
}

# Ombi is enabled, not running, and its route names no port: it holds none, so none is named as its
test_proxy_names_no_port_when_ombi_holds_none() {
    p_running_ours standalone; p_route_without_a_port; fake_ombi 0; fake_ombi_unit inactive enabled; p_terminal
    _action_proxy < <(printf 'y\n5099\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Stopping and disabling Ombi..."
    t_eq 1 "$(grep -c 'Ombi stopped and disabled$' <(sed 's/\x1b\[[0-9;]*m//g' "$HOME/out"))"
    t_eq "" "$(grep -E 'free port|is free' "$HOME/out" || true)"
    t_called '^sudo box disable ombi'; t_eq "PROXY_PORT=5099" "$(p_proxy_unit PROXY_PORT)"; t_contains "$(cat "$HOME/out")" "Ready:"
}

# The record that Ombi is about to be turned off cannot be written: Ombi is left alone
test_proxy_leaves_ombi_alone_when_that_cannot_be_recorded() {
    p_running_ours standalone; p_route; p_ombi_on; p_terminal
    local s e; s="$(p_sum "$(p_settings)")"; e="$(p_sum "$HOME/seerr/env.conf")"
    eval "p_real_marker_write() $(declare -f _marker_write | tail -n +2)"
    _marker_write() { [[ "${TXN_OMBI_TURNING_OFF:-0}" -ne 1 || "${ROLLBACK_RUNNING:-0}" -eq 1 ]] || return 1; p_real_marker_write "$@"; }
    ( _action_proxy < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Could not record the change in $MARKER_FILE"; t_contains "$(cat "$HOME/out")" "The change was undone"
    t_not_called '^sudo box (stop|disable|install|enable|start)'; t_not_called '^pkill'
    _ombi_state; t_eq "1 1" "$OMBI_ENABLED $OMBI_ACTIVE"
    t_eq "" "$(grep -E 'Ombi was on before|turned Ombi off' "$HOME/out" || true)"
    t_eq "$s" "$(p_sum "$(p_settings)")"; t_eq "$e" "$(p_sum "$HOME/seerr/env.conf")"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_eq "active" "$(systemctl --user is-active seerr)"
}

# The yes was to Ombi being stopped and disabled. Its route is removed in the host's panel before
# Ombi is reached, so Ombi would now be installed first, which nobody accepted: the action ends.
test_proxy_stops_when_the_route_is_gone_by_the_time_ombi_is_reached() {
    p_running_ours standalone; p_route; p_ombi_on; p_terminal
    local s e; s="$(p_sum "$(p_settings)")"; e="$(p_sum "$HOME/seerr/env.conf")"
    # Removed once the question is answered
    eval "p_real_precheck() $(declare -f _settings_precheck | tail -n +2)"
    _settings_precheck() { rm "$HOME/.install/.ombi.lock"; p_real_precheck "$@"; }
    # The record of the change as it is while the change is undone
    eval "p_real_restore_backup() $(declare -f _txn_restore_backup | tail -n +2)"
    _txn_restore_backup() { cp "$MARKER_FILE" "$HOME/marker-then"; p_real_restore_backup "$@"; }
    ( _action_proxy < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "Accept that Ombi will be disabled and proceed? [y/N]: "
    t_contains "$out" "Ombi's state changed while this action ran"; t_contains "$out" "$HOME/.install/.ombi.lock"
    t_contains "$out" "Ombi was not touched. Run this again"; t_contains "$out" "The change was undone"
    t_not_called '^sudo box (stop|disable|install|enable|start)'; t_not_called '^pkill'
    t_not_called '^sleep'                                             # at once: a route that is gone is not waited for
    _ombi_state; t_eq "1 1" "$OMBI_ENABLED $OMBI_ACTIVE"
    # Nothing is asked in the middle of a change, and nothing is said of an Ombi that was turned off
    t_eq "" "$(grep -E 'Ombi was on before|turned Ombi off|route this action created' "$HOME/out" || true)"
    t_eq 1 "$(grep -ciF '[y/n]' "$HOME/out")"
    t_eq "$s" "$(p_sum "$(p_settings)")"; t_eq "$e" "$(p_sum "$HOME/seerr/env.conf")"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_eq "" "$(grep Ready "$HOME/out" || true)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    # The action ended before it recorded that Ombi is being turned off: the record of the change
    # that is undone names nothing that would turn on again an Ombi this run never turned off
    t_eq "OMBI_OFF=" "$(grep '^OMBI_OFF=' "$HOME/marker-then")"
}
# The yes was to Ombi being installed for its route and then turned off. The route is there by the
# time Ombi is reached: turning it off alone is less than was accepted, so the action goes on.
test_proxy_goes_on_when_the_route_is_there_by_the_time_ombi_is_reached() {
    p_running_ours standalone; p_ombi_on; p_terminal
    eval "p_real_precheck() $(declare -f _settings_precheck | tail -n +2)"
    _settings_precheck() { p_route; p_real_precheck "$@"; }
    _action_proxy < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Accept that Ombi will be installed and then disabled, and proceed? [y/N]: "
    t_not_called '^sudo box install'; t_called '^sudo box disable ombi'
    t_eq "PROXY_PORT=5054" "$(p_proxy_unit PROXY_PORT)"; t_contains "$(cat "$HOME/out")" "Ready:"
}

# --- The proxy is given time to listen ---------------------------------------------

# The proxy has only just been started when it is checked. On a run that changes nothing Seerr is
# not restarted, so nothing else gives the proxy time: unwaited for, a healthy setup would be undone.
test_proxy_waits_for_the_proxy_to_listen_before_it_is_checked() {
    p_running_ours proxy
    # After each start of the proxy the first two connections to it are refused
    systemctl() { [[ "$*" != "--user restart seerr-proxy" ]] || echo 2 > "$HOME/refuse"; t_systemctl "$@"; }
    curl() {
        local left=0
        [[ ! -f "$HOME/refuse" || "$*" != *"127.0.0.1:5054$OMBI_BASE_PATH/"* ]] || left="$(< "$HOME/refuse")"
        if ((left > 0)); then
            echo $((left - 1)) > "$HOME/refuse"; _t_record "refused $*"
            return 7
        fi
        p_proxy_rule; _t_curl "$@"
    }
    _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Ready:"; t_eq "" "$(grep -E 'Undoing|undone' "$HOME/out" || true)"
    # It answered on the third try, and was waited for no longer
    t_eq 2 "$(p_count '^refused ')"; t_eq 2 "$(p_count '^sleep 1$')"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
}

# The seconds a wait took, by the clock the script reads. That clock counts whole seconds, so up to
# one more has passed than it shows: 14 on it is the most that is 15 at the latest.  $1 = SECONDS before
p_waited_15_seconds_at_most() {
    ((SECONDS - $1 <= 14)) || _t_die "the wait took $((SECONDS - $1)) seconds by the clock, which can be one more"
}
# The wait decides nothing: 15 seconds after it began at the latest, the checks do
test_wait_for_the_proxy_ends_after_15_seconds_whatever_the_outcome() {
    fx_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    local began="$SECONDS"
    _action_wait_for_proxy 5054; t_eq 0 "$?"
    p_waited_15_seconds_at_most "$began"
    t_eq 14 "$(p_count '^sleep 1$')"; t_eq 14 "$(p_count "^curl .*http://127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status")"
    # A port that accepts the connection and says nothing costs each try the whole time curl was
    # given. The time is counted, not the tries: the last try is given only what is left.
    : > "$HOME/.fake/calls"
    curl() {
        local arg given=0 before=""
        for arg in "$@"; do [[ "$before" != "--max-time" ]] || given="$arg"; before="$arg"; done
        _t_record "curl $*"; _t_pass "$given"
        return 28
    }
    began="$SECONDS"
    _action_wait_for_proxy 5054; t_eq 0 "$?"
    p_waited_15_seconds_at_most "$began"
    t_eq 4 "$(p_count '^curl ')"; t_eq 3 "$(p_count '^curl .*--max-time 3 ')"; t_eq 1 "$(p_count '^curl .*--max-time 2 ')"
    t_eq "curl" "$(grep -E '^(curl|sleep) ' "$HOME/.fake/calls" | tail -n 1 | cut -d' ' -f1)"   # no sleep follows it
    # Any answer shows that the proxy listens, also one that says Seerr is not up yet
    : > "$HOME/.fake/calls"; _t_fakes
    fake_http "127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status" 502 'Bad Gateway'
    _action_wait_for_proxy 5054; t_eq 0 "$?"
    t_eq 1 "$(p_count '^curl ')"; t_not_called '^sleep'
    # A proxy that is not running will not start to listen, and without a port there is nothing to ask
    : > "$HOME/.fake/calls"; rm -rf "$HOME/.fake/http"; mkdir -p "$HOME/.fake/http"
    fake_unit seerr-proxy.service failed enabled
    _action_wait_for_proxy 5054; t_eq 0 "$?"; t_eq 1 "$(p_count '^curl ')"; t_not_called '^sleep'
    : > "$HOME/.fake/calls"
    _action_wait_for_proxy ""; t_eq 0 "$?"; t_not_called '^(curl|sleep)'
}
# An answer from the port while another program holds it is not the proxy's. The proxy waits for the
# port and takes it once it is free, so the wait goes on, and ends when the proxy listens there.
test_wait_for_the_proxy_goes_on_while_another_program_answers_on_its_port() {
    fx_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    fake_http "127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status" 200 'this is Ombi'
    fake_listen 5054 Ombi 999
    local began="$SECONDS" n=0
    _action_wait_for_proxy 5054; t_eq 0 "$?"
    p_waited_15_seconds_at_most "$began"; t_eq 14 "$(p_count '^sleep 1$')"
    # The other program goes, and the proxy takes the port
    : > "$HOME/.fake/calls"
    sleep() {
        _t_record "sleep $*"; _t_pass "${1:-0}"; n=$((n + 1))
        ((n != 3)) || { fake_listen_none; fake_listen 5054 node 4300; }
    }
    _action_wait_for_proxy 5054; t_eq 0 "$?"
    t_eq 3 "$(p_count '^sleep 1$')"
    # A listener that ss names no process for, and that nothing says is another account's, can be
    # the proxy on a host that names none: its answer ends the wait at once, as before
    sleep() { _t_record "sleep $*"; _t_pass "${1:-0}"; }
    fake_listen_none; fake_listen 5054 - 1 127.0.0.1 unlisted; : > "$HOME/.fake/calls"
    _action_wait_for_proxy 5054; t_eq 0 "$?"
    t_eq 0 "$(p_count '^sleep 1$')"
}
# The time that has passed is not the only end. A clock that stands still, or is set back while the
# proxy is waited for, would leave none: so the tries are counted as well, and 30 are the most.
test_wait_for_the_proxy_ends_also_when_the_clock_stands_still() {
    fx_ours proxy; fake_unit seerr-proxy.service active enabled 4300 0
    sleep() { :; }                                                 # takes no time
    curl() {
        _t_record "curl $*"
        (($(p_count '^curl ') <= 30)) || _t_die "the wait went on after 30 tries, with nothing to end it"
        return 7
    }
    local began="$SECONDS"
    _action_wait_for_proxy 5054; t_eq 0 "$?"
    t_eq 30 "$(p_count '^curl ')"; t_eq "$began" "$SECONDS"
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
    # Yes to Ombi, and no to turning it on again
    ( _action_proxy < <(printf 'y\nn\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "Ombi is still enabled or running"; t_contains "$out" "The change was undone"
    t_not_called '^sudo box (enable|start) ombi'
    # The route was there before, so nothing is said about one that was made
    [[ "$out" != *"route this action created"* ]] || _t_die "a route that was there before was said to be new"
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
    p_running_ours standalone; p_route; sed -i 's/^PORT=.*/PORT=5054/' "$HOME/seerr/env.conf"; p_seerr_answers 15000
    # No listener is shown, as before: a program seen on the route's port would first be asked about as Ombi
    ss() { _t_ss "$@"; }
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

test_proxy_needs_node_before_anything_is_changed() {
    p_running_ours standalone; p_route; p_ombi_on; p_terminal
    _installed_node_bin() { return 1; }
    ( trap _cleanup EXIT; _action_proxy < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Node.js was not found"; t_contains "$(cat "$HOME/out")" "Nothing was changed"
    t_eq "" "$(grep 'Accept that Ombi' "$HOME/out" || true)"; p_nothing_changed
}

# --- A killed run that had turned Ombi off --------------------------------------

# A run that is killed cannot say afterwards that it turned Ombi off, so the marker says it first
test_proxy_records_ombi_in_the_marker_before_ombi_is_touched() {
    p_running_ours standalone; p_route; p_ombi_on; p_terminal
    # The marker as it is when the first command reaches Ombi
    sudo() { [[ "${1:-}" != "box" || -e "$HOME/marker-then" ]] || cp "$MARKER_FILE" "$HOME/marker-then"; _t_sudo "$@"; }
    _action_proxy < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "box stop ombi" "$(grep -m1 '^sudo box' "$HOME/.fake/calls" | cut -d' ' -f2-)"
    t_eq "OMBI_OFF=enable start" "$(grep '^OMBI_OFF=' "$HOME/marker-then")"
    t_eq "PHASE=changing" "$(grep '^PHASE=' "$HOME/marker-then")"; t_nofile "$MARKER_FILE"
}

test_proxy_records_no_ombi_in_the_marker_when_ombi_is_left_alone() {
    p_running_ours standalone; p_route
    # The marker as it is when the proxy's files are written
    eval "p_real_proxy_write() $(declare -f _proxy_write | tail -n +2)"
    _proxy_write() { cp "$MARKER_FILE" "$HOME/marker-then"; p_real_proxy_write "$@"; }
    _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "OMBI_OFF=" "$(grep '^OMBI_OFF=' "$HOME/marker-then")"; t_not_called '^sudo box'
}

# What turns Ombi on again is also on record beside the marker, for a run that ends without one
test_proxy_records_what_turns_ombi_on_again_before_ombi_is_touched() {
    p_running_ours standalone; p_route; p_ombi_on; p_terminal
    sudo() { [[ "${1:-}" != "box" || -e "$HOME/record-then" ]] || cp "$OMBI_OFF_FILE" "$HOME/record-then"; _t_sudo "$@"; }
    _action_proxy < <(printf 'y\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "box stop ombi" "$(grep -m1 '^sudo box' "$HOME/.fake/calls" | cut -d' ' -f2-)"
    t_eq "enable start" "$(cat "$HOME/record-then")"
    # Seerr is behind the proxy now, where Ombi is meant to be off
    t_contains "$(cat "$HOME/out")" "Ready:"; t_nofile "$OMBI_OFF_FILE"
}

# Seerr works behind the proxy, so Ombi is meant to be off: a record that an earlier run left says
# nothing, and goes
test_a_record_of_ombi_turned_off_says_nothing_behind_a_proxy_that_works() {
    p_running_ours proxy; mkdir -p "$BACKUP_ROOT"; echo "enable start" > "$OMBI_OFF_FILE"
    _txn_prepare proxy 1 > "$HOME/out" 2>&1
    t_eq "1 1" "$DET_MODE $TXN_BASELINE_OK"
    t_eq "" "$(grep -E 'Ombi|sudo box' "$HOME/out" || true)"; t_nofile "$OMBI_OFF_FILE"
}
test_a_record_of_ombi_turned_off_is_said_behind_a_proxy_that_does_not_work() {
    p_running_ours proxy; fake_unit seerr-proxy.service failed enabled
    mkdir -p "$BACKUP_ROOT"; echo "enable start" > "$OMBI_OFF_FILE"
    _txn_prepare proxy 1 > "$HOME/out" 2>&1
    t_eq "1 0" "$DET_MODE $TXN_BASELINE_OK"
    t_contains "$(cat "$HOME/out")" "An earlier run turned Ombi off and ended before it could say so, and it is still off"
    t_contains "$(cat "$HOME/out")" "sudo box enable ombi"; t_contains "$(cat "$HOME/out")" "sudo box start ombi"
    t_not_called '^sudo box (enable|start) ombi'; t_nofile "$OMBI_OFF_FILE"
}

test_the_run_after_a_proxy_setup_killed_with_ombi_off_says_so() {
    p_running_ours standalone; p_route; p_ombi_on; p_terminal
    local e; e="$(p_sum "$HOME/seerr/env.conf")"
    # Killed once Ombi is off: nothing of that run cleans up
    ( sudo() { _t_sudo "$@"; [[ "$*" != "box disable ombi" ]] || exit 137; }; _action_proxy < <(printf 'y\n') ) > /dev/null 2>&1
    t_eq 137 "$?"; t_file "$MARKER_FILE"; t_eq "enable start" "$(_marker_get OMBI_OFF)"
    _ombi_state; t_eq "0 0" "$OMBI_ENABLED $OMBI_ACTIVE"
    _txn_prepare proxy 1 > "$HOME/out" 2>&1
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "An earlier run turned Ombi off, and it is still off"
    t_contains "$out" "sudo box enable ombi"; t_contains "$out" "sudo box start ombi"
    t_not_called '^sudo box (enable|start) ombi'           # said, not done
    t_nofile "$MARKER_FILE"; t_eq "active" "$(systemctl --user is-active seerr)"; t_eq "$e" "$(p_sum "$HOME/seerr/env.conf")"
}

# --- A step that fails undoes the change ----------------------------------------

test_proxy_carry_over_that_fails_is_undone() {
    p_running_base; local before; before="$(p_tree)"
    _adopt_place_data() { echo HALF > "$CONFIG_DIR/settings.json"; return 1; }
    ( _action_proxy ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Undoing the change: The data in $HOME/seerr/config could not be carried over"
    p_base_is_as_before "$before"; t_not_called '^systemctl --user (enable|restart) seerr-proxy'
}

test_proxy_settings_that_cannot_be_written_undo_the_change() {
    p_running_base; local before; before="$(p_tree)"
    _settings_write() { return 1; }
    ( _action_proxy ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Undoing the change: settings.json could not be brought up to date"
    p_base_is_as_before "$before"; t_not_called '^systemctl --user (enable|restart) seerr-proxy'
}

test_proxy_files_that_cannot_be_written_undo_the_change() {
    p_running_base; local before; before="$(p_tree)"
    _write_proxy_script() { return 1; }
    ( _action_proxy ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Undoing the change: The subpath proxy could not be set up"
    p_base_is_as_before "$before"; t_not_called '^systemctl --user (enable|restart) seerr-proxy'
}

# The ledger that is there already says "behind the proxy" on the same port, so reading it back
# proves nothing: only the status of the write does
test_proxy_ledger_that_cannot_be_written_undoes_the_change() {
    p_running_ours proxy
    local l; l="$(p_sum "$HOME/.config/seerr/install.conf")"
    _save_ledger() { return 1; }
    ( _action_proxy ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Undoing the change: Could not write $HOME/.config/seerr/install.conf"
    t_contains "$(cat "$HOME/out")" "The change was undone"; t_eq "" "$(grep Ready "$HOME/out" || true)"
    t_eq "false" "$(jq -r '.network.trustProxy' "$(p_settings)")"; t_eq "$l" "$(p_sum "$HOME/.config/seerr/install.conf")"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# A write that reports success and leaves the old ledger is caught by reading it back
test_proxy_ledger_that_does_not_say_what_was_written_undoes_the_change() {
    p_running_ours standalone; p_route
    local s e; s="$(p_sum "$(p_settings)")"; e="$(p_sum "$HOME/seerr/env.conf")"
    _save_ledger() { return 0; }
    ( _action_proxy ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Undoing the change: Could not record the proxy setup in $HOME/.config/seerr/install.conf"
    t_contains "$(cat "$HOME/out")" "The change was undone"; t_eq "" "$(grep Ready "$HOME/out" || true)"
    t_eq "$s" "$(p_sum "$(p_settings)")"; t_eq "$e" "$(p_sum "$HOME/seerr/env.conf")"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_nofile "$HOME/seerr/proxy.mjs"
    t_eq "active" "$(systemctl --user is-active seerr)"; t_not_called '^systemctl --user (enable|restart) seerr-proxy'
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# --- A route that this action has the host make -----------------------------------

# The port of a new route is checked like any other, before anything is written for it
test_proxy_refuses_a_new_route_whose_port_cannot_be_used() {
    p_running_ours standalone; p_terminal
    local s e; s="$(p_sum "$(p_settings)")"; e="$(p_sum "$HOME/seerr/env.conf")"
    sudo() { [[ "$*" != "box install ombi" ]] || { mkdir -p "$HOME/.install"; echo 'OMBIPORT=80' > "$HOME/.install/.ombi.lock"; p_ombi_on; }; _t_sudo "$@"; }
    ( _action_proxy < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "names port 80"; t_contains "$out" "The change was undone"; t_eq "" "$(grep Ready "$HOME/out" || true)"
    t_contains "$out" "The route has to be made again: remove Ombi and install it again in your host's panel, or ask your host's support."
    t_eq "$s" "$(p_sum "$(p_settings)")"; t_eq "$e" "$(p_sum "$HOME/seerr/env.conf")"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_nofile "$HOME/seerr/proxy.mjs"
    t_not_called '^systemctl --user (enable|restart) seerr-proxy'
    t_eq "active" "$(systemctl --user is-active seerr)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# A new route that names no port leaves nothing to write the proxy for. The change is undone, and
# what is said is what helps: the next run finds the route and asks for the port.
test_proxy_says_what_to_do_about_a_new_route_that_names_no_port() {
    p_running_ours standalone; p_terminal
    local s e; s="$(p_sum "$(p_settings)")"; e="$(p_sum "$HOME/seerr/env.conf")"
    sudo() { [[ "$*" != "box install ombi" ]] || { p_route_without_a_port; p_ombi_on; }; _t_sudo "$@"; }
    ( _action_proxy < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "$HOME/.install/.ombi.lock) names no port"
    t_contains "$out" 'Run "Configure Subpath Proxy" again at a terminal: it then asks for the port.'
    [[ "$out" != *"names port none"* && "$out" != *"ordinary user"* ]] || _t_die "a missing port was called one that cannot be used"
    t_contains "$out" "The change was undone"; t_eq 1 "$(grep -c 'This action had the host install Ombi' "$HOME/out")"
    t_eq "$s" "$(p_sum "$(p_settings)")"; t_eq "$e" "$(p_sum "$HOME/seerr/env.conf")"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    # And so it does
    _action_proxy < <(printf '5099\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Ombi proxy port (e.g. 5054): "; t_eq "PROXY_PORT=5099" "$(p_proxy_unit PROXY_PORT)"
}

# Undoing the change does not undo what the host did: the route stays, and so does Ombi
test_proxy_undone_after_it_made_the_route_says_what_was_left() {
    p_running_ours standalone; p_terminal
    sudo() { [[ "$*" != "box install ombi" ]] || { p_route; p_ombi_on; }; _t_sudo "$@"; }
    fake_http "127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status" 502 'Bad Gateway'
    ( _action_proxy < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "these checks failed after the change: proxy_answers"; t_contains "$out" "The change was undone"
    out="$(t_shown < "$HOME/out")"
    t_eq 1 "$(grep -c 'This action had the host install Ombi' <<< "$out")"
    t_contains "$out" "This action had the host install Ombi, which made the route $OMBI_BASE_PATH ($HOME/.install/.ombi.lock). Both were left in place: Ombi is installed and disabled."
    t_contains "$out" "To remove Ombi, use your host's panel, or run: sudo box remove ombi"
    t_file "$HOME/.install/.ombi.lock"; _ombi_state; t_eq "0 0" "$OMBI_ENABLED $OMBI_ACTIVE"
    # Ombi was not on before, so nothing offers to turn it on
    t_eq "" "$(grep -E 'Ombi was on before|sudo box (enable|start) ombi' "$HOME/out" || true)"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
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
    # The carry-over wrote seerr.service anew, so systemd reads it before Seerr is started from it
    local reload start
    reload="$(grep -nE -m1 '^systemctl --user daemon-reload$' "$HOME/.fake/calls" | cut -d: -f1)"
    start="$(grep -nE '^systemctl --user start seerr$' "$HOME/.fake/calls" | tail -n 1 | cut -d: -f1)"
    if [[ -z "$reload" || -z "$start" ]] || ((reload >= start)); then
        _t_die "expected daemon-reload ($reload) before the start of Seerr ($start)"
    fi
    _detect; t_eq "home 0" "$DET_DATA_KIND $DET_LEGACY_HAS_DATA"
}

# An install of this script behind the proxy, over which the original script was run since: the
# record still says "behind the proxy", while the Seerr in use keeps its data in the app folder and
# listens on every interface, at its own address
p_original_script_over_a_proxy_install() {
    fx_base_after_proxy; printf 'PORT=2725\n' > "$HOME/seerr/env.conf"
    printf '%s\n' USE_OMBI_PROXY=1 AUTO_CONFIG_APPS=1 SEERR_PORT=12345 SEERR_HOST=127.0.0.1 PROXY_PORT=5054 \
        "BASE_PATH=$OMBI_BASE_PATH" > "$HOME/.config/seerr/install.conf"
    fake_unit seerr.service active enabled 4242 0; fake_proc_env 4242 PORT=2725
    p_route; p_answers 2725
}
# Every file of both data folders, with its checksum
p_data_tree() {
    (cd "$HOME" && find seerr/config .config/seerr -type f | sort | xargs cksum)
}

# Linking the apps never changes how Seerr is reached. Carried over "behind the proxy", this Seerr
# would listen on 127.0.0.1 alone, behind a proxy that is not there: so nothing is carried over, and
# the two actions that take the choice of the user are named.
test_auto_config_refuses_data_in_the_app_folder_of_an_install_recorded_as_behind_the_proxy() {
    p_original_script_over_a_proxy_install; p_radarr
    _detect; t_eq "legacy 1" "$DET_DATA_KIND $DET_MODE"
    local before data; before="$(p_tree)"; data="$(p_data_tree)"
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" 'run "Configure Subpath Proxy" to serve this Seerr at '"$OMBI_BASE_PATH"
    t_contains "$(cat "$HOME/out")" 'run "Reinstall / Update" to keep it at its own address'
    t_contains "$(cat "$HOME/out")" '"Use Ombi Subpath Proxy"'; t_contains "$(cat "$HOME/out")" "Nothing was changed"
    # env.conf, the unit and both data folders are as they were, and Seerr was never stopped
    t_eq "$before" "$(p_tree)"; t_eq "$data" "$(p_data_tree)"; p_nothing_changed
    t_eq "PORT=2725" "$(cat "$HOME/seerr/env.conf")"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"
    [[ "$(cat "$HOME/out")" != *"Radarr: added"* ]] || _t_die "an app was linked"
    # A proxy unit left behind is such a record too
    rm "$HOME/.config/seerr/install.conf"; : > "$HOME/.config/systemd/user/seerr-proxy.service"; : > "$HOME/.fake/calls"
    before="$(p_tree)"; data="$(p_data_tree)"
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" 'run "Configure Subpath Proxy"'
    t_eq "$before" "$(p_tree)"; t_eq "$data" "$(p_data_tree)"; p_nothing_changed
}

# The same install with a record that says standalone is carried over, and stays at its address
test_auto_config_carries_over_an_original_install_recorded_as_standalone() {
    p_original_script_over_a_proxy_install; p_radarr
    sed -i 's/^USE_OMBI_PROXY=1$/USE_OMBI_PROXY=0/' "$HOME/.config/seerr/install.conf"
    _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "KEY1" "$(jq -r '.radarr[0].apiKey' "$(p_settings)")"; t_eq "fx_base_after_proxy" "$(cat "$HOME/.config/seerr/db/db.sqlite3")"
    t_eq "2725" "$(_env_conf_get PORT)"; t_eq "1" "$(_env_conf_get HOST > /dev/null; echo $?)"
    t_eq "false" "$(jq -r '.network.trustProxy' "$(p_settings)")"
    t_eq "1" "$(p_ledger USE_OMBI_PROXY=0)"; t_eq "1" "$(p_ledger LISTEN_ALL=1)"
    t_eq "active" "$(systemctl --user is-active seerr)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

test_auto_config_carry_over_that_fails_is_undone() {
    p_running_base; p_radarr; local before; before="$(p_tree)"
    _adopt_place_data() { echo HALF > "$CONFIG_DIR/settings.json"; return 1; }
    ( _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Undoing the change: The data in $HOME/seerr/config could not be carried over"
    p_base_is_as_before "$before"
}

test_auto_config_settings_that_cannot_be_written_undo_the_change() {
    p_running_base; p_radarr; local before; before="$(p_tree)"
    _settings_write() { return 1; }
    ( _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Undoing the change: settings.json could not be brought up to date"
    p_base_is_as_before "$before"; t_eq "[]" "$(jq -c '.radarr' "$HOME/seerr/config/settings.json")"
}

# A ledger an earlier install left is there already, so that the file exists proves nothing: only the
# status of the write does
test_auto_config_ledger_that_cannot_be_written_undoes_the_change() {
    p_running_base; p_radarr
    printf '%s\n' USE_OMBI_PROXY=0 SEERR_PORT=2725 > "$HOME/.config/seerr/install.conf"
    local before l; before="$(p_tree)"; l="$(p_sum "$HOME/.config/seerr/install.conf")"
    _save_ledger() { return 1; }
    ( _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Undoing the change: Could not write $HOME/.config/seerr/install.conf"
    t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq "$before" "$(p_tree)"; t_eq "$l" "$(p_sum "$HOME/.config/seerr/install.conf")"
    t_eq "fx_base" "$(cat "$HOME/seerr/config/db/db.sqlite3")"; t_nofile "$(p_settings)"
    t_eq "active" "$(systemctl --user is-active seerr)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

test_auto_config_is_undone_when_systemd_cannot_read_the_new_unit() {
    p_running_base; p_radarr; local before; before="$(p_tree)"
    systemctl() { [[ "$*" != "--user daemon-reload" ]] || return 1; t_systemctl "$@"; }
    ( _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Undoing the change: systemctl --user daemon-reload failed"
    p_base_is_as_before "$before"
}

# A recovery on the way can change the mode: the checks that decide are those of the mode it left
test_auto_config_checks_the_mode_a_recovery_left() {
    p_running_ours standalone; p_route; p_radarr
    # A proxy setup that was killed at its end: the files say "behind the proxy" until the next run
    # puts the backup back
    ( systemctl() { [[ "$*" != "--user restart seerr-proxy" ]] || exit 137; t_systemctl "$@"; }; _action_proxy ) > /dev/null 2>&1
    t_eq 137 "$?"; t_file "$MARKER_FILE"; _detect; t_eq 1 "$DET_MODE"
    ( _action_auto_config ) > "$HOME/out" 2>&1; t_eq 0 "$?" "$(grep -E 'Undoing the change' "$HOME/out" || true)"
    t_contains "$(cat "$HOME/out")" "restoring the backup"; t_contains "$(cat "$HOME/out")" "Radarr: added"
    _detect; t_eq 0 "$DET_MODE"; t_eq "KEY1" "$(jq -r '.radarr[0].apiKey' "$(p_settings)")"
    t_eq "false" "$(jq -r '.network.trustProxy' "$(p_settings)")"; t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"
    t_eq "active" "$(systemctl --user is-active seerr)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

test_auto_config_stops_before_any_change_when_the_new_settings_cannot_be_worked_out() {
    p_running_ours standalone; p_radarr
    local before; before="$(p_sum "$(p_settings)")"
    _auto_config_compute() { return 1; }
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "The new settings could not be worked out from $HOME/.config/seerr/settings.json. Nothing was changed."
    t_eq "$before" "$(p_sum "$(p_settings)")"; p_nothing_changed
}

# The working copy of the dry run holds the API keys of settings.json
test_auto_config_interrupted_in_its_dry_run_leaves_no_working_copy() {
    p_running_ours standalone; p_radarr
    local before; before="$(p_sum "$(p_settings)")"
    (
        trap _cleanup EXIT; trap 'exit 143' TERM
        _auto_config_compute() {
            cp "$3" "$4"; _t_record "dry run on ${4##*/}"
            kill -TERM "$BASHPID"
            _t_record "went on after the signal"
        }
        _action_auto_config
    ) > "$HOME/out" 2>&1; t_eq 143 "$?"
    t_called '^dry run on \.seerr-work\.settings\.'; t_not_called '^went on'
    t_eq "$before" "$(p_sum "$(p_settings)")"; p_nothing_changed
    # Its name is the one the script gives all its working files, which is written in one place
    t_eq 1 "$(grep -c '\.seerr-work\.' "$T_ROOT/seerr.sh")"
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
    fx_ours standalone; fake_unit seerr.service inactive enabled; p_answers 12345; p_radarr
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
    # Seerr runs and says that it is set up: one that is not is turned away before this, for that reason
    fake_unit seerr.service active enabled 4242 0; fake_proc_env 4242 PORT=2725
    p_seerr_answers 2725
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

# An app that answers on every address is linked at this user's subnet address, which is looked up
# for it. Nothing is said of the lookup.
test_auto_config_links_an_app_on_every_address_at_the_subnet_address() {
    p_running_ours standalone; p_radarr
    _resolve_subnet_ip() { echo "LOOKED UP"; SUBNET_IP=10.0.0.5; }
    fake_http 127.0.0.1:7878 502 ''
    fake_http 10.0.0.5:7878/u/radarr/api/v3/qualityprofile 200 '[{"id":4,"name":"HD-1080p"}]'
    fake_http 10.0.0.5:7878/u/radarr/api/v3/rootfolder 200 '[{"path":"/m"}]'
    fake_http 10.0.0.5:7878/u/radarr/api/v3/system/status 200 '{"version":"5"}'
    _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "10.0.0.5|KEY1" "$(jq -r '.radarr[0] | [.hostname, .apiKey] | join("|")' "$(p_settings)")"
    t_contains "$(cat "$HOME/out")" "Radarr: added (10.0.0.5:7878/u/radarr,"
    [[ "$(cat "$HOME/out")" != *"LOOKED UP"* ]] || _t_die "the lookup of the subnet address was shown"
    local s; s="$(p_sum "$(p_settings)")"
    : > "$HOME/.fake/calls"; _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "nothing to change"; t_eq "$s" "$(p_sum "$(p_settings)")"
    t_not_called '^systemctl --user (stop|start|restart)'
}

# --- Auto-Configure Apps and a Seerr that is not set up ------------------------
# The API keys of the apps are written only to a Seerr that says it is set up. One that is not is
# signed in to first, when a sign-in is ready, and is left alone otherwise.

# Seerr says that it is not set up, and its settings say the same
p_not_set_up() {
    fake_http ":12345/api/v1/settings/public" 200 '{"initialized":false,"mediaServerType":4}'
    p_edit '.public.initialized = false'
}
# Plex is found and its token can be read, as the menu learns it: a sign-in is ready
p_plex_ready() {
    fake_plex_signed_in; _media_detect; t_eq plex "$MEDIA_CHOICE"
}
p_login_options() {
    jq -r '[.main.localLogin, .main.mediaServerLogin, .main.newPlexLogin] | map(tostring) | join("|")' "$(p_settings)"
}
p_row_of() {
    grep -n -m1 -F -- "$1" "$HOME/out" | cut -d: -f1
}

test_auto_config_signs_in_to_a_seerr_that_is_not_set_up_and_then_links_the_apps() {
    p_running_ours standalone; p_radarr; p_not_set_up; p_plex_ready; fake_seerr_first_signin
    _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    t_eq "POST /auth/plex,POST /settings/initialize" "$(t_sent | grep -oE '^POST .*/(auth/plex|settings/initialize)$' | sed 's|http://[^/]*/api/v1||' | paste -sd,)"
    t_contains "$(cat "$HOME/out")" "Seerr is set up with Plex: 2 libraries enabled"
    t_eq "KEY1" "$(jq -r '.radarr[0].apiKey' "$(p_settings)")"; t_eq 'false|true|false' "$(p_login_options)"
    t_eq "true" "$(jq -r '.public.initialized' "$(p_settings)")"
    local set_up linked; set_up="$(p_row_of 'Seerr is set up with Plex')"; linked="$(p_row_of 'Radarr: added')"
    [[ -n "$set_up" && -n "$linked" && "$set_up" -lt "$linked" ]] || _t_die "set up at row [$set_up], linked at row [$linked]"
    # Seerr was stopped for the write of the keys only after it was told that its setup is complete
    local told stopped
    told="$(grep -n -m1 '^curl .*/api/v1/settings/initialize$' "$HOME/.fake/calls" | cut -d: -f1)"
    stopped="$(grep -n -m1 '^systemctl --user stop seerr$' "$HOME/.fake/calls" | cut -d: -f1)"
    [[ -n "$told" && -n "$stopped" && "$told" -lt "$stopped" ]] || _t_die "told at call [$told], stopped at call [$stopped]"
    [[ "$(cat "$HOME/out")" != *KEY1* && "$(cat "$HOME/out")" != *plextoken* ]] || _t_die "a secret is shown"
    t_eq "0" "$SETTINGS_LOGIN_DEFAULTS"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_eq "" "$(find "$HOME/.config/seerr" -name '.seerr-work.*')"
    t_boxes_stand_alone "$(cat "$HOME/out")"
}

test_auto_config_refuses_a_seerr_that_is_not_set_up_when_no_sign_in_is_ready() {
    p_running_ours standalone; p_radarr; p_not_set_up
    local before; before="$(p_sum "$(p_settings)")"
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "Seerr is not set up yet, so the apps were not linked"; t_contains "$out" '"Media Server"'
    t_contains "$out" "browser"; t_contains "$out" "Nothing was changed."
    t_eq "$before" "$(p_sum "$(p_settings)")"; p_nothing_changed; t_not_called '/api/v1/auth/'
    [[ "$out" != *"Radarr: added"* ]] || _t_die "an app was linked"
}

# The settings can say "set up" of a Seerr that says it is not: only its own word counts
test_auto_config_takes_the_word_of_seerr_over_its_settings() {
    p_running_ours standalone; p_radarr
    fake_http ":12345/api/v1/settings/public" 200 '{"initialized":false,"mediaServerType":4}'
    t_eq "true" "$(jq -r '.public.initialized' "$(p_settings)")"
    local before; before="$(p_sum "$(p_settings)")"
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(t_shown < "$HOME/out")" "Seerr is not set up yet"; t_eq "$before" "$(p_sum "$(p_settings)")"; p_nothing_changed
}

# Only this user's Seerr may say that Seerr is set up. While Seerr is down another account can listen
# on its port and answer "set up": the keys of the apps would then be written into the settings of a
# Seerr that anybody can still become the administrator of.
test_auto_config_does_not_take_the_word_of_another_program_on_the_port_of_seerr() {
    p_running_ours standalone; p_radarr; p_edit '.public.initialized = false'
    fake_unit seerr.service inactive enabled; fake_listen_none; fake_listen 12345 - 1 10.0.0.5
    # What answers there says that Seerr is set up (p_seerr_answers)
    t_eq '{"initialized":true}' "$(curl -s http://10.0.0.5:12345/api/v1/settings/public)" "the answer on Seerr's port"
    local before; before="$(p_sum "$(p_settings)")"
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "Seerr is not set up yet, so the apps were not linked"; t_contains "$out" "Nothing was changed."
    t_eq "$before" "$(p_sum "$(p_settings)")"; t_eq "0" "$(jq -r '.radarr | length' "$(p_settings)")"
    t_eq "" "$(_backup_list)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_not_called '/api/v1/auth/'
    [[ "$out" != *"Radarr: added"* ]] || _t_die "an app was linked"
}

# The same for a program of this account that is not the main process of seerr.service, with a
# sign-in ready: nothing is sent to it, and nothing is linked
test_auto_config_does_not_take_the_word_of_a_program_that_the_service_did_not_start() {
    p_running_ours standalone; p_radarr; p_edit '.public.initialized = false'; p_plex_ready
    fake_listen_none; fake_listen 12345 node 999 10.0.0.5
    local before; before="$(p_sum "$(p_settings)")"
    _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "the apps were not linked"; [[ "$out" != *"Radarr: added"* ]] || _t_die "an app was linked"
    t_eq "$before" "$(p_sum "$(p_settings)")"; t_eq "" "$(_backup_list)"; t_nofile "$LOCK_FILE"; t_not_called '/api/v1/auth/'
}

test_auto_config_whose_sign_in_fails_links_nothing_and_ends_well() {
    p_running_ours standalone; p_radarr; p_not_set_up; p_plex_ready; fake_seerr_first_signin
    fake_http 'POST /api/v1/auth/plex$' 500 '{"message":"boom"}'
    local before; before="$(p_sum "$(p_settings)")"
    _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    local out; out="$(t_shown < "$HOME/out")"
    t_eq "1" "$(grep -c 'WARNING' <<< "$out")" "warning boxes"
    t_contains "$out" "Seerr refused the sign-in with Plex (HTTP 500: boom)"
    t_contains "$out" "Seerr was not set up by this script, and the apps were not linked. The install is kept."
    t_eq "$before" "$(p_sum "$(p_settings)")"; p_nothing_changed; t_not_called '/api/v1/settings/initialize'
    t_eq "0|0" "$SETTINGS_LOGIN_DEFAULTS|$LOCK_HELD"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

# Somebody completes Seerr's setup just as the sign-in begins: the sign-in then leaves Seerr alone,
# and whoever did it may be its administrator
test_auto_config_does_not_link_the_apps_to_a_seerr_that_somebody_else_set_up() {
    p_running_ours standalone; p_radarr; p_not_set_up; p_plex_ready; fake_seerr_first_signin
    eval "p_real_media_api() $(declare -f _media_api | tail -n +2)"
    _media_api() {
        fake_http ":12345/api/v1/settings/public" 200 '{"initialized":true,"mediaServerType":1}'
        p_real_media_api "$@"
    }
    local before; before="$(p_sum "$(p_settings)")"
    _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    local out; out="$(t_shown < "$HOME/out")"
    t_eq "1" "$(grep -c 'WARNING' <<< "$out")" "warning boxes"
    t_contains "$out" "Seerr was set up by someone else while this ran"; t_contains "$out" "the apps were not linked"
    t_contains "$out" "check who its administrator is"; t_contains "$out" '"Auto-Configure Apps Now"'
    t_eq "$before" "$(p_sum "$(p_settings)")"; p_nothing_changed; t_not_called '/api/v1/auth/'
    t_eq "0" "$SETTINGS_LOGIN_DEFAULTS"; t_boxes_stand_alone "$(cat "$HOME/out")"
}

# Seerr gives no usable answer and its settings cannot be read: nothing says whether it is set up
test_auto_config_refuses_when_nothing_says_whether_seerr_is_set_up() {
    p_running_ours standalone; p_radarr; p_plex_ready; fake_seerr_first_signin
    fake_http ":12345/api/v1/settings/public" 500 '{"message":"boom"}'
    cp "$(p_settings)" "$HOME/.config/seerr/settings.old.json"; echo '{broken' > "$(p_settings)"
    p_terminal
    ( trap _cleanup EXIT; _action_auto_config < <(printf 'y\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "Could not tell whether Seerr is set up"; t_contains "$out" "Nothing was changed."
    # Nothing was asked, and nothing was sent
    [[ "$out" != *"Use settings.old.json instead?"* ]] || _t_die "a question was asked"
    t_eq "{broken" "$(cat "$(p_settings)")"; p_nothing_changed; t_not_called '/api/v1/auth/'
}

# A Seerr that was set up before this ran keeps the login options that were chosen in it
test_auto_config_writes_no_login_options_to_a_seerr_that_was_set_up_before() {
    p_running_ours standalone; p_radarr; p_edit '.main.localLogin = true | .main.newPlexLogin = true'
    _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "KEY1" "$(jq -r '.radarr[0].apiKey' "$(p_settings)")"; t_eq 'true|null|true' "$(p_login_options)"
    t_eq "" "$(grep -E 'Login' "$HOME/out" || true)" "what was said of the login options"
}

# The settings a working copy is made of get the login options only while the run says so
test_auto_config_compute_writes_the_login_options_only_when_told() {
    p_running_ours standalone; p_no_apps
    _auto_config_compute 0 1 "$(p_settings)" "$HOME/work.json"; t_eq 0 "$?"
    t_eq 'null|null|null' "$(jq -r '[.main.localLogin, .main.mediaServerLogin, .main.newPlexLogin] | map(tostring) | join("|")' "$HOME/work.json")"
    SETTINGS_LOGIN_DEFAULTS=1
    _auto_config_compute 0 1 "$(p_settings)" "$HOME/work.json"; t_eq 0 "$?"
    t_eq 'false|true|false' "$(jq -r '[.main.localLogin, .main.mediaServerLogin, .main.newPlexLogin] | map(tostring) | join("|")' "$HOME/work.json")"
}
# --- An existing setup that is to be set aside ----------------------------------
# Only "Reinstall / Update" sets the setup in the app folder aside, as it builds Seerr anew. The two
# actions that do not build are about the Seerr in use, and end before anything is asked or touched.

# The action ended saying so, and nothing was changed  $1 = p_tree before  $2 = p_data_tree before
p_refused_to_set_aside() {
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" '"Use the existing setup" is not ticked under "Media Server"'
    t_contains "$out" "$HOME/seerr/config"; t_contains "$out" '"Reinstall / Update"'
    t_contains "$out" "tick the choice again"; t_contains "$out" "Nothing was changed."
    t_eq "$1" "$(p_tree)"; t_eq "$2" "$(p_data_tree)"; p_nothing_changed
    t_eq "active" "$(systemctl --user is-active seerr)"; t_eq "PORT=2725" "$(cat "$HOME/seerr/env.conf")"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"
}

test_proxy_refuses_an_existing_setup_that_is_to_be_set_aside() {
    p_running_base; p_terminal; p_ombi_on; MEDIA_USE_EXISTING=0
    local before data; before="$(p_tree)"; data="$(p_data_tree)"
    ( trap _cleanup EXIT; _action_proxy < <(printf 'y\ny\n') ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    p_refused_to_set_aside "$before" "$data"
    # Before Ombi is asked about: a yes would be of no use
    t_eq "" "$(grep -F 'Ombi' "$HOME/out" || true)" "what was said of Ombi"
}

test_auto_config_refuses_an_existing_setup_that_is_to_be_set_aside() {
    p_running_base; p_radarr; MEDIA_USE_EXISTING=0
    # Before Seerr's setup is looked at: this one says that it is not set up, and that is not the reason
    fake_http ":2725/api/v1/settings/public" 200 '{"initialized":false,"mediaServerType":4}'
    local before data; before="$(p_tree)"; data="$(p_data_tree)"
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    p_refused_to_set_aside "$before" "$data"
    t_eq "" "$(grep -E 'Seerr is not set up yet|Radarr: added' "$HOME/out" || true)"; t_not_called '/api/v1/auth/'
}

# Ticked, which is what a run starts with, both carry the setup over as they always did
test_proxy_carries_the_existing_setup_over_while_it_is_ticked() {
    t_eq "1" "$MEDIA_USE_EXISTING" "the choice a run starts with"
    p_running_base; MEDIA_USE_EXISTING=1
    _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "fx_base" "$(cat "$HOME/.config/seerr/db/db.sqlite3")"; t_contains "$(cat "$(p_settings)")" "SEERRKEY"
    t_eq "fx_base" "$(cat "$HOME"/seerr/config.adopted-*/db/db.sqlite3)"; t_eq "1" "$MEDIA_USE_EXISTING"
}
test_auto_config_carries_the_existing_setup_over_while_it_is_ticked() {
    t_eq "1" "$MEDIA_USE_EXISTING" "the choice a run starts with"
    p_running_base; p_radarr; MEDIA_USE_EXISTING=1
    _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "KEY1" "$(jq -r '.radarr[0].apiKey' "$(p_settings)")"; t_eq "fx_base" "$(cat "$HOME/.config/seerr/db/db.sqlite3")"
    t_eq "fx_base" "$(cat "$HOME"/seerr/config.adopted-*/db/db.sqlite3)"; t_eq "1" "$MEDIA_USE_EXISTING"
}

# Data in the app folder that Seerr does not use is no setup to choose about: neither action is
# refused for it, and it is set aside as it always was
test_proxy_sets_unused_data_aside_whatever_was_chosen() {
    fx_base_after_proxy; fake_unit seerr.service active enabled 4242 0; p_route; p_answers 2725; MEDIA_USE_EXISTING=0
    local used; used="$(p_sum "$HOME/.config/seerr/db/db.sqlite3")"
    _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$used" "$(p_sum "$HOME/.config/seerr/db/db.sqlite3")"
    t_eq "fx_base_after_proxy" "$(cat "$HOME"/seerr/config.unused-*/db/db.sqlite3)"
    t_contains "$(cat "$HOME/out")" "was not in use"; t_eq "" "$(grep -E 'was not used|is not ticked' "$HOME/out" || true)"
}

# --- A refusal after this run's sign-in ------------------------------------------
# Once the sign-in of this run has set Seerr up, an action that ends without linking the apps has
# changed something, and says so.

test_auto_config_refused_after_its_sign_in_says_that_seerr_was_set_up() {
    p_running_ours standalone; p_radarr; p_not_set_up; p_plex_ready; fake_seerr_first_signin
    _action_settings_same() { return 2; }
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "Seerr is set up with Plex"; t_contains "$out" "The new settings could not be worked out"
    t_contains "$out" "Seerr was set up, and nothing else was changed."
    [[ "$out" != *"Nothing was changed."* ]] || _t_die "it says that nothing was changed"
    t_eq "true|0" "$(jq -r '[.public.initialized, (.radarr | length)] | map(tostring) | join("|")' "$(p_settings)")"
    t_eq "" "$(_backup_list)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

test_auto_config_that_cannot_back_up_after_its_sign_in_says_that_seerr_was_set_up() {
    p_running_ours standalone; p_radarr; p_not_set_up; p_plex_ready; fake_seerr_first_signin
    _backup_create() { return 1; }
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "Could not make a backup. Seerr was set up, and nothing else was changed."
    [[ "$out" != *"Nothing was changed."* ]] || _t_die "it says that nothing was changed"
    t_eq "0" "$(jq -r '.radarr | length' "$(p_settings)")"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# The same when the sign-in was made by what called the action, as after an install
test_auto_config_refused_after_the_sign_in_of_an_install_says_that_seerr_was_set_up() {
    p_running_ours standalone; p_radarr; MEDIA_BOOTSTRAPPED=1
    _action_settings_same() { return 2; }
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "Seerr was set up, and nothing else was changed."
    [[ "$out" != *"Nothing was changed."* ]] || _t_die "it says that nothing was changed"
    p_nothing_changed
}

# Without a sign-in of this run a refusal says what it always said, and so does the next action
test_auto_config_refused_without_a_sign_in_says_that_nothing_was_changed() {
    p_running_ours standalone; p_radarr
    _action_settings_same() { return 2; }
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "Nothing was changed."; t_eq "" "$(grep -F 'Seerr was set up' <<< "$out" || true)"
    p_nothing_changed
}

# A Seerr that says it is not set up was not set up, whatever a sign-in before it did
test_auto_config_of_a_seerr_that_is_not_set_up_does_not_say_that_it_was_set_up() {
    p_running_ours standalone; p_radarr; p_not_set_up; MEDIA_BOOTSTRAPPED=1
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "Seerr is not set up yet, so the apps were not linked."
    t_contains "$out" "Nothing was changed."; t_eq "" "$(grep -F 'Seerr was set up' <<< "$out" || true)"
    p_nothing_changed
}

# An action that linked the apps after its sign-in leaves nothing behind for a later refusal to say
test_auto_config_that_linked_the_apps_leaves_no_word_of_its_sign_in_behind() {
    p_running_ours standalone; p_radarr; p_not_set_up; p_plex_ready; fake_seerr_first_signin
    _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out")"
    t_eq "" "$FAIL_KEPT_CHANGE" "what a later refusal would say"
    ( _fail "Could not do it. Nothing was changed." ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(t_shown < "$HOME/out")" "Could not do it. Nothing was changed."
}

# --- The keys of the apps in a Seerr that is not set up ----------------------------
# An install of an earlier version of this script can hold the links to the apps in a Seerr that
# nobody ever signed in to. Whoever signs in to it first would hold their keys. So the links are
# taken out first, as a change of its own that is kept whatever the sign-in does, and made again
# only once Seerr is set up.

P_OLD_KEYS=(RADARRKEY0123456789 SONARRKEY0123456789 TAUTULLIKEY0123456789)

# Links to the three apps in settings.json, as an earlier install wrote them  $1 = the file (default
# settings.json)
p_linked() {
    local file="${1:-$(p_settings)}"
    jq --arg r "${P_OLD_KEYS[0]}" --arg s "${P_OLD_KEYS[1]}" --arg t "${P_OLD_KEYS[2]}" '
        .radarr = [{id: 0, name: "Radarr", hostname: "host.test", port: 443, apiKey: $r, useSsl: true, baseUrl: "/u/radarr",
            activeProfileId: 7, activeProfileName: "Ultra", activeDirectory: "/data/m", is4k: false, isDefault: true}]
        | .sonarr = [{id: 0, name: "Sonarr", hostname: "127.0.0.1", port: 8989, apiKey: $s, useSsl: false, is4k: false, isDefault: true}]
        | .tautulli = {hostname: "127.0.0.1", port: 8181, apiKey: $t, useSsl: false, urlBase: "/u/tautulli"}
        | .main.applicationTitle = "Mine"' "$file" > "$HOME/t" && mv "$HOME/t" "$file"
}
# Print the keys of the apps that a settings file holds  $1 = the file (default settings.json)
p_app_keys() {
    jq -r '[(.radarr // [])[].apiKey, (.sonarr // [])[].apiKey, .tautulli.apiKey] | map(select(. != null and . != "")) | join(",")' "${1:-$(p_settings)}"
}
# Fails when one of the keys from before is in a file  $@ = the files
p_no_old_key_in() {
    local key file
    for key in "${P_OLD_KEYS[@]}"; do
        for file in "$@"; do
            [[ ! -f "$file" ]] || ! grep -qF -- "$key" "$file" || _t_die "$key is in $file"
        done
    done
}
# Print the backups an action took, oldest first  $1 = the action
p_backups_of() {
    local dir
    while IFS= read -r dir; do
        [[ "$(_manifest_get "$dir" ACTION)" != "$1" ]] || printf '%s\n' "$dir"
    done < <(_backup_list) | sort
}
# The one box that says which links were taken out  $1 = the apps  $2 = the backup
p_said_that_the_links_were_taken_out() {
    local out; out="$(t_shown < "$HOME/out")"
    t_eq "1" "$(grep -c 'were taken out of its settings' <<< "$out")" "boxes about the links"
    t_contains "$out" "Seerr is not set up, so its links to these apps were taken out of its settings: $1."
    t_contains "$out" "becomes its administrator, and would hold the API keys of the apps"
    t_contains "$out" 'Once Seerr is set up, "Auto-Configure Apps" links them again.'
    t_contains "$out" "The settings as they were are in the backup $2"
}

# Without a sign-in the action ends as before, once the links are out: and says what it did change
test_auto_config_takes_the_links_out_of_a_seerr_that_is_not_set_up_before_it_refuses() {
    p_running_ours standalone; p_radarr; p_not_set_up; p_linked
    local ledger; ledger="$(p_sum "$HOME/.config/seerr/install.conf")"
    # shellcheck disable=SC2154 # set by seerr.sh
    printf 'before\n' > "$log"
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out b; out="$(t_shown < "$HOME/out")"; b="$(p_backups_of auto-config)"
    t_eq "" "$(p_app_keys)"; p_no_old_key_in "$(p_settings)" "$HOME/out" "$log"
    t_eq '[]|[]|{}|Mine|false' "$(jq -r '[(.radarr | tojson), (.sonarr | tojson), (.tautulli | tojson), .main.applicationTitle, (.public.initialized | tostring)] | join("|")' "$(p_settings)")"
    # Backed up first, and written as every change is: Seerr stopped for it and started again
    t_eq "1" "$(wc -l <<< "$b" | tr -d ' ')" "backups"; t_eq "${P_OLD_KEYS[0]},${P_OLD_KEYS[1]},${P_OLD_KEYS[2]}" "$(p_app_keys "$b/config-home/settings.json")"
    t_called '^systemctl --user stop seerr$'; t_eq "active" "$(systemctl --user is-active seerr)"
    p_said_that_the_links_were_taken_out "Radarr, Sonarr, Tautulli" "$b"
    # That backup alone holds what was chosen for the apps: it is marked as one to keep
    t_eq "1" "$(_manifest_get "$b" LINKS_TAKEN_OUT)" "the mark in the manifest"
    t_contains "$(_backup_describe "$b")" "settings only  + the links to the apps"
    # Then what it said before, but for "Nothing was changed."
    t_contains "$out" "Seerr is not set up yet, so the apps were not linked. Complete its setup in your browser"
    t_contains "$out" "The links to Radarr, Sonarr, Tautulli were taken out of Seerr's settings, and nothing else was changed."
    [[ "$out" != *"Nothing was changed."* ]] || _t_die "it says that nothing was changed"
    local taken refused; taken="$(p_row_of 'were taken out of its settings')"; refused="$(p_row_of 'Seerr is not set up yet, so the apps were not linked')"
    [[ -n "$taken" && -n "$refused" && "$taken" -lt "$refused" ]] || _t_die "taken out at row [$taken], refused at row [$refused]"
    # The tick is as it was, nothing was sent, and nothing is left behind
    t_eq "$ledger" "$(p_sum "$HOME/.config/seerr/install.conf")"; t_not_called '/api/v1/auth/'
    [[ "$out" != *"Radarr: added"* ]] || _t_die "an app was linked"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_eq "" "$(find "$HOME/.config/seerr" -name '.seerr-work.*')"
    t_boxes_stand_alone "$(cat "$HOME/out")"
}

# A Seerr that was down is started for settings without the links, as for any new settings: this
# action goes on to its sign-in, or says what is left to do
test_auto_config_starts_a_seerr_that_was_down_once_the_links_are_taken_out() {
    fx_ours standalone; fake_unit seerr.service inactive enabled; p_answers 12345; p_radarr; p_not_set_up; p_linked
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "" "$(p_app_keys)"; t_eq 1 "$(p_count '^systemctl --user start seerr$')"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_eq "" "$(grep -F 'left stopped' "$HOME/out" || true)"
    t_contains "$(t_shown < "$HOME/out")" "Seerr is not set up yet, so the apps were not linked."
}

# With a sign-in ready: the links out, the sign-in, the links anew, in that order
test_auto_config_takes_the_links_out_before_it_signs_in_and_links_the_apps_anew_afterwards() {
    p_running_ours standalone; p_radarr; p_not_set_up; p_linked; p_plex_ready; fake_seerr_first_signin
    _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    # Radarr is linked as it is found now. What is not found now stays out.
    t_eq "KEY1" "$(p_app_keys)"; p_no_old_key_in "$(p_settings)" "$HOME/out"
    t_eq "true" "$(jq -r '.public.initialized' "$(p_settings)")"; t_eq 'false|true|false' "$(p_login_options)"
    local b; b="$(p_backups_of auto-config | head -n 1)"
    t_eq "2" "$(p_backups_of auto-config | wc -l | tr -d ' ')" "backups"
    t_eq "${P_OLD_KEYS[0]},${P_OLD_KEYS[1]},${P_OLD_KEYS[2]}" "$(p_app_keys "$b/config-home/settings.json")"
    p_said_that_the_links_were_taken_out "Radarr, Sonarr, Tautulli" "$b"
    # Only the backup from before the links were taken out is one to keep, not that of the links made anew
    t_eq "1|1" "$(_manifest_get "$b" LINKS_TAKEN_OUT)|$(grep -l '^LINKS_TAKEN_OUT=1$' "$BACKUP_ROOT"/*/manifest | wc -l | tr -d ' ')" "the mark, and the backups that have it"
    local taken set_up linked
    taken="$(p_row_of 'were taken out of its settings')"; set_up="$(p_row_of 'Seerr is set up with Plex')"; linked="$(p_row_of 'Radarr: added')"
    [[ -n "$taken" && -n "$set_up" && -n "$linked" && "$taken" -lt "$set_up" && "$set_up" -lt "$linked" ]] ||
        _t_die "taken out at row [$taken], set up at row [$set_up], linked at row [$linked]"
    # Seerr was stopped for the write that took the links out before anything of the sign-in was sent
    local stopped sent
    stopped="$(grep -n -m1 '^systemctl --user stop seerr$' "$HOME/.fake/calls" | cut -d: -f1)"
    sent="$(grep -n -m1 '^curl .*/api/v1/auth/plex$' "$HOME/.fake/calls" | cut -d: -f1)"
    [[ -n "$stopped" && -n "$sent" && "$stopped" -lt "$sent" ]] || _t_die "stopped at call [$stopped], signed in at call [$sent]"
    t_eq "0|0|" "$SETTINGS_LOGIN_DEFAULTS|$SETTINGS_UNLINK_APPS|$FAIL_KEPT_CHANGE"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"; t_eq "" "$(find "$HOME/.config/seerr" -name '.seerr-work.*')"
    t_boxes_stand_alone "$(cat "$HOME/out")"
}

# The links stay out when the sign-in fails: a Seerr that is still not set up holds no key
test_auto_config_keeps_the_links_out_when_its_sign_in_fails() {
    p_running_ours standalone; p_radarr; p_not_set_up; p_linked; p_plex_ready; fake_seerr_first_signin
    fake_http 'POST /api/v1/auth/plex$' 500 '{"message":"boom"}'
    _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "Seerr refused the sign-in with Plex (HTTP 500: boom)"
    t_eq "" "$(p_app_keys)"; p_said_that_the_links_were_taken_out "Radarr, Sonarr, Tautulli" "$(p_backups_of auto-config)"
    t_eq "1" "$(p_backups_of auto-config | wc -l | tr -d ' ')" "backups"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    t_boxes_stand_alone "$(cat "$HOME/out")"
}

# A change that fails after the links were taken out is undone: they are back as they were
test_auto_config_that_fails_after_the_links_were_taken_out_puts_them_back() {
    p_running_ours standalone; p_radarr; p_not_set_up; p_linked; p_plex_ready; fake_seerr_first_signin
    local before; before="$(p_sum "$(p_settings)")"
    # Seerr does not start on settings without the links
    systemctl() {
        if [[ "$*" == "--user start seerr" ]] && ! grep -qF -- "${P_OLD_KEYS[0]}" "$(p_settings)"; then
            fake_unit seerr.service failed enabled
            return 1
        fi
        t_systemctl "$@"
    }
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "The change was undone"; t_eq "" "$(grep -F 'taken out' <<< "$out" || true)"
    t_eq "$before" "$(p_sum "$(p_settings)")"; t_eq "active" "$(t_systemctl --user is-active seerr)"
    t_not_called '/api/v1/auth/'; p_no_old_key_in "$HOME/out"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    # That they are back, in a Seerr that is anybody's to take, is said with the undoing
    t_eq "1" "$(grep -c "in Seerr's settings again" <<< "$out")" "rows about the links that are back"
    t_contains "$out" "The links to Radarr, Sonarr, Tautulli are in Seerr's settings again, and Seerr is not set up: whoever signs in first becomes its administrator."
    # The backup of a change that was undone is an ordinary one
    t_eq "0" "$(grep -c '^LINKS_TAKEN_OUT=' "$(p_backups_of auto-config)/manifest")" "the mark in the manifest"
    t_boxes_stand_alone "$(cat "$HOME/out")"
}

# What a change that is undone says of the links is read from the settings that were put back, and
# only where that change had taken links out
test_links_are_said_to_be_back_only_where_the_change_took_them_out_and_they_are_there() {
    p_running_ours standalone; p_not_set_up; p_linked; _detect
    TXN_UNLINKED=""
    t_eq "" "$(_txn_links_put_back)" "after a change that took no link out"
    TXN_UNLINKED="Radarr"
    t_eq "Radarr, Sonarr, Tautulli" "$(_txn_links_put_back)" "the links in the settings that were put back"
    p_edit '.sonarr = [] | .tautulli = {}'
    t_eq "Radarr" "$(_txn_links_put_back)"
    # A Seerr that is set up is nobody's to take, and settings without a link hold no key
    p_edit '.public.initialized = true'
    t_eq "" "$(_txn_links_put_back)" "of a Seerr that is set up"
    p_edit '.public.initialized = false | .radarr = []'
    t_eq "" "$(_txn_links_put_back)" "of settings without a link"
    echo '{broken' > "$(p_settings)"
    t_eq "0" "$(_txn_links_put_back; echo "$?")" "of settings that cannot be read"
}

# A Seerr that is set up has an administrator: its links are its own
test_auto_config_keeps_the_links_of_a_seerr_that_is_set_up() {
    p_running_ours standalone; p_no_apps; p_linked
    local before; before="$(p_sum "$(p_settings)")"
    _action_auto_config > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 30 "$HOME/out")"
    t_eq "$before" "$(p_sum "$(p_settings)")"; t_contains "$(cat "$HOME/out")" "nothing to change"
    t_eq "" "$(grep -F 'taken out' "$HOME/out" || true)"; p_nothing_changed
}

# Nothing says whether this one is set up, so nothing is taken out of it
test_auto_config_keeps_the_links_of_a_seerr_whose_setup_could_not_be_read() {
    p_running_ours standalone; p_radarr; p_linked
    fake_http ":12345/api/v1/settings/public" 500 '{"message":"boom"}'
    cp "$(p_settings)" "$HOME/.config/seerr/settings.old.json"; echo '{broken' > "$(p_settings)"
    local old; old="$(p_sum "$HOME/.config/seerr/settings.old.json")"
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(t_shown < "$HOME/out")" "Could not tell whether Seerr is set up"
    t_eq "{broken" "$(cat "$(p_settings)")"; t_eq "$old" "$(p_sum "$HOME/.config/seerr/settings.old.json")"; p_nothing_changed
}

# With nothing to take out the action refuses as it did
test_auto_config_without_a_link_to_take_out_refuses_a_seerr_that_is_not_set_up_as_before() {
    p_running_ours standalone; p_radarr; p_not_set_up
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "Seerr is not set up yet, so the apps were not linked."; t_contains "$out" "Nothing was changed."
    t_eq "" "$(grep -F 'taken out' <<< "$out" || true)"; p_nothing_changed
}

# Data in the app folder is carried over with the change that takes the links out, as by any change
test_auto_config_takes_the_links_out_of_a_setup_in_the_app_folder_that_was_never_finished() {
    p_running_base; p_radarr
    fake_http ":2725/api/v1/settings/public" 200 '{"initialized":false,"mediaServerType":4}'
    jq '.public.initialized = false' "$HOME/seerr/config/settings.json" > "$HOME/t" && mv "$HOME/t" "$HOME/seerr/config/settings.json"
    p_linked "$HOME/seerr/config/settings.json"
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out b; out="$(t_shown < "$HOME/out")"; b="$(p_backups_of auto-config)"
    t_eq "" "$(p_app_keys)"; t_eq "Mine|fx_base" "$(jq -r '.main.applicationTitle' "$(p_settings)")|$(cat "$HOME/.config/seerr/db/db.sqlite3")"
    t_eq "${P_OLD_KEYS[0]},${P_OLD_KEYS[1]},${P_OLD_KEYS[2]}" "$(p_app_keys "$b/app-config/settings.json")"
    p_said_that_the_links_were_taken_out "Radarr, Sonarr, Tautulli" "$b"
    t_contains "$out" "Seerr is not set up yet, so the apps were not linked."
    t_contains "$out" "Seerr's data was carried over to $HOME/.config/seerr, the links to Radarr, Sonarr, Tautulli were taken out of the settings, and nothing else was changed."
    [[ "$out" != *"Nothing was changed."* ]] || _t_die "it says that nothing was changed"
    t_eq "active" "$(systemctl --user is-active seerr)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    _detect; t_eq "home 0" "$DET_DATA_KIND $DET_LEGACY_HAS_DATA"
}

# --- The settings without the links, worked out on a copy ---------------------------

test_settings_without_apps_takes_out_the_links_and_nothing_else() {
    p_running_ours standalone; p_linked
    local was; was="$(jq -cS 'del(.radarr, .sonarr, .tautulli)' "$(p_settings)")"
    _settings_without_apps "$(p_settings)" > "$HOME/work.json"; t_eq 0 "$?"
    t_eq '[]|[]|{}' "$(jq -r '[.radarr, .sonarr, .tautulli] | map(tojson) | join("|")' "$HOME/work.json")"
    t_eq "$was" "$(jq -cS 'del(.radarr, .sonarr, .tautulli)' "$HOME/work.json")" "everything else"
    p_no_old_key_in "$HOME/work.json"
    # The file read is not touched, and a file that is no settings file gives nothing
    t_eq "${P_OLD_KEYS[0]},${P_OLD_KEYS[1]},${P_OLD_KEYS[2]}" "$(p_app_keys)"
    echo '{broken' > "$HOME/broken.json"
    local out; out="$(_settings_without_apps "$HOME/broken.json" 2> /dev/null)"; t_eq "1|" "$?|$out"
}

test_settings_linked_apps_names_the_apps_that_are_linked() {
    p_running_ours standalone
    _settings_linked_apps "$(p_settings)" > "$HOME/apps"; t_eq "0|" "$?|$(cat "$HOME/apps")"
    p_linked
    t_eq "Radarr, Sonarr, Tautulli" "$(_settings_linked_apps "$(p_settings)")"
    p_edit '.sonarr = [] | .tautulli = {"hostname": "", "apiKey": ""}'
    t_eq "Radarr" "$(_settings_linked_apps "$(p_settings)")"
    # Whatever stands where a link is kept counts, also a shape that Seerr does not write
    p_edit '.radarr = [] | .tautulli = "TAUTULLIKEY0123456789" | .sonarr = {"apiKey": "x"}'
    t_eq "Sonarr, Tautulli" "$(_settings_linked_apps "$(p_settings)")"
    p_edit 'del(.radarr, .sonarr, .tautulli)'
    t_eq "" "$(_settings_linked_apps "$(p_settings)")"
    echo '{broken' > "$HOME/broken.json"
    _settings_linked_apps "$HOME/broken.json" > /dev/null 2>&1; t_eq 1 "$?"
    _settings_linked_apps "$HOME/none.json" > /dev/null 2>&1; t_eq 1 "$?"
}

# The settings a working copy is made of lose the links only while the run says so, and are given
# none then, whatever was asked for
test_auto_config_compute_takes_the_links_out_only_when_told() {
    p_running_ours standalone; p_radarr; p_linked; p_edit '.sonarr = [] | .tautulli = {} | .public.initialized = false'
    _auto_config_compute 0 0 "$(p_settings)" "$HOME/work.json"; t_eq 0 "$?"
    t_eq "${P_OLD_KEYS[0]}|" "$(p_app_keys "$HOME/work.json")|$AUTO_UNLINKED"
    SETTINGS_UNLINK_APPS=1
    _auto_config_compute 0 1 "$(p_settings)" "$HOME/work.json"; t_eq 0 "$?"
    t_eq "|Radarr" "$(p_app_keys "$HOME/work.json")|$AUTO_UNLINKED"
    t_eq "0" "${#AUTO_NOTES[@]}" "notes about links"; t_not_called '^curl '
    # Without a link there is nothing to take out
    p_edit '.radarr = []'
    _auto_config_compute 0 0 "$(p_settings)" "$HOME/work.json"; t_eq 0 "$?"
    t_eq "" "$AUTO_UNLINKED"; t_eq "$(jq -cS . "$(p_settings)")" "$(jq -cS . "$HOME/work.json")" "the settings worked out"
}

# Settings that say "set up" by the time they are worked out are those of a Seerr that has an
# administrator, whatever Seerr said when the run looked: their links stay, and none is named
test_auto_config_compute_takes_no_link_out_of_settings_that_say_set_up() {
    p_running_ours standalone; p_radarr; p_linked
    local keys="${P_OLD_KEYS[0]},${P_OLD_KEYS[1]},${P_OLD_KEYS[2]}"
    t_eq "true" "$(jq -r '.public.initialized' "$(p_settings)")"
    SETTINGS_UNLINK_APPS=1
    _auto_config_compute 0 1 "$(p_settings)" "$HOME/work.json"; t_eq 0 "$?"
    t_eq "$keys|" "$(p_app_keys "$HOME/work.json")|$AUTO_UNLINKED"
    t_eq "$(jq -cS . "$(p_settings)")" "$(jq -cS . "$HOME/work.json")" "the settings worked out"
    # No app is linked either, whatever was asked for: nothing says who set this Seerr up
    t_eq "0" "${#AUTO_NOTES[@]}" "notes about links"; t_not_called '^curl '
    # The same settings, not set up: out they go
    p_edit '.public.initialized = false'
    _auto_config_compute 0 1 "$(p_settings)" "$HOME/work.json"; t_eq 0 "$?"
    t_eq "|Radarr, Sonarr, Tautulli" "$(p_app_keys "$HOME/work.json")|$AUTO_UNLINKED"
    # And settings without a word on the setup are not set up
    p_edit 'del(.public)'
    _auto_config_compute 0 1 "$(p_settings)" "$HOME/work.json"; t_eq 0 "$?"
    t_eq "|Radarr, Sonarr, Tautulli" "$(p_app_keys "$HOME/work.json")|$AUTO_UNLINKED"
    # Settings that are made those of a new Seerr lose their links whatever they say
    p_edit '.public.initialized = true'
    SETTINGS_UNLINK_APPS=0 SETTINGS_AS_NEW=1
    _auto_config_compute 0 1 "$(p_settings)" "$HOME/work.json"; t_eq 0 "$?"
    t_eq "|Radarr, Sonarr, Tautulli|false" "$(p_app_keys "$HOME/work.json")|$AUTO_UNLINKED|$(jq -r '.public.initialized' "$HOME/work.json")"
}

# Seerr is set up while this runs: it said "not set up" when it was asked, and its settings say
# "set up" by the time they are written. The links are its administrator's by then, and stay.
test_auto_config_takes_no_link_out_of_a_seerr_that_is_set_up_by_the_time_of_the_write() {
    p_running_ours standalone; p_radarr; p_not_set_up; p_linked
    # Seerr writes its settings as it stops
    systemctl() {
        [[ "$*" != "--user stop seerr" ]] || p_edit '.public.initialized = true'
        t_systemctl "$@"
    }
    ( trap _cleanup EXIT; _action_auto_config ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    local out; out="$(t_shown < "$HOME/out")"
    t_eq "${P_OLD_KEYS[0]},${P_OLD_KEYS[1]},${P_OLD_KEYS[2]}|true" "$(p_app_keys)|$(jq -r '.public.initialized' "$(p_settings)")"
    t_eq "" "$(grep -F 'taken out' <<< "$out" || true)" "what was said of links that were taken out"
    [[ "$out" != *"The change was undone"* ]] || _t_die "the change was undone"
    # The backup of a change that took nothing out is an ordinary one
    t_eq "0" "$(grep -c '^LINKS_TAKEN_OUT=' "$(p_backups_of auto-config)/manifest")" "the mark in the manifest"
    t_eq "active" "$(t_systemctl --user is-active seerr)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    t_eq "" "$(find "$HOME/.config/seerr" -name '.seerr-work.*')"
}
