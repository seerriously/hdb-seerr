#!/bin/bash
# The health checks: each reports pass, problem, not applicable or unknown, and reads only.

# A healthy standalone install, detected
_t_start() {
    fx_ours standalone
    fake_unit seerr.service active enabled 4242 0
    fake_seerr_listens
    _detect
    CHK_MODE=0
}

# Run one check on its own and compare its state  $1 = id  $2 = state
_t_check() {
    _chk_reset
    "_chk_$1"
    t_eq "$2" "$(_chk_state "$1")" "state of $1"
}

_t_node_script() {
    printf '%s\n' '#!/bin/sh' "exit $1" > "$HOME/.fake/bin/node"
}

test_chk_store() {
    _chk_reset
    t_eq "na" "$(_chk_state app)"
    t_eq "0" "${#CHK_ID[@]}"
    _chk_add one seerr problem 1 "the detail" "the why" "the fix"
    _chk_add two proxy pass 0 "fine"
    t_eq "problem pass" "$(_chk_state one) $(_chk_state two)"
    t_eq "one|seerr|1|the detail|the why|the fix" \
        "${CHK_ID[0]}|${CHK_GROUP[0]}|${CHK_CRITICAL[0]}|${CHK_DETAIL[0]}|${CHK_WHY[0]}|${CHK_FIX[0]}"
    t_eq "two|proxy|0|fine||" \
        "${CHK_ID[1]}|${CHK_GROUP[1]}|${CHK_CRITICAL[1]}|${CHK_DETAIL[1]}|${CHK_WHY[1]}|${CHK_FIX[1]}"
    _chk_reset
    t_eq "0" "${#CHK_ID[@]}"
}

test_installed_node_bin() {
    _t_start
    t_eq "$HOME/.fake/bin/node" "$(_installed_node_bin)"
    sed -i "s|^ExecStart=.*|ExecStart=$HOME/gone/node dist/index.js|" "$HOME/.config/systemd/user/seerr.service"
    t_eq "node" "$(_installed_node_bin)"                 # the one on PATH (the fake)
    unset -f node
    # shellcheck disable=SC2329 # called by seerr.sh
    command() { [[ "${2:-}" != "node" ]] || return 1; builtin command "$@"; }
    _installed_node_bin > /dev/null
    t_eq 1 "$?"
}

test_settings_valid() {
    _t_start
    local f="$HOME/s.json" bad
    _settings_valid "$f"; t_eq 1 "$?" "missing"
    for bad in '' '[]' 'null' '{' '"text"'; do
        printf '%s' "$bad" > "$f"
        _settings_valid "$f"; t_eq 1 "$?" "[$bad]"
    done
    echo '{}' > "$f"
    _settings_valid "$f"; t_eq 0 "$?"
}

test_seerr_url() {
    _t_start
    t_eq "http://10.0.0.5:12345" "$(_seerr_url)"
    # shellcheck disable=SC2034 # read by the checks
    DET_HOST=""
    t_eq "http://127.0.0.1:12345" "$(_seerr_url)"
    # An IPv6 address is no address of a page without brackets
    DET_HOST="::1"; t_eq "http://[::1]:12345" "$(_seerr_url)"
    # shellcheck disable=SC2034 # read by the checks
    DET_HOST="[::1]"; t_eq "http://[::1]:12345" "$(_seerr_url)"
}

# The wait for Seerr and the address the user is given name an IPv6 address in the same way
test_an_ipv6_host_is_asked_and_shown_in_brackets() {
    fx_ours standalone
    sed -i 's/^HOST=.*/HOST=::1/' "$HOME/seerr/env.conf"
    fake_http "[::1]:12345/api/v1/status" 200 '{"version":"3.5.2"}'
    _wait_for_seerr 3 3; t_eq 0 "$?"
    t_contains "$(_print_ready 0 2>&1)" "http://[::1]:12345"
}

test_chk_app() {
    _t_start
    _t_check app pass
    t_eq "v3.5.2" "${CHK_DETAIL[0]}"
    LATEST_RELEASE_TAG=v3.5.2; _t_check app pass; t_eq "v3.5.2 (latest)" "${CHK_DETAIL[0]}"
    LATEST_RELEASE_TAG=v3.6.0; _t_check app pass; t_eq "v3.5.2 (latest is v3.6.0)" "${CHK_DETAIL[0]}"
    # shellcheck disable=SC2034 # read by the checks
    LATEST_RELEASE_TAG="" DET_VERSION=""; _t_check app pass; t_eq "unknown" "${CHK_DETAIL[0]}"
    # A build that was cut off can have made its "dist" already
    : > "$HOME/seerr/.seerr-build-unfinished"
    _t_check app problem
    t_contains "${CHK_DETAIL[0]}" "not finished"
    t_contains "${CHK_FIX[0]}" 'run "Reinstall / Update"'
    t_eq 1 "${CHK_CRITICAL[0]}"
    rm "$HOME/seerr/.seerr-build-unfinished"
    rm -r "$HOME/seerr/dist"
    _t_check app problem
    t_eq 'run "Install Seerr"' "${CHK_FIX[0]}"
    t_eq 1 "${CHK_CRITICAL[0]}"
}

test_chk_data_home() {
    _t_start
    _t_check data_home pass
    t_eq 0 "${CHK_CRITICAL[0]}"
    DET_DATA_KIND=none; _t_check data_home pass
    DET_DATA_KIND=legacy; _t_check data_home problem
    t_eq 'run "Reinstall / Update"' "${CHK_FIX[0]}"
    DET_DATA_KIND=home DET_LEGACY_HAS_DATA=1; _t_check data_home problem
    t_eq 'run "Reinstall / Update"' "${CHK_FIX[0]}"
}

test_chk_data_home_unreadable() {
    _t_start
    # shellcheck disable=SC2034 # read by the checks
    DET_UNREADABLE="$HOME/seerr/config" DET_DATA_KIND=other
    _t_check data_home problem
    t_eq "make $HOME/seerr/config readable, then run this script again" "${CHK_FIX[0]}"
    t_eq 0 "${CHK_CRITICAL[0]}"
}

test_chk_data_home_linked() {
    _t_start
    # shellcheck disable=SC2034 # read by the checks
    DET_DATA_KIND=linked DET_LEGACY_HAS_DATA=1
    _t_check data_home problem
    t_eq "stop Seerr, remove the link and move the real folder to ~/.config/seerr, then run this script again before starting Seerr" "${CHK_FIX[0]}"
}

test_chk_data_home_other() {
    _t_start
    # shellcheck disable=SC2034 # read by the checks
    DET_DATA_KIND=other DET_DATA_DIR="$HOME/elsewhere"
    _t_check data_home problem
    # The folder is named by CONFIG_DIRECTORY, which can be set in either of two files
    t_eq "this script does not manage that folder, and works only with data in $HOME/.config/seerr. CONFIG_DIRECTORY names the folder: see $HOME/seerr/env.conf and the Environment= lines of $HOME/.config/systemd/user/seerr.service" "${CHK_FIX[0]}"
}

# --- A fix names no action that would refuse -----------------------------------
# "Reinstall / Update" refuses a data folder that this script does not manage, and an env.conf it
# cannot edit. A fix that names that action then names first what has to be put right.
T_DATA_FIRST='see the fix for "Data folder" first, as "Reinstall / Update" refuses this data folder the way it is. Then run "Reinstall / Update"'
test_a_fix_names_the_data_folder_first_where_the_update_refuses_it() {
    _t_start
    t_eq 'run "Reinstall / Update"' "$(_chk_fix_update)"
    t_eq 'run "Reinstall / Update", which builds it again' "$(_chk_fix_update ", which builds it again")"
    local kind
    for kind in other linked unreadable; do
        _detect
        # shellcheck disable=SC2034 # read by the checks
        case "$kind" in
            other) DET_DATA_KIND=other DET_DATA_DIR="$HOME/elsewhere" ;;
            linked) DET_DATA_KIND=linked ;;
            unreadable) DET_UNREADABLE="$HOME/.config/seerr" ;;
        esac
        t_eq "$T_DATA_FIRST" "$(_chk_fix_update)" "$kind"
        t_eq "$T_DATA_FIRST, which builds it again" "$(_chk_fix_update ", which builds it again")" "$kind"
    done
}
test_a_fix_names_env_conf_first_where_the_update_cannot_edit_it() {
    _t_start
    printf 'PORT=12345 \\\n' >> "$HOME/seerr/env.conf"
    t_eq "first make $HOME/seerr/env.conf a file that can be edited (readable, and with no line that ends in a backslash), as \"Reinstall / Update\" refuses it otherwise. Then run \"Reinstall / Update\"" "$(_chk_fix_update)"
}
# The checks whose fix is that action say so
test_the_checks_name_what_the_update_needs_first() {
    _t_start
    # shellcheck disable=SC2034 # read by the checks
    DET_DATA_KIND=other DET_DATA_DIR="$HOME/elsewhere"
    _t_node_script 1; _t_check sqlite problem; t_eq "$T_DATA_FIRST" "${CHK_FIX[0]}"
    echo '{"engines":{"node":"^99.0.0"}}' > "$HOME/seerr/package.json"
    printf '%s\n' '#!/bin/sh' 'echo v22.24.0' > "$HOME/.fake/bin/node"
    _t_check node problem; t_eq "$T_DATA_FIRST" "${CHK_FIX[0]}"
    rm "$HOME/seerr/env.conf"; _t_check env_conf problem; t_eq "$T_DATA_FIRST" "${CHK_FIX[0]}"
    fake_unit seerr.service inactive enabled 4242 0; _t_check service problem
    t_eq "start Seerr: systemctl --user start seerr. If Seerr does not stay up, read ~/.logs/seerr-runtime.log. If that does not explain it, $T_DATA_FIRST" "${CHK_FIX[0]}"
    rm "$HOME/.config/systemd/user/seerr.service"; _t_check service problem
    t_eq "$T_DATA_FIRST, which writes seerr.service and starts Seerr" "${CHK_FIX[0]}"
}
# "Configure Subpath Proxy" refuses the same, and an install that is not built or whose build was not
# finished: the fix of the proxy's checks names what comes first there
test_the_fix_of_the_proxy_names_what_configure_subpath_proxy_needs_first() {
    _t_start
    t_eq 'run "Configure Subpath Proxy"' "$(_chk_fix_proxy)"
    : > "$BUILD_FLAG"
    t_eq 'run "Reinstall / Update", which builds the app again and writes the proxy anew' "$(_chk_fix_proxy)"
    rm "$BUILD_FLAG"; mv "$HOME/seerr/dist" "$HOME/seerr/dist.away"
    t_eq 'see the fix for "App" first, as "Configure Subpath Proxy" needs a Seerr that is built. Then run "Configure Subpath Proxy"' "$(_chk_fix_proxy)"
    mv "$HOME/seerr/dist.away" "$HOME/seerr/dist"
    mkdir -p "$HOME/.install"; echo 'OMBIPORT=80' > "$HOME/.install/.ombi.lock"
    t_eq 'see the fix for "Ombi route" first, as "Configure Subpath Proxy" refuses a route with such a port. Then run "Configure Subpath Proxy"' "$(_chk_fix_proxy)"
    echo 'OMBIPORT=5054' > "$HOME/.install/.ombi.lock"
    t_eq 'run "Configure Subpath Proxy"' "$(_chk_fix_proxy)"
    printf 'PORT=12345 \\\n' >> "$HOME/seerr/env.conf"
    t_eq "first make $HOME/seerr/env.conf a file that can be edited (readable, and with no line that ends in a backslash), as \"Configure Subpath Proxy\" refuses it otherwise. Then run \"Configure Subpath Proxy\"" "$(_chk_fix_proxy)"
    # shellcheck disable=SC2034 # read by the checks
    DET_DATA_KIND=linked
    t_eq 'see the fix for "Data folder" first, as "Configure Subpath Proxy" refuses this data folder the way it is. Then run "Configure Subpath Proxy"' "$(_chk_fix_proxy)"
}

test_chk_settings() {
    _t_start
    _t_check settings pass
    t_eq 1 "${CHK_CRITICAL[0]}"
    _backup_create update settings > /dev/null || _t_die "no backup"
    rm "$HOME/.config/seerr/settings.json"
    _t_check settings problem                              # there is a database, so it was set up
    t_eq 'run "Restore Backup"' "${CHK_FIX[0]}"
    rm "$HOME/.config/seerr/db/db.sqlite3"
    _t_check settings na
}

