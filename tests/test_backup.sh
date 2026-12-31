#!/bin/bash
# Creating a backup: which files are copied where, and what the manifest records.

_expect_mode() {
    t_eq "$1" "$(stat -c %a "$2")" "mode of $2"
}

_backup_count() {
    find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l | tr -d ' '
}

# Make $2 a link to the folder $1
_link_folder() {
    ln -s "$1" "$2" || _t_die "could not make $2 a link to $1"
    [[ -L "$2" ]] || _t_die "$2 is not a link"
}

# Make $1 a link that leads nowhere
_dangling_folder() {
    mkdir -p "$HOME/.fake/gone"
    _link_folder "$HOME/.fake/gone" "$1"
    rmdir "$HOME/.fake/gone"
    [[ -L "$1" && ! -e "$1" ]] || _t_die "$1 is not a link that leads nowhere"
}

# chmod takes no access away from root
_can_lock() {
    [[ "$EUID" -ne 0 ]]
}

# A full backup that must fail, name $1 and leave nothing behind
_expect_unreadable() {
    _backup_create update full > "$HOME/out"
    local rc=$?
    chmod -R u+rwx "$HOME/.config/seerr" "$HOME/seerr" 2>/dev/null
    t_eq 1 "$rc"
    t_eq "" "$BACKUP_DIR"
    t_contains "$(< "$HOME/out")" "Could not read $1"
    t_eq "0" "$(_backup_count)"
}