# "Restore Backup" is not in the menu without a backup, so the fix names what works without one
test_chk_settings_fix_without_a_backup() {
    _t_start
    local file="$HOME/.config/seerr/settings.json"
    echo '{broken' > "$file"
    _t_check settings problem
    # The cheapest thing that works: the file to repair, with its full path
    t_eq "there is no backup to restore: repair $file by hand" "${CHK_FIX[0]}"
    # A valid settings.old.json can take its place. No app to link was found, so the menu has no
    # "Auto-Configure Apps Now": the update offers the file too, and is always there.
    echo '{"main":{}}' > "$HOME/.config/seerr/settings.old.json"
    _t_check settings problem
    t_eq 'there is no backup to restore: run "Reinstall / Update", which offers to use settings.old.json in place of settings.json' "${CHK_FIX[0]}"
    echo '{broken' > "$HOME/.config/seerr/settings.old.json"
    _t_check settings problem
    t_eq "there is no backup to restore: repair $file by hand" "${CHK_FIX[0]}"
    rm "$file" "$HOME/.config/seerr/settings.old.json"
    _t_check settings problem
    t_eq 'there is no backup to restore: restart Seerr (systemctl --user restart seerr), which writes a new settings.json, then set Seerr up again in the browser' "${CHK_FIX[0]}"
    (
        # shellcheck disable=SC2329 # called by seerr.sh
        _path_state() { return 2; }
        _t_check settings problem
        t_eq "there is no backup to restore: make $file readable, then open Status / Help again" "${CHK_FIX[0]}"
    ) || exit 1
    # A backup that holds the broken file is none to restore for it
    echo '{broken' > "$file"; _detect; _backup_create update settings > /dev/null || _t_die "no backup"
    _t_check settings problem
    t_eq "no backup that can be restored holds valid settings: repair $file by hand" "${CHK_FIX[0]}"
    # With a backup of settings that are valid, the fix is to restore it
    echo '{"main":{}}' > "$file"; _backup_create update settings > /dev/null || _t_die "no backup"; echo '{broken' > "$file"
    _t_check settings problem
    t_eq 'run "Restore Backup"' "${CHK_FIX[0]}"
}

# The fix names "Auto-Configure Apps Now", which needs no build, only while the menu lists it and the
# action takes this install. Otherwise it names the update, which the menu always lists.
test_chk_settings_fix_names_auto_configure_only_when_the_menu_lists_it() {
    _t_start
    local file="$HOME/.config/seerr/settings.json" ledger="$HOME/.config/seerr/install.conf"
    local auto='there is no backup to restore: run "Auto-Configure Apps Now", which needs no build and offers to use settings.old.json in place of settings.json'
    local update='there is no backup to restore: run "Reinstall / Update", which offers to use settings.old.json in place of settings.json'
    cp "$file" "$HOME/.config/seerr/settings.old.json"; echo '{broken' > "$file"
    # shellcheck disable=SC2329 # called by seerr.sh
    _detect_installed_apps_label() { echo "Radarr"; }
    # An app was found, but the option to link the apps is recorded as off
    t_eq 1 "$(grep -c '^AUTO_CONFIG_APPS=0$' "$ledger")"
    _t_check settings problem; t_eq "$update" "${CHK_FIX[0]}"
    sed -i 's/^AUTO_CONFIG_APPS=0$/AUTO_CONFIG_APPS=1/' "$ledger"
    # Whether Seerr is set up cannot be told from settings that are not valid: the apps wait, and
    # the menu does not list the action until Seerr itself says that it is
    _t_check settings problem; t_eq "$update" "${CHK_FIX[0]}"
    fake_http /api/v1/settings/public 200 '{"initialized":true,"mediaServerType":1}'
    _t_check settings problem; t_eq "$auto" "${CHK_FIX[0]}"
    # Nothing recorded: the option starts as on
    sed -i '/^AUTO_CONFIG_APPS=/d' "$ledger"
    _t_check settings problem; t_eq "$auto" "${CHK_FIX[0]}"
    # Not built
    mv "$HOME/seerr/dist" "$HOME/seerr/dist.away"
    _t_check settings problem; t_eq "$update" "${CHK_FIX[0]}"
    mv "$HOME/seerr/dist.away" "$HOME/seerr/dist"
    # No app found
    # shellcheck disable=SC2329 # called by seerr.sh
    _detect_installed_apps_label() { :; }
    _t_check settings problem; t_eq "$update" "${CHK_FIX[0]}"
}

# Linking the apps refuses data in the app folder under a record that says "behind the proxy"
test_chk_settings_fix_does_not_name_auto_configure_where_it_refuses() {
    # Seerr runs and is the program on its port: only then is its word that it is set up taken
    fx_base; fake_unit seerr.service active enabled 4242 0; fake_proc_env 4242 PORT=2725; fake_seerr_listens
    printf 'USE_OMBI_PROXY=1\nPROXY_PORT=5054\n' > "$HOME/.config/seerr/install.conf"
    # shellcheck disable=SC2329 # called by seerr.sh
    _detect_installed_apps_label() { echo "Radarr"; }
    _detect; t_eq "legacy 1" "$DET_DATA_KIND $DET_MODE"
    local file="$HOME/seerr/config/settings.json"
    cp "$file" "$HOME/seerr/config/settings.old.json"; echo '{broken' > "$file"
    fake_http /api/v1/settings/public 200 '{"initialized":true,"mediaServerType":1}'
    _t_check settings problem
    t_eq "a backup cannot be restored while Seerr keeps its data in $HOME/seerr/config: run \"Reinstall / Update\", which offers to use settings.old.json in place of settings.json" "${CHK_FIX[0]}"
    # Recorded as standalone, the action takes it
    printf 'USE_OMBI_PROXY=0\n' > "$HOME/.config/seerr/install.conf"; _detect
    _t_check settings problem
    t_contains "${CHK_FIX[0]}" 'run "Auto-Configure Apps Now", which needs no build'
}

# Every action refuses a data folder that is linked, kept elsewhere or cannot be read. So the fix for
# its settings and its database names no action: it points to the fix of the data folder first, and
# to what can be done by hand.
test_chk_fix_names_no_action_for_a_data_folder_this_script_does_not_manage() {
    _t_start; fake_unit seerr.service inactive enabled
    local dir="$HOME/.config/seerr" kind
    local first='see the fix for "Data folder" first, as no action of this script changes this data folder the way it is; otherwise '
    # A backup that would be the fix anywhere else, and an app to link
    _backup_create update full > /dev/null || _t_die "no full backup"
    # shellcheck disable=SC2329 # called by seerr.sh
    _detect_installed_apps_label() { echo "Radarr"; }
    sed -i '/^AUTO_CONFIG_APPS=/d' "$dir/install.conf"
    cp "$dir/settings.json" "$dir/settings.old.json"; echo '{broken' > "$dir/settings.json"; rm "$dir/db/db.sqlite3"
    _t_check settings problem; t_eq 'run "Restore Backup"' "${CHK_FIX[0]}"
    for kind in linked other unreadable; do
        _detect
        # shellcheck disable=SC2034 # read by the checks
        [[ "$kind" == "unreadable" ]] || DET_DATA_KIND="$kind"
        # shellcheck disable=SC2034 # read by the checks
        [[ "$kind" != "unreadable" ]] || DET_UNREADABLE="$dir"
        _t_check settings problem
        t_eq "${first}repair $dir/settings.json by hand" "${CHK_FIX[0]}" "settings, $kind"
        _t_check database problem
        t_eq "${first}restart Seerr (systemctl --user restart seerr), which makes a new, empty database" "${CHK_FIX[0]}" "database, $kind"
    done
}

# Data that Seerr was not using is offered by Restore Backup only when the backup says it holds some
test_chk_fix_counts_unused_data_only_when_the_backup_says_it_holds_some() {
    _t_start; fake_unit seerr.service inactive enabled
    rm "$HOME/.config/seerr/db/db.sqlite3"; _t_fx_data "$HOME/seerr/config" unused; _detect
    t_eq "home 1" "$DET_DATA_KIND $DET_LEGACY_HAS_DATA"
    _backup_create update full > /dev/null || _t_die "no full backup"
    t_eq "config-home 1" "$(_manifest_get "$BACKUP_DIR" DATA_IN_USE) $(_manifest_get "$BACKUP_DIR" HAS_UNUSED_DATA)"
    t_file "$BACKUP_DIR/app-config/db/db.sqlite3"; t_nofile "$BACKUP_DIR/config-home/db/db.sqlite3"
    _t_check database problem
    t_eq 'run "Restore Backup"' "${CHK_FIX[0]}"
    sed -i 's/^HAS_UNUSED_DATA=1$/HAS_UNUSED_DATA=0/' "$BACKUP_DIR/manifest"
    _t_check database problem
    t_eq "no backup that can be restored holds a database: restart Seerr (systemctl --user restart seerr), which makes a new, empty database" "${CHK_FIX[0]}"
}

# "Restore Backup" is named only where it would help: it has to accept this install, and a backup that
# is complete has to hold what is missing
test_chk_fix_names_restore_backup_only_where_it_helps() {
    _t_start
    local db="$HOME/.config/seerr/db/db.sqlite3" fresh="restart Seerr (systemctl --user restart seerr), which makes a new, empty database"
    # A lost database, and the only backup holds settings alone
    _backup_create update settings > /dev/null || _t_die "no backup"
    rm "$db"
    _t_check database problem
    t_eq "no backup that can be restored holds a database: $fresh" "${CHK_FIX[0]}"
    # A backup that has one
    echo data > "$db"; fake_unit seerr.service inactive enabled
    _backup_create update full > /dev/null || _t_die "no full backup"
    local full="$BACKUP_DIR"
    rm "$db"
    _t_check database problem; t_eq 'run "Restore Backup"' "${CHK_FIX[0]}"
    # A backup that lost a file cannot be restored, so it does not count
    rm "$full/config-home/settings.json"
    _t_check database problem
    t_eq "no backup that can be restored holds a database: $fresh" "${CHK_FIX[0]}"
}

# Restore Backup refuses an install that keeps its data in the app folder, so it is not the fix there
test_chk_fix_does_not_name_restore_backup_for_data_in_the_app_folder() {
    fx_base; fake_unit seerr.service inactive enabled; _detect; CHK_MODE=0
    t_eq "legacy" "$DET_DATA_KIND"
    _backup_create update full > /dev/null || _t_die "no full backup"
    local file="$HOME/seerr/config/settings.json" db="$HOME/seerr/config/db/db.sqlite3"
    echo '{broken' > "$file"
    _t_check settings problem
    t_eq "a backup cannot be restored while Seerr keeps its data in $HOME/seerr/config: repair $file by hand" "${CHK_FIX[0]}"
    rm "$db"
    _t_check database problem
    t_eq "a backup cannot be restored while Seerr keeps its data in $HOME/seerr/config: restart Seerr (systemctl --user restart seerr), which makes a new, empty database" "${CHK_FIX[0]}"
}

test_chk_database_fix_without_a_backup() {
    _t_start
    local file="$HOME/.config/seerr/db/db.sqlite3"
    : > "$file"
    _t_check database problem
    t_eq "there is no backup to restore: move $file out of the way, then restart Seerr (systemctl --user restart seerr), which makes a new, empty database" "${CHK_FIX[0]}"
    rm "$file"
    _t_check database problem
    t_eq 'there is no backup to restore: restart Seerr (systemctl --user restart seerr), which makes a new, empty database' "${CHK_FIX[0]}"
    # shellcheck disable=SC2329 # called by seerr.sh
    _path_state() { return 2; }
    _t_check database problem
    t_eq "there is no backup to restore: make $file readable, then open Status / Help again" "${CHK_FIX[0]}"
}

test_chk_settings_rejects_empty_and_non_object() {
    fx_ours standalone; _detect; CHK_MODE=0
    : > "$HOME/.config/seerr/settings.json"; _chk_reset; _chk_settings; t_eq "problem" "$(_chk_state settings)"
    echo '[]' > "$HOME/.config/seerr/settings.json"; _chk_reset; _chk_settings; t_eq "problem" "$(_chk_state settings)"
    echo '{"a":1}' > "$HOME/.config/seerr/settings.json"; _chk_reset; _chk_settings; t_eq "pass" "$(_chk_state settings)"
}

test_chk_settings_never_shows_its_contents() {
    _t_start
    echo '["SEERRKEY"]' > "$HOME/.config/seerr/settings.json"
    _t_check settings problem
    [[ "${CHK_DETAIL[0]}${CHK_WHY[0]}${CHK_FIX[0]}" != *SEERRKEY* ]] || _t_die "the key is shown"
}

test_chk_unreadable_data_is_not_reported_as_absent() {
    _t_start
    # shellcheck disable=SC2329 # called by seerr.sh
    _path_state() { return 2; }
    _t_check settings problem
    t_contains "${CHK_DETAIL[0]}" "cannot be read"
    _t_check database problem
    t_contains "${CHK_DETAIL[0]}" "cannot be read"
}

test_chk_database() {
    _t_start
    _t_check database pass
    t_eq 1 "${CHK_CRITICAL[0]}"
    # A backup with the database in it, for which Seerr is stopped
    fake_unit seerr.service inactive enabled; _detect
    _backup_create update full > /dev/null || _t_die "no backup"
    : > "$HOME/.config/seerr/db/db.sqlite3"
    _t_check database problem
    t_eq 'run "Restore Backup"' "${CHK_FIX[0]}"
    rm "$HOME/.config/seerr/db/db.sqlite3"
    _t_check database problem
}

test_chk_database_na_for_postgres() {
    fx_ours standalone; echo 'DB_TYPE=postgres' >> "$HOME/seerr/env.conf"; rm "$HOME/.config/seerr/db/db.sqlite3"
    _detect; CHK_MODE=0; _chk_reset; _chk_database; t_eq "na" "$(_chk_state database)"
}

# A folder the unit names in a way that cannot be read is not stood in for by ~/.config/seerr
test_chk_data_checks_are_unknown_when_the_data_folder_cannot_be_read() {
    _t_start
    # shellcheck disable=SC2034 # read by the checks
    DET_DATA_KIND=other DET_DATA_DIR=""
    local id
    for id in settings database trust_proxy no_proxy_leftover; do
        _t_check "$id" unknown
        t_eq "the data folder could not be read" "${CHK_DETAIL[0]}" "$id"
    done
    : > "$HOME/.config/systemd/user/seerr-proxy.service"
    _t_check no_proxy_leftover problem
}

test_chk_proxy_settings_are_read_in_the_folder_in_use() {
    fx_base_after_proxy
    printf '%s\n' PORT=2725 > "$HOME/seerr/env.conf"
    _detect; t_eq legacy "$DET_DATA_KIND"
    local used="$HOME/seerr/config/settings.json" other="$HOME/.config/seerr/settings.json"
    local proxied='{"network":{"trustProxy":true},"main":{"applicationUrl":"https://host.test/someone/ombi"}}'
    printf '%s' "$proxied" > "$used"
    echo '{}' > "$other"
    _t_check trust_proxy pass
    _t_check no_proxy_leftover problem
    echo '{}' > "$used"
    printf '%s' "$proxied" > "$other"
    _t_check trust_proxy problem
    _t_check no_proxy_leftover pass
}

# A running, set-up install made by the base script: its data is inside the app folder
test_healthy_base_install_has_no_critical_problem() {
    fx_base; fake_unit seerr.service active enabled 4242 0; _detect
    t_eq legacy "$DET_DATA_KIND"
    _run_checks 0 quick
    t_eq "pass pass" "$(_chk_state settings) $(_chk_state database)"
    _checks_critical_ok; t_eq 0 "$?"
}

test_healthy_install_with_data_elsewhere_has_no_critical_problem() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0
    mv "$HOME/.config/seerr" "$HOME/elsewhere"
    printf '%s\n' PORT=12345 "CONFIG_DIRECTORY=$HOME/elsewhere" HOST=10.0.0.5 > "$HOME/seerr/env.conf"
    _detect; t_eq other "$DET_DATA_KIND"
    _run_checks 0 quick
    t_eq "pass pass" "$(_chk_state settings) $(_chk_state database)"
    _checks_critical_ok; t_eq 0 "$?"
}

# The folder in use is the one examined, whatever else holds a copy
test_chk_settings_and_database_in_the_folder_in_use() {
    fx_base_after_proxy
    printf '%s\n' PORT=2725 > "$HOME/seerr/env.conf"
    _detect; t_eq legacy "$DET_DATA_KIND"
    _t_check database pass
    rm "$HOME/seerr/config/db/db.sqlite3"
    _t_check database problem
    rm "$HOME/seerr/config/settings.json"
    _t_check settings na
}

test_chk_settings_missing_with_postgres_is_a_problem() {
    _t_start
    echo 'DB_TYPE=postgres' >> "$HOME/seerr/env.conf"
    rm "$HOME/.config/seerr/settings.json" "$HOME/.config/seerr/db/db.sqlite3"
    _t_check settings problem
    t_eq "missing" "${CHK_DETAIL[0]}"
}

test_chk_env_conf() {
    _t_start
    _t_check env_conf pass
    t_eq 0 "${CHK_CRITICAL[0]}"
    local bad
    for bad in "PORT=abc" "CONFIG_DIRECTORY=$HOME/seerr/config"; do
        printf '%s\n' PORT=12345 "CONFIG_DIRECTORY=$HOME/.config/seerr" HOST=10.0.0.5 "$bad" > "$HOME/seerr/env.conf"
        _t_check env_conf problem
        t_eq 'run "Reinstall / Update"' "${CHK_FIX[0]}"
    done
    rm "$HOME/seerr/env.conf"
    _t_check env_conf problem
}

test_chk_env_conf_proxy_mode_needs_loopback() {
    _t_start
    CHK_MODE=1
    _t_check env_conf problem                             # HOST=10.0.0.5
    t_eq 'run "Reinstall / Update"' "${CHK_FIX[0]}"
    printf '%s\n' PORT=12345 "CONFIG_DIRECTORY=$HOME/.config/seerr/" HOST=127.0.0.1 > "$HOME/seerr/env.conf"
    _t_check env_conf pass
    printf '%s\n' PORT=12345 "CONFIG_DIRECTORY=$HOME/.config/seerr" > "$HOME/seerr/env.conf"
    _t_check env_conf problem
}

# Behind the proxy, HOST has to be the one address the proxy connects to: 127.0.0.1 unless the
# proxy's unit names another. Every interface is never that address.
test_chk_env_conf_behind_the_proxy_agrees_with_the_address_the_proxy_connects_to() {
    _t_proxy
    local unit="$HOME/.config/systemd/user/seerr-proxy.service"
    _t_host() {
        printf '%s\n' PORT=12345 "CONFIG_DIRECTORY=$HOME/.config/seerr" > "$HOME/seerr/env.conf"
        [[ "$1" == "none" ]] || printf 'HOST=%s\n' "$1" >> "$HOME/seerr/env.conf"
    }
    # The unit names no address: the proxy connects to 127.0.0.1
    _t_host 127.0.0.1; _t_check env_conf pass; t_eq "port 12345 on 127.0.0.1" "${CHK_DETAIL[0]}"
    local bad
    for bad in 10.0.0.5 none 0.0.0.0 '::'; do
        _t_host "$bad"; _t_check env_conf problem
        t_eq "HOST is not 127.0.0.1, which the subpath proxy needs" "${CHK_DETAIL[0]}" "HOST [$bad]"
    done
    # The unit names the subnet address
    sed -i 's|^Environment=BASE_PATH=.*|&\nEnvironment=TARGET_HOST=10.0.0.5\nEnvironment=LISTEN_HOST=10.0.0.5|' "$unit"
    _t_host 10.0.0.5; _t_check env_conf pass; t_eq "port 12345 on 10.0.0.5" "${CHK_DETAIL[0]}"
    for bad in 127.0.0.1 10.0.0.6 none 0.0.0.0 '::'; do
        _t_host "$bad"; _t_check env_conf problem
        t_eq "HOST is not 10.0.0.5, which the subpath proxy needs" "${CHK_DETAIL[0]}" "HOST [$bad]"
        t_eq 'run "Reinstall / Update"' "${CHK_FIX[0]}"
    done
    # A unit that names every interface is not agreed with: the proxy itself connects to 127.0.0.1 then
    for bad in 0.0.0.0 '::' '[::]' '*'; do
        sed -i "s|^Environment=TARGET_HOST=.*|Environment=TARGET_HOST=$bad|" "$unit"
        _t_host "$bad"; _t_check env_conf problem
        t_eq "HOST is not 127.0.0.1, which the subpath proxy needs" "${CHK_DETAIL[0]}" "both [$bad]"
        _t_host 127.0.0.1; _t_check env_conf pass
    done
    # Standalone, none of this is asked
    CHK_MODE=0; _t_host 10.0.0.9; _t_check env_conf pass; _t_host none; _t_check env_conf pass
}

test_chk_env_conf_missing_host_is_fine_standalone() {
    fx_base; _detect
    printf '%s\n' PORT=2725 "CONFIG_DIRECTORY=$HOME/.config/seerr" > "$HOME/seerr/env.conf"
    _detect; CHK_MODE=0; _chk_reset; _chk_env_conf
    t_eq "pass" "$(_chk_state env_conf)"; t_contains "${CHK_DETAIL[0]}" "every interface"
}

test_chk_service() {
    _t_start
    _t_check service pass
    t_eq 1 "${CHK_CRITICAL[0]}"
    local state
    # A Seerr that is merely stopped is started first: only where that does not help is the log
    # read, and only then is Seerr built again
    local then='If Seerr does not stay up, read ~/.logs/seerr-runtime.log. If that does not explain it, run "Reinstall / Update"'
    fake_unit seerr.service inactive enabled 4242 0
    _t_check service problem
    t_eq "seerr.service is not running" "${CHK_DETAIL[0]}"
    t_eq "start Seerr: systemctl --user start seerr. $then" "${CHK_FIX[0]}"
    # One that failed at every start is no longer started by systemd, and is refused a start by hand
    # as well until its count of starts is put back: the log comes first, and the command does both
    fake_unit seerr.service failed enabled 0 5
    _t_check service problem
    t_eq "seerr.service has failed, and systemd no longer starts it again" "${CHK_DETAIL[0]}"
    t_eq "read ~/.logs/seerr-runtime.log, which says why Seerr stops. To start it again: systemctl --user reset-failed seerr && systemctl --user start seerr. If that does not explain it, run \"Reinstall / Update\"" "${CHK_FIX[0]}"
    # One that is not enabled does not start again after a reboot, whether it runs now or not
    for state in "active disabled" "inactive disabled"; do
        # shellcheck disable=SC2086 # two words on purpose
        fake_unit seerr.service $state 4242 0
        _t_check service problem
        t_eq "enable and start Seerr: systemctl --user enable --now seerr. $then" "${CHK_FIX[0]}" "$state"
    done
    fake_unit seerr.service active enabled 4242 2
    _t_check service pass
    rm "$HOME/.config/systemd/user/seerr.service"
    _t_check service problem
    t_eq 'run "Reinstall / Update", which writes seerr.service and starts Seerr' "${CHK_FIX[0]}"
}

test_chk_service_detects_restart_loop() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 5; fake_unit_active_for seerr 60
    _detect; CHK_MODE=0; _chk_reset; _chk_service
    t_eq "problem" "$(_chk_state service)"; t_contains "${CHK_FIX[0]}" "seerr-runtime.log"
}

# systemd counts restarts for as long as the unit stays loaded, so the count alone says nothing about
# now: three crashes spread over weeks are no restart loop
test_chk_service_passes_once_seerr_has_stayed_up() {
    _t_start; fake_unit seerr.service active enabled 4242 3
    fake_clock                                             # the limit of 300 seconds is tested to the second
    fake_unit_active_for seerr 600
    _t_check service pass
    t_eq "enabled and running, restarted 3 times since it was started" "${CHK_DETAIL[0]}"
    fake_unit_active_for seerr 300
    _t_check service pass
    fake_unit_active_for seerr 299
    _t_check service problem
    fake_unit_active_for seerr 60
    _t_check service problem
    t_eq "seerr.service keeps restarting (3 restarts)" "${CHK_DETAIL[0]}"
    t_eq 1 "${CHK_CRITICAL[0]}"
    # Fewer than three restarts are not looked at
    fake_unit seerr.service active enabled 4242 2
    _t_check service pass
    t_eq "enabled and running" "${CHK_DETAIL[0]}"
}