test_full_backup_of_our_install() {
    fx_ours proxy; _detect; _backup_create update full; t_eq 0 "$?"
    t_same "$HOME/.config/seerr/settings.json"  "$BACKUP_DIR/config-home/settings.json"
    t_same "$HOME/.config/seerr/db/db.sqlite3"  "$BACKUP_DIR/config-home/db/db.sqlite3"
    t_same "$HOME/seerr/env.conf"               "$BACKUP_DIR/app/env.conf"
    t_file "$BACKUP_DIR/units/seerr-proxy.service"
    t_nofile "$BACKUP_DIR/app-config"
    t_eq "config-home" "$(_manifest_get "$BACKUP_DIR" DATA_IN_USE)"
    t_eq "full" "$(_manifest_get "$BACKUP_DIR" KIND)"; t_eq "0" "$(_manifest_get "$BACKUP_DIR" HAS_UNUSED_DATA)"
    t_contains "$(_manifest_absent "$BACKUP_DIR")" "config-home/settings.old.json"
    _expect_mode 700 "$BACKUP_ROOT"
    _expect_mode 700 "$BACKUP_DIR"
    _expect_mode 700 "$BACKUP_DIR/config-home/db"
    _expect_mode 600 "$BACKUP_DIR/config-home/settings.json"
    _expect_mode 600 "$BACKUP_DIR/manifest"
}
test_settings_backup_has_no_database() {
    fx_ours standalone; _detect; _backup_create auto-config settings
    t_file "$BACKUP_DIR/config-home/settings.json"; t_nofile "$BACKUP_DIR/config-home/db"
    t_eq "" "$(_manifest_absent "$BACKUP_DIR" | grep db/ || true)"
}
test_both_folders_are_backed_up_separately() {
    fx_base_after_proxy; _detect; _backup_create proxy settings
    t_same "$HOME/.config/seerr/settings.json" "$BACKUP_DIR/config-home/settings.json"
    t_same "$HOME/seerr/config/db/db.sqlite3"  "$BACKUP_DIR/app-config/db/db.sqlite3"   # unused folder: always in full
    t_eq "config-home" "$(_manifest_get "$BACKUP_DIR" DATA_IN_USE)"; t_eq "1" "$(_manifest_get "$BACKUP_DIR" HAS_UNUSED_DATA)"
}
test_base_install_backup_uses_app_config() {
    fx_base; _detect; _backup_create update full
    t_same "$HOME/seerr/config/settings.json" "$BACKUP_DIR/app-config/settings.json"
    t_eq "app-config" "$(_manifest_get "$BACKUP_DIR" DATA_IN_USE)"
}
test_backup_failure_leaves_nothing() {
    fx_ours standalone; _detect
    # shellcheck disable=SC2329 # called by seerr.sh
    cmp() { return 1; }          # every comparison fails
    _backup_create update full; t_eq 1 "$?"; t_eq "" "$BACKUP_DIR"
    t_eq "0" "$(_backup_count)"
}
test_two_backups_in_one_second_get_distinct_names() {
    fx_ours standalone; _detect
    # shellcheck disable=SC2329 # called by seerr.sh
    date() { echo "20261228-121500"; }
    _backup_create a settings; local first="$BACKUP_DIR"; _backup_create a settings
    t_eq "$BACKUP_ROOT/20261228-121500-a" "$first"; t_eq "$BACKUP_ROOT/20261228-121500-a-2" "$BACKUP_DIR"
}
test_manifest_records_the_state() {
    fx_ours proxy
    fake_unit seerr.service active enabled 4242
    fake_proc_env 4242 "CONFIG_DIRECTORY=$HOME/.config/seerr"
    fake_unit seerr-proxy.service inactive disabled
    # shellcheck disable=SC2329 # called by seerr.sh
    date() { echo "20261228-121500"; }
    _detect
    _backup_create auto-config settings; t_eq 0 "$?"
    local key
    local -a got=()
    for key in ACTION TIME KIND VERSION MODE DATA_IN_USE DATA_SOURCE HAS_UNUSED_DATA SEERR_ENABLED \
        SEERR_ACTIVE PROXY_ENABLED PROXY_ACTIVE OMBI_ENABLED OMBI_RUNNING CHECKS_OK BUILD; do
        got+=("$key=$(_manifest_get "$BACKUP_DIR" "$key")")
    done
    t_eq "ACTION=auto-config TIME=20261228-121500 KIND=settings VERSION=v3.5.2 MODE=1 DATA_IN_USE=config-home DATA_SOURCE=process HAS_UNUSED_DATA=0 SEERR_ENABLED=1 SEERR_ACTIVE=1 PROXY_ENABLED=0 PROXY_ACTIVE=0 OMBI_ENABLED=unknown OMBI_RUNNING=unknown CHECKS_OK=0 BUILD=0" "${got[*]}"
    _manifest_get "$BACKUP_DIR" NOPE; t_eq 1 "$?"
    _manifest_get "$BACKUP_ROOT" KIND; t_eq 1 "$?"
}
# A full backup is taken after the stop, so what ran before comes from the transaction
test_manifest_takes_the_state_from_the_transaction() {
    fx_ours proxy; _detect
    # shellcheck disable=SC2034 # read by the backup functions
    TXN_SEERR_WAS_ACTIVE=1 TXN_PROXY_WAS_ACTIVE=1 TXN_OMBI_WAS_ENABLED=1 TXN_OMBI_WAS_RUNNING=0
    # shellcheck disable=SC2034 # read by the backup functions
    TXN_BASELINE_OK=1 TXN_BUILD=1
    _backup_create update full
    t_eq "1 1 1 0 1 1" "$(_manifest_get "$BACKUP_DIR" SEERR_ACTIVE) $(_manifest_get "$BACKUP_DIR" PROXY_ACTIVE) $(_manifest_get "$BACKUP_DIR" OMBI_ENABLED) $(_manifest_get "$BACKUP_DIR" OMBI_RUNNING) $(_manifest_get "$BACKUP_DIR" CHECKS_OK) $(_manifest_get "$BACKUP_DIR" BUILD)"
}
test_full_backup_needs_seerr_stopped() {
    fx_ours standalone
    fake_unit seerr.service active enabled
    _detect
    _backup_create update full > /dev/null; t_eq 1 "$?"; t_eq "" "$BACKUP_DIR"
    t_nofile "$BACKUP_ROOT"
    t_not_called ' (stop|start|restart)( |$)'
    _backup_create auto-config settings; t_eq 0 "$?"
}
test_backup_of_a_path_that_is_not_a_file_leaves_nothing() {
    fx_ours standalone; _detect
    mkdir "$HOME/.config/seerr/settings.old.json"
    _backup_create update full > /dev/null; t_eq 1 "$?"; t_eq "" "$BACKUP_DIR"
    t_eq "0" "$(_backup_count)"
}
test_backup_that_cannot_write_its_manifest_leaves_nothing() {
    fx_ours standalone; _detect
    # shellcheck disable=SC2329 # called by seerr.sh
    mv() { return 1; }
    _backup_create update full > /dev/null; t_eq 1 "$?"; t_eq "" "$BACKUP_DIR"
    t_eq "0" "$(_backup_count)"
}
test_backup_of_linked_folders_stores_them_once() {
    fx_ours standalone
    rm -rf "$HOME/seerr/config"
    _link_folder "$HOME/.config/seerr" "$HOME/seerr/config"
    _detect; t_eq linked "$DET_DATA_KIND"
    _backup_create update full; t_eq 0 "$?"
    t_file "$BACKUP_DIR/config-home/db/db.sqlite3"; t_nofile "$BACKUP_DIR/app-config"
    t_eq "config-home 0" "$(_manifest_get "$BACKUP_DIR" DATA_IN_USE) $(_manifest_get "$BACKUP_DIR" HAS_UNUSED_DATA)"
}
test_backup_copies_the_file_a_link_points_to() {
    fx_ours standalone
    mv "$HOME/seerr/env.conf" "$HOME/real-env.conf"
    ln -s "$HOME/real-env.conf" "$HOME/seerr/env.conf" || _t_die "could not link env.conf"
    _detect; _backup_create update full; t_eq 0 "$?"
    t_same "$HOME/real-env.conf" "$BACKUP_DIR/app/env.conf"
    [[ ! -L "$BACKUP_DIR/app/env.conf" ]] || _t_die "the backup holds a link, not the file"
    # A link that leads nowhere exists but cannot be read
    rm "$HOME/real-env.conf"
    _backup_create update full > /dev/null; t_eq 1 "$?"
}
# install.conf lives in ~/.config/seerr whichever folder Seerr uses
test_data_home_is_backed_up_when_it_is_not_in_use() {
    fx_base
    printf 'SEERR_PORT=2725\n' > "$HOME/.config/seerr/install.conf"
    _detect; _backup_create update full; t_eq 0 "$?"
    t_same "$HOME/.config/seerr/install.conf" "$BACKUP_DIR/config-home/install.conf"
    t_eq "app-config 0" "$(_manifest_get "$BACKUP_DIR" DATA_IN_USE) $(_manifest_get "$BACKUP_DIR" HAS_UNUSED_DATA)"
}
test_empty_data_home_is_recorded_as_absent() {
    fx_base; _detect; _backup_create update full; t_eq 0 "$?"
    local absent
    absent="$(_manifest_absent "$BACKUP_DIR")"
    t_contains "$absent" "config-home/install.conf"
    t_contains "$absent" "config-home/settings.json"
    t_contains "$absent" "config-home/db/db.sqlite3"
    t_eq "app-config" "$(_manifest_get "$BACKUP_DIR" DATA_IN_USE)"
}
test_leftover_partial_backup_is_removed() {
    fx_ours standalone; _detect
    mkdir -p "$BACKUP_ROOT/x.partial/config-home"
    _backup_create update full; t_eq 0 "$?"
    t_nofile "$BACKUP_ROOT/x.partial"
    t_eq "" "$(find "$BACKUP_ROOT" -name '*.partial')"
    t_file "$BACKUP_DIR/manifest"
}
# "Absent" must be proved: a database that cannot be reached is not one that does not exist
test_backup_with_a_dangling_database_folder_fails() {
    fx_ours standalone; _detect
    rm -rf "$HOME/.config/seerr/db"
    _dangling_folder "$HOME/.config/seerr/db"
    _expect_unreadable "$HOME/.config/seerr/db/db.sqlite3"
}
test_backup_with_a_dangling_unused_data_folder_fails() {
    fx_ours standalone; _detect
    rm -rf "$HOME/seerr/config"
    _dangling_folder "$HOME/seerr/config"
    _expect_unreadable "$HOME/seerr/config/settings.json"
}
test_backup_with_an_unsearchable_database_folder_fails() {
    _can_lock || { echo "skip: the tests run as root, from whom chmod takes no access away"; return 0; }
    fx_ours standalone; _detect
    chmod 000 "$HOME/.config/seerr/db"
    _expect_unreadable "$HOME/.config/seerr/db/db.sqlite3"
}
test_backup_with_an_unsearchable_unused_data_folder_fails() {
    _can_lock || { echo "skip: the tests run as root, from whom chmod takes no access away"; return 0; }
    fx_base_after_proxy; _detect
    chmod 000 "$HOME/seerr/config"
    _expect_unreadable "$HOME/seerr/config/settings.json"
}
# The callers detect, stop Seerr and then back up: the stop must be seen, the detection kept
test_full_backup_after_the_stop_keeps_what_was_detected() {
    fx_base_after_proxy
    fake_unit seerr.service active enabled 4242
    fake_proc_env 4242 "CONFIG_DIRECTORY=$HOME/seerr/config"
    _detect
    systemctl --user stop seerr
    _backup_create update full; t_eq 0 "$?"
    t_eq "process app-config 1" "$(_manifest_get "$BACKUP_DIR" DATA_SOURCE) $(_manifest_get "$BACKUP_DIR" DATA_IN_USE) $(_manifest_get "$BACKUP_DIR" SEERR_ACTIVE)"
    t_eq "1 legacy" "$DET_SEERR_ACTIVE $DET_DATA_KIND"
}
test_full_backup_is_refused_when_seerr_started_after_detection() {
    fx_ours standalone; _detect; t_eq 0 "$DET_SEERR_ACTIVE"
    systemctl --user start seerr
    _backup_create update full > /dev/null; t_eq 1 "$?"; t_eq "" "$BACKUP_DIR"
    t_nofile "$BACKUP_ROOT"
    _backup_create auto-config settings; t_eq 0 "$?"
}
test_full_backup_is_refused_while_seerr_changes_state() {
    fx_ours standalone; _detect
    local state
    for state in activating deactivating reloading; do
        fake_unit seerr.service "$state" enabled
        _backup_create update full > /dev/null; t_eq 1 "$?" "$state"
    done
    t_nofile "$BACKUP_ROOT"
    fake_unit seerr.service failed enabled
    _backup_create update full; t_eq 0 "$?"
}
# No answer means stopped only when there is no unit that could be running
test_full_backup_is_refused_when_systemd_gives_no_answer() {
    fx_ours standalone; _detect
    # shellcheck disable=SC2329 # called by seerr.sh
    systemctl() { return 1; }
    _backup_create update full > /dev/null; t_eq 1 "$?"; t_nofile "$BACKUP_ROOT"
    rm "$HOME/.config/systemd/user/seerr.service"
    _backup_create update full; t_eq 0 "$?"
}
test_backup_that_cannot_take_its_final_name_leaves_nothing() {
    fx_ours standalone; _detect
    # shellcheck disable=SC2329 # called by seerr.sh
    mv() { [[ "$1" != *.partial ]] || return 1; command mv "$@"; }
    _backup_create update full > /dev/null; t_eq 1 "$?"; t_eq "" "$BACKUP_DIR"
    t_eq "0" "$(_backup_count)"
}
test_partial_backup_that_cannot_be_removed_is_named() {
    fx_ours standalone; _detect
    mkdir -p "$BACKUP_ROOT/x.partial"
    # shellcheck disable=SC2329 # called by seerr.sh
    rm() { [[ "${*: -1}" != *.partial ]] || return 1; command rm "$@"; }
    _backup_create update full > "$HOME/out"; t_eq 0 "$?"
    t_contains "$(< "$HOME/out")" "Could not remove $BACKUP_ROOT/x.partial"
    # shellcheck disable=SC2329 # called by seerr.sh
    cmp() { return 1; }
    # shellcheck disable=SC2329 # called by seerr.sh
    date() { echo "20261228-121500"; }
    _backup_create update full > "$HOME/out"; t_eq 1 "$?"; t_eq "" "$BACKUP_DIR"
    t_contains "$(< "$HOME/out")" "Could not remove $BACKUP_ROOT/20261228-121500-update.partial"
}
# A dead mount put right on a path fails -e and -L while its parent still lists the name. None can be
# made here, so ls is faked: that branch is only covered through the fake.
test_path_state_of_a_name_that_is_listed_but_not_reachable() {
    fx_ours standalone
    rm -rf "$HOME/.config/seerr/db"
    # shellcheck disable=SC2329 # called by seerr.sh
    ls() { printf 'db\nsettings.json\n'; }
    _path_state "$HOME/.config/seerr/db"; t_eq 2 "$?" "the path itself"
    _path_state "$HOME/.config/seerr/db/db.sqlite3"; t_eq 2 "$?" "a path below it"
    # shellcheck disable=SC2329 # called by seerr.sh
    ls() { printf 'settings.json\ndb.old\n'; }
    _path_state "$HOME/.config/seerr/db/db.sqlite3"; t_eq 1 "$?" "a name that is not listed"
    # shellcheck disable=SC2329 # called by seerr.sh
    ls() { return 2; }
    _path_state "$HOME/.config/seerr/db/db.sqlite3"; t_eq 2 "$?" "a folder that cannot be listed"
}
test_path_state_below_a_folder_that_cannot_be_listed() {
    _can_lock || { echo "skip: the tests run as root, from whom chmod takes no access away"; return 0; }
    fx_ours standalone
    chmod 111 "$HOME/.config/seerr"
    _path_state "$HOME/.config/seerr/settings.old.json"
    local rc=$?
    chmod 700 "$HOME/.config/seerr"
    t_eq 2 "$rc"
}