# A time that cannot be read is never a critical problem
test_chk_service_passes_when_the_running_time_cannot_be_read() {
    _t_start; fake_unit seerr.service active enabled 4242 7
    local stamp detail="enabled and running, restarted 7 times since it was started (how long it has been running could not be read)"
    for stamp in "" "n/a" "Tue 2026-13-45 99:99:99 UTC"; do
        fake_unit_since seerr "$stamp"
        _t_check service pass
        t_eq "$detail" "${CHK_DETAIL[0]}" "for [$stamp]"
    done
    # A time that is still to come: the clock was set back
    fake_unit_active_for seerr -3600
    _t_check service pass
    t_eq "$detail" "${CHK_DETAIL[0]}"
    fake_unit_active_for seerr 60
    # shellcheck disable=SC2329 # called by seerr.sh
    systemctl() { [[ "$*" != *ActiveEnterTimestamp* ]] || return 1; t_systemctl "$@"; }
    _t_check service pass
    t_eq "$detail" "${CHK_DETAIL[0]}"
}

# systemd prints the time in the time zone of whoever asks
test_chk_service_reads_the_running_time_in_any_time_zone() {
    local zone
    for zone in Asia/Tokyo America/Los_Angeles; do
        export TZ="$zone"
        fx_ours standalone; fake_unit seerr.service active enabled 4242 3; _detect; CHK_MODE=0
        fake_unit_active_for seerr 60
        _t_check service problem
        fake_unit_active_for seerr 600
        _t_check service pass
    done
}

test_chk_answers() {
    _t_start
    _t_check answers problem
    t_eq 'wait a minute, then read ~/.logs/seerr-runtime.log' "${CHK_FIX[0]}"
    t_eq 1 "${CHK_CRITICAL[0]}"
    fake_http /api/v1/status 401 ''
    _t_check answers pass                                  # any answer proves it listens
    t_called '^curl .*--max-time 5 .*http://10.0.0.5:12345/api/v1/status'
}

# While Seerr is down another account of the host can listen on its port. ss names no process for
# such a listener. What answers there is not Seerr: the row says whose the port is and what moves
# Seerr off it, and that program is asked nothing.
test_chk_answers_names_a_port_that_another_account_holds() {
    _t_start
    fake_unit seerr.service inactive enabled; fake_http /api/v1/status 200 '{"version":"3.5.2"}'
    fake_listen 12345 - 1 10.0.0.5
    _t_check answers problem
    t_eq "port 12345 is held by a program of another account" "${CHK_DETAIL[0]}"
    t_eq "Another account's program answers where Seerr is expected, so Seerr cannot listen there and nobody reaches it." "${CHK_WHY[0]}"
    t_eq 'run "Reinstall / Update", which moves Seerr to a port that is free' "${CHK_FIX[0]}"
    t_eq 1 "${CHK_CRITICAL[0]}"; t_not_called '^curl '
    # On every address, where a request to Seerr arrives as well
    fake_listen_none; fake_listen 12345 - 1 '*'
    _t_check answers problem; t_contains "${CHK_DETAIL[0]}" "another account"
}
# A listener of another account that takes nothing from Seerr is no problem: one at another address,
# and one beside this account's own listener, as on IPv6 alone
test_chk_answers_goes_by_what_a_request_to_seerr_reaches() {
    _t_start
    fake_http /api/v1/status 200 '{"version":"3.5.2"}'
    fake_listen 12345 - 1 10.0.0.6
    _t_check answers pass
    # Seerr's own listener is in the kernel's lists as well, and is the nearest one there
    fake_listen 12345 node 4242 10.0.0.5; fake_listen 12345 - 1 '[::]'
    _t_check answers pass
    t_called '^curl .*http://10.0.0.5:12345/api/v1/status'
}
# Such a listener is named, as a note and not as a problem: it listens on Seerr's port at another
# address. That is one on another address, and one on every IPv6 address that takes no IPv4
# connection, which ss writes as [::]. Seerr can listen beside it, so the row does not say that it
# cannot, and Seerr is asked.
test_chk_answers_notes_a_listener_of_another_account_at_another_address() {
    local address note=" (a program of another account listens on port 12345 at another address)"
    _t_start
    fake_unit seerr.service inactive enabled
    for address in '[::]' 10.0.0.6 '[::1]'; do
        fake_listen_none; fake_listen 12345 - 1 "$address"; : > "$HOME/.fake/calls"
        _t_check answers problem
        t_eq "no answer at http://10.0.0.5:12345/api/v1/status$note" "${CHK_DETAIL[0]}" "$address"
        t_eq "Seerr is not reachable, so nobody can use it." "${CHK_WHY[0]}"
        t_eq 'wait a minute, then read ~/.logs/seerr-runtime.log' "${CHK_FIX[0]}"
        t_called '^curl .*http://10.0.0.5:12345/api/v1/status'
    done
    # A Seerr that answers is a pass, with the note
    fake_unit seerr.service active enabled 4242 0; fake_http /api/v1/status 200 '{"version":"3.5.2"}'
    _t_check answers pass; t_eq "http://10.0.0.5:12345/api/v1/status$note" "${CHK_DETAIL[0]}"
    # One on every address that takes IPv4 connections holds the port: no note, the problem
    fake_listen_none; fake_listen 12345 - 1 '*'
    _t_check answers problem; t_eq "port 12345 is held by a program of another account" "${CHK_DETAIL[0]}"
    # No listener of another account: no note
    fake_listen_none
    _t_check answers pass; t_eq "http://10.0.0.5:12345/api/v1/status" "${CHK_DETAIL[0]}"
}
# Where Seerr is not asked at one IPv4 address, every listener on its port counts, and which of
# them a request reaches is not known: the row then says what is known
test_chk_answers_says_what_is_known_where_seerr_is_asked_at_no_one_address() {
    _t_start
    fake_unit seerr.service inactive enabled; fake_http /api/v1/status 200 '{"version":"3.5.2"}'
    # shellcheck disable=SC2034 # read by the checks
    DET_HOST=0.0.0.0
    fake_listen 12345 - 1 10.0.0.6
    _t_check answers problem; t_not_called '^curl '
    t_eq "a program of another account listens on port 12345, and none of this account" "${CHK_DETAIL[0]}"
    t_eq "What answers on Seerr's port is not known to be Seerr, so it was asked nothing." "${CHK_WHY[0]}"
    t_eq 'run "Reinstall / Update", which moves Seerr to a port that is free' "${CHK_FIX[0]}"
}
# Where the listeners cannot be read, nothing says whose the port is, and Seerr is asked as before
test_chk_answers_asks_as_before_where_the_listeners_cannot_be_read() {
    _t_start
    fake_http /api/v1/status 200 '{"version":"3.5.2"}'
    # shellcheck disable=SC2329 # called by seerr.sh
    ss() { return 1; }
    fake_socket_lists_unreadable
    _t_check answers pass
}
# Whose the port is, the kernel's lists of sockets say, by the account they name. That ss names no
# process for a listener says nothing: a host whose ss named none for this account's own listeners
# would otherwise have a healthy Seerr read as another account's, and every build undone.
test_chk_answers_goes_by_the_account_of_the_listener_and_not_by_what_ss_names() {
    _t_start
    fake_http /api/v1/status 200 '{"version":"3.5.2"}'
    # This account's by the lists, and no process named by ss
    fake_listen 12345 - 1 10.0.0.5 "$(id -u)"
    _t_check answers pass; t_eq "http://10.0.0.5:12345/api/v1/status" "${CHK_DETAIL[0]}"
    t_called '^curl .*http://10.0.0.5:12345/api/v1/status'
    # Lists that cannot be read: could not tell, which is no "another account's"
    fake_socket_lists_unreadable
    _t_check answers pass
    # Lists that do not hold the listener ss shows
    fake_listen_none; fake_listen 12345 - 1 10.0.0.5 unlisted
    _t_check answers pass
    # Another account's by the lists, though ss names a process for it
    fake_listen_none; fake_listen 12345 node 4242 10.0.0.5 "$T_OTHER_UID"; : > "$HOME/.fake/calls"
    _t_check answers problem; t_eq "port 12345 is held by a program of another account" "${CHK_DETAIL[0]}"
    t_not_called '^curl '
}

test_chk_answers_without_a_port() {
    _t_start
    fake_http /api/v1/status 200 '{}'
    # shellcheck disable=SC2034 # read by the checks
    DET_PORT=""
    _t_check answers problem
    t_not_called '^curl '
}

test_chk_initialized() {
    _t_start
    fake_http /api/v1/settings/public 200 '{"initialized":true}';  _chk_reset; _chk_initialized; t_eq "pass" "$(_chk_state initialized)"
    fake_http /api/v1/settings/public 200 '{"initialized":false}'; _chk_reset; _chk_initialized; t_eq "na" "$(_chk_state initialized)"
    t_eq "not set up yet" "${CHK_DETAIL[0]}"
    t_eq 'run "Restore Backup"' "${CHK_FIX[0]}"
    t_eq 1 "${CHK_CRITICAL[0]}"
}

test_chk_initialized_no_answer() {
    _t_start
    _t_check initialized unknown
    t_eq "no usable answer (HTTP 000)" "${CHK_DETAIL[0]}"
    # Not a sign of lost settings: nothing was read
    t_eq "Seerr gave no usable answer, so its setup state could not be read." "${CHK_WHY[0]}"
    t_eq 'start Seerr if it is not running (systemctl --user start seerr), then open Status / Help again' "${CHK_FIX[0]}"
    t_called '^sleep 2$'
    fake_http /api/v1/settings/public 502 'Bad gateway'
    _t_check initialized unknown
    t_eq "no usable answer (HTTP 502)" "${CHK_DETAIL[0]}"
}

test_chk_initialized_error_reply_is_not_an_unused_install() {
    _t_start
    fake_http /api/v1/settings/public 500 '{"message":"boom"}'
    _t_check initialized unknown
    t_eq "no usable answer (HTTP 500)" "${CHK_DETAIL[0]}"
    t_eq 1 "${CHK_CRITICAL[0]}"
    fake_http /api/v1/settings/public 200 '{"other":1}'
    _t_check initialized unknown
    t_eq "no usable answer (HTTP 200)" "${CHK_DETAIL[0]}"
}

test_chk_initialized_asks_once_more() {
    _t_start
    # shellcheck disable=SC2329 # called by seerr.sh
    curl() {
        if [[ -e "$HOME/.fake/asked" ]]; then
            printf '{"initialized":true}\n200'
        else
            : > "$HOME/.fake/asked"
            printf '{"message":"boom"}\n500'
        fi
    }
    _t_check initialized pass
    t_called '^sleep 2$'
}

# Only this account's own seerr service is asked. While Seerr is down another account of the host can
# listen on its port, and whatever answers there says nothing about Seerr's setup.
_t_setup_was_not_asked() {
    _t_check initialized unknown
    t_eq "$1" "${CHK_DETAIL[0]}"
    t_eq 1 "${CHK_CRITICAL[0]}"
    t_not_called '^curl '
    [[ "${CHK_FIX[0]}" != *"Restore Backup"* ]] || _t_die "a backup is to be restored: ${CHK_FIX[0]}"
}

test_chk_initialized_does_not_ask_another_program_on_the_port_of_seerr() {
    fx_ours standalone; fake_unit seerr.service inactive enabled; fake_listen 12345 - 1 10.0.0.5; _detect
    local said
    for said in true false; do
        : > "$HOME/.fake/calls"
        fake_http /api/v1/settings/public 200 "{\"initialized\":$said}"
        _t_setup_was_not_asked "could not tell: the program on port 12345 is not known to be this account's seerr service"
        t_eq "Only this account's own seerr service is asked whether Seerr is set up: any other program on that port could answer anything." "${CHK_WHY[0]}"
        t_eq 'check that Seerr was started by seerr.service (systemctl --user status seerr), which "Reinstall / Update" writes and starts, then open Status / Help again' "${CHK_FIX[0]}"
    done
}

test_chk_initialized_does_not_ask_a_program_that_the_service_did_not_start() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; fake_listen 12345 node 999 10.0.0.5; _detect
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
    _t_setup_was_not_asked "could not tell: the program on port 12345 is not known to be this account's seerr service"
}

test_chk_initialized_does_not_ask_while_the_listeners_cannot_be_read() {
    _t_start
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
    # shellcheck disable=SC2329 # called by seerr.sh
    ss() { return 1; }
    _t_setup_was_not_asked "could not tell: the program on port 12345 is not known to be this account's seerr service"
}

test_chk_initialized_of_a_seerr_that_is_stopped() {
    fx_ours standalone; fake_unit seerr.service inactive enabled; _detect
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
    _t_setup_was_not_asked "could not tell: Seerr is not running"
    t_eq "Seerr is not running, so it was not asked whether it is set up." "${CHK_WHY[0]}"
    t_eq 'start Seerr if it is not running (systemctl --user start seerr), then open Status / Help again' "${CHK_FIX[0]}"
    # A service that neither runs nor is being started has no Seerr to wait for
    t_not_called '^sleep '
}

# One that systemd gave up on is not running either, and nothing listens: no program is spoken of
test_chk_initialized_of_a_seerr_that_failed() {
    fx_ours standalone; fake_unit seerr.service failed enabled; _detect
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
    _t_setup_was_not_asked "could not tell: Seerr is not running"
    t_eq "Seerr is not running, so it was not asked whether it is set up." "${CHK_WHY[0]}"
    # systemd refuses it a start until its count of starts is put back
    t_eq 'start Seerr (systemctl --user reset-failed seerr && systemctl --user start seerr), then open Status / Help again' "${CHK_FIX[0]}"
    t_not_called '^sleep '
}

# systemd starts a Seerr that ended again, and calls it "activating" in between and while it
# starts. Nothing listens then, so there is no program on its port to speak of: the row says that
# Seerr is starting or keeps stopping, and where its log is, as the sign-in does.
test_chk_initialized_of_a_seerr_that_keeps_stopping_as_it_starts() {
    # Between two starts the service has no process; while it starts it has one that does not listen yet
    local pid
    fx_ours standalone; _detect
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
    for pid in 0 4242; do
        fake_unit seerr.service activating enabled "$pid"
        : > "$HOME/.fake/calls"
        _t_setup_was_not_asked "could not tell: Seerr is starting, or keeps stopping as it starts"
        t_eq "Seerr does not answer yet, so it was not asked whether it is set up." "${CHK_WHY[0]}"
        t_eq "wait a minute, then open Status / Help again. If Seerr does not come up, check $HOME/.logs/seerr-runtime.log" "${CHK_FIX[0]}"
        # It is waited for once, as a Seerr that is starting
        t_eq 1 "$(grep -c '^sleep 2$' "$HOME/.fake/calls")" "waits, with process $pid"
    done
}

# A program that does listen there is not this account's Seerr, whatever its service does
test_chk_initialized_names_another_program_on_the_port_whatever_the_service_of_seerr_does() {
    local state
    fx_ours standalone; fake_listen 12345 - 1 10.0.0.5; _detect
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
    for state in activating failed inactive; do
        fake_unit seerr.service "$state" enabled
        : > "$HOME/.fake/calls"
        _t_setup_was_not_asked "could not tell: the program on port 12345 is not known to be this account's seerr service"
    done
    # Nor is a service that runs without listening called stopped or starting
    fake_listen_none; fake_unit seerr.service active enabled 4242 0
    : > "$HOME/.fake/calls"
    _t_setup_was_not_asked "could not tell: the program on port 12345 is not known to be this account's seerr service"
}

# Seerr can come up between the two times it is looked for: it is then asked, and its word counts
test_chk_initialized_asks_a_seerr_that_listens_the_second_time() {
    _t_start
    fake_http /api/v1/settings/public 200 '{"initialized":false}'
    # shellcheck disable=SC2329 # called by seerr.sh
    sleep() { _t_record "sleep $*"; fake_listen 12345 node 4242 10.0.0.5; }
    # shellcheck disable=SC2329 # called by seerr.sh
    ss() { _t_ss "$@"; }
    _t_check initialized na
    t_called '^sleep 2$'
    t_eq 1 "$(grep -c '^curl ' "$HOME/.fake/calls")" "requests"
}

test_chk_linger() {
    _t_start
    _t_check linger unknown                                # the fake loginctl says nothing: that is not "off"
    t_eq "loginctl gave no answer" "${CHK_DETAIL[0]}"
    t_eq "loginctl enable-linger $(id -un)" "${CHK_FIX[0]}"
    t_eq 0 "${CHK_CRITICAL[0]}"
    # shellcheck disable=SC2329 # called by seerr.sh
    loginctl() { return 1; }
    _t_check linger unknown
    # shellcheck disable=SC2329 # called by seerr.sh
    loginctl() { printf 'Linger=yes\n'; }
    _t_check linger pass
    # shellcheck disable=SC2329 # called by seerr.sh
    loginctl() { printf 'Linger=no\n'; }
    _t_check linger problem
    unset -f loginctl
    # shellcheck disable=SC2329 # called by seerr.sh
    command() { [[ "${2:-}" != "loginctl" ]] || return 1; builtin command "$@"; }
    _t_check linger pass
}

# Until the version comparison exists there is nothing to judge by
test_chk_node_na_without_version_comparison() {
    _t_start
    unset -f _semver_satisfies
    _t_check node na
    t_eq 0 "${CHK_CRITICAL[0]}"
    t_eq 'run "Reinstall / Update"' "${CHK_FIX[0]}"
}

test_chk_node_unknown_when_the_installed_node_cannot_be_run() {
    _t_start
    local script
    for script in 'exit 1' 'echo v22.24.0; exit 126' 'exit 0'; do
        printf '%s\n' '#!/bin/sh' "$script" > "$HOME/.fake/bin/node"
        _t_check node unknown
        t_eq "the installed Node cannot be run" "${CHK_DETAIL[0]}" "$script"
    done
    # shellcheck disable=SC2329 # called by seerr.sh
    _installed_node_bin() { return 1; }
    _t_check node unknown
}

test_chk_sqlite() {
    _t_start
    _t_check sqlite pass
    t_eq 0 "${CHK_CRITICAL[0]}"
    _t_node_script 1
    _t_check sqlite problem
    t_eq 'run "Reinstall / Update"' "${CHK_FIX[0]}"
    echo 'DB_TYPE=postgres' >> "$HOME/seerr/env.conf"
    _t_check sqlite na
}

test_run_checks_full_in_table_order() {
    _t_start
    _run_checks 0 full
    t_eq 0 "$CHK_MODE"
    t_contains " ${CHK_ID[*]} " " app data_home settings database env_conf service answers initialized linger node sqlite "
}

test_quick_run_makes_no_network_request() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; _detect; _run_checks 1 quick
    t_eq 1 "$CHK_MODE"
    t_not_called '^(curl|node) '
    local id
    for id in answers initialized node sqlite proxy_answers public_url; do
        [[ " ${CHK_ID[*]} " != *" $id "* ]] || _t_die "$id ran in a quick check"
    done
}

test_critical_ok() {
    fx_ours standalone; fake_unit seerr.service inactive enabled; _detect; _run_checks 0 quick
    _checks_critical_ok; t_eq 1 "$?"
}

test_critical_ok_ignores_other_problems() {
    _t_start
    _chk_reset
    _checks_critical_ok; t_eq 0 "$?" "nothing ran"
    _chk_add linger seerr problem 0 "off"
    _chk_add initialized seerr na 1 "not set up yet"
    _checks_critical_ok; t_eq 0 "$?"
}

test_checks_write_nothing() {
    _t_start
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
    local before after
    before="$(cd "$HOME" && find seerr .config -type f -exec cksum {} + | sort)"
    _run_checks 0 full
    after="$(cd "$HOME" && find seerr .config -type f -exec cksum {} + | sort)"
    t_eq "$before" "$after"
    t_not_called '^(sudo|pkill) |^systemctl .*(start|stop|restart|enable|disable|reload) '
}

# Behind the proxy the one privileged call is the read-only box status, made when systemctl is silent
test_checks_write_nothing_in_proxy_mode() {
    fx_ours proxy
    fake_unit seerr.service active enabled 4242 0
    fake_unit seerr-proxy.service active enabled 4343 0
    _detect
    # systemctl gives no answer outside --user. The call is recorded first, so that one that changes
    # something would be seen below.
    # shellcheck disable=SC2329 # called by seerr.sh
    systemctl() { [[ "$1" == "--user" ]] || { _t_record "systemctl $*"; return 1; }; t_systemctl "$@"; }
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
    local before after calls
    before="$(cd "$HOME" && find seerr .config .install -type f -exec cksum {} + | sort)"
    _run_checks 1 full
    after="$(cd "$HOME" && find seerr .config .install -type f -exec cksum {} + | sort)"
    t_eq "$before" "$after"
    t_called '^systemctl is-enabled ombi@'
    calls="$(grep -E '^(sudo|pkill|kill) |^systemctl .*(start|stop|restart|enable|disable|reload|mask|kill) ' "$HOME/.fake/calls" | sort -u)"
    t_eq "sudo -n box status ombi" "$calls"
}

# A healthy install behind the subpath proxy, detected
_t_proxy() {
    fx_ours proxy
    fake_unit seerr.service active enabled 4242 0
    fake_unit seerr-proxy.service active enabled 4343 0
    _detect
    CHK_MODE=1
}

_t_unit_line() {
    sed -i "s|^Environment=$1=.*|Environment=$1=$2|" "$HOME/.config/systemd/user/seerr-proxy.service"
}

test_port_holder_names_the_listener() {
    _t_proxy
    _t_holder_name() { _port_holder "$1"; printf '%s' "$PORT_HOLDER_NAME"; }
    t_eq "" "$(_t_holder_name 5054)"
    fake_listen 15054 other
    t_eq "" "$(_t_holder_name 5054)"                       # another port that ends the same way
    fake_listen 5054 node 4343
    t_eq "node" "$(_t_holder_name 5054)"
    fake_listen 5054 Ombi
    t_eq "Ombi" "$(_t_holder_name 5054)"                   # anything but the proxy comes first
    t_eq "" "$(_t_holder_name '')"
    t_called '^ss -Hltnp'
}

test_ombi_running() {
    _t_proxy
    _ombi_running; t_eq 1 "$?"
    fake_ombi 1
    _ombi_running; t_eq 0 "$?"
}

test_ombi_state_from_the_unit() {
    _t_proxy
    fake_ombi_unit activating enabled
    _ombi_state
    t_eq "unit 1 1" "$OMBI_STATE_SOURCE $OMBI_ENABLED $OMBI_ACTIVE"
    fake_ombi_unit failed disabled
    _ombi_state
    t_eq "unit 0 0" "$OMBI_STATE_SOURCE $OMBI_ENABLED $OMBI_ACTIVE"
    fake_ombi 1
    _ombi_state
    t_eq "unit 0 1" "$OMBI_STATE_SOURCE $OMBI_ENABLED $OMBI_ACTIVE"
    t_not_called '^sudo '
}

test_ombi_state_falls_back_to_box_status_then_to_the_process() {
    fx_ours proxy
    # shellcheck disable=SC2329 # called by seerr.sh
    systemctl() { [[ "$1" == "--user" ]] || return 1; t_systemctl "$@"; }
    _ombi_state; t_eq "box" "$OMBI_STATE_SOURCE"; t_eq "0" "$OMBI_ENABLED"; t_called '^sudo -n box status ombi'
    # shellcheck disable=SC2329 # called by seerr.sh
    sudo() { return 1; }; fake_ombi 1; _ombi_state; t_eq "process" "$OMBI_STATE_SOURCE"; t_eq "unknown" "$OMBI_ENABLED"; t_eq "1" "$OMBI_ACTIVE"
    fake_ombi 0; _ombi_state; t_eq "0" "$OMBI_ACTIVE"
}

# box prints noise first and exits 3 for a stopped service: only the two status lines count
test_ombi_state_reads_box_status_lines_not_its_exit_status() {
    _t_proxy
    # shellcheck disable=SC2329 # called by seerr.sh
    systemctl() { [[ "$1" == "--user" ]] || return 1; t_systemctl "$@"; }
    # shellcheck disable=SC2329 # called by seerr.sh
    sudo() {
        printf 'tput: unknown terminal\n     Loaded: loaded (/etc/systemd/system/ombi@.service; enabled; vendor preset: enabled)\n     Active: inactive (dead)\n'
        return 3
    }
    _ombi_state
    t_eq "box 1 0" "$OMBI_STATE_SOURCE $OMBI_ENABLED $OMBI_ACTIVE"
    # shellcheck disable=SC2329 # called by seerr.sh
    sudo() {
        printf '     Loaded: loaded (/etc/systemd/system/ombi@.service; disabled; vendor preset: enabled)\n     Active: active (running) since today\n'
    }
    _ombi_state
    t_eq "box 0 1" "$OMBI_STATE_SOURCE $OMBI_ENABLED $OMBI_ACTIVE"
}

test_ombi_is_back() {
    _t_proxy
    _ombi_is_back; t_eq 1 "$?" "off"
    fake_listen 5054 node 4343
    _ombi_is_back; t_eq 1 "$?" "the proxy holds the port"
    fake_listen 5054 Ombi
    _ombi_is_back; t_eq 0 "$?" "something else holds the port"
}