# --- Restoring, listing and pruning ------------------------------------------

test_restore_all_returns_every_path() {
    fx_ours proxy; _detect; _backup_create update full; local b="$BACKUP_DIR"
    echo NEW > "$HOME/.config/seerr/settings.json"; echo NEWDB > "$HOME/.config/seerr/db/db.sqlite3"
    echo WAL > "$HOME/.config/seerr/db/db.sqlite3-wal"; echo X > "$HOME/.config/seerr/settings.old.json"
    rm "$HOME/seerr/env.conf"
    _backup_restore_all "$b"; t_eq 0 "$?"
    t_same "$b/config-home/settings.json" "$HOME/.config/seerr/settings.json"
    t_same "$b/config-home/db/db.sqlite3" "$HOME/.config/seerr/db/db.sqlite3"
    t_nofile "$HOME/.config/seerr/db/db.sqlite3-wal"      # a newer -wal is never left beside an old database
    t_nofile "$HOME/.config/seerr/settings.old.json"      # recorded absent, so removed
    t_same "$b/app/env.conf" "$HOME/seerr/env.conf"
    t_eq "" "$(find "$HOME" -name '*.restore-*')"
    t_not_called ' (stop|start|restart|enable|disable|daemon-reload)( |$)'
}
test_restore_all_from_settings_backup_keeps_the_database() {
    fx_ours standalone; _detect; _backup_create auto-config settings
    echo NEWDB > "$HOME/.config/seerr/db/db.sqlite3"; echo NEW > "$HOME/.config/seerr/settings.json"
    _backup_restore_all "$BACKUP_DIR"
    t_eq "NEWDB" "$(cat "$HOME/.config/seerr/db/db.sqlite3")"
    t_same "$BACKUP_DIR/config-home/settings.json" "$HOME/.config/seerr/settings.json"
}
test_restore_data_from_the_unused_set() {
    fx_base_after_proxy; _detect; _backup_create proxy full; local b="$BACKUP_DIR" env_before
    env_before="$(cat "$HOME/seerr/env.conf")"
    _backup_restore_data "$b" app-config; t_eq 0 "$?"
    t_same "$b/app-config/db/db.sqlite3" "$HOME/.config/seerr/db/db.sqlite3"
    t_same "$b/app-config/settings.json" "$HOME/.config/seerr/settings.json"
    t_eq "$env_before" "$(cat "$HOME/seerr/env.conf")"
}
test_list_skips_folders_without_a_manifest() {
    fx_ours standalone; _detect; _backup_create a settings; mkdir -p "$BACKUP_ROOT/20200101-000000-junk"
    t_eq "$BACKUP_DIR" "$(_backup_list)"
}
# Make a backup folder that holds only a manifest  $1 = name  $2 = kind  $3 = checks ok  $4 = unused
_fake_backup() {
    mkdir -p "$BACKUP_ROOT/$1"
    printf 'KIND=%s\nCHECKS_OK=%s\nHAS_UNUSED_DATA=%s\n' "$2" "$3" "$4" > "$BACKUP_ROOT/$1/manifest"
}
# The names of all backup folders, in one line
_backup_names() {
    (cd "$BACKUP_ROOT" && command ls -d -- */ | tr -d / | tr '\n' ' ' | sed 's/ $//')
}
test_prune_keeping_rules() {
    fx_ours standalone; mkdir -p "$BACKUP_ROOT"
    _fake_backup 20260101-000001-a full 1 0; _fake_backup 20260101-000002-a full 0 1
    _fake_backup 20260101-000003-a full 0 0; _fake_backup 20260101-000004-a full 0 0
    _fake_backup 20260101-000005-a full 0 0; _fake_backup 20260101-000006-a full 0 0
    _fake_backup 20260101-000007-a settings 1 0; _fake_backup 20260101-000008-a settings 1 0
    _fake_backup 20260101-000009-a settings 1 0; _fake_backup 20260101-000010-a settings 1 0
    mkdir -p "$BACKUP_ROOT/no-manifest"; BACKUP_DIR=""
    _backup_prune
    t_eq "20260101-000001-a 20260101-000002-a 20260101-000004-a 20260101-000005-a 20260101-000006-a 20260101-000008-a 20260101-000009-a 20260101-000010-a no-manifest" \
        "$(_backup_names)"
}

# A backup that holds a setup the user chose not to use is the only copy of it once the next build
# has run, so it is kept however old it is. It still counts as one of the full backups.
test_prune_keeps_the_backup_of_a_setup_that_was_set_aside() {
    fx_ours standalone; mkdir -p "$BACKUP_ROOT"
    local n
    for n in 1 2 3 4 5 6; do _fake_backup "20260101-00000$n-a" full 0 0; done
    echo 'SETUP_SET_ASIDE=1' >> "$BACKUP_ROOT/20260101-000001-a/manifest"
    # Only the mark itself counts
    echo 'SETUP_SET_ASIDE=0' >> "$BACKUP_ROOT/20260101-000002-a/manifest"
    BACKUP_DIR=""
    _backup_prune
    t_eq "20260101-000001-a 20260101-000004-a 20260101-000005-a 20260101-000006-a" "$(_backup_names)"
}