test_chk_ombi_route() {
    _t_proxy
    _t_check ombi_route pass
    t_eq 0 "${CHK_CRITICAL[0]}"
    echo 'OMBIPORT=abc' > "$HOME/.install/.ombi.lock"
    _t_check ombi_route problem
    t_eq 'run "Configure Subpath Proxy"' "${CHK_FIX[0]}"
    rm "$HOME/.install/.ombi.lock"
    _t_check ombi_route problem
    t_eq 'run "Configure Subpath Proxy"' "${CHK_FIX[0]}"
}

# A route to a port that no ordinary user can listen on: "Configure Subpath Proxy" refuses it, and
# only the host can make the route anew
test_chk_ombi_route_with_a_port_that_cannot_be_used() {
    _t_proxy
    local port
    for port in 80 1023 65536 100000; do
        echo "OMBIPORT=$port" > "$HOME/.install/.ombi.lock"
        _t_check ombi_route problem
        t_eq "$HOME/.install/.ombi.lock names port $port, which an ordinary user cannot listen on" "${CHK_DETAIL[0]}"
        t_eq "have the host's route for Ombi made again: remove Ombi and install it again in your host's panel, or ask your host's support" "${CHK_FIX[0]}"
        t_eq 0 "${CHK_CRITICAL[0]}"
    done
    for port in 1024 65535; do
        echo "OMBIPORT=$port" > "$HOME/.install/.ombi.lock"
        _t_check ombi_route pass
        t_eq "port $port" "${CHK_DETAIL[0]}"
    done
}

# The port of the route is read by one rule wherever it is needed: the first OMBIPORT line that names
# a number, which is what the proxy is written from
test_the_port_of_the_ombi_route_is_read_one_way() {
    _t_proxy
    printf 'OMBIPORT=5054\nOMBIPORT=6000\n' > "$HOME/.install/.ombi.lock"
    t_eq 5054 "$(_ombi_route_port)"; t_eq 5054 "$(_detect_ombi_port)"
    _t_check ombi_route pass
    t_eq "port 5054" "${CHK_DETAIL[0]}"
    _action_ask_proxy_port > /dev/null; t_eq 5054 "$ACTION_PROXY_PORT"
    printf 'OMBIPORT=6000 \nOMBIPORT=5054\n' > "$HOME/.install/.ombi.lock"
    t_eq 6000 "$(_ombi_route_port)"; t_eq 6000 "$(_detect_ombi_port)"
    _t_check ombi_route pass
    t_eq "port 6000" "${CHK_DETAIL[0]}"
    # A route that names none, and no route: only _detect_ombi_port goes on to what was recorded
    echo 'OMBI=installed' > "$HOME/.install/.ombi.lock"
    t_eq "" "$(_ombi_route_port)"; t_eq 5054 "$(_detect_ombi_port)"
    rm "$HOME/.install/.ombi.lock"
    t_eq "" "$(_ombi_route_port)"; t_eq 5054 "$(_detect_ombi_port)"
}

test_ombi_running_again_is_explained() {
    fx_ours proxy; fake_ombi 1; _detect; CHK_MODE=1; _chk_reset; _chk_ombi_stopped
    t_eq "problem" "$(_chk_state ombi_stopped)"; t_contains "${CHK_DETAIL[0]}" "holding port 5054"
    t_contains "${CHK_WHY[0]}" "Swizzin panel"; t_eq 'run "Configure Subpath Proxy"' "${CHK_FIX[0]}"
    t_contains "${CHK_WHY[0]}" "$OMBI_BASE_PATH"
    t_eq 0 "${CHK_CRITICAL[0]}"
}

test_ombi_enabled_but_not_running_is_found() {
    fx_ours proxy; fake_ombi 0; fake_ombi_unit inactive enabled; _detect; CHK_MODE=1; _chk_reset; _chk_ombi_stopped
    t_eq "problem" "$(_chk_state ombi_stopped)"; t_contains "${CHK_DETAIL[0]}" "enabled again (not running)"
    t_not_called '^sudo '                                   # the service state is readable without sudo
}

test_ombi_off_passes() {
    fx_ours proxy; fake_unit seerr-proxy.service active enabled 4343 0
    fake_ombi 0; fake_ombi_unit inactive disabled; fake_listen 5054 node 4343; _detect; CHK_MODE=1; _chk_reset; _chk_ombi_stopped
    t_eq "pass" "$(_chk_state ombi_stopped)"
}

test_chk_proxy_service() {
    _t_proxy
    _t_check proxy_service pass
    t_eq 1 "${CHK_CRITICAL[0]}"
    local state
    for state in "inactive enabled" "active disabled"; do
        # shellcheck disable=SC2086 # two words on purpose
        fake_unit seerr-proxy.service $state 4343 0
        _t_check proxy_service problem
        t_eq 'run "Configure Subpath Proxy"' "${CHK_FIX[0]}"
    done
    t_eq "seerr-proxy.service is not enabled" "${CHK_DETAIL[0]}"
    fake_unit seerr-proxy.service inactive enabled 4343 0
    _t_check proxy_service problem
    t_eq "seerr-proxy.service is not running" "${CHK_DETAIL[0]}"
    t_eq "Without the proxy, $OMBI_BASE_PATH does not reach Seerr." "${CHK_WHY[0]}"
    # One that failed at every start, as while another program holds its port, is given up on by
    # systemd: it is named as that, with the log that says why. The action starts it again.
    fake_unit seerr-proxy.service failed enabled 0 5
    _t_check proxy_service problem
    t_eq "seerr-proxy.service has failed, and systemd no longer starts it again" "${CHK_DETAIL[0]}"
    t_eq "Without the proxy, $OMBI_BASE_PATH does not reach Seerr. ~/.logs/seerr-proxy.log says why the proxy stops." "${CHK_WHY[0]}"
    t_eq 'run "Configure Subpath Proxy"' "${CHK_FIX[0]}"
    # A proxy whose port another program holds stays up and waits for the port: the service runs,
    # and the proxy does not listen. That is not called running well.
    fake_unit seerr-proxy.service active enabled 4343 0
    fake_listen 5054 Ombi 999
    _t_check proxy_service problem
    t_eq "seerr-proxy.service runs, but the proxy does not listen: another program holds port 5054" "${CHK_DETAIL[0]}"
    t_eq "Without the proxy, $OMBI_BASE_PATH does not reach Seerr. The proxy tries the port again each second, and takes it as soon as it is free." "${CHK_WHY[0]}"
    t_eq 1 "${CHK_CRITICAL[0]}"
    # So with a listener that ss names no process of, which is another account's
    fake_listen_none; fake_listen 5054 - 1
    _t_check proxy_service problem
    t_eq "seerr-proxy.service runs, but the proxy does not listen: another program holds port 5054" "${CHK_DETAIL[0]}"
    # With the proxy on the port as well, at whatever address, it listens
    fake_listen 5054 node 4343 10.0.0.5
    _t_check proxy_service pass
    # Nothing is said of a port on which no listener is seen: the proxy may only just have started
    fake_listen_none
    _t_check proxy_service pass
    # Nor of a listener that ss names no process for where nothing says that it is another
    # account's: on a host that names none, that is the proxy itself
    fake_listen 5054 - 1 127.0.0.1 unlisted
    _t_check proxy_service pass
    fake_listen_none; fake_listen 5054 - 1 127.0.0.1 "$(command id -u)"
    _t_check proxy_service pass
    fake_listen_none; fake_listen 5054 - 1; fake_socket_lists_unreadable
    _t_check proxy_service pass
    # Nor of another account's listener at an address that a connection to 127.0.0.1 does not reach
    fake_listen_none; fake_listen 5054 - 1 10.0.0.5
    _t_check proxy_service pass
    fake_listen_none
    rm "$HOME/.config/systemd/user/seerr-proxy.service"
    _t_check proxy_service problem
}

test_chk_proxy_config() {
    _t_proxy
    _t_check proxy_config pass
    t_eq 0 "${CHK_CRITICAL[0]}"
    local key
    for key in PROXY_PORT TARGET_PORT BASE_PATH; do
        cp "$HOME/.config/systemd/user/seerr-proxy.service" "$HOME/unit.good"
        _t_unit_line "$key" 999
        _t_check proxy_config problem
        t_eq 'run "Configure Subpath Proxy"' "${CHK_FIX[0]}"
        cp "$HOME/unit.good" "$HOME/.config/systemd/user/seerr-proxy.service"
    done
    rm "$HOME/.config/systemd/user/seerr-proxy.service"
    _t_check proxy_config problem
}

# Settings that pass name no address: Status / Help states the ports, the addresses and the path
# above its checks, and this row points there, whatever addresses the unit names
test_chk_proxy_config_that_passes_points_to_the_configuration_above() {
    _t_proxy
    local unit="$HOME/.config/systemd/user/seerr-proxy.service"
    _t_check proxy_config pass
    t_eq "match the configuration above" "${CHK_DETAIL[0]}"
    sed -i 's|^Environment=BASE_PATH=.*|&\nEnvironment=TARGET_HOST=10.0.0.5\nEnvironment=LISTEN_HOST=10.0.0.5|' "$unit"
    _t_check proxy_config pass
    t_eq "match the configuration above" "${CHK_DETAIL[0]}"
    sed -i 's|^Environment=LISTEN_HOST=.*|Environment=LISTEN_HOST=0.0.0.0|' "$unit"
    _t_check proxy_config pass
    t_eq "match the configuration above" "${CHK_DETAIL[0]}"
    # What is wrong is still said in full
    _t_unit_line PROXY_PORT 999
    _t_check proxy_config problem
    t_eq "it listens on port 999, Ombi's port is 5054" "${CHK_DETAIL[0]}"
}

test_chk_port_owner() {
    _t_proxy
    _t_check port_owner pass
    t_eq 0 "${CHK_CRITICAL[0]}"
    t_eq "nothing is listening on port 5054" "${CHK_DETAIL[0]}"
    fake_listen 5054 node 4343
    _t_check port_owner pass
    t_eq "port 5054 is held by this script's proxy" "${CHK_DETAIL[0]}"
    fake_listen 5054 Ombi
    _t_check port_owner problem
    t_eq "port 5054 is held by Ombi" "${CHK_DETAIL[0]}"
    t_eq 'run "Configure Subpath Proxy"' "${CHK_FIX[0]}"
}

# Node 24 names its main thread MainThread, and newer ones node-MainThread
test_proxy_is_recognised_by_its_process() {
    local name
    _t_proxy
    for name in MainThread node-MainThread; do
        fake_listen_none
        fake_listen 5054 "$name" 4343
        _t_check ombi_stopped pass
        _t_check port_owner pass
        t_eq "port 5054 is held by this script's proxy" "${CHK_DETAIL[0]}"
    done
    t_called '^systemctl --user show --property=MainPID --value seerr-proxy.service'
}

test_another_node_process_is_not_the_proxy() {
    _t_proxy
    fake_listen 5054 node 999
    _port_holder 5054
    t_eq "other node" "$PORT_HOLDER_STATE $PORT_HOLDER_NAME"
    _t_check port_owner problem
    _t_check ombi_stopped problem
    t_contains "${CHK_DETAIL[0]}" "holding port 5054"
}

# Without a MainPID only the name is left, and only for a running proxy service
test_port_holder_without_a_main_pid() {
    local name
    _t_proxy
    for name in node MainThread node-MainThread; do
        fake_listen_none
        fake_listen 5054 "$name" 999
        fake_unit seerr-proxy.service active enabled 0 0
        _port_holder 5054; t_eq ours "$PORT_HOLDER_STATE" "$name, running"
        fake_unit seerr-proxy.service inactive enabled 0 0
        _port_holder 5054; t_eq other "$PORT_HOLDER_STATE" "$name, stopped"
    done
    fake_unit seerr-proxy.service active enabled 0 0
    fake_listen_none
    fake_listen 5054 Ombi 999
    _port_holder 5054; t_eq other "$PORT_HOLDER_STATE"
}