# The backup from before the links to the apps were taken out of a Seerr that is not set up alone
# holds what the user chose for the apps, so it is kept however old it is, whatever its kind
test_prune_keeps_the_backup_from_before_the_links_were_taken_out() {
    fx_ours standalone; mkdir -p "$BACKUP_ROOT"
    local n
    for n in 1 2 3 4 5 6; do _fake_backup "20260101-00000$n-a" settings 0 0; done
    for n in 1 2 3 4 5 6; do _fake_backup "20260102-00000$n-a" full 0 0; done
    echo 'LINKS_TAKEN_OUT=1' >> "$BACKUP_ROOT/20260101-000001-a/manifest"
    echo 'LINKS_TAKEN_OUT=1' >> "$BACKUP_ROOT/20260102-000001-a/manifest"
    # Only the mark itself counts
    echo 'LINKS_TAKEN_OUT=0' >> "$BACKUP_ROOT/20260101-000002-a/manifest"
    echo 'LINKS_TAKEN_OUT=' >> "$BACKUP_ROOT/20260102-000002-a/manifest"
    BACKUP_DIR=""
    _backup_prune
    t_eq "20260101-000001-a 20260101-000004-a 20260101-000005-a 20260101-000006-a 20260102-000001-a 20260102-000004-a 20260102-000005-a 20260102-000006-a" "$(_backup_names)"
}
# The backup an uninstall keeps can be the only copy of the user's data, so the newest one is kept
# however many backups follow it. It still counts as one of the full backups, and an older one behind
# it goes by the rules for every backup.
test_prune_keeps_the_newest_backup_of_an_uninstall() {
    fx_ours standalone; mkdir -p "$BACKUP_ROOT"
    local n
    for n in 1 2; do
        _fake_backup "20260101-00000$n-uninstall" full 0 0
        printf 'ACTION=uninstall\nUNINSTALLED=1\n' >> "$BACKUP_ROOT/20260101-00000$n-uninstall/manifest"
    done
    for n in 3 4 5 6; do
        _fake_backup "20260101-00000$n-update" full 0 0
        echo 'ACTION=update' >> "$BACKUP_ROOT/20260101-00000$n-update/manifest"
    done
    BACKUP_DIR=""
    _backup_prune
    t_eq "20260101-000002-uninstall 20260101-000004-update 20260101-000005-update 20260101-000006-update" "$(_backup_names)"
    # Again, as after every later change: it stays
    _fake_backup 20260101-000007-update full 0 0; _fake_backup 20260101-000008-auto-config settings 0 0
    _backup_prune
    t_eq "20260101-000002-uninstall 20260101-000005-update 20260101-000006-update 20260101-000007-update 20260101-000008-auto-config" "$(_backup_names)"
}
# An uninstall takes its backup first and can end after that with nothing removed: at a question
# answered no, at a folder that cannot be kept, at an interrupt while the host removes Ombi. Its
# backup is one of an install that is still there, and does not take the place of the backup of the
# last uninstall that did remove Seerr (UNINSTALLED=1 in the manifest).
test_prune_keeps_the_backup_of_the_last_uninstall_that_removed_seerr() {
    fx_ours standalone; mkdir -p "$BACKUP_ROOT"
    local n
    _fake_backup 20260101-000001-uninstall full 0 0
    printf 'ACTION=uninstall\nUNINSTALLED=1\n' >> "$BACKUP_ROOT/20260101-000001-uninstall/manifest"
    _fake_backup 20260101-000002-uninstall full 0 0         # given up: nothing was removed
    printf 'ACTION=uninstall\nREMOVAL_IS_MARKED=1\n' >> "$BACKUP_ROOT/20260101-000002-uninstall/manifest"
    for n in 3 4 5; do
        _fake_backup "20260101-00000$n-update" full 0 0
        echo 'ACTION=update' >> "$BACKUP_ROOT/20260101-00000$n-update/manifest"
    done
    BACKUP_DIR=""
    _backup_prune
    # The one that was given up goes by the rules for every backup
    t_eq "20260101-000001-uninstall 20260101-000003-update 20260101-000004-update 20260101-000005-update" "$(_backup_names)"
    # Only the mark itself counts
    _fake_backup 20260101-000006-uninstall full 0 0
    printf 'ACTION=uninstall\nREMOVAL_IS_MARKED=1\nUNINSTALLED=0\n' >> "$BACKUP_ROOT/20260101-000006-uninstall/manifest"
    _fake_backup 20260101-000007-update full 0 0; _fake_backup 20260101-000008-update full 0 0
    _fake_backup 20260101-000009-update full 0 0
    _backup_prune
    t_eq "20260101-000001-uninstall 20260101-000007-update 20260101-000008-update 20260101-000009-update" "$(_backup_names)"
}
# A backup that an uninstall took before that mark was written has none. Where no backup has the
# mark, the newest one that an uninstall took is kept, as it was then.
test_prune_keeps_the_newest_backup_of_an_uninstall_from_before_the_mark() {
    fx_ours standalone; mkdir -p "$BACKUP_ROOT"
    local n
    for n in 1 2; do
        _fake_backup "20260101-00000$n-uninstall" full 0 0
        echo 'ACTION=uninstall' >> "$BACKUP_ROOT/20260101-00000$n-uninstall/manifest"
    done
    for n in 3 4 5 6; do
        _fake_backup "20260101-00000$n-update" full 0 0
        echo 'ACTION=update' >> "$BACKUP_ROOT/20260101-00000$n-update/manifest"
    done
    BACKUP_DIR=""
    _backup_prune
    t_eq "20260101-000002-uninstall 20260101-000004-update 20260101-000005-update 20260101-000006-update" "$(_backup_names)"
}
# An uninstall by this script says in its backup, from the start, that it marks a removal
# (REMOVAL_IS_MARKED). One that was given up has that line and no mark, and is no stand-in: it does
# not take the place of the backup of a real uninstall from before the mark, which has neither.
test_prune_keeps_an_uninstall_from_before_the_mark_over_a_later_one_that_was_given_up() {
    fx_ours standalone; mkdir -p "$BACKUP_ROOT"
    local n
    _fake_backup 20260101-000001-uninstall full 0 0         # from before the mark: Seerr was removed
    echo 'ACTION=uninstall' >> "$BACKUP_ROOT/20260101-000001-uninstall/manifest"
    _fake_backup 20260101-000002-uninstall full 0 0         # by this script, given up
    printf 'ACTION=uninstall\nREMOVAL_IS_MARKED=1\n' >> "$BACKUP_ROOT/20260101-000002-uninstall/manifest"
    for n in 3 4 5; do
        _fake_backup "20260101-00000$n-update" full 0 0
        echo 'ACTION=update' >> "$BACKUP_ROOT/20260101-00000$n-update/manifest"
    done
    BACKUP_DIR=""
    t_eq "$BACKUP_ROOT/20260101-000001-uninstall" "$(_backup_of_the_last_uninstall)"
    _backup_prune
    t_eq "20260101-000001-uninstall 20260101-000003-update 20260101-000004-update 20260101-000005-update" "$(_backup_names)"
    # With nothing from before the mark, one that was given up is not kept for being an uninstall's
    rm -rf "$BACKUP_ROOT/20260101-000001-uninstall"
    _fake_backup 20260101-000006-uninstall full 0 0
    printf 'ACTION=uninstall\nREMOVAL_IS_MARKED=1\n' >> "$BACKUP_ROOT/20260101-000006-uninstall/manifest"
    t_eq "" "$(_backup_of_the_last_uninstall)"
    for n in 7 8 9; do _fake_backup "20260101-00000$n-update" full 0 0; done
    _backup_prune
    t_eq "20260101-000007-update 20260101-000008-update 20260101-000009-update" "$(_backup_names)"
}
# The backup of an uninstall says so from the start, and that of another action does not
test_the_backup_of_an_uninstall_says_that_a_removal_is_marked() {
    fx_ours standalone; _detect; fake_clock
    _backup_create uninstall full > /dev/null; t_eq 0 "$?"
    t_eq 1 "$(_manifest_get "$BACKUP_DIR" REMOVAL_IS_MARKED)" "in the backup of an uninstall"
    t_eq "" "$(grep '^UNINSTALLED=' "$BACKUP_DIR/manifest" || true)" "the mark before anything is removed"
    _restore_usable "$BACKUP_DIR" || _t_die "the backup of an uninstall cannot be restored"
    local taken="$BACKUP_DIR"
    _backup_mark_uninstalled "$taken"; t_eq 0 "$?"
    t_eq "1 1" "$(_manifest_get "$taken" REMOVAL_IS_MARKED) $(_manifest_get "$taken" UNINSTALLED)"
    fake_clock_step 60
    _backup_create update full > /dev/null; t_eq 0 "$?"
    t_eq "" "$(grep '^REMOVAL_IS_MARKED=' "$BACKUP_DIR/manifest" || true)" "in the backup of an update"
}
# What made a backup is read from its manifest, as _backup_create writes it, not from its name
test_prune_knows_the_backup_of_an_uninstall_by_its_manifest() {
    fx_ours standalone; _detect; fake_clock
    _backup_create uninstall full > /dev/null; t_eq 0 "$?"
    local n kept="$BACKUP_DIR"
    t_eq "uninstall" "$(_manifest_get "$kept" ACTION)"
    # As the uninstall does when it goes on to remove Seerr
    _backup_mark_uninstalled "$kept"; t_eq 0 "$?"
    for n in 1 2 3 4; do
        fake_clock_step 60
        _backup_create update full > /dev/null; t_eq 0 "$?" "backup $n"
    done
    _fake_backup 20200101-000001-uninstall full 0 0     # named like one, and made by another action
    echo 'ACTION=update' >> "$BACKUP_ROOT/20200101-000001-uninstall/manifest"
    BACKUP_DIR=""
    _backup_prune
    t_file "$kept/manifest"; t_nofile "$BACKUP_ROOT/20200101-000001-uninstall"
    t_eq 4 "$(_backup_list | wc -l | tr -d ' ')"
}
test_backup_mark_adds_one_line_with_the_key_to_the_manifest() {
    fx_ours standalone; _detect; _backup_create update settings; t_eq 0 "$?"
    local before; before="$(< "$BACKUP_DIR/manifest")"
    t_eq "1" "$(_manifest_get "$BACKUP_DIR" LINKS_TAKEN_OUT > /dev/null; echo $?)" "the mark of an ordinary backup"
    _backup_mark "$BACKUP_DIR" LINKS_TAKEN_OUT; t_eq 0 "$?"
    t_eq "$before"$'\n'"LINKS_TAKEN_OUT=1" "$(< "$BACKUP_DIR/manifest")" "the manifest"
    _expect_mode 600 "$BACKUP_DIR/manifest"; t_nofile "$BACKUP_DIR/manifest.tmp"
    _restore_usable "$BACKUP_DIR" || _t_die "the marked backup cannot be restored"
    # Marked once, however often it is asked for, and each mark is a line of its own
    _backup_mark "$BACKUP_DIR" LINKS_TAKEN_OUT; t_eq 0 "$?"
    t_eq "1" "$(grep -c '^LINKS_TAKEN_OUT=' "$BACKUP_DIR/manifest")" "lines of the mark"
    _backup_mark_set_aside "$BACKUP_DIR"; t_eq 0 "$?"
    t_eq "$before"$'\n'"LINKS_TAKEN_OUT=1"$'\n'"SETUP_SET_ASIDE=1" "$(< "$BACKUP_DIR/manifest")" "the manifest with both marks"
    # Nothing but a key is written, and nothing but a backup is written to
    _backup_mark "$BACKUP_DIR" ""; t_eq 1 "$?"; _backup_mark "$BACKUP_DIR" $'A=1\nKIND'; t_eq 1 "$?"
    _backup_mark "" LINKS_TAKEN_OUT; t_eq 1 "$?"
    t_eq "$before"$'\n'"LINKS_TAKEN_OUT=1"$'\n'"SETUP_SET_ASIDE=1" "$(< "$BACKUP_DIR/manifest")" "the manifest after marks that were refused"
}
test_backup_mark_set_aside_adds_one_line_to_the_manifest() {
    fx_ours standalone; _detect; _backup_create update settings; t_eq 0 "$?"
    local before; before="$(< "$BACKUP_DIR/manifest")"
    t_eq "1" "$(_manifest_get "$BACKUP_DIR" SETUP_SET_ASIDE > /dev/null; echo $?)" "the mark of an ordinary backup"
    _backup_mark_set_aside "$BACKUP_DIR"; t_eq 0 "$?"
    t_eq "$before"$'\n'"SETUP_SET_ASIDE=1" "$(< "$BACKUP_DIR/manifest")" "the manifest"
    _expect_mode 600 "$BACKUP_DIR/manifest"; t_nofile "$BACKUP_DIR/manifest.tmp"
    _restore_usable "$BACKUP_DIR" || _t_die "the marked backup cannot be restored"
    # Marked once, however often it is asked for
    _backup_mark_set_aside "$BACKUP_DIR"; t_eq 0 "$?"
    t_eq "1" "$(grep -c '^SETUP_SET_ASIDE=' "$BACKUP_DIR/manifest")" "lines of the mark"
}
test_backup_mark_set_aside_keeps_a_last_line_that_was_not_ended() {
    fx_ours standalone; mkdir -p "$BACKUP_ROOT"; _fake_backup 20260101-000001-a full 0 0
    printf 'KIND=full\nPART=app full' > "$BACKUP_ROOT/20260101-000001-a/manifest"
    _backup_mark_set_aside "$BACKUP_ROOT/20260101-000001-a"; t_eq 0 "$?"
    t_eq $'KIND=full\nPART=app full\nSETUP_SET_ASIDE=1' "$(< "$BACKUP_ROOT/20260101-000001-a/manifest")"
}
test_backup_mark_set_aside_leaves_the_manifest_whole_when_it_cannot_be_written() {
    fx_ours standalone; _detect; _backup_create update settings; t_eq 0 "$?"
    local before; before="$(< "$BACKUP_DIR/manifest")"
    # shellcheck disable=SC2329 # called by seerr.sh
    mv() { return 1; }
    _backup_mark_set_aside "$BACKUP_DIR"; t_eq 1 "$?"
    unset -f mv
    t_eq "$before" "$(< "$BACKUP_DIR/manifest")" "the manifest"; t_nofile "$BACKUP_DIR/manifest.tmp"
    # Nothing but a backup is written to
    mkdir -p "$HOME/elsewhere"; echo 'KIND=full' > "$HOME/elsewhere/manifest"
    _backup_mark_set_aside "$HOME/elsewhere"; t_eq 1 "$?"
    _backup_mark_set_aside ""; t_eq 1 "$?"
    t_eq "KIND=full" "$(< "$HOME/elsewhere/manifest")"
}

# Every file below the given folders with its checksum, to show that nothing changed
_snapshot() {
    find "$@" -type f | sort | xargs cksum
}
# Change what the backup holds, so that a restore that wrongly happens shows
_change_data() {
    echo NEW > "$HOME/.config/seerr/settings.json"; echo NEWDB > "$HOME/.config/seerr/db/db.sqlite3"
    echo WAL > "$HOME/.config/seerr/db/db.sqlite3-wal"; echo OLD > "$HOME/.config/seerr/settings.old.json"
    echo PORT=1 > "$HOME/seerr/env.conf"
}
# Both restore functions must refuse $1 and change nothing
_expect_not_restorable() {
    local before
    before="$(_snapshot "$HOME/.config/seerr" "$HOME/seerr")"
    _backup_restore_all "$1" > /dev/null; t_eq 1 "$?" "restore all of $1"
    _backup_restore_data "$1" config-home > /dev/null; t_eq 1 "$?" "restore data of $1"
    t_eq "$before" "$(_snapshot "$HOME/.config/seerr" "$HOME/seerr")"
}
test_restore_refuses_what_is_not_a_backup() {
    fx_ours standalone; _detect; _backup_create update full; local b="$BACKUP_DIR"
    _change_data
    cp -r "$b" "$HOME/elsewhere"
    cp -r "$b" "$BACKUP_ROOT/copy.partial"
    cp -r "$b" "$BACKUP_ROOT/no-manifest"; rm "$BACKUP_ROOT/no-manifest/manifest"
    cp -r "$b" "$BACKUP_ROOT/no-kind"; sed -i '/^KIND=/d' "$BACKUP_ROOT/no-kind/manifest"
    cp -r "$b/." "$HOME/.config"          # so that $BACKUP_ROOT/.. looks like a backup
    mkdir -p "$b/inner"; cp -r "$b/config-home" "$b/manifest" "$b/inner"
    local dir
    for dir in "$HOME/elsewhere" "$BACKUP_ROOT/copy.partial" "$BACKUP_ROOT/no-manifest" "$BACKUP_ROOT/no-kind" \
        "$BACKUP_ROOT/.." "$b/inner" "$BACKUP_ROOT/missing" "$BACKUP_ROOT" ""; do
        _expect_not_restorable "$dir"
    done
}
test_restore_data_refuses_an_unknown_part() {
    fx_ours standalone; _detect; _backup_create update full; local b="$BACKUP_DIR"
    _change_data
    local before part
    before="$(_snapshot "$HOME/.config/seerr" "$HOME/seerr")"
    for part in app units "" ../config-home; do
        _backup_restore_data "$b" "$part" > /dev/null; t_eq 1 "$?" "part $part"
    done
    t_eq "$before" "$(_snapshot "$HOME/.config/seerr" "$HOME/seerr")"
}
test_restore_is_refused_while_seerr_is_active() {
    fx_ours standalone; _detect; _backup_create update full; local b="$BACKUP_DIR"
    _change_data
    systemctl --user start seerr
    local before
    before="$(_snapshot "$HOME/.config/seerr" "$HOME/seerr")"
    _backup_restore_all "$b" > "$HOME/out"; t_eq 1 "$?"
    t_contains "$(< "$HOME/out")" "not stopped"
    _backup_restore_data "$b" config-home > "$HOME/out"; t_eq 1 "$?"
    t_contains "$(< "$HOME/out")" "not stopped"
    t_eq "$before" "$(_snapshot "$HOME/.config/seerr" "$HOME/seerr")"
    t_not_called ' (stop|restart|enable|disable)( |$)'
}
test_restore_of_a_settings_backup_is_allowed_while_seerr_is_active() {
    fx_ours standalone; _detect; _backup_create auto-config settings; local b="$BACKUP_DIR"
    _change_data
    systemctl --user start seerr
    _backup_restore_all "$b"; t_eq 0 "$?"
    t_same "$b/config-home/settings.json" "$HOME/.config/seerr/settings.json"
    echo NEW > "$HOME/.config/seerr/settings.json"
    _backup_restore_data "$b" config-home; t_eq 0 "$?"
    t_same "$b/config-home/settings.json" "$HOME/.config/seerr/settings.json"
    t_eq "NEWDB WAL" "$(cat "$HOME/.config/seerr/db/db.sqlite3") $(cat "$HOME/.config/seerr/db/db.sqlite3-wal")"
}
# Removing a database that did not exist is as much a change to it as replacing one
test_restore_that_would_remove_a_database_is_refused_while_seerr_is_active() {
    fx_ours standalone; rm "$HOME/.config/seerr/db/db.sqlite3"
    _detect; _backup_create update full; local b="$BACKUP_DIR"
    echo NEWDB > "$HOME/.config/seerr/db/db.sqlite3"
    systemctl --user start seerr
    _backup_restore_all "$b" > /dev/null; t_eq 1 "$?"
    t_eq "NEWDB" "$(cat "$HOME/.config/seerr/db/db.sqlite3")"
    systemctl --user stop seerr
    _backup_restore_all "$b"; t_eq 0 "$?"
    t_nofile "$HOME/.config/seerr/db/db.sqlite3"
}
test_failed_comparison_leaves_the_destination_alone() {
    fx_ours standalone; _detect; _backup_create update full; local b="$BACKUP_DIR"
    _change_data
    # shellcheck disable=SC2329 # called by seerr.sh
    cmp() { [[ "${*: -1}" != */settings.json.restore-tmp ]] || return 1; command cmp "$@"; }
    _backup_restore_all "$b" > "$HOME/out"; t_eq 1 "$?"
    unset -f cmp
    t_contains "$(< "$HOME/out")" "Could not restore $HOME/.config/seerr/settings.json"
    t_eq "NEW" "$(cat "$HOME/.config/seerr/settings.json")"
    t_eq "" "$(find "$HOME" -name '*.restore-tmp')"
    # The other files are still put back, but no data file is removed
    t_same "$b/config-home/db/db.sqlite3" "$HOME/.config/seerr/db/db.sqlite3"
    t_same "$b/app/env.conf" "$HOME/seerr/env.conf"
    t_file "$HOME/.config/seerr/settings.old.json"
}
# A database that cannot be moved in still needs the -wal and -shm it had
test_failed_database_move_keeps_the_current_wal() {
    fx_ours standalone; _detect; _backup_create update full; local b="$BACKUP_DIR"
    _change_data
    echo SHM > "$HOME/.config/seerr/db/db.sqlite3-shm"
    # shellcheck disable=SC2329 # called by seerr.sh
    mv() { [[ "${*: -1}" != */db/db.sqlite3 ]] || return 1; command mv "$@"; }
    local db="$HOME/.config/seerr/db/db.sqlite3" call
    for call in "_backup_restore_all $b" "_backup_restore_data $b config-home"; do
        $call > /dev/null; t_eq 1 "$?" "$call"
        t_eq "NEWDB WAL SHM" "$(cat "$db") $(cat "$db-wal" 2>&1) $(cat "$db-shm" 2>&1)" "$call"
        t_eq "" "$(find "$HOME" -name '*.restore-*')" "$call"
    done
}
# The current database and its -wal belong together: neither goes unless the stored one is ready
test_failed_database_copy_keeps_the_current_database_whole() {
    fx_ours standalone; _detect; _backup_create update full; local b="$BACKUP_DIR"
    _change_data
    # shellcheck disable=SC2329 # called by seerr.sh
    cp() { [[ "${*: -1}" != */db.sqlite3.restore-tmp ]] || return 1; command cp "$@"; }
    _backup_restore_all "$b" > /dev/null; t_eq 1 "$?"
    t_eq "NEWDB WAL" "$(cat "$HOME/.config/seerr/db/db.sqlite3") $(cat "$HOME/.config/seerr/db/db.sqlite3-wal")"
    t_same "$b/config-home/settings.json" "$HOME/.config/seerr/settings.json"
    _change_data
    _backup_restore_data "$b" config-home > /dev/null; t_eq 1 "$?"
    t_eq "NEWDB WAL" "$(cat "$HOME/.config/seerr/db/db.sqlite3") $(cat "$HOME/.config/seerr/db/db.sqlite3-wal")"
    t_eq "" "$(find "$HOME" -name '*.restore-tmp')"
}
test_database_is_not_replaced_when_the_newer_wal_stays() {
    fx_ours standalone; _detect; _backup_create update full; local b="$BACKUP_DIR"
    _change_data
    # The -wal cannot be set aside
    # shellcheck disable=SC2329 # called by seerr.sh
    mv() { [[ "${*: -2:1}" != */db.sqlite3-wal ]] || return 1; command mv "$@"; }
    _backup_restore_all "$b" > /dev/null; t_eq 1 "$?"
    t_eq "NEWDB WAL" "$(cat "$HOME/.config/seerr/db/db.sqlite3") $(cat "$HOME/.config/seerr/db/db.sqlite3-wal")"
    t_eq "" "$(find "$HOME" -name '*.restore-*')"
}