test_port_holder_states() {
    _t_proxy
    _port_holder 5054; t_eq "free " "$PORT_HOLDER_STATE $PORT_HOLDER_NAME"
    fake_listen 15054 Ombi
    _port_holder 5054; t_eq free "$PORT_HOLDER_STATE" "another port"
    fake_listen 5054 node 4343
    _port_holder 5054; t_eq "ours node" "$PORT_HOLDER_STATE $PORT_HOLDER_NAME"
    # a listener on another address that ss shows no process of does not hide the proxy
    fake_listen 5054 -
    _port_holder 5054; t_eq "ours node" "$PORT_HOLDER_STATE $PORT_HOLDER_NAME"
    fake_listen_none
    fake_listen 5054 -
    _port_holder 5054; t_eq "hidden " "$PORT_HOLDER_STATE $PORT_HOLDER_NAME"
    _port_free 5054; t_eq 1 "$?" "held by another account"
    # No process named by ss: another account's only where the kernel's lists name another account.
    # One of this account, one the lists do not hold, and lists that cannot be read: a listener is
    # there, so the port is not free, and whose it is was not told
    fake_listen_none; fake_listen 5054 - 1 127.0.0.1 "$(id -u)"
    _port_holder 5054; t_eq "unnamed own" "$PORT_HOLDER_STATE $PORT_HOLDER_NAME$LISTENER_OWNER"
    _port_free 5054; t_eq 1 "$?" "held by a program of this account that ss does not name"
    fake_listen_none; fake_listen 5054 - 1 127.0.0.1 unlisted
    _port_holder 5054; t_eq "unnamed none" "$PORT_HOLDER_STATE $PORT_HOLDER_NAME$LISTENER_OWNER"
    fake_listen_none; fake_listen 5054 -; fake_socket_lists_unreadable
    _port_holder 5054; t_eq "unnamed unknown" "$PORT_HOLDER_STATE $PORT_HOLDER_NAME$LISTENER_OWNER"
    _port_free 5054; t_eq 1 "$?" "held, and by whom could not be told"
    fake_listen_none; fake_listen 5054 -
    fake_listen 5054 node 4343
    _port_holder 5054; t_eq "ours node" "$PORT_HOLDER_STATE $PORT_HOLDER_NAME"
    _t_check port_owner pass
    fake_listen 5054 Ombi 77
    _port_holder 5054; t_eq "other Ombi" "$PORT_HOLDER_STATE $PORT_HOLDER_NAME"
    # several processes on one socket
    # shellcheck disable=SC2329 # called by seerr.sh
    ss() { printf 'LISTEN 0 511 *:5054 *:* users:(("node",pid=4343,fd=3),("x y",pid=8,fd=4))\n'; }
    _port_holder 5054; t_eq "other x y" "$PORT_HOLDER_STATE $PORT_HOLDER_NAME"
}

test_port_holder_unknown() {
    _t_proxy
    _port_holder ''; t_eq unknown "$PORT_HOLDER_STATE" "no port"
    # shellcheck disable=SC2329 # called by seerr.sh
    ss() { return 127; }
    _port_holder 5054; t_eq "unknown " "$PORT_HOLDER_STATE $PORT_HOLDER_NAME"
    _ombi_is_back; t_eq 1 "$?" "unknown does not say that Ombi is back"
}

# ss names no process for a listener of another account. One on the proxy's port, with no proxy of
# this account there, is where the web server sends every request for Seerr: a problem, and not
# something the script could not tell.
test_chk_port_owner_hidden_and_unknown() {
    _t_proxy
    fake_listen 5054 -
    _t_check port_owner problem
    t_eq "port 5054 is held by a program of another account" "${CHK_DETAIL[0]}"
    t_eq "Another account's program takes the connections to 127.0.0.1:5054, where the proxy is expected: what the web server sends to $OMBI_BASE_PATH there goes to that program, not to Seerr." "${CHK_WHY[0]}"
    t_eq "run \"Configure Subpath Proxy\" once that port is free. If it stays held: $OMBI_ROUTE_REMAKE" "${CHK_FIX[0]}"
    t_eq 0 "${CHK_CRITICAL[0]}"
    _ombi_is_back; t_eq 1 "$?" "hidden does not say that Ombi is back"
    _t_check ombi_stopped pass
    # shellcheck disable=SC2329 # called by seerr.sh
    ss() { return 1; }
    _t_check port_owner unknown
    t_eq "could not read the listening ports" "${CHK_DETAIL[0]}"
    t_eq 0 "${CHK_CRITICAL[0]}"
}
# The proxy is expected at 127.0.0.1, which is where the host's route for Ombi leads. A listener of
# another account holds the proxy's port only where a connection to that address reaches it: on the
# address, on every IPv4 address, or on every address with IPv4 taken as well (which ss writes as
# *). One at another address, or for IPv6 alone, takes nothing from the proxy: it is named as a
# note, the row is no problem, and the port is still not one to give to Seerr.
test_chk_port_owner_notes_a_listener_of_another_account_at_another_address() {
    local address note=" (a program of another account listens on that port at another address)"
    _t_proxy
    for address in 127.0.0.2 '[::1]' '[::]' 10.0.0.5; do
        fake_listen_none; fake_listen 5054 - 1 "$address"
        _port_holder 5054; t_eq "elsewhere " "$PORT_HOLDER_STATE $PORT_HOLDER_NAME" "$address"
        _port_free 5054; t_eq 1 "$?" "$address"
        _t_check port_owner pass
        t_eq "nothing is listening on port 5054 at 127.0.0.1$note" "${CHK_DETAIL[0]}" "$address"
        t_eq "" "${CHK_WHY[0]}"
        # Beside the proxy
        fake_listen 5054 node 4343
        _t_check port_owner pass; t_eq "port 5054 is held by this script's proxy$note" "${CHK_DETAIL[0]}" "$address"
    done
    for address in 127.0.0.1 0.0.0.0 '*' '[::ffff:127.0.0.1]'; do
        fake_listen_none; fake_listen 5054 - 1 "$address"
        _port_holder 5054; t_eq "hidden" "$PORT_HOLDER_STATE" "$address"
        _t_check port_owner problem
        t_eq "port 5054 is held by a program of another account" "${CHK_DETAIL[0]}" "$address"
    done
    # No note without such a listener
    fake_listen_none; fake_listen 5054 node 4343
    _t_check port_owner pass; t_eq "port 5054 is held by this script's proxy" "${CHK_DETAIL[0]}"
}
# A listener that ss names no process for is another account's only where the kernel's lists name
# another account for it. Where they name this account, or do not say, the row could not tell which
# program it is: that is no problem, and no reason for the menu's notice.
test_chk_port_owner_could_not_tell_which_program_where_only_ss_names_none() {
    _t_proxy
    fake_listen 5054 - 1 127.0.0.1 "$(id -u)"
    _t_check port_owner unknown
    t_eq "a program of this account listens on port 5054, and which one could not be read" "${CHK_DETAIL[0]}"
    t_eq "" "${CHK_WHY[0]}"; t_eq 'run "Configure Subpath Proxy"' "${CHK_FIX[0]}"
    _ombi_is_back; t_eq 1 "$?" "that does not say that Ombi is back"
    fake_listen_none; fake_listen 5054 -; fake_socket_lists_unreadable
    _t_check port_owner unknown
    t_eq "a program listens on port 5054, and whose it is could not be read" "${CHK_DETAIL[0]}"
    fake_listen_none; fake_listen 5054 - 1 127.0.0.1 unlisted
    _t_check port_owner unknown
    t_eq "a program listens on port 5054, and whose it is could not be read" "${CHK_DETAIL[0]}"
}

test_chk_trust_proxy() {
    _t_proxy
    _t_check trust_proxy problem                           # the fixture has it off
    t_eq 'run "Configure Subpath Proxy"' "${CHK_FIX[0]}"
    t_eq 0 "${CHK_CRITICAL[0]}"
    echo '{"network":{"trustProxy":true}}' > "$HOME/.config/seerr/settings.json"
    _t_check trust_proxy pass
}

test_chk_proxy_answers() {
    _t_proxy
    local u="http://127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status"
    _t_check proxy_answers problem
    t_eq 'run "Configure Subpath Proxy"' "${CHK_FIX[0]}"
    t_eq 1 "${CHK_CRITICAL[0]}"
    fake_http "$u" 200 '{"version":"3.5.2"}'; _t_check proxy_answers pass
    fake_http "$u" 200 '<html></html>';       _t_check proxy_answers problem
    fake_http "$u" 502 '{"version":"3.5.2"}'; _t_check proxy_answers problem
    t_called '^curl .*--max-time 5 .*http://127.0.0.1:5054/'
}

# With the option that has the proxy listen on the subnet address as well, the unit names that
# address. Whether the proxy listens there is asked, not read from the unit: the proxy goes on
# without the address when it could not listen on it. Not critical, as it still serves 127.0.0.1.
# Without such an address in the unit there is nothing to ask, and no row.
test_chk_proxy_subnet_asks_the_proxy_at_its_second_address() {
    _t_proxy
    local unit="$HOME/.config/systemd/user/seerr-proxy.service" u="http://10.0.0.5:5054$OMBI_BASE_PATH/api/v1/status"
    _chk_reset; _chk_proxy_subnet; t_eq 0 "${#CHK_ID[@]}" "a row without a second address in the unit"
    t_not_called '^curl .*10\.0\.0\.5'
    sed -i 's|^Environment=BASE_PATH=.*|&\nEnvironment=TARGET_HOST=10.0.0.5\nEnvironment=LISTEN_HOST=10.0.0.5|' "$unit"
    _t_check proxy_subnet problem
    t_eq 0 "${CHK_CRITICAL[0]}"
    t_eq "the proxy does not answer on 10.0.0.5:5054" "${CHK_DETAIL[0]}"
    # The row is about that address, and the reason names it and no other
    t_eq "The proxy is not reached at 10.0.0.5. A host whose route for Ombi leads to that address does not reach Seerr." "${CHK_WHY[0]}"
    t_contains "${CHK_FIX[0]}" "systemctl --user restart seerr-proxy"
    fake_http "$u" 200 '{"version":"3.5.2"}'; _t_check proxy_subnet pass
    t_eq "$u" "${CHK_DETAIL[0]}"
    fake_http "$u" 200 '<html></html>'; _t_check proxy_subnet problem
    t_called '^curl .*--max-time 5 .*http://10\.0\.0\.5:5054/'
    # An address the proxy does not use is not asked
    sed -i 's|^Environment=LISTEN_HOST=.*|Environment=LISTEN_HOST=0.0.0.0|' "$unit"
    _chk_reset; _chk_proxy_subnet; t_eq 0 "${#CHK_ID[@]}" "a row for an address the proxy does not use"
}

test_public_url_three_answers() {
    fx_ours proxy; _detect; CHK_MODE=1; local u="https://host.test$OMBI_BASE_PATH/api/v1/status"
    fake_http "$u" 200 '{"version":"3.5.2"}'; _chk_reset; _chk_public_url; t_eq "pass"    "$(_chk_state public_url)"
    fake_http "$u" 302 '';                    _chk_reset; _chk_public_url; t_eq "unknown" "$(_chk_state public_url)"
    fake_http "$u" 200 '<html>login</html>';  _chk_reset; _chk_public_url; t_eq "unknown" "$(_chk_state public_url)"
    fake_http "$u" 502 '';                    _chk_reset; _chk_public_url; t_eq "problem" "$(_chk_state public_url)"
}

test_chk_public_url_other_answers() {
    _t_proxy
    local u="https://host.test$OMBI_BASE_PATH/api/v1/status" code
    _t_check public_url problem                            # no answer
    t_eq "no answer at $u" "${CHK_DETAIL[0]}"
    t_eq 0 "${CHK_CRITICAL[0]}"
    for code in 301 401 403; do
        fake_http "$u" "$code" ''
        _t_check public_url unknown
        t_eq "$u" "${CHK_DETAIL[0]}"
    done
    for code in 404 503; do
        fake_http "$u" "$code" ''
        _t_check public_url problem
    done
    t_called '^curl .*--max-time 10 https://host.test/'
}

# --- A problem at the public address is worded for what answered ---------------
# Each has another cause and another fix, so none is put down to "the web server route" unseen.
# The address that is asked
_t_public() { printf 'https://host.test%s/api/v1/status\n' "$OMBI_BASE_PATH"; }
T_ROUTE_REMAKE="remove Ombi and install it again in your host's panel, or ask your host's support"

# A name that is not found is about the name. Nothing was asked, so nothing is said of the route.
test_public_address_whose_name_is_not_found_is_not_put_down_to_the_route() {
    _t_proxy
    # shellcheck disable=SC2329 # called by seerr.sh
    curl() { _t_record "curl $*"; printf '\n000'; return 6; }
    _t_check public_url problem
    t_eq "the name host.test was not found" "${CHK_DETAIL[0]}"
    t_eq "This host could not look up its own name, as 'hostname -f' gives it, so the public address was not asked. That is about the name, and says nothing of the route to Seerr." "${CHK_WHY[0]}"
    t_eq "open Seerr in a browser at the address your host gave you. If it works there, the route is fine and this host only does not know its public name. If it does not, contact your host's support" "${CHK_FIX[0]}"
    [[ "${CHK_WHY[0]}${CHK_FIX[0]}" != *"does not reach Seerr"* && "${CHK_WHY[0]}" != *"does not lead to Seerr"* ]] \
        || _t_die "a name that was not found was put down to the route"
}

# No answer at all: a refused connection, or none within the time
test_public_address_that_gives_no_answer_says_that_nothing_was_seen() {
    _t_proxy
    local u; u="$(_t_public)"
    local rc
    for rc in 7 28; do
        # shellcheck disable=SC2329 # called by seerr.sh
        curl() { _t_record "curl $*"; printf '\n000'; return "$rc"; }
        _t_check public_url problem
        t_eq "no answer at $u" "${CHK_DETAIL[0]}" "curl $rc"
        t_eq "No web server answered at that name from this host, so it was not seen whether the address leads to Seerr." "${CHK_WHY[0]}" "curl $rc"
        t_eq "open the address in a browser. If it answers there, the route is fine and this host only does not reach its own public name. If it does not, contact your host's support: the host's web server does not answer" "${CHK_FIX[0]}" "curl $rc"
    done
}

# 404 is the host's web server, or what its route leads to: not this script's proxy, which answers
# every path below its own
test_public_address_that_answers_404_is_the_route_of_the_host() {
    _t_proxy
    local u; u="$(_t_public)"
    fake_http "$u" 404 '<html>404 Not Found</html>'
    _t_check public_url problem
    t_eq "$u answers 404" "${CHK_DETAIL[0]}"
    t_eq "A web server answers at that name and has nothing of Seerr at $OMBI_BASE_PATH: the host has no route for that path, or its route leads to a program that is not this script's proxy." "${CHK_WHY[0]}"
    t_eq "see the other checks of the proxy first. If they pass, the fault is the host's route: $T_ROUTE_REMAKE" "${CHK_FIX[0]}"
}

# 502 and 503 in the proxy's own words came through the route, which therefore works: the fault is
# the one the proxy names, and the fix is that fault's
test_public_address_that_answers_in_the_words_of_the_proxy_is_not_put_down_to_the_route() {
    _t_proxy
    local u; u="$(_t_public)"
    fake_http "$u" 502 'Seerr is not answering on 127.0.0.1:12345 yet. A start takes up to a minute: reload this page shortly.'
    _t_check public_url problem
    t_eq "$u answers 502: Seerr does not answer the proxy" "${CHK_DETAIL[0]}"
    t_eq "The address leads to this script's proxy, so the host's route works. The proxy answered itself, as it got no answer from Seerr." "${CHK_WHY[0]}"
    t_eq 'see the fix for "Service" and for "Answering": once Seerr answers, this address does too' "${CHK_FIX[0]}"
    fake_http "$u" 502 'Proxy error: socket hang up'
    _t_check public_url problem
    t_eq "$u answers 502: Seerr does not answer the proxy" "${CHK_DETAIL[0]}"

    fake_http "$u" 502 'Seerr is not running: the program that answers on 127.0.0.1:12345 belongs to another account of this host, so nothing was sent to it.'
    _t_check public_url problem
    t_eq "$u answers 502: a program of another account holds Seerr's port" "${CHK_DETAIL[0]}"
    t_eq "The address leads to this script's proxy, so the host's route works. The proxy answered itself, as it sends nothing to a program of another account on Seerr's port." "${CHK_WHY[0]}"
    t_eq 'see the fix for "Answering"' "${CHK_FIX[0]}"

    fake_http "$u" 503 'Seerr is being installed or updated. It is back when that is done, which takes a few minutes: reload this page then.'
    _t_check public_url problem
    t_eq "$u answers 503: Seerr is being installed or updated" "${CHK_DETAIL[0]}"
    t_eq "The address leads to this script's proxy, so the host's route works. The proxy answered itself, as a change of Seerr is in progress, or was cut off." "${CHK_WHY[0]}"
    t_eq 'wait until the change is done, then open Status / Help again. If no change is running, run "Reinstall / Update", which finishes or undoes it' "${CHK_FIX[0]}"
    local row
    for row in "${CHK_WHY[0]}" "${CHK_FIX[0]}"; do
        [[ "$row" != *"support"* ]] || _t_die "the proxy's own answer was sent to the host's support: $row"
    done
}

# The proxy of an earlier version, which runs until it is set up again, names the address in its
# words (as above). Today's are known too.
test_public_address_knows_the_words_of_todays_proxy() {
    _t_proxy
    local u said; u="$(_t_public)"
    for said in 'Seerr is not answering yet. A start takes up to a minute: reload this page shortly.' \
        'Seerr was not reached: the proxy could not make sure that it is Seerr that answers, so nothing was sent.' \
        "Seerr's answer could not be used." 'Seerr is busy: too many requests wait for it.'; do
        fake_http "$u" 502 "$said"
        _t_check public_url problem
        t_eq "$u answers 502: Seerr does not answer the proxy" "${CHK_DETAIL[0]}" "$said"
    done
    fake_http "$u" 502 'Seerr is not running, so nothing was sent.'
    _t_check public_url problem
    t_eq "$u answers 502: a program of another account holds Seerr's port" "${CHK_DETAIL[0]}"
}

# 502 and 503 in other words are the host's web server, with a route that leads to nothing
test_public_address_that_answers_502_or_503_of_the_host_names_the_route() {
    _t_proxy
    local u; u="$(_t_public)"
    local code body
    for code in 502 503; do
        for body in '' '<html><h1>502 Bad Gateway</h1><hr>nginx</html>' 'Seerr'; do
            fake_http "$u" "$code" "$body"
            _t_check public_url problem
            t_eq "$u answers $code" "${CHK_DETAIL[0]}" "$code $body"
            t_eq "The answer is not one of this script's proxy: the host's web server has a route for $OMBI_BASE_PATH, and got no answer where that route leads." "${CHK_WHY[0]}" "$code $body"
            t_eq "see the other checks of the proxy first. If they pass, the host's route leads somewhere else than to the proxy: $T_ROUTE_REMAKE" "${CHK_FIX[0]}" "$code $body"
        done
    done
}

test_chk_public_url_without_a_host_name() {
    _t_proxy
    # shellcheck disable=SC2329 # called by seerr.sh
    hostname() { return 1; }
    _t_check public_url unknown
    t_eq "could not read this host's name" "${CHK_DETAIL[0]}"
    # shellcheck disable=SC2329 # called by seerr.sh
    hostname() { :; }
    _t_check public_url unknown
    t_eq "could not read this host's name" "${CHK_DETAIL[0]}"
    t_not_called '^curl '
}

test_chk_public_url_untrusted_certificate() {
    _t_proxy
    # shellcheck disable=SC2329 # called by seerr.sh
    curl() { printf '\n000'; return 60; }
    _t_check public_url unknown
    t_contains "${CHK_DETAIL[0]}" "certificate"
    [[ "${CHK_DETAIL[0]}" != *"no answer"* ]] || _t_die "reported as no answer"
}

test_chk_public_url_unlisted_code() {
    _t_proxy
    local u="https://host.test$OMBI_BASE_PATH/api/v1/status" code
    for code in 500 504; do
        fake_http "$u" "$code" ''
        _t_check public_url unknown
        t_eq "$u answered HTTP $code" "${CHK_DETAIL[0]}"
        [[ "${CHK_WHY[0]}" != *"login page"* ]] || _t_die "called a login page"
    done
    fake_http "$u" 302 ''
    _t_check public_url unknown
    t_contains "${CHK_WHY[0]}" "login page"
}

# M5
test_services_with_an_unreadable_restart_count() {
    _t_proxy
    # shellcheck disable=SC2329 # called by seerr.sh
    systemctl() { [[ "$*" != *NRestarts* ]] || return 1; t_systemctl "$@"; }
    _t_check service pass
    t_eq "enabled and running (restart count not readable)" "${CHK_DETAIL[0]}"
    _t_check proxy_service pass
    t_eq "enabled and running (restart count not readable)" "${CHK_DETAIL[0]}"
}

# M6
test_chk_no_proxy_leftover_with_unreadable_settings() {
    _t_start
    local bad
    for bad in '{' '' '[]'; do
        printf '%s' "$bad" > "$HOME/.config/seerr/settings.json"
        _t_check no_proxy_leftover unknown
        t_eq "settings.json could not be read" "${CHK_DETAIL[0]}"
    done
    rm "$HOME/.config/seerr/settings.json"
    _t_check no_proxy_leftover pass
}

test_chk_no_proxy_leftover() {
    _t_start
    _t_check no_proxy_leftover pass
    t_eq 0 "${CHK_CRITICAL[0]}"
    local f="$HOME/.config/seerr/settings.json"
    echo '{"network":{"trustProxy":true},"main":{"applicationUrl":"https://seerr.example.org"}}' > "$f"
    _t_check no_proxy_leftover pass                        # the user's own proxy
    echo '{"network":{"trustProxy":true},"main":{"applicationUrl":"https://host.test/someone/ombi"}}' > "$f"
    _t_check no_proxy_leftover problem
    t_eq 'run "Reinstall / Update"' "${CHK_FIX[0]}"
    echo '{}' > "$f"
    : > "$HOME/.config/systemd/user/seerr-proxy.service"
    _t_check no_proxy_leftover problem
}

test_run_checks_proxy_and_standalone() {
    _t_proxy
    _run_checks 1 full
    t_contains " ${CHK_ID[*]} " " sqlite ombi_route ombi_stopped proxy_service proxy_config port_owner trust_proxy proxy_answers public_url "
    [[ " ${CHK_ID[*]} " != *" no_proxy_leftover "* ]] || _t_die "standalone check ran in proxy mode"
    _run_checks 0 full
    t_contains " ${CHK_ID[*]} " " sqlite no_proxy_leftover "
    [[ " ${CHK_ID[*]} " != *" ombi_"* && " ${CHK_ID[*]} " != *" proxy_answers "* ]] || _t_die "proxy checks ran"
}

test_checks_snapshot() {
    _chk_reset
    t_eq "" "$(_checks_snapshot)"
    _chk_add app seerr pass 1 "x"
    _chk_add linger seerr problem 0 "off"
    t_eq $'app=pass\nlinger=problem' "$(_checks_snapshot)"
}

test_checks_snapshot_with_changes_the_one_state_of_the_one_check() {
    local before=$'answers=pass\ninitialized=pass\nun_initialized=pass\nservice=pass'
    t_eq $'answers=pass\ninitialized=na\nun_initialized=pass\nservice=pass' "$(_checks_snapshot_with "$before" initialized pass na)"
    t_eq "$before" "$(_checks_snapshot_with "$before" initialized problem na)"      # it did not have that state
    t_eq "$before" "$(_checks_snapshot_with "$before" proxy_answers pass na)"       # no such check ran
}

# shellcheck disable=SC2034 # read by the checks
test_failed_since_only_counts_new_critical_problems() {
    CHK_ID=(service answers trust_proxy); CHK_STATE=(problem pass problem); CHK_CRITICAL=(1 1 0)
    t_eq "service" "$(_checks_failed_since $'service=pass\nanswers=pass\ntrust_proxy=pass')"
    t_eq ""        "$(_checks_failed_since $'service=problem\nanswers=pass\ntrust_proxy=pass')"   # already failing before
    t_eq "service" "$(_checks_failed_since $'answers=pass')"                                      # was not applicable before
    _checks_failed_since $'service=pass' > /dev/null; t_eq 1 "$?"
    _checks_failed_since $'service=problem' > /dev/null; t_eq 0 "$?"
}

# shellcheck disable=SC2034 # read by the checks
test_failed_since_notices_lost_setup() {
    CHK_ID=(answers initialized); CHK_STATE=(pass na); CHK_CRITICAL=(1 1)
    t_eq "initialized" "$(_checks_failed_since $'answers=pass\ninitialized=pass')"
    t_eq ""            "$(_checks_failed_since $'answers=pass\ninitialized=na')"
}

# No usable answer about the setup proves nothing: only Seerr's own "not set up" is a lost setup
# shellcheck disable=SC2034 # read by the checks
test_failed_since_does_not_take_an_unread_setup_for_a_lost_one() {
    CHK_ID=(answers initialized); CHK_STATE=(pass unknown); CHK_CRITICAL=(1 1)
    t_eq "" "$(_checks_failed_since $'answers=pass\ninitialized=pass')"
    _checks_failed_since $'answers=pass\ninitialized=pass' > /dev/null; t_eq 0 "$?"
}