# --- A restore needs a complete backup ---------------------------------------

_destinations() {
    _snapshot "$HOME/.config/seerr" "$HOME/seerr" "$HOME/.config/systemd"
}
# Restoring all of $1 must fail, name $2 and leave every destination as it was
_expect_incomplete() {
    local before
    before="$(_destinations)"
    _backup_restore_all "$1" > "$HOME/out"; t_eq 1 "$?" "restore all without $2"
    t_contains "$(< "$HOME/out")" "$2"
    t_eq "$before" "$(_destinations)" "after restore all without $2"
}
# The same for restoring the data of part $2; $3 is the file that must be named
_expect_incomplete_data() {
    local before
    before="$(_destinations)"
    _backup_restore_data "$1" "$2" > "$HOME/out"; t_eq 1 "$?" "restore data without $3"
    t_contains "$(< "$HOME/out")" "$3"
    t_eq "$before" "$(_destinations)" "after restore data without $3"
}
# A full backup of our install with the proxy, then other data in place  $1... = files it loses
_incomplete_backup() {
    fx_ours proxy; _detect; _backup_create update full
    local file
    for file in "$@"; do
        rm "$BACKUP_DIR/$file" || _t_die "the backup has no $file"
    done
    _change_data
}
test_restore_all_refuses_a_backup_that_lost_its_settings() {
    _incomplete_backup config-home/settings.json
    _expect_incomplete "$BACKUP_DIR" "$BACKUP_DIR/config-home/settings.json"
    _expect_incomplete_data "$BACKUP_DIR" config-home "$BACKUP_DIR/config-home/settings.json"
}
test_restore_all_refuses_a_backup_that_lost_env_conf() {
    _incomplete_backup app/env.conf
    rm "$HOME/seerr/env.conf"
    _expect_incomplete "$BACKUP_DIR" "$BACKUP_DIR/app/env.conf"
}
# A backup that lost its database file does not say there was none
test_restore_all_refuses_a_backup_that_lost_its_database() {
    _incomplete_backup config-home/db/db.sqlite3
    _expect_incomplete "$BACKUP_DIR" "$BACKUP_DIR/config-home/db/db.sqlite3"
}
test_restore_data_refuses_a_backup_that_lost_its_database() {
    _incomplete_backup config-home/db/db.sqlite3
    _expect_incomplete_data "$BACKUP_DIR" config-home "$BACKUP_DIR/config-home/db/db.sqlite3"
}
test_restore_all_refuses_a_backup_that_lost_a_unit_or_the_ledger() {
    _incomplete_backup units/seerr.service
    _expect_incomplete "$BACKUP_DIR" "$BACKUP_DIR/units/seerr.service"
    cp "$HOME/.config/systemd/user/seerr.service" "$BACKUP_DIR/units/seerr.service"
    rm "$BACKUP_DIR/config-home/install.conf"
    _expect_incomplete "$BACKUP_DIR" "$BACKUP_DIR/config-home/install.conf"
}
test_restore_refuses_a_folder_where_a_stored_file_should_be() {
    _incomplete_backup config-home/settings.json
    mkdir "$BACKUP_DIR/config-home/settings.json"
    _expect_incomplete "$BACKUP_DIR" "$BACKUP_DIR/config-home/settings.json"
}
# Data that was not in use is taken whole, so its database is accounted for at any kind of backup
test_restore_refuses_a_settings_backup_that_lost_the_unused_database() {
    fx_base_after_proxy; _detect; _backup_create proxy settings; local b="$BACKUP_DIR"
    _change_data
    rm "$b/app-config/db/db.sqlite3"
    _expect_incomplete "$b" "$b/app-config/db/db.sqlite3"
    _expect_incomplete_data "$b" app-config "$b/app-config/db/db.sqlite3"
    rm -rf "$b/app-config"
    _expect_incomplete "$b" "$b/app-config/"
    _expect_incomplete_data "$b" app-config "$b/app-config/"
}
test_restore_refuses_a_manifest_that_does_not_name_its_parts() {
    fx_ours standalone; _detect; _backup_create update full; local b="$BACKUP_DIR"
    _change_data
    sed -i '/^PART=/d' "$b/manifest"
    _expect_not_restorable "$b"
}
test_manifest_names_every_part_and_its_kind() {
    fx_base_after_proxy; _detect; _backup_create proxy settings
    t_eq "app settings|units settings|config-home settings|app-config full" \
        "$(sed -n 's/^PART=//p' "$BACKUP_DIR/manifest" | tr '\n' '|' | sed 's/|$//')"
}
# With the data somewhere else, a stored folder can hold data with nothing about it listed as absent
test_restore_refuses_a_backup_that_lost_a_stored_folder_with_no_data_in_use() {
    fx_ours standalone
    echo WAL > "$HOME/.config/seerr/db/db.sqlite3-wal"; echo SHM > "$HOME/.config/seerr/db/db.sqlite3-shm"
    printf '%s\n' PORT=12345 "CONFIG_DIRECTORY=$HOME/elsewhere" > "$HOME/seerr/env.conf"
    _detect; _backup_create uninstall settings; local b="$BACKUP_DIR"
    t_eq "none 1" "$(_manifest_get "$b" DATA_IN_USE) $(_manifest_get "$b" HAS_UNUSED_DATA)"
    rm -rf "$b/config-home/db"
    _expect_not_restorable "$b"
}
# A restore that was killed half way leaves the -wal and -shm under another name
test_restore_puts_back_what_a_killed_restore_set_aside() {
    fx_ours standalone; _detect; _backup_create update full; local b="$BACKUP_DIR"
    local db="$HOME/.config/seerr/db/db.sqlite3"
    echo NEWDB > "$db"; echo WAL > "$db-wal.restore-old"; echo SHM > "$db-shm.restore-old"
    # shellcheck disable=SC2329 # called by seerr.sh
    cp() { [[ "${*: -1}" != */db.sqlite3.restore-tmp ]] || return 1; command cp "$@"; }
    _backup_restore_all "$b" > /dev/null; t_eq 1 "$?"
    t_eq "NEWDB WAL SHM" "$(cat "$db") $(cat "$db-wal" 2>&1) $(cat "$db-shm" 2>&1)"
    t_eq "" "$(find "$HOME" -name '*.restore-*')"
}
# The name is taken by a newer file, which stays where it is
test_restore_keeps_a_wal_that_has_its_own_name() {
    fx_ours standalone; _detect; _backup_create update full; local b="$BACKUP_DIR"
    local db="$HOME/.config/seerr/db/db.sqlite3"
    echo NEWDB > "$db"; echo NEWER > "$db-wal"; echo OLDER > "$db-wal.restore-old"
    # shellcheck disable=SC2329 # called by seerr.sh
    cp() { [[ "${*: -1}" != */db.sqlite3.restore-tmp ]] || return 1; command cp "$@"; }
    _backup_restore_all "$b" > /dev/null; t_eq 1 "$?"
    t_eq "NEWER" "$(cat "$db-wal")"
}
# With the data somewhere else, only what one of the two folders held was taken from it
test_restore_accepts_backups_of_an_install_with_its_data_elsewhere() {
    fx_ours standalone
    printf '%s\n' PORT=12345 "CONFIG_DIRECTORY=$HOME/elsewhere" > "$HOME/seerr/env.conf"
    _detect; t_eq other "$DET_DATA_KIND"
    local kind
    for kind in full settings; do
        _backup_create uninstall "$kind"; _backup_restore_all "$BACKUP_DIR"; t_eq 0 "$?" "home data, $kind"
    done
    rm -rf "$HOME/.config/seerr/db" "$HOME/.config/seerr/settings.json"
    _t_fx_data "$HOME/seerr/config" legacy
    _detect
    for kind in full settings; do
        _backup_create uninstall "$kind"; _backup_restore_all "$BACKUP_DIR"; t_eq 0 "$?" "legacy data, $kind"
    done
}
# Every copy comes before every removal, and data is removed only when all of it came back
test_restore_all_removes_no_data_when_data_could_not_be_copied() {
    fx_base; _detect; _backup_create update full; local b="$BACKUP_DIR" fail
    for fail in settings.json db/db.sqlite3; do
        _t_fx_data "$HOME/.config/seerr" adopted
        echo OLD > "$HOME/.config/seerr/settings.old.json"; echo LEDGER > "$HOME/.config/seerr/install.conf"
        rm -rf "$HOME/seerr/config"
        # shellcheck disable=SC2329 # called by seerr.sh
        cp() { [[ "${*: -1}" != "$HOME/seerr/config/$fail.restore-tmp" ]] || return 1; command cp "$@"; }
        _backup_restore_all "$b" > "$HOME/out"; t_eq 1 "$?" "$fail"
        unset -f cp
        t_file "$HOME/.config/seerr/settings.json"
        t_file "$HOME/.config/seerr/settings.old.json"
        t_eq "adopted" "$(cat "$HOME/.config/seerr/db/db.sqlite3")" "$fail"
        t_nofile "$HOME/.config/seerr/install.conf"      # neither settings nor a database
        t_contains "$(< "$HOME/out")" "were left in the data folders"
    done
}
test_restore_all_removes_data_when_only_another_file_could_not_be_copied() {
    fx_base; _detect; _backup_create update full; local b="$BACKUP_DIR"
    _t_fx_data "$HOME/.config/seerr" adopted
    # shellcheck disable=SC2329 # called by seerr.sh
    cp() { [[ "${*: -1}" != */env.conf.restore-tmp ]] || return 1; command cp "$@"; }
    _backup_restore_all "$b" > /dev/null; t_eq 1 "$?"
    t_nofile "$HOME/.config/seerr/settings.json"
    t_nofile "$HOME/.config/seerr/db/db.sqlite3"
}
test_restore_all_of_a_base_install_removes_what_was_added_to_the_data_home() {
    fx_base; _detect; _backup_create update full; local b="$BACKUP_DIR" name
    _t_fx_data "$HOME/.config/seerr" adopted
    for name in settings.old.json install.conf db/db.sqlite3-wal db/db.sqlite3-shm notes.txt db/other.db; do
        echo ADDED > "$HOME/.config/seerr/$name"
    done
    echo CHANGED > "$HOME/seerr/config/db/db.sqlite3"
    _backup_restore_all "$b"; t_eq 0 "$?"
    t_eq "db/other.db notes.txt" \
        "$(cd "$HOME/.config/seerr" && find . -type f | sed 's|^\./||' | sort | tr '\n' ' ' | sed 's/ $//')"
    t_same "$b/app-config/db/db.sqlite3" "$HOME/seerr/config/db/db.sqlite3"
}
test_restore_never_removes_a_folder() {
    fx_ours standalone; _detect; _backup_create update full
    mkdir -p "$HOME/.config/seerr/settings.old.json"
    echo KEEP > "$HOME/.config/seerr/settings.old.json/file"
    _backup_restore_all "$BACKUP_DIR" > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(< "$HOME/out")" "Could not remove $HOME/.config/seerr/settings.old.json"
    t_file "$HOME/.config/seerr/settings.old.json/file"
}
test_restore_never_moves_a_file_into_a_folder() {
    fx_ours standalone; _detect; _backup_create update full
    rm "$HOME/seerr/env.conf"; mkdir "$HOME/seerr/env.conf"
    _backup_restore_all "$BACKUP_DIR" > /dev/null; t_eq 1 "$?"
    t_eq "" "$(find "$HOME/seerr/env.conf" -mindepth 1)"
}
# Both parts would be written into one folder, the second over the first
test_restore_all_refuses_two_parts_for_one_linked_folder() {
    fx_base_after_proxy; _detect; _backup_create proxy full; local b="$BACKUP_DIR"
    rm -rf "$HOME/seerr/config"
    _link_folder "$HOME/.config/seerr" "$HOME/seerr/config"
    local before
    before="$(_snapshot "$HOME/.config/seerr")"
    _backup_restore_all "$b" > "$HOME/out"; t_eq 1 "$?"
    t_contains "$(< "$HOME/out")" "one folder through a link"
    t_eq "$before" "$(_snapshot "$HOME/.config/seerr")"
}
test_restore_data_into_a_data_home_without_a_database_folder() {
    fx_ours standalone; _detect; _backup_create update full; local b="$BACKUP_DIR"
    rm -rf "$HOME/.config/seerr/db"
    _backup_restore_data "$b" config-home; t_eq 0 "$?"
    t_same "$b/config-home/db/db.sqlite3" "$HOME/.config/seerr/db/db.sqlite3"
    _expect_mode 700 "$HOME/.config/seerr/db"
}
test_restore_data_touches_only_the_data() {
    fx_ours proxy; _detect; _backup_create update full; local b="$BACKUP_DIR"
    _change_data
    echo LEDGER > "$HOME/.config/seerr/install.conf"
    rm "$HOME/.config/systemd/user/seerr-proxy.service"
    _backup_restore_data "$b" config-home; t_eq 0 "$?"
    t_eq "OLD LEDGER PORT=1" "$(cat "$HOME/.config/seerr/settings.old.json") $(cat "$HOME/.config/seerr/install.conf") $(cat "$HOME/seerr/env.conf")"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"
    t_nofile "$HOME/.config/seerr/db/db.sqlite3-wal"
}
test_restore_data_from_a_part_that_holds_nothing_fails() {
    fx_ours standalone; _detect; _backup_create update full; local b="$BACKUP_DIR"
    _change_data
    local before
    before="$(_snapshot "$HOME/.config/seerr")"
    _backup_restore_data "$b" app-config > "$HOME/out"; t_eq 1 "$?"
    t_contains "$(< "$HOME/out")" "holds no data"
    t_eq "$before" "$(_snapshot "$HOME/.config/seerr")"
}
test_restore_of_an_unreadable_stored_folder_fails() {
    _can_lock || { echo "skip: the tests run as root, from whom chmod takes no access away"; return 0; }
    fx_ours standalone; _detect; _backup_create update full; local b="$BACKUP_DIR"
    _change_data
    chmod 000 "$b/config-home/db"
    _backup_restore_all "$b" > /dev/null; local all=$?
    _backup_restore_data "$b" config-home > /dev/null; local data=$?
    chmod 700 "$b/config-home/db"
    t_eq "1 1" "$all $data"
    t_eq "NEWDB WAL" "$(cat "$HOME/.config/seerr/db/db.sqlite3") $(cat "$HOME/.config/seerr/db/db.sqlite3-wal")"
}
test_list_is_newest_first_and_skips_partial_folders() {
    fx_ours standalone
    t_eq "" "$(_backup_list)"
    local name
    for name in 20260101-000001-a 20260102-000001-a 20260102-000001-a-2 20260102-000001-a-10 20260103-000001-a.partial; do
        _fake_backup "$name" full 0 0
    done
    t_eq "$(printf "$BACKUP_ROOT/%s\n" 20260102-000001-a-10 20260102-000001-a-2 20260102-000001-a 20260101-000001-a)" \
        "$(_backup_list)"
}
test_prune_ignores_partial_folders() {
    fx_ours standalone
    local n
    for n in 1 2 3 4; do _fake_backup "20260101-00000$n-a" full 0 0; done
    _fake_backup 20260101-000005-a.partial full 0 0
    BACKUP_DIR=""
    _backup_prune
    t_eq "20260101-000002-a 20260101-000003-a 20260101-000004-a 20260101-000005-a.partial" "$(_backup_names)"
}
test_prune_never_removes_the_backup_just_taken() {
    fx_ours standalone
    local n
    for n in 1 2 3 4 5; do _fake_backup "20260101-00000$n-a" full 0 0; done
    BACKUP_DIR="$BACKUP_ROOT/20260101-000001-a"
    _backup_prune
    t_eq "20260101-000001-a 20260101-000003-a 20260101-000004-a 20260101-000005-a" "$(_backup_names)"
}
test_prune_leaves_links_and_unknown_kinds() {
    fx_ours standalone
    local n
    for n in 1 2 3 4; do _fake_backup "20260101-00000$n-a" full 0 0; done
    _fake_backup 20250101-000000-odd other 0 0
    BACKUP_DIR=""
    mkdir -p "$HOME/kept"; cp "$BACKUP_ROOT/20260101-000001-a/manifest" "$HOME/kept"
    _link_folder "$HOME/kept" "$BACKUP_ROOT/20270101-000000-link"
    _backup_prune
    t_file "$HOME/kept/manifest"
    t_eq "20250101-000000-odd 20260101-000002-a 20260101-000003-a 20260101-000004-a 20270101-000000-link" "$(_backup_names)"
}
test_prune_names_a_backup_it_cannot_remove_and_goes_on() {
    fx_ours standalone
    local n
    for n in 1 2 3 4 5; do _fake_backup "20260101-00000$n-a" full 0 0; done
    BACKUP_DIR=""
    # shellcheck disable=SC2329 # called by seerr.sh
    rm() { [[ "${*: -1}" != */20260101-000002-a.partial ]] || return 1; command rm "$@"; }
    _backup_prune > "$HOME/out"
    t_contains "$(< "$HOME/out")" "Could not remove the old backup $BACKUP_ROOT/20260101-000002-a"
    t_eq "20260101-000002-a.partial 20260101-000003-a 20260101-000004-a 20260101-000005-a" "$(_backup_names)"
}
# A removal that stops half way must not leave something that still counts as a backup
test_prune_leaves_no_damaged_backup_behind_a_failed_removal() {
    fx_ours standalone
    local n
    for n in 1 2 3 4; do
        _fake_backup "20260101-00000$n-a" full 0 0
        mkdir -p "$BACKUP_ROOT/20260101-00000$n-a/config-home" "$BACKUP_ROOT/20260101-00000$n-a/app"
    done
    BACKUP_DIR=""
    # shellcheck disable=SC2329 # called by seerr.sh
    rm() {
        [[ "${*: -1}" == */20260101-000001-a* ]] || { command rm "$@"; return; }
        command rm -rf "${*: -1}/config-home"
        return 1
    }
    _backup_prune > "$HOME/out"
    t_nofile "$BACKUP_ROOT/20260101-000001-a"
    t_file "$BACKUP_ROOT/20260101-000001-a.partial/manifest"
    t_eq "$(printf "$BACKUP_ROOT/%s\n" 20260101-000004-a 20260101-000003-a 20260101-000002-a)" "$(_backup_list)"
    t_contains "$(< "$HOME/out")" "$BACKUP_ROOT/20260101-000001-a.partial"
}
test_prune_keeps_a_backup_whole_when_it_cannot_be_renamed() {
    fx_ours standalone
    local n
    for n in 1 2 3 4 5; do _fake_backup "20260101-00000$n-a" full 0 0; done
    mkdir "$BACKUP_ROOT/20260101-000001-a.partial"          # in the way of the new name
    BACKUP_DIR=""
    # shellcheck disable=SC2329 # called by seerr.sh
    mv() { [[ "${*: -2:1}" != */20260101-000002-a ]] || return 1; command mv "$@"; }
    _backup_prune > "$HOME/out"
    t_file "$BACKUP_ROOT/20260101-000001-a/manifest"
    t_file "$BACKUP_ROOT/20260101-000002-a/manifest"
    t_nofile "$BACKUP_ROOT/20260101-000001-a.partial/20260101-000001-a"
    t_contains "$(< "$HOME/out")" "Could not remove the old backup $BACKUP_ROOT/20260101-000001-a"
    t_contains "$(< "$HOME/out")" "Could not remove the old backup $BACKUP_ROOT/20260101-000002-a"
}
# Only the names this script gives say how old a backup is
test_prune_neither_counts_nor_removes_a_renamed_folder() {
    fx_ours standalone
    local n
    for n in 1 2 3 4; do _fake_backup "20260101-00000$n-a" full 0 0; done
    for n in keep-1 keep-2 keep-3 keep-4 99999999-backup; do _fake_backup "$n" full 1 0; done
    BACKUP_DIR=""
    _backup_prune
    t_eq "20260101-000002-a 20260101-000003-a 20260101-000004-a 99999999-backup keep-1 keep-2 keep-3 keep-4" "$(_backup_names)"
}
test_list_puts_dated_folders_before_renamed_ones() {
    fx_ours standalone
    local name
    for name in keep-1 20260101-000001-a zzz 20260102-000001-a; do _fake_backup "$name" full 0 0; done
    t_eq "$(printf "$BACKUP_ROOT/%s\n" 20260102-000001-a 20260101-000001-a zzz keep-1)" "$(_backup_list)"
}

# The killed restore had replaced the database already: what it set aside belongs to the one that is
# gone, and must not end up beside the restored one, also when this restore fails
test_restore_does_not_put_a_set_aside_wal_beside_a_restored_database() {
    fx_ours standalone; _detect; _backup_create update full; local b="$BACKUP_DIR"
    local db="$HOME/.config/seerr/db/db.sqlite3"
    echo WAL > "$db-wal.restore-old"; echo SHM > "$db-shm.restore-old"
    # shellcheck disable=SC2329 # called by seerr.sh
    cp() { [[ "${*: -1}" != */db.sqlite3.restore-tmp ]] || return 1; command cp "$@"; }
    _backup_restore_all "$b" > /dev/null; t_eq 1 "$?"
    t_same "$b/config-home/db/db.sqlite3" "$db"
    t_eq "" "$(find "$HOME" -name 'db.sqlite3-*')"
}
