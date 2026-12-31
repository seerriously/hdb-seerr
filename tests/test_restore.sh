#!/bin/bash
# Restore Backup puts data back as a change that can be undone. Uninstall keeps a backup, and what
# earlier runs left, unless its options say otherwise, and lists what it removes. Nothing is restored
# or removed without a yes.
# shellcheck source=tests/lib.sh
# shellcheck disable=SC2317,SC2329 # tests and their stubs are called by tests/run.sh and seerr.sh

# Answer the questions as at a terminal
_t_terminal() {
    _can_ask() { return 0; }
}

_t_db() {
    printf '%s\n' "$HOME/.config/seerr/db/db.sqlite3"
}

# A running standalone install that answers
_t_running() {
    fx_ours standalone
    fake_unit seerr.service active enabled 4242 0
    fake_http /api/v1/status 200 '{"version":"3.5.2"}'
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
}

# Back up the install with this as its database, and set BACKUP_DIR  $1 = content  $2 = kind
_t_backup_of() {
    local was
    was="$(cat "$(_t_db)")"
    echo "$1" > "$(_t_db)"
    _detect
    systemctl --user stop seerr
    _backup_create update "${2:-full}" || _t_die "no backup"
    systemctl --user start seerr
    echo "$was" > "$(_t_db)"
}

_t_count() {
    _backup_list | wc -l | tr -d ' '
}

# An unfinished change whose backup is $1
_t_marker_for() {
    printf 'BACKUP=%s\nPHASE=changing\nACTION=update\nBUILD=0\n' "${1##*/}" > "$MARKER_FILE"
}

# An app folder that an earlier run left beside the app, with settings and a database found nowhere
# else  $1 = folder
_t_old_app() {
    mkdir -p "$1/config/db" "$1/dist"
    printf '%s\n' '{"main":{"apiKey":"ONLYCOPY"}}' > "$1/config/settings.json"
    echo ONLYCOPY > "$1/config/db/db.sqlite3"
}

# --- The questions -----------------------------------------------------------

test_confirm_takes_one_whole_line_as_the_answer() {
    _t_terminal
    local keys
    for keys in 'y\n' 'Y\n' 'yes\n' ' y \n'; do
        _confirm "Sure?" < <(printf '%b' "$keys") > /dev/null || _t_die "[$keys] was not taken as a yes"
    done
    # Nothing, a line that was not ended with Enter, and every other line
    for keys in '' 'y' 'n\n' '\n' 'yy\n' 'yn\n' 'no\n' 'x\n'; do
        ! _confirm "Sure?" < <(printf '%b' "$keys") > /dev/null || _t_die "[$keys] was taken as a yes"
    done
    # The Enter after an answer is not left for the next question
    local first=1 second=1
    {
        _confirm "One?" && first=0
        _confirm "Two?" && second=0
    } < <(printf 'y\ny\n') > /dev/null
    t_eq "0 0" "$first $second"
    # Without a terminal nothing is read
    _can_ask() { return 1; }
    ! _confirm "Sure?" < <(printf 'y\n') > /dev/null || _t_die "a yes was taken without a terminal"
}

# The question whose default is yes: 0 for yes, 1 for no, 2 when no answer could be read
test_ask_yes_takes_one_whole_line_as_the_answer() {
    local keys
    for keys in '\n' 'y\n' 'Y\n' 'yes\n' ' y \n'; do
        _ask_yes "Sure?" < <(printf '%b' "$keys") > /dev/null; t_eq 0 "$?" "[$keys]"
    done
    for keys in 'n\n' 'N\n' 'no\n' 'yy\n' 'yn\n' 'x\n'; do
        _ask_yes "Sure?" < <(printf '%b' "$keys") > /dev/null; t_eq 1 "$?" "[$keys]"
    done
    # The end of the input, and a line that was not ended with Enter, are no answer
    for keys in '' 'y' 'n'; do
        _ask_yes "Sure?" < <(printf '%b' "$keys") > /dev/null; t_eq 2 "$?" "[$keys]"
    done
    # The Enter after an answer is not left for the next question, which it would answer with yes
    local first=9 second=9
    {
        _ask_yes "One?"; first=$?
        _ask_yes "Two?"; second=$?
    } < <(printf 'y\nn\n') > /dev/null
    t_eq "0 1" "$first $second"
    t_contains "$(_ask_yes "Sure?" < <(printf 'y\n'))" "Sure? [Y/n]"
}

test_the_ombi_card_takes_one_whole_line_as_the_answer() {
    _t_terminal
    local keys out
    for keys in 'y\n' 'Y\n' 'yes\n'; do
        ( _confirm_ombi_disable ) < <(printf '%b' "$keys") > /dev/null 2>&1; t_eq 0 "$?" "[$keys]"
    done
    # Nothing, a line that was not ended with Enter, and every other line
    for keys in '' 'y' 'n\n' '\n' 'yy\n' 'x\n'; do
        out="$( (_confirm_ombi_disable) < <(printf '%b' "$keys") 2>&1)"; t_eq 1 "$?" "[$keys]"
        t_contains "$out" "Ombi was not modified"
    done
    # The Enter after the answer is not left for the next question, which it would answer with no
    local first=1 second=1
    {
        ( _confirm_ombi_disable ) && first=0
        _confirm "Next?" && second=0
    } < <(printf 'y\ny\n') > /dev/null 2>&1
    t_eq "0 0" "$first $second"
    t_contains "$( (_confirm_ombi_disable) < <(printf 'y\n') 2>&1)" "Accept that Ombi will be disabled and proceed? [y/N]: "
    # Without a terminal nothing is read, and nothing is accepted
    _can_ask() { return 1; }
    ( _confirm_ombi_disable ) < <(printf 'y\n') > /dev/null 2>&1; t_eq 1 "$?" "no terminal"
}

# --- The list ----------------------------------------------------------------

test_backup_describe_names_time_action_version_and_contents() {
    _t_running
    _t_backup_of OLD
    local stamp; stamp="$(_backup_time "$BACKUP_DIR")"
    t_eq "$stamp  update  Seerr v3.5.2  with database" "$(_backup_describe "$BACKUP_DIR")"
    _t_backup_of OLD settings
    sed -i 's/^VERSION=.*/VERSION=/' "$BACKUP_DIR/manifest"
    t_eq "$(_backup_time "$BACKUP_DIR")  update  Seerr unknown  settings only" "$(_backup_describe "$BACKUP_DIR")"
    sed -i 's/^HAS_UNUSED_DATA=.*/HAS_UNUSED_DATA=1/' "$BACKUP_DIR/manifest"
    t_contains "$(_backup_describe "$BACKUP_DIR")" "settings only  + data that was not in use"
}

# The backup that holds a setup the user chose not to use is the one to restore to get it back, and
# is never removed with the old ones: the list says which it is
test_backup_describe_names_the_setup_that_was_set_aside() {
    _t_running
    _t_backup_of OLD
    local plain widest; plain="$(_backup_describe "$BACKUP_DIR")"
    [[ "$plain" != *"set aside"* ]] || _t_die "an ordinary backup is said to hold a setup that was set aside: [$plain]"
    sed -i 's/^HAS_UNUSED_DATA=.*/HAS_UNUSED_DATA=1/' "$BACKUP_DIR/manifest"
    widest="$(_backup_describe "$BACKUP_DIR")"
    sed -i 's/^HAS_UNUSED_DATA=.*/HAS_UNUSED_DATA=0/' "$BACKUP_DIR/manifest"
    _backup_mark_set_aside "$BACKUP_DIR"; t_eq 0 "$?"
    t_eq "$plain  + setup that was set aside" "$(_backup_describe "$BACKUP_DIR")"
    # No wider than the widest row the list had before
    local described; described="$(_backup_describe "$BACKUP_DIR")"
    ((${#described} <= ${#widest})) || _t_die "the row is ${#described} wide, and the widest before was ${#widest}"
    # A mark that says no is none
    sed -i 's/^SETUP_SET_ASIDE=.*/SETUP_SET_ASIDE=0/' "$BACKUP_DIR/manifest"
    t_eq "$plain" "$(_backup_describe "$BACKUP_DIR")"
}

test_restore_lists_the_backup_of_a_setup_that_was_set_aside_as_that() {
    _t_terminal
    _t_running; fake_clock
    _t_backup_of ONE; local marked="$BACKUP_DIR"
    _backup_mark_set_aside "$marked"; t_eq 0 "$?"
    fake_clock_step 1; _t_backup_of TWO
    local out; out="$(_action_restore < <(printf '\n') 2>&1)"
    t_eq 1 "$(grep -c -F '+ setup that was set aside' <<< "$out")" "rows that name the setup that was set aside"
    t_contains "$out" "$(_backup_describe "$marked")"
}

test_restore_lists_the_backups_and_takes_the_chosen_number() {
    _t_terminal
    _t_running; fake_clock
    # The list is ordered by the time in each name, newest first
    _t_backup_of FIRST; fake_clock_step 1; _t_backup_of SECOND; fake_clock_step 1
    mkdir -p "$BACKUP_ROOT/replaced-20260101-000000/config-home"
    local out; out="$(_action_restore < <(printf '2\ny\n'))"; t_eq 0 "$?"
    t_contains "$out" "1) "; t_contains "$out" "2) "; t_contains "$out" "with database"
    [[ "$out" != *replaced-* && "$out" != *"3) "* ]] || _t_die "a folder that is no backup was listed"
    t_eq FIRST "$(cat "$(_t_db)")"
}

test_restore_never_offers_or_accepts_an_incomplete_backup() {
    _t_terminal
    _t_running
    _t_backup_of GOOD; local good="$BACKUP_DIR"
    _t_backup_of BROKEN; local broken="$BACKUP_DIR"
    rm "$broken/config-home/settings.json"
    local out; out="$(_action_restore < <(printf '1\ny\n'))"; t_eq 0 "$?"
    t_contains "$out" "damaged, cannot be restored: $broken"
    [[ "$out" != *"2) "* ]] || _t_die "the damaged backup was numbered"
    t_eq GOOD "$(cat "$(_t_db)")"
    local count; count="$(_t_count)"
    echo KEPT > "$(_t_db)"
    out="$(_action_restore "$broken" config-home < <(printf 'y\n'))"; t_eq 1 "$?"
    t_contains "$out" "cannot be restored"
    t_eq KEPT "$(cat "$(_t_db)")"; t_eq "$count" "$(_t_count)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    t_file "$good/manifest"
}

# --- Restoring ---------------------------------------------------------------

test_restore_puts_back_data_and_keeps_mode_and_port() {
    _t_terminal
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    fake_http /api/v1/status 200 '{"version":"3.5.2"}'; fake_http /api/v1/settings/public 200 '{"initialized":true}'
    _detect; systemctl --user stop seerr; _backup_create update full; local b="$BACKUP_DIR"; systemctl --user start seerr
    echo LATER > "$HOME/.config/seerr/db/db.sqlite3"; echo WAL > "$HOME/.config/seerr/db/db.sqlite3-wal"
    sed -i 's/^PORT=.*/PORT=13000/' "$HOME/seerr/env.conf"
    _action_restore "$b" config-home < <(printf 'y\n') > "$HOME/out"; t_eq 0 "$?"
    t_same "$b/config-home/db/db.sqlite3" "$HOME/.config/seerr/db/db.sqlite3"; t_nofile "$HOME/.config/seerr/db/db.sqlite3-wal"
    t_eq "13000" "$(_env_conf_get PORT)"; t_eq "true" "$(jq -r '.network.trustProxy' "$HOME/.config/seerr/settings.json")"
    t_eq "2" "$(_t_count)"          # the state before the restore was backed up too
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# A database is its file together with its -wal and -shm: rows that were committed can be in the
# -wal alone, as after a Seerr that was killed. A backup that holds them gives them back.
test_restore_puts_back_a_stored_wal_and_shm() {
    _t_terminal
    _t_running
    echo OLDWAL > "$(_t_db)-wal"; echo OLDSHM > "$(_t_db)-shm"
    _t_backup_of OLD; local b="$BACKUP_DIR"
    t_eq "OLDWAL OLDSHM" "$(cat "$b/config-home/db/db.sqlite3-wal") $(cat "$b/config-home/db/db.sqlite3-shm")"
    echo NEWWAL > "$(_t_db)-wal"; echo NEWSHM > "$(_t_db)-shm"
    _action_restore "$b" config-home < <(printf 'y\n') > "$HOME/out"; t_eq 0 "$?"
    t_eq "OLD OLDWAL OLDSHM" "$(cat "$(_t_db)") $(cat "$(_t_db)-wal") $(cat "$(_t_db)-shm")"
    t_eq "" "$(find "$HOME/.config/seerr/db" -name '*.restore-*')"
}

# One that holds neither leaves neither: a -wal of the newer database would corrupt the older one
test_restore_of_a_backup_without_wal_and_shm_leaves_none() {
    _t_terminal
    _t_running
    _t_backup_of OLD; local b="$BACKUP_DIR"
    t_nofile "$b/config-home/db/db.sqlite3-wal"; t_nofile "$b/config-home/db/db.sqlite3-shm"
    echo NEWWAL > "$(_t_db)-wal"; echo NEWSHM > "$(_t_db)-shm"
    _action_restore "$b" config-home < <(printf 'y\n') > "$HOME/out"; t_eq 0 "$?"
    t_eq OLD "$(cat "$(_t_db)")"; t_nofile "$(_t_db)-wal"; t_nofile "$(_t_db)-shm"
    t_eq "" "$(find "$HOME/.config/seerr/db" -name '*.restore-*')"
}

test_restore_from_a_settings_backup_leaves_the_database() {
    _t_terminal
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; fake_http /api/v1/status 200 '{}'
    _detect; _backup_create auto-config settings; local b="$BACKUP_DIR"; echo LATER > "$HOME/.config/seerr/db/db.sqlite3"
    _action_restore "$b" config-home < <(printf 'y\n') >/dev/null; t_eq 0 "$?"; t_eq "LATER" "$(cat "$HOME/.config/seerr/db/db.sqlite3")"
}

test_restore_the_unused_data_set() {
    _t_terminal
    fx_base_after_proxy; fake_unit seerr.service inactive enabled; fake_http /api/v1/status 200 '{}'
    _detect; _backup_create proxy full; local b="$BACKUP_DIR"
    _action_restore "$b" app-config < <(printf 'y\n') >/dev/null; t_eq 0 "$?"
    t_same "$b/app-config/db/db.sqlite3" "$HOME/.config/seerr/db/db.sqlite3"
}

test_restore_asks_which_of_two_data_sets() {
    _t_terminal
    fx_base_after_proxy; fake_unit seerr.service inactive enabled; fake_http /api/v1/status 200 '{}'
    _detect; _backup_create proxy full; local b="$BACKUP_DIR"
    echo CHANGED > "$(_t_db)"
    # Each answer is typed and ended with Enter: the Enter must not answer the next question
    local out; out="$(_action_restore "$b" < <(printf '2\ny\n'))"; t_eq 0 "$?"
    t_contains "$out" "1) the data Seerr was using"; t_contains "$out" "2) the data that was not in use"
    t_same "$b/app-config/db/db.sqlite3" "$(_t_db)"
    out="$(_action_restore "$b" < <(printf '1\ny\n'))"; t_eq 0 "$?"
    t_same "$b/config-home/db/db.sqlite3" "$(_t_db)"
    # Anything else cancels
    local keys
    for keys in '\ny\n' '3\ny\n' '12\ny\n' '2'; do
        echo CHANGED > "$(_t_db)"
        out="$(_action_restore "$b" < <(printf '%b' "$keys"))"
        t_eq CHANGED "$(cat "$(_t_db)")" "keys [$keys]"
    done
}

test_restore_names_both_folders_when_neither_data_set_was_in_use() {
    _t_terminal
    fx_base_after_proxy; fake_unit seerr.service inactive enabled; fake_http /api/v1/status 200 '{}'
    _detect; _backup_create proxy full; local b="$BACKUP_DIR"
    sed -i 's/^DATA_IN_USE=.*/DATA_IN_USE=none/' "$b/manifest"
    echo CHANGED > "$(_t_db)"
    local out; out="$(_action_restore "$b" < <(printf '2\ny\n'))"; t_eq 0 "$?"
    # shellcheck disable=SC2088 # text for the user, not a path to expand
    t_contains "$out" "1) the data that was in ~/.config/seerr"
    # shellcheck disable=SC2088 # text for the user, not a path to expand
    t_contains "$out" "2) the data that was in ~/seerr/config"
    t_same "$b/app-config/db/db.sqlite3" "$(_t_db)"
}

test_restore_does_not_ask_when_only_one_folder_held_data() {
    _t_terminal
    _t_running
    _t_backup_of OLD; local b="$BACKUP_DIR"
    sed -i 's/^DATA_IN_USE=.*/DATA_IN_USE=none/' "$b/manifest"
    local out; out="$(_action_restore "$b" < <(printf 'y\n'))"; t_eq 0 "$?"
    [[ "$out" != *"1) "* ]] || _t_die "a choice was offered"
    t_eq OLD "$(cat "$(_t_db)")"
}

test_restore_without_an_app_points_to_install() {
    _t_terminal
    fx_ours standalone; _detect; _backup_create uninstall full; local b="$BACKUP_DIR"
    rm -rf "$HOME/seerr" "$HOME/.config/seerr" "$HOME/.config/systemd/user/seerr.service"
    local out; out="$(_action_restore "$b" config-home < <(printf 'y\n'))"; t_eq 0 "$?"
    t_contains "$out" 'The data is restored. Run "Install Seerr" to build the app.'
    t_file "$HOME/.config/seerr/db/db.sqlite3"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    t_not_called '^systemctl --user (start|enable|restart)'
}

test_restore_warns_about_a_newer_backup() {
    _t_terminal
    fx_ours standalone; _detect; _backup_create update full; sed -i 's/^VERSION=.*/VERSION=v9.0.0/' "$BACKUP_DIR/manifest"
    local out; out="$(_action_restore "$BACKUP_DIR" config-home < <(printf 'n\n'))"; t_contains "$out" "newer Seerr (v9.0.0)"
    t_contains "$out" "Its database may not open in v3.5.2."
    t_eq "1" "$(_t_count)"          # declined: nothing else was done
}

test_restore_of_a_newer_backup_needs_both_answers() {
    _t_terminal
    _t_running
    _t_backup_of OLD; local b="$BACKUP_DIR"
    sed -i 's/^VERSION=.*/VERSION=v3.10.0/' "$b/manifest"
    local out; out="$(_action_restore "$b" < <(printf 'y\nn\n'))"
    t_contains "$out" "newer Seerr (v3.10.0)"
    t_contains "$out" "Restore the data from $(_backup_describe "$b")? Your current data is backed up first. [y/N]"
    t_eq fx_ours "$(cat "$(_t_db)")"
    _action_restore "$b" < <(printf 'y\ny\n') > /dev/null; t_eq 0 "$?"
    t_eq OLD "$(cat "$(_t_db)")"
}

test_restore_needs_a_yes_at_a_terminal() {
    _t_running
    _t_backup_of OLD; local b="$BACKUP_DIR" keys
    # No terminal
    _action_restore "$b" < <(printf 'y\n') > "$HOME/out"
    t_eq fx_ours "$(cat "$(_t_db)")"
    _action_restore < <(printf '1\ny\n') > "$HOME/out"
    t_eq fx_ours "$(cat "$(_t_db)")"
    # A terminal whose input ends, a y that was not ended with Enter, and every other answer
    _t_terminal
    for keys in '' 'y' 'n\n' '\n' 'x\n' 'yn\n'; do
        _action_restore "$b" < <(printf '%b' "$keys") > "$HOME/out"
        t_eq fx_ours "$(cat "$(_t_db)")" "keys [$keys]"
    done
    t_eq 1 "$(_t_count)"; t_nofile "$LOCK_FILE"
    t_not_called '^systemctl --user stop seerr-proxy'
}

test_restore_is_refused_while_seerr_uses_another_folder() {
    _t_terminal
    fx_base; fake_unit seerr.service active enabled 4242 0; _t_seerr_environ 4242
    mkdir -p "$BACKUP_ROOT/20260101-000000-update"
    local out; out="$(_action_restore < <(printf '1\ny\n') 2>&1)"; t_eq 1 "$?"
    t_contains "$out" 'Run "Reinstall / Update" first'
    t_not_called '^systemctl --user (stop|start|restart)'
    echo 'CONFIG_DIRECTORY=/somewhere/else' >> "$HOME/seerr/env.conf"
    fake_unit seerr.service inactive enabled
    out="$(_action_restore < <(printf '1\ny\n') 2>&1)"; t_eq 1 "$?"
    t_contains "$out" "which this script does not manage. Nothing was changed."
    t_not_called '^systemctl --user (stop|start|restart)'
}

test_restore_that_leaves_seerr_worse_is_undone() {
    _t_terminal
    _t_running
    _t_backup_of BAD; local b="$BACKUP_DIR"
    # Seerr does not stay up on that database
    systemctl() {
        if [[ "$*" == "--user start seerr" && "$(cat "$(_t_db)")" == BAD ]]; then
            fake_unit seerr.service failed enabled
            return 1
        fi
        t_systemctl "$@"
    }
    local out; out="$(_action_restore "$b" config-home < <(printf 'y\n') 2>&1)"; t_eq 1 "$?"
    t_contains "$out" "Undoing the change: these checks failed after the change: service"
    t_eq fx_ours "$(cat "$(_t_db)")"; t_eq active "$(t_systemctl --user is-active seerr)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# Seerr answers about its setup as its settings.json says
_t_setup_as_settings() {
    curl() {
        if [[ "${!#}" == */api/v1/settings/public ]]; then
            _t_record "curl $*"
            printf '{"initialized":%s}\n200' "$(jq '.public.initialized' "$HOME/.config/seerr/settings.json")"
            return 0
        fi
        _t_curl "$@"
    }
}

# A backup from before the setup was finished gives back a Seerr that is not set up. That is what
# was chosen and confirmed, and no sign that settings were lost.
test_restore_to_data_that_was_not_set_up_is_kept() {
    _t_terminal
    _t_running; _t_setup_as_settings
    local settings="$HOME/.config/seerr/settings.json" was
    was="$(cat "$settings")"
    jq -c '.public.initialized = false' <<< "$was" > "$settings"
    _t_backup_of FRESH; local b="$BACKUP_DIR"
    printf '%s\n' "$was" > "$settings"
    local out; out="$(_action_restore "$b" config-home < <(printf 'y\n') 2>&1)"; t_eq 0 "$?"
    [[ "$out" != *"Undoing the change"* ]] || _t_die "the restore was undone: $out"
    t_eq FRESH "$(cat "$(_t_db)")"; t_eq false "$(jq '.public.initialized' "$settings")"
    t_eq active "$(t_systemctl --user is-active seerr)"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# The data of a Seerr that was set up, which then starts as a new install: the settings were lost
test_restore_that_loses_the_setup_is_undone() {
    _t_terminal
    _t_running; _t_setup_as_settings
    _t_backup_of OLD; local b="$BACKUP_DIR"
    local settings="$HOME/.config/seerr/settings.json"
    systemctl() {
        if [[ "$*" == "--user start seerr" && "$(cat "$(_t_db)")" == OLD ]]; then
            jq -c '.public.initialized = false' "$settings" > "$HOME/t" && mv "$HOME/t" "$settings"
        fi
        t_systemctl "$@"
    }
    local out; out="$(_action_restore "$b" config-home < <(printf 'y\n') 2>&1)"; t_eq 1 "$?"
    t_contains "$out" "Undoing the change: these checks failed after the change: initialized"
    t_eq fx_ours "$(cat "$(_t_db)")"; t_eq true "$(jq '.public.initialized' "$settings")"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
}

# --- An unfinished earlier change --------------------------------------------

# A chosen backup (CHOSEN), one an unfinished change took (BEFORE) and what is there now (NOW)
s_unfinished() {
    _t_running
    _t_backup_of CHOSEN; T_CHOSEN="$BACKUP_DIR"
    _t_backup_of BEFORE; T_BEFORE="$BACKUP_DIR"
    echo NOW > "$(_t_db)"
    _t_marker_for "$T_BEFORE"
}

# True when a backup holds this database  $1 = content
_t_backed_up() {
    local dir
    while IFS= read -r dir; do
        [[ "$(cat "$dir/config-home/db/db.sqlite3" 2>/dev/null)" != "$1" ]] || return 0
    done < <(_backup_list)
    return 1
}

test_unfinished_change_is_finished_first_by_default() {
    _t_terminal
    s_unfinished
    local out; out="$(_action_restore "$T_CHOSEN" < <(printf '\ny\n'))"; t_eq 0 "$?"
    t_contains "$out" "An earlier change was not finished"
    t_contains "$out" "Finish the earlier change first (recommended), or set it aside and restore the backup you choose? [F/s]"
    t_contains "$out" "was interrupted: restoring the backup"
    t_eq CHOSEN "$(cat "$(_t_db)")"; t_nofile "$MARKER_FILE"
    # What was there before the restore is what finishing the earlier change left
    t_eq 3 "$(_t_count)"
    local dir
    while IFS= read -r dir; do
        [[ "$(_manifest_get "$dir" ACTION)" != restore ]] || t_eq BEFORE "$(cat "$dir/config-home/db/db.sqlite3")"
    done < <(_backup_list)
    _t_backed_up BEFORE || _t_die "no backup of what finishing the earlier change left"
}

test_unfinished_change_is_finished_without_a_terminal_and_nothing_else() {
    s_unfinished
    local out; out="$(_action_restore "$T_CHOSEN" < <(printf 's\ny\n'))"
    t_contains "$out" "was interrupted: restoring the backup"
    t_eq BEFORE "$(cat "$(_t_db)")"; t_nofile "$MARKER_FILE"; t_eq 2 "$(_t_count)"
}

# The end of the input at the question is no answer, and so is an s that was not ended with Enter:
# both finish the earlier change and never set it aside
test_unfinished_change_is_finished_when_the_input_ends() {
    _t_terminal
    s_unfinished
    local out keys
    for keys in '' 's'; do
        echo NOW > "$(_t_db)"; _t_marker_for "$T_BEFORE"
        out="$(_action_restore "$T_CHOSEN" < <(printf '%b' "$keys"))"
        t_contains "$out" "was interrupted: restoring the backup"
        [[ "$out" != *"was set aside"* ]] || _t_die "keys [$keys] set the earlier change aside"
        t_eq BEFORE "$(cat "$(_t_db)")" "keys [$keys]"; t_nofile "$MARKER_FILE"; t_eq 2 "$(_t_count)"
    done
}

test_unfinished_change_can_be_set_aside() {
    _t_terminal
    s_unfinished
    # A recovery that failed leaves the services stopped
    fake_unit seerr.service inactive enabled
    local out; out="$(_action_restore "$T_CHOSEN" < <(printf 's\ny\n'))"; t_eq 0 "$?"
    [[ "$out" != *"was interrupted"* ]] || _t_die "the earlier change was finished"
    t_contains "$out" "The backup from before it is still in $T_BEFORE"
    t_eq CHOSEN "$(cat "$(_t_db)")"; t_nofile "$MARKER_FILE"; t_file "$T_BEFORE/manifest"
    t_eq 3 "$(_t_count)"
    _t_backed_up NOW || _t_die "the state before the restore was not backed up"
    t_eq active "$(systemctl --user is-active seerr)" "it ran before the change that was set aside"
}

# s and Enter at the first question, then a number and Enter at the list, then y and Enter
test_set_aside_then_a_backup_picked_from_the_list() {
    _t_terminal
    s_unfinished
    fake_unit seerr.service inactive enabled
    local out; out="$(_action_restore < <(printf 's\n2\ny\n'))"; t_eq 0 "$?"
    t_contains "$out" "Backups, newest first:"
    [[ "$out" != *"Cancelled"* ]] || _t_die "the Enter after an answer answered the next question"
    t_eq CHOSEN "$(cat "$(_t_db)")"; t_nofile "$MARKER_FILE"
}

test_set_aside_does_not_point_to_a_backup_that_is_gone() {
    _t_terminal
    s_unfinished
    fake_unit seerr.service inactive enabled
    rm -rf "$T_BEFORE"
    local out; out="$(_action_restore "$T_CHOSEN" < <(printf 's\ny\n'))"; t_eq 0 "$?"
    t_contains "$out" "The unfinished change was set aside. The backup of the earlier change is no longer there."
    [[ "$out" != *"still in"* ]] || _t_die "a backup that is gone was said to be still there"
    t_eq CHOSEN "$(cat "$(_t_db)")"; t_nofile "$MARKER_FILE"
}

test_set_aside_does_not_call_a_damaged_backup_still_there() {
    _t_terminal
    s_unfinished
    fake_unit seerr.service inactive enabled
    rm "$T_BEFORE/config-home/settings.json"
    local out; out="$(_action_restore "$T_CHOSEN" < <(printf 's\ny\n'))"; t_eq 0 "$?"
    t_contains "$out" "The backup of the earlier change is no longer there in full: what is left of it is in $T_BEFORE"
    [[ "$out" != *"still in"* ]] || _t_die "a damaged backup was said to be still there"
    t_eq CHOSEN "$(cat "$(_t_db)")"; t_nofile "$MARKER_FILE"
    # A marker that names no backup
    echo NOW > "$(_t_db)"; printf 'PHASE=changing\n' > "$MARKER_FILE"
    out="$(_action_restore "$T_CHOSEN" < <(printf 's\ny\n'))"; t_eq 0 "$?"
    t_contains "$out" "The backup of the earlier change is no longer there."
    [[ "$out" != *"still in"* ]] || _t_die "the backup folder itself was named as a backup"
}

# Setting the earlier change aside is part of the restore: while the restore can still be refused,
# the earlier change stays on record, and "Nothing was changed" is true
test_unfinished_change_stays_on_record_when_the_restore_is_refused() {
    _t_terminal
    s_unfinished
    systemctl() { [[ "$*" != "--user stop seerr" ]] || return 1; t_systemctl "$@"; }
    local out; out="$(_action_restore "$T_CHOSEN" < <(printf 's\ny\n') 2>&1)"; t_eq 1 "$?"
    t_contains "$out" "Seerr could not be stopped. Nothing was changed."
    [[ "$out" != *"was set aside"* ]] || _t_die "the earlier change was said to be set aside"
    t_file "$MARKER_FILE"; t_eq "${T_BEFORE##*/}" "$(_marker_get BACKUP)"; t_eq changing "$(_marker_get PHASE)"
    t_eq NOW "$(cat "$(_t_db)")"; t_eq 2 "$(_t_count)"; t_nofile "$LOCK_FILE"
}

test_unfinished_change_stays_when_the_restore_is_cancelled() {
    _t_terminal
    s_unfinished
    _action_restore "$T_CHOSEN" < <(printf 's\nn\n') > "$HOME/out"
    t_eq NOW "$(cat "$(_t_db)")"; t_file "$MARKER_FILE"; t_eq 2 "$(_t_count)"; t_nofile "$LOCK_FILE"
}

test_unfinished_change_of_a_running_copy_is_left_alone() {
    _t_terminal
    s_unfinished
    _lock_holder_runs() { [[ "$1" == 4321 ]]; }
    echo 4321 > "$LOCK_FILE"
    local out; out="$(_action_restore "$T_CHOSEN" < <(printf 's\ny\n') 2>&1)"; t_eq 1 "$?"
    t_contains "$out" "Another copy of seerr.sh is changing this install."
    t_file "$MARKER_FILE"; t_eq NOW "$(cat "$(_t_db)")"
}

# --- Uninstall ---------------------------------------------------------------

test_uninstall_keeps_a_backup() {
    fx_ours proxy; _confirm_uninstall() { return 0; }; local db; db="$(cksum < "$HOME/.config/seerr/db/db.sqlite3")"
    local out; out="$(_action_uninstall)"; t_nofile "$HOME/.config/seerr/settings.json"; t_nofile "$HOME/seerr"
    local b; b="$(_backup_list | head -n1)"; t_eq "$db" "$(cksum < "$b/config-home/db/db.sqlite3")"; t_contains "$out" "Backup kept at: $b"
    t_nofile "$HOME/.config/systemd/user/seerr.service"; t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"
    t_nofile "$MARKER_FILE"; t_nofile "$STOPPED_FILE"; t_nofile "$LOCK_FILE"
    [[ "$out" != *"older app folder"* && "$out" != *"remove by hand"* ]] || _t_die "a folder that is not there was named"
}

test_uninstall_card_names_the_backup_folder_and_needs_a_yes() {
    _t_running
    local out; out="$(_action_uninstall < <(printf 'y\n'))"      # no terminal
    t_contains "$out" "A backup is kept in ~/.config/seerr-backups"
    t_contains "$out" "Aborted. Nothing was removed."
    _t_terminal
    out="$(_action_uninstall < <(printf 'n\n'))"
    out="$(_action_uninstall < <(printf ''))"
    out="$(_action_uninstall < <(printf 'y'))"                 # not ended with Enter
    t_file "$HOME/.config/seerr/settings.json"; t_file "$HOME/seerr/env.conf"; t_eq 0 "$(_t_count)"
    t_not_called '^systemctl --user (stop|disable)'
    out="$(_action_uninstall < <(printf 'y\n'))"
    t_nofile "$HOME/seerr"; t_contains "$out" "Backup kept at: "
}

# What the uninstall does not remove is said before the yes, not only afterwards
test_uninstall_card_says_which_folders_are_kept() {
    _t_running
    local out; out="$(_confirm_uninstall < <(printf 'n\n'))"
    t_contains "$out" "An older app folder that holds settings or a database, and the"
    t_contains "$out" "folders that earlier runs left, are kept and named afterwards."
    t_contains "$out" "A backup is kept in ~/.config/seerr-backups"
}

# Leftovers of an install are no install, but they are still the user's files: whatever a backup
# takes is backed up before it is removed
test_uninstall_backs_up_what_is_left_in_the_data_folder() {
    fx_none; _confirm_uninstall() { return 0; }
    mkdir -p "$HOME/.config/seerr"
    printf '%s\n' '{"main":{"apiKey":"OLDKEY"}}' > "$HOME/.config/seerr/settings.old.json"
    printf '%s\n' 'USE_OMBI_PROXY=0' 'SEERR_PORT=12345' > "$HOME/.config/seerr/install.conf"
    local out; out="$(_action_uninstall)"; t_eq 0 "$?"
    t_eq 1 "$(_t_count)"
    local b; b="$(_backup_list | head -n1)"
    t_contains "$out" "Backup kept at: $b"
    t_contains "$(cat "$b/config-home/settings.old.json")" "OLDKEY"
    t_contains "$(cat "$b/config-home/install.conf")" "SEERR_PORT=12345"
    t_nofile "$HOME/.config/seerr"; t_nofile "$LOCK_FILE"
}

test_uninstall_removes_nothing_while_seerr_still_runs() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    _confirm_uninstall() { return 0; }
    systemctl() { [[ "$*" != "--user stop seerr" ]] || return 1; t_systemctl "$@"; }
    local out; out="$(_action_uninstall 2>&1)"; t_eq 1 "$?"
    t_contains "$out" "Seerr could not be stopped"; t_contains "$out" "Nothing was removed."
    t_file "$HOME/seerr/env.conf"; t_file "$HOME/.config/seerr/settings.json"; t_eq 0 "$(_t_count)"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_not_called '^systemctl --user disable'
}

test_uninstall_without_a_backup_asks_first() {
    _t_running; _confirm_uninstall() { return 0; }
    _backup_create() { BACKUP_DIR=""; return 1; }
    local out; out="$(_action_uninstall < <(printf 'y\n'))"     # no terminal
    t_file "$HOME/.config/seerr/settings.json"
    _t_terminal
    out="$(_action_uninstall < <(printf 'n\n'))"
    t_contains "$out" "No backup could be made. Uninstall anyway? [y/N]"
    t_file "$HOME/.config/seerr/settings.json"; t_file "$HOME/seerr/env.conf"
    t_eq active "$(systemctl --user is-active seerr)" "started again"
    t_nofile "$STOPPED_FILE"; t_nofile "$LOCK_FILE"
    out="$(_action_uninstall < <(printf 'y\n'))"
    t_nofile "$HOME/.config/seerr"; t_nofile "$HOME/seerr"
    [[ "$out" != *"Backup kept at"* ]] || _t_die "a backup that was not made was announced"
}

test_uninstall_leaves_no_record_that_would_bring_seerr_back() {
    s_unfinished; _confirm_uninstall() { return 0; }
    _action_uninstall > "$HOME/out"
    t_nofile "$MARKER_FILE"; t_nofile "$HOME/.config/seerr"; t_file "$T_CHOSEN/manifest"; t_file "$T_BEFORE/manifest"
}

# An interrupt while the folders are being removed must leave neither record: the next run would
# start Seerr again, or put the backup of an earlier change back, on an install that is half removed
test_uninstall_interrupted_while_it_removes_leaves_no_record() {
    s_unfinished; _confirm_uninstall() { return 0; }
    echo no > "$HOME/stop-record"
    _remove() { [[ ! -e "$STOPPED_FILE" ]] || echo yes > "$HOME/stop-record"; rm -rf "$HOME/seerr/dist"; exit 130; }
    ( trap _cleanup EXIT; _action_uninstall ) > "$HOME/out" 2>&1; t_eq 130 "$?"
    t_nofile "$MARKER_FILE"; t_nofile "$STOPPED_FILE"; t_nofile "$LOCK_FILE"
    t_eq no "$(cat "$HOME/stop-record")" "the stop record was still there when the removal began"
    t_eq inactive "$(systemctl --user is-active seerr)"
    # The run after it finds nothing to bring back
    _recover_killed_run > "$HOME/out" 2>&1
    t_eq inactive "$(systemctl --user is-active seerr)"; t_eq "" "$(grep -E 'restoring|starting again' "$HOME/out" || true)"
}

# What an earlier run could not say about Ombi is said by an uninstall as by any other action
test_uninstall_says_that_an_earlier_run_left_ombi_off() {
    fx_ours standalone; _confirm_uninstall() { return 0; }
    mkdir -p "$BACKUP_ROOT"; echo 'enable start' > "$OMBI_OFF_FILE"
    local out; out="$(_action_uninstall)"; t_eq 0 "$?"
    t_contains "$out" "An earlier run turned Ombi off and ended before it could say so, and it is still off"
    t_contains "$out" "sudo box enable ombi"; t_contains "$out" "sudo box start ombi"
    t_not_called '^sudo box'; t_nofile "$OMBI_OFF_FILE"; t_nofile "$HOME/seerr"
}

# The app folder a build moved aside is in no backup, so its data must outlive the uninstall
test_uninstall_keeps_an_older_app_folder_that_holds_data() {
    fx_ours standalone; _confirm_uninstall() { return 0; }
    _t_old_app "$HOME/seerr.previous"
    local out; out="$(_action_uninstall)"; t_eq 0 "$?"
    local -a moved=("$HOME"/seerr.previous.kept-*)
    t_eq 1 "${#moved[@]}"
    t_eq ONLYCOPY "$(cat "${moved[0]}/config/db/db.sqlite3")"; t_file "${moved[0]}/config/settings.json"
    t_contains "$out" "An older app folder with data in it was kept at: ${moved[0]}"
    [[ "$out" != *"remove by hand"* ]] || _t_die "the folder that was just kept was named twice"
    t_nofile "$HOME/seerr.previous"; t_nofile "$HOME/seerr"; t_nofile "$HOME/.config/seerr"
    t_contains "$out" "Backup kept at: $(_backup_list | head -n1)"; t_nofile "$LOCK_FILE"
}

test_uninstall_keeps_an_older_app_folder_with_only_a_database_or_only_settings() {
    local name
    for name in settings.json db/db.sqlite3; do
        rm -rf "$HOME"/seerr.previous*
        fx_ours standalone; _confirm_uninstall() { return 0; }
        mkdir -p "$HOME/seerr.previous/config/db"; echo ONLYCOPY > "$HOME/seerr.previous/config/$name"
        _action_uninstall > "$HOME/out"; t_eq 0 "$?"
        t_eq ONLYCOPY "$(cat "$HOME"/seerr.previous.kept-*/config/"$name")" "$name"
    done
}

# What cannot be read may be data, so that folder is kept as well
test_uninstall_keeps_an_older_app_folder_that_cannot_be_read() {
    # chmod 000 takes no access away on Windows, nor from root
    if command -v cygpath >/dev/null 2>&1 || [[ "$EUID" -eq 0 ]]; then
        echo "skip: chmod 000 does not take away access here"; return 0
    fi
    fx_ours standalone; _confirm_uninstall() { return 0; }
    _t_old_app "$HOME/seerr.previous"
    chmod 000 "$HOME/seerr.previous/config"
    local out; out="$(_action_uninstall)"; local rc=$?
    chmod -R u+rwx "$HOME"/seerr.previous* 2>/dev/null
    t_eq 0 "$rc"
    t_eq ONLYCOPY "$(cat "$HOME"/seerr.previous.kept-*/config/db/db.sqlite3)"
    t_nofile "$HOME/seerr.previous"; t_nofile "$HOME/seerr"
}

test_uninstall_removes_an_older_app_folder_without_data() {
    fx_ours standalone; _confirm_uninstall() { return 0; }
    mkdir -p "$HOME/seerr.previous/config/db" "$HOME/seerr.previous/config/logs" "$HOME/seerr.previous/dist"
    local out; out="$(_action_uninstall)"; t_eq 0 "$?"
    t_nofile "$HOME/seerr.previous"
    local -a moved=("$HOME"/seerr.previous.kept-*)
    [[ ! -e "${moved[0]}" ]] || _t_die "a folder without data was kept: ${moved[0]}"
    [[ "$out" != *"older app folder"* ]] || _t_die "a folder that was not kept was named"
}

test_uninstall_keeps_the_older_app_folder_under_a_name_that_is_free() {
    fx_ours standalone; _confirm_uninstall() { return 0; }
    _t_old_app "$HOME/seerr.previous"
    date() { printf '20260101-000000\n'; }
    mkdir -p "$HOME/seerr.previous.kept-20260101-000000"; echo EARLIER > "$HOME/seerr.previous.kept-20260101-000000/mine"
    local out; out="$(_action_uninstall)"; t_eq 0 "$?"
    t_eq EARLIER "$(cat "$HOME/seerr.previous.kept-20260101-000000/mine")"
    t_nofile "$HOME/seerr.previous.kept-20260101-000000/config"; t_nofile "$HOME/seerr.previous.kept-20260101-000000/seerr.previous"
    t_eq ONLYCOPY "$(cat "$HOME/seerr.previous.kept-20260101-000000-2/config/db/db.sqlite3")"
    t_contains "$out" "An older app folder with data in it was kept at: $HOME/seerr.previous.kept-20260101-000000-2$C_RESET"
    t_contains "$out" "Kept, remove by hand if you no longer need it: $HOME/seerr.previous.kept-20260101-000000$C_RESET"
    [[ "$out" != *"remove by hand if you no longer need it: $HOME/seerr.previous.kept-20260101-000000-2"* ]] || _t_die "the folder that was just kept was named twice"
}

test_uninstall_removes_nothing_when_the_older_app_folder_cannot_be_kept() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    _confirm_uninstall() { return 0; }
    _t_old_app "$HOME/seerr.previous"
    mv() { [[ "$*" != *"seerr.previous"* ]] || return 1; command mv "$@"; }
    local out; out="$(_action_uninstall 2>&1)"; t_eq 1 "$?"
    t_contains "$out" "Could not move $HOME/seerr.previous"; t_contains "$out" "Nothing was removed."
    t_eq ONLYCOPY "$(cat "$HOME/seerr.previous/config/db/db.sqlite3")"; t_file "$HOME/seerr.previous/config/settings.json"
    t_file "$HOME/seerr/env.conf"; t_file "$HOME/seerr/dist/index.js"
    t_file "$HOME/.config/seerr/settings.json"; t_file "$HOME/.config/seerr/db/db.sqlite3"
    t_file "$HOME/.config/systemd/user/seerr.service"; t_file "$HOME/.config/systemd/user/seerr-proxy.service"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_not_called '^systemctl --user disable'
    t_nofile "$STOPPED_FILE"; t_nofile "$LOCK_FILE"
    [[ "$out" != *"Seerr uninstalled"* ]] || _t_die "the uninstall went on"
}

# A running proxy install whose Seerr keeps its data in a folder this script does not manage
# $1 = CONFIG_DIRECTORY as env.conf names it  $2 = the folder that is
_t_unmanaged_data() {
    fx_ours proxy; _confirm_uninstall() { return 0; }
    sed -i "s|^CONFIG_DIRECTORY=.*|CONFIG_DIRECTORY=$1|" "$HOME/seerr/env.conf"
    _t_fx_data "${2:-$1}" unmanaged
    fake_unit seerr.service active enabled 4242 0; _t_seerr_environ 4242
    fake_unit seerr-proxy.service active enabled 4300 0
}

# Nothing was stopped, backed up or removed  $1 = the output  $2 = the folder named  $3 = the data
_t_uninstall_was_refused() {
    t_contains "$1" "Seerr keeps its data in $2"; t_contains "$1" "Move it out of there first"
    t_contains "$1" "or tick Backups to remove everything with no copy kept. Nothing was removed."
    [[ "$1" != *"Seerr uninstalled"* && "$1" != *"Backup kept at"* ]] || _t_die "the uninstall went on"
    t_eq unmanaged "$(cat "$3/db/db.sqlite3")"; t_file "$3/settings.json"
    t_file "$HOME/seerr/env.conf"; t_file "$HOME/seerr/dist/index.js"; t_file "$HOME/.config/seerr/install.conf"
    t_file "$HOME/.config/systemd/user/seerr.service"; t_file "$HOME/.config/systemd/user/seerr-proxy.service"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_not_called '^systemctl --user (stop|disable)'
    t_eq 0 "$(_t_count)"; t_nofile "$STOPPED_FILE"; t_nofile "$LOCK_FILE"
}

# Data in a folder this script does not manage is in no backup. Inside a folder that an uninstall
# removes it would go with that folder, so the uninstall is refused before anything is stopped.
test_uninstall_refuses_unmanaged_data_inside_the_app_folder() {
    _t_unmanaged_data "$HOME/seerr/data"
    local out; out="$(_action_uninstall 2>&1)"; t_eq 1 "$?"
    _t_uninstall_was_refused "$out" "$HOME/seerr/data" "$HOME/seerr/data"
    t_contains "$out" "inside $HOME/seerr, which an uninstall removes"
}

test_uninstall_refuses_unmanaged_data_inside_the_settings_folder() {
    _t_unmanaged_data "$HOME/.config/seerr/data/"
    local out; out="$(_action_uninstall 2>&1)"; t_eq 1 "$?"
    _t_uninstall_was_refused "$out" "$HOME/.config/seerr/data" "$HOME/.config/seerr/data"
    t_contains "$out" "inside $HOME/.config/seerr, which an uninstall removes"
}

test_uninstall_refuses_unmanaged_data_inside_the_older_app_folder() {
    _t_unmanaged_data "$HOME/seerr.previous/data"
    local out; out="$(_action_uninstall 2>&1)"; t_eq 1 "$?"
    _t_uninstall_was_refused "$out" "$HOME/seerr.previous/data" "$HOME/seerr.previous/data"
}

# Seerr reads a path that does not start at / from the folder it is started in, the app folder
test_uninstall_refuses_unmanaged_data_named_from_the_app_folder() {
    _t_unmanaged_data "data" "$HOME/seerr/data"
    local out; out="$(_action_uninstall 2>&1)"; t_eq 1 "$?"
    _t_uninstall_was_refused "$out" "$HOME/seerr/data" "$HOME/seerr/data"
}

# By its name the folder is elsewhere, but the name is a link into the app folder
test_uninstall_refuses_unmanaged_data_that_is_in_the_app_folder_through_a_link() {
    _t_unmanaged_data "$HOME/elsewhere" "$HOME/seerr/data"
    ln -s "$HOME/seerr/data" "$HOME/elsewhere"
    local out; out="$(_action_uninstall 2>&1)"; t_eq 1 "$?"
    _t_uninstall_was_refused "$out" "$HOME/elsewhere" "$HOME/seerr/data"
}

# Outside those folders nothing is removed, so the uninstall goes on and the data stays
test_uninstall_leaves_unmanaged_data_outside_the_folders_it_removes() {
    _t_unmanaged_data "$HOME/elsewhere"
    local out; out="$(_action_uninstall 2>&1)"; t_eq 0 "$?"
    t_contains "$out" "Seerr uninstalled"
    t_nofile "$HOME/seerr"; t_nofile "$HOME/.config/seerr"; t_nofile "$HOME/.config/systemd/user/seerr.service"
    t_eq unmanaged "$(cat "$HOME/elsewhere/db/db.sqlite3")"; t_file "$HOME/elsewhere/settings.json"
    t_nofile "$LOCK_FILE"
}

# A folder that is named and not there holds nothing that could be lost
test_uninstall_goes_on_when_the_unmanaged_folder_is_not_there() {
    _t_unmanaged_data "$HOME/seerr/data"; rm -rf "$HOME/seerr/data"
    local out; out="$(_action_uninstall 2>&1)"; t_eq 0 "$?"
    t_contains "$out" "Seerr uninstalled"; t_nofile "$HOME/seerr"; t_nofile "$LOCK_FILE"
}

# The unit names the data folder in a form that cannot be read, so where the data is cannot be told:
# it may be inside a folder that is removed, and it is in no backup
test_uninstall_refuses_when_the_unit_names_a_data_folder_that_cannot_be_read() {
    fx_ours standalone; _confirm_uninstall() { return 0; }
    sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    printf 'Environment="CONFIG_DIRECTORY=%s\n' "$HOME/seerr/data" >> "$HOME/.config/systemd/user/seerr.service"
    _t_fx_data "$HOME/seerr/data" unmanaged
    _detect; t_eq "other:" "$DET_DATA_KIND:$DET_DATA_DIR"
    local out; out="$(_action_uninstall 2>&1)"; t_eq 1 "$?"
    t_contains "$out" "sets CONFIG_DIRECTORY in a way this script cannot read"
    t_contains "$out" "or tick Backups to remove everything with no copy kept. Nothing was removed."
    [[ "$out" != *"Seerr uninstalled"* && "$out" != *"Backup kept at"* ]] || _t_die "the uninstall went on"
    t_eq unmanaged "$(cat "$HOME/seerr/data/db/db.sqlite3")"; t_file "$HOME/seerr/data/settings.json"
    t_file "$HOME/seerr/env.conf"; t_file "$HOME/.config/systemd/user/seerr.service"
    t_not_called '^systemctl --user (stop|disable)'
    t_eq 0 "$(_t_count)"; t_nofile "$LOCK_FILE"
}

test_uninstall_on_nothing_makes_no_backup() {
    fx_none; _confirm_uninstall() { return 0; }
    local out; out="$(_action_uninstall)"; t_eq 0 "$?"
    [[ "$out" != *"Backup kept at"* ]] || _t_die "a backup of nothing was announced"
    t_eq 0 "$(_t_count)"
    # Folders without settings or a database in them, and a log, are no install either
    mkdir -p "$HOME/.config/seerr" "$HOME/.logs"; echo line > "$HOME/.logs/seerr-runtime.log"
    out="$(_action_uninstall)"; t_eq 0 "$?"
    [[ "$out" != *"Backup kept at"* ]] || _t_die "a backup of nothing was announced"
    t_eq 0 "$(_t_count)"; t_nofile "$HOME/.config/seerr"; t_nofile "$HOME/.logs/seerr-runtime.log"; t_nofile "$LOCK_FILE"
    [[ -z "$(ls -A "$BACKUP_ROOT")" ]] || _t_die "something was left in $BACKUP_ROOT: $(ls -A "$BACKUP_ROOT")"
}

test_uninstall_never_announces_a_backup_that_holds_nothing() {
    fx_none; _confirm_uninstall() { return 0; }
    # An app folder with none of the files a backup takes
    mkdir -p "$HOME/seerr/dist"; echo x > "$HOME/seerr/dist/index.js"
    local out; out="$(_action_uninstall)"; t_eq 0 "$?"
    [[ "$out" != *"Backup kept at"* ]] || _t_die "a backup that holds nothing was announced"
    t_eq 0 "$(_t_count)"; t_nofile "$HOME/seerr"
    [[ -z "$(ls -A "$BACKUP_ROOT")" ]] || _t_die "something was left in $BACKUP_ROOT: $(ls -A "$BACKUP_ROOT")"
}

test_uninstall_backs_up_data_that_cannot_be_read_or_asks() {
    _t_running; _confirm_uninstall() { return 0; }
    # Whether the folder holds data cannot be told: that is not "nothing to back up"
    _data_state() { return 2; }
    _holds_data() { return 1; }
    local out; out="$(_action_uninstall < <(printf 'y\n'))"     # no terminal to ask at
    t_contains "$out" "Nothing was removed."
    t_file "$HOME/.config/seerr/settings.json"; t_file "$HOME/seerr/env.conf"
}

test_uninstall_names_the_leftover_folders_it_keeps() {
    fx_ours standalone; _confirm_uninstall() { return 0; }
    local kept="$HOME/seerr.previous.kept-20260101-000000" failed="$HOME/seerr.failed-20260102-000000"
    _t_old_app "$kept"; _t_old_app "$failed"
    local out; out="$(_action_uninstall)"; t_eq 0 "$?"
    t_contains "$out" "Kept, remove by hand if you no longer need it: $kept"
    t_contains "$out" "Kept, remove by hand if you no longer need it: $failed"
    t_eq ONLYCOPY "$(cat "$kept/config/db/db.sqlite3")"; t_eq ONLYCOPY "$(cat "$failed/config/db/db.sqlite3")"
    t_nofile "$HOME/seerr"
}

# --- The options of an uninstall ---------------------------------------------
# Each option adds to what an uninstall removes. With Backups and Leftover files nothing of Seerr is
# left, and with Ombi nothing of Ombi either.

# Tick the options of an uninstall  $1 = Backups  $2 = Leftover files  $3 = Ombi (0 when left out)
_t_tick() {
    # shellcheck disable=SC2034 # read by seerr.sh
    UNINSTALL_BACKUPS="$1" UNINSTALL_LEFTOVERS="$2" UNINSTALL_OMBI="${3:-0}"
}

# The last line of text that was printed, without colours and what it begins with: of a warning that
# is the last row of text in its box, which the rule of the box and a blank row follow
_t_last_line() {
    printf '%s\n' "$1" | sed -e 's/\x1b\[[0-9;]*[mK]//g' | grep -v -e '^$' -e "^  $G_BL" | tail -n 1 | sed -e 's/^[^A-Za-z]*//'
}

# What could not be removed is not followed by a line that says all went well, and the status says so
test_remove_and_uninstall_do_not_end_well_when_something_is_left() {
    _t_terminal
    fx_ours standalone
    # shellcheck disable=SC2329 # called by seerr.sh
    rm() { [[ "${!#}" == "$SEERR_DIR" ]] || command rm "$@"; }
    local out; out="$(_remove 2>&1)"; t_eq 1 "$?"
    t_contains "$out" "Could not remove $HOME/seerr (check permissions)"
    t_eq "Seerr was not removed completely: see above for what is left" "$(_t_last_line "$out")"
    [[ "$out" != *"Seerr uninstalled"* ]] || _t_die "the uninstall was called done"
    # With no option ticked
    out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 1 "$?"
    t_contains "$out" "Could not remove $HOME/seerr (check permissions)"
    t_eq "The uninstall is not complete: see above for what is left" "$(_t_last_line "$out")"
    [[ "$out" != *"Seerr uninstalled"* ]] || _t_die "the uninstall was called done"
    t_boxes_stand_alone "$out"
    t_nofile "$LOCK_FILE"
    _t_tick 1 1
    out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 1 "$?"
    t_eq "The uninstall is not complete: see above for what is left" "$(_t_last_line "$out")"
    [[ "$out" != *"Seerr uninstalled"* ]] || _t_die "the uninstall was called done"
    unset -f rm
    out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 0 "$?"
    t_contains "$out" "Seerr uninstalled"; t_nofile "$HOME/seerr"; t_nofile "$BACKUP_ROOT"
    [[ "$out" != *"is not complete"* ]] || _t_die "an uninstall that left nothing was called incomplete"
}

# So it is for what each option removes  $1 = the path that cannot be removed  $2... = the options
_t_uninstall_leaves() {
    local keep="$1" out
    shift
    fx_ours proxy; _detect; _backup_create x settings
    mkdir -p "$HOME/Apps/Ombi" "$HOME/.config/ombi"; _t_old_app "$HOME/seerr.failed-20260102-000000"
    echo line > "$HOME/.logs/seerr.log"
    _t_tick "$@"
    # shellcheck disable=SC2329 # called by seerr.sh
    rm() { [[ "${!#}" == "$keep" ]] || command rm "$@"; }
    out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 1 "$?" "$keep"
    unset -f rm
    t_contains "$out" "Could not remove $keep"
    t_eq "The uninstall is not complete: see above for what is left" "$(_t_last_line "$out")"
    [[ -e "$keep" ]] || _t_die "the fixture did not keep $keep"
    t_nofile "$HOME/seerr"; t_nofile "$LOCK_FILE"
    command rm -rf "$keep"
}

test_uninstall_does_not_end_well_when_an_option_leaves_something() {
    _t_terminal
    _t_uninstall_leaves "$HOME/Apps/Ombi" 0 0 1
    _t_uninstall_leaves "$HOME/seerr.failed-20260102-000000" 0 1
    _t_uninstall_leaves "$HOME/.logs/seerr.log" 0 1
    _t_uninstall_leaves "$BACKUP_ROOT" 1 0
}

test_uninstall_with_backups_removes_the_backups() {
    _t_terminal
    fx_ours standalone; _detect; _backup_create x settings
    _t_tick 1 1
    local out; out="$(_action_uninstall < <(printf 'y\n'))"; t_eq 0 "$?"
    t_contains "$out" "These backups are removed as well"; t_nofile "$BACKUP_ROOT"
    [[ "$out" != *"Backup kept at"* ]] || _t_die "a backup was announced"
}

# What an earlier run could not say about Ombi is said before its record goes with the backups. Not
# when Ombi itself is removed.
test_uninstall_with_backups_says_that_an_earlier_run_left_ombi_off() {
    _t_terminal
    fx_ours standalone; mkdir -p "$BACKUP_ROOT"; echo 'enable start' > "$OMBI_OFF_FILE"
    _t_tick 1 1
    local out; out="$(_action_uninstall < <(printf 'y\n'))"
    t_contains "$out" "An earlier run turned Ombi off and ended before it could say so, and it is still off"
    t_contains "$out" "sudo box enable ombi"; t_contains "$out" "sudo box start ombi"
    t_not_called '^sudo box'; t_nofile "$BACKUP_ROOT"
    fx_ours standalone; mkdir -p "$BACKUP_ROOT"; echo 'enable start' > "$OMBI_OFF_FILE"
    _t_tick 1 1 1
    out="$(_action_uninstall < <(printf 'y\n'))"
    t_eq "" "$(grep 'turned Ombi off' <<< "$out" || true)"; t_called '^sudo box remove ombi'; t_nofile "$BACKUP_ROOT"
}

test_uninstall_with_backups_lists_every_backup_and_set_aside_folder() {
    _t_running
    _t_backup_of ONE; _t_backup_of TWO settings
    mkdir -p "$BACKUP_ROOT/replaced-20260101-000000/config-home"
    local lines; lines="$(while IFS= read -r d; do _backup_describe "$d"; done < <(_backup_list))"
    _t_tick 1 1
    local out; out="$(_action_uninstall < <(printf 'y\n'))"    # no terminal
    t_eq 2 "$(_t_count)"; t_file "$HOME/seerr/env.conf"
    _t_terminal
    out="$(_action_uninstall < <(printf 'n\n'))"
    t_contains "$out" "These backups are removed as well:"
    local line
    while IFS= read -r line; do t_contains "$out" "$line"; done <<< "$lines"
    t_contains "$out" "replaced-20260101-000000"
    t_contains "$out" "No backup is taken, and ~/.config/seerr-backups is removed."
    [[ "$out" != *"A backup is kept"* ]] || _t_die "a backup was promised"
    t_eq 2 "$(_t_count)"; t_file "$HOME/seerr/env.conf"
    out="$(_action_uninstall < <(printf 'y'))"                 # not ended with Enter
    t_eq 2 "$(_t_count)"; t_file "$HOME/seerr/env.conf"
}

test_uninstall_with_backups_lists_none_where_there_are_none() {
    _t_terminal
    fx_ours standalone
    _t_tick 1 1
    local out; out="$(_action_uninstall < <(printf 'n\n'))"
    [[ "$out" != *"These backups"* ]] || _t_die "backups were announced"
    [[ "$out" != *"seerr.previous"* && "$out" != *"seerr.failed"* ]] || _t_die "a folder that is not there was listed"
    t_nofile "$BACKUP_ROOT"
}

test_uninstall_keeps_the_backups_while_another_copy_runs() {
    _t_terminal
    _t_running; _t_backup_of ONE
    _t_old_app "$HOME/seerr.failed-20260102-000000"
    _lock_holder_runs() { [[ "$1" == 4321 ]]; }
    echo 4321 > "$LOCK_FILE"
    _t_tick 1 1 1
    local out; out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 1 "$?"
    t_eq 1 "$(_t_count)"; t_file "$HOME/seerr/env.conf"
    t_file "$HOME/seerr.failed-20260102-000000/config/db/db.sqlite3"
    t_not_called '^(sudo|pkill) '
}

# What earlier runs left beside the app can hold a database and API keys: the card names each folder
# and a yes removes exactly those
test_uninstall_with_leftover_files_lists_and_removes_the_leftover_folders() {
    _t_terminal
    fx_ours standalone
    local previous="$HOME/seerr.previous" kept="$HOME/seerr.previous.kept-20260101-000000"
    local failed="$HOME/seerr.failed-20260102-000000" other
    _t_old_app "$previous"; _t_old_app "$kept"; _t_old_app "$failed"
    # Not this script's: a name that only looks alike, a file and a link
    mkdir -p "$HOME/seerr.failed" "$HOME/seerr.previous-notes" "$HOME/seerrx.failed-1" "$HOME/elsewhere"
    echo MINE > "$HOME/elsewhere/file"; echo MINE > "$HOME/seerr.failed-notes.txt"
    ln -s "$HOME/elsewhere" "$HOME/seerr.failed-link"

    _t_tick 1 1
    local out; out="$(_action_uninstall < <(printf 'n\n'))"
    t_contains "$out" "$G_BULLET ~/seerr.previous (an older app folder)"
    t_contains "$out" "$G_BULLET ~/seerr.previous.kept-20260101-000000 (an older app folder)"
    t_contains "$out" "$G_BULLET ~/seerr.failed-20260102-000000 (a build that failed)"
    [[ "$out" != *"seerr.failed-link"* && "$out" != *"notes"* && "$out" != *"seerrx"* ]] || _t_die "a folder that is not this script's was listed"
    t_contains "$out" "Aborted. Nothing was removed."
    for other in "$previous" "$kept" "$failed"; do t_file "$other/config/db/db.sqlite3"; done

    out="$(_action_uninstall < <(printf 'y\n'))"; t_eq 0 "$?"
    t_nofile "$previous"; t_nofile "$kept"; t_nofile "$failed"; t_nofile "$HOME/seerr"
    [[ -d "$HOME/seerr.failed" && -d "$HOME/seerr.previous-notes" && -d "$HOME/seerrx.failed-1" ]] || _t_die "a folder that is not this script's was removed"
    t_eq MINE "$(cat "$HOME/seerr.failed-notes.txt")"; t_eq MINE "$(cat "$HOME/elsewhere/file")"
    [[ -L "$HOME/seerr.failed-link" ]] || _t_die "a link was removed"
    [[ "$out" != *"was kept at"* && "$out" != *"remove by hand"* ]] || _t_die "a folder that was removed was said to be kept"
}

# Only what the card named is removed: a folder that appears after the yes was not agreed to
test_uninstall_removes_only_the_folders_its_card_named() {
    _t_terminal
    fx_ours standalone
    _t_old_app "$HOME/seerr.failed-20260102-000000"
    _action_lock() { _t_old_app "$HOME/seerr.failed-20260103-000000"; }
    _t_tick 1 1
    _action_uninstall < <(printf 'y\n') > "$HOME/out"; t_eq 0 "$?"
    t_nofile "$HOME/seerr.failed-20260102-000000"
    t_file "$HOME/seerr.failed-20260103-000000/config/db/db.sqlite3"
    t_contains "$(cat "$HOME/out")" "Kept, remove by hand if you no longer need it: $HOME/seerr.failed-20260103-000000"
}

# So it is for the older app folder: one that was not there for the card to name is kept when it
# holds data, as it is without the option
test_uninstall_keeps_an_older_app_folder_its_card_did_not_name() {
    _t_terminal
    fx_ours standalone
    _action_lock() { _lock_acquire; _t_old_app "$HOME/seerr.previous"; }
    _t_tick 0 1
    local out; out="$(_action_uninstall < <(printf 'y\n'))"; t_eq 0 "$?"
    local -a moved=("$HOME"/seerr.previous.kept-*)
    t_eq ONLYCOPY "$(cat "${moved[0]}/config/db/db.sqlite3")"
    t_contains "$out" "An older app folder with data in it was kept at: ${moved[0]}"
    t_nofile "$HOME/seerr.previous"; t_nofile "$HOME/seerr"
}

# Backups alone: no backup is taken and every backup goes. What earlier runs left is kept as it is
# without the option, the older app folder that holds data under a new name.
test_uninstall_with_backups_alone_keeps_what_earlier_runs_left() {
    _t_terminal
    _t_running; _t_backup_of ONE
    local failed="$HOME/seerr.failed-20260102-000000"
    _t_old_app "$HOME/seerr.previous"; _t_old_app "$failed"
    echo line > "$HOME/.logs/seerr.log"
    : > "$HOME/.fake/calls"
    _backup_create() { echo "a backup was taken"; return 1; }
    _t_tick 1 0
    local out; out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 0 "$?"
    [[ "$out" != *"a backup was taken"* && "$out" != *"Backup kept at"* ]] || _t_die "a backup was taken"
    t_nofile "$BACKUP_ROOT"; t_nofile "$HOME/seerr"; t_nofile "$HOME/.config/seerr"; t_nofile "$HOME/seerr.previous"
    t_not_called '^systemctl --user stop'; t_not_called '^sudo box'
    local -a moved=("$HOME"/seerr.previous.kept-*)
    t_eq 1 "${#moved[@]}"; t_eq ONLYCOPY "$(cat "${moved[0]}/config/db/db.sqlite3")"
    t_contains "$out" "An older app folder with data in it was kept at: ${moved[0]}"
    t_eq ONLYCOPY "$(cat "$failed/config/db/db.sqlite3")"
    t_contains "$out" "Kept, remove by hand if you no longer need it: $failed"
    t_file "$HOME/.logs/seerr.log"
}

# Leftover files alone: a backup is taken and kept. The older app folder goes even though it holds
# data, with the other folders and the installer's logs: the card named each of them.
test_uninstall_with_leftover_files_alone_keeps_a_backup() {
    _t_terminal
    _t_running
    local kept="$HOME/seerr.previous.kept-20260101-000000" failed="$HOME/seerr.failed-20260102-000000"
    _t_old_app "$HOME/seerr.previous"; _t_old_app "$kept"; _t_old_app "$failed"
    echo line > "$HOME/.logs/seerr.log"; echo line > "$HOME/.logs/seerr.log.1"
    mkdir -p "$HOME/Apps/Ombi"
    local db; db="$(cksum < "$(_t_db)")"
    _t_tick 0 1
    local out; out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 0 "$?"
    t_eq 1 "$(_t_count)"
    local b; b="$(_backup_list | head -n1)"; t_eq "$db" "$(cksum < "$b/config-home/db/db.sqlite3")"
    t_contains "$out" "Backup kept at: $b"
    t_nofile "$HOME/seerr.previous"; t_nofile "$kept"; t_nofile "$failed"
    local -a moved=("$HOME"/seerr.previous.kept-*)
    [[ ! -e "${moved[0]}" ]] || _t_die "the older app folder was kept: ${moved[0]}"
    t_nofile "$HOME/.logs/seerr.log"; t_nofile "$HOME/.logs/seerr.log.1"
    [[ "$out" != *"was kept at"* && "$out" != *"remove by hand"* ]] || _t_die "a folder that was removed was said to be kept"
    t_nofile "$HOME/seerr"; t_nofile "$LOCK_FILE"; t_not_called '^(sudo|pkill) '
    [[ -d "$HOME/Apps/Ombi" ]] || _t_die "Ombi was removed"
}

# Ombi alone: the host removes Ombi and its files go. A backup of Seerr is kept, and so is what
# earlier runs left. The record that an earlier run turned Ombi off goes without a word.
test_uninstall_with_ombi_alone_removes_ombi_and_keeps_a_backup() {
    _t_terminal
    fx_ours proxy
    local failed="$HOME/seerr.failed-20260102-000000"
    _t_old_app "$failed"
    mkdir -p "$HOME/Apps/Ombi" "$HOME/.config/ombi" "$BACKUP_ROOT"; echo x > "$HOME/Apps/Ombi/Ombi"
    echo 'enable start' > "$OMBI_OFF_FILE"; echo line > "$HOME/.logs/seerr.log"
    _t_tick 0 0 1
    local out; out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 0 "$?"
    t_called '^sudo box remove ombi'; t_called '^pkill '; t_contains "$out" "Ombi removed"
    t_nofile "$HOME/Apps/Ombi"; t_nofile "$HOME/.config/ombi"; t_nofile "$HOME/.install/.ombi.lock"
    t_eq 1 "$(_t_count)"; t_contains "$out" "Backup kept at: $(_backup_list | head -n1)"
    t_eq "" "$(grep 'turned Ombi off' <<< "$out" || true)"; t_nofile "$OMBI_OFF_FILE"
    t_eq ONLYCOPY "$(cat "$failed/config/db/db.sqlite3")"
    t_contains "$out" "Kept, remove by hand if you no longer need it: $failed"
    t_file "$HOME/.logs/seerr.log"; t_nofile "$HOME/seerr"; t_nofile "$LOCK_FILE"
}

# Without the option Ombi is never touched, whatever the mode
test_uninstall_leaves_ombi_alone_without_its_option() {
    _t_terminal
    fx_ours proxy
    mkdir -p "$HOME/Apps/Ombi" "$HOME/.config/ombi"
    _t_tick 1 1
    local out; out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 0 "$?"
    t_not_called '^(sudo|pkill) '
    [[ -d "$HOME/Apps/Ombi" && -d "$HOME/.config/ombi" ]] || _t_die "Ombi's files were removed"
    t_file "$HOME/.install/.ombi.lock"; t_nofile "$HOME/seerr"; t_nofile "$BACKUP_ROOT"
}

# The host's own removal of Ombi can take long. An interrupt there finds nothing of Seerr removed:
# what was stopped for the backup is started again, and the record that has the next run start it
# after a kill is still there while the host works
test_uninstall_interrupted_while_it_removes_ombi_starts_seerr_again() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    _confirm_uninstall() { return 0; }
    mkdir -p "$HOME/Apps/Ombi"; echo x > "$HOME/Apps/Ombi/Ombi"
    echo no > "$HOME/stop-record"
    sudo() { _t_record "sudo $*"; [[ ! -e "$STOPPED_FILE" ]] || echo yes > "$HOME/stop-record"; exit 130; }
    _t_tick 0 0 1
    ( trap _cleanup EXIT; _action_uninstall ) > "$HOME/out" 2>&1; t_eq 130 "$?"
    t_called '^sudo box remove ombi'
    t_eq yes "$(cat "$HOME/stop-record")" "the stop record was gone when the removal of Ombi began"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_file "$HOME/seerr/env.conf"; t_file "$HOME/seerr/dist/index.js"; t_file "$HOME/.config/seerr/settings.json"
    t_file "$HOME/.config/systemd/user/seerr.service"; t_file "$HOME/.config/systemd/user/seerr-proxy.service"
    t_file "$HOME/Apps/Ombi/Ombi"; t_not_called '^systemctl --user disable'
    t_eq 1 "$(_t_count)"; t_eq fx_ours "$(cat "$(_backup_list | head -n1)/config-home/db/db.sqlite3")"
    t_nofile "$STOPPED_FILE"; t_nofile "$LOCK_FILE"
    [[ "$(cat "$HOME/out")" != *"Seerr uninstalled"* ]] || _t_die "the uninstall went on"
}

# An interrupt after the host has removed Ombi leaves Ombi gone and all of Seerr in place, running
# again. That much is said as the run ends, with what finishes the uninstall. It is said on that
# path only: not when the host had not removed Ombi, and not after an uninstall that finished.
test_uninstall_interrupted_after_the_host_removed_ombi_says_how_to_finish() {
    local said="The uninstall was interrupted after Ombi was removed" finish="Run Uninstall Seerr again to finish it."
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    _confirm_uninstall() { return 0; }
    mkdir -p "$HOME/Apps/Ombi"
    pkill() { _t_record "pkill $*"; exit 130; }
    _t_tick 0 0 1
    ( trap _cleanup EXIT; _action_uninstall ) > "$HOME/out" 2>&1; t_eq 130 "$?"
    t_called '^sudo box remove ombi'; t_called '^pkill '
    t_contains "$(cat "$HOME/out")" "$said: Seerr is running again and nothing of Seerr was removed. $finish"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_file "$HOME/seerr/env.conf"; t_file "$HOME/.config/seerr/settings.json"; t_file "$HOME/.config/systemd/user/seerr.service"
    t_nofile "$STOPPED_FILE"; t_nofile "$LOCK_FILE"

    # With Backups Seerr was not stopped, so it is not said to run again
    : > "$HOME/.fake/calls"
    _t_tick 1 0 1
    ( trap _cleanup EXIT; _action_uninstall ) > "$HOME/out" 2>&1; t_eq 130 "$?"
    t_contains "$(cat "$HOME/out")" "$said: nothing of Seerr was removed. $finish"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_file "$HOME/seerr/env.conf"; t_not_called '^systemctl --user (stop|disable)'

    # Nor is a Seerr that was not running before
    systemctl --user stop seerr-proxy; systemctl --user stop seerr
    _t_tick 0 0 1
    ( trap _cleanup EXIT; _action_uninstall ) > "$HOME/out" 2>&1; t_eq 130 "$?"
    t_contains "$(cat "$HOME/out")" "$said: nothing of Seerr was removed. $finish"
    t_eq "inactive inactive" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    systemctl --user start seerr; systemctl --user start seerr-proxy

    # The host's removal failed, and then came the interrupt: Ombi was not removed
    _t_tick 0 0 1
    sudo() { _t_record "sudo $*"; return 1; }
    ( trap _cleanup EXIT; _action_uninstall ) > "$HOME/out" 2>&1; t_eq 130 "$?"
    [[ "$(cat "$HOME/out")" != *"was interrupted"* ]] || _t_die "said after a removal by the host that failed"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    # The interrupt came while the host was at it. The host can have finished all the same, so
    # whether Ombi is gone cannot be told, and that is what is said.
    sudo() { _t_record "sudo $*"; exit 130; }
    ( trap _cleanup EXIT; _action_uninstall ) > "$HOME/out" 2>&1; t_eq 130 "$?"
    t_contains "$(cat "$HOME/out")" "The uninstall was interrupted while the host was removing Ombi, which may or may not be gone: Seerr is running again and nothing of Seerr was removed. $finish"
    [[ "$(cat "$HOME/out")" != *"after Ombi was removed"* ]] || _t_die "Ombi was said to be removed after an interrupt during the removal by the host"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"

    # An uninstall that finished
    sudo() { _t_sudo "$@"; }; pkill() { _t_pkill "$@"; }
    ( trap _cleanup EXIT; _action_uninstall ) > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Ombi removed"; t_contains "$(cat "$HOME/out")" "Seerr uninstalled"
    [[ "$(cat "$HOME/out")" != *"was interrupted"* ]] || _t_die "said after an uninstall that finished"
    t_nofile "$HOME/seerr"; t_nofile "$HOME/Apps/Ombi"
}

# The host's removal of Ombi failed, and Ombi's files went all the same: that is what is said, not
# that Ombi was removed. Nothing waits for a next run, which may never come: the record that an
# earlier run turned Ombi off goes, with or without the backups. What is said of it is that nothing
# is left to turn on again, not the commands that turn on an Ombi whose files are gone.
test_uninstall_says_so_when_the_host_could_not_remove_ombi() {
    _t_terminal
    local backups out gone="'sudo box remove ombi' returned an error: Ombi's files were removed all the same"
    sudo() { [[ "$*" != "box remove ombi" ]] || { _t_record "sudo $*"; return 1; }; _t_sudo "$@"; }
    for backups in 0 1; do
        fx_ours proxy
        mkdir -p "$HOME/Apps/Ombi" "$HOME/.config/ombi" "$BACKUP_ROOT"; echo 'enable start' > "$OMBI_OFF_FILE"
        _t_tick "$backups" 0 1
        out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 0 "$?" "Backups $backups"
        t_called '^sudo box remove ombi'
        t_nofile "$HOME/Apps/Ombi"; t_nofile "$HOME/.config/ombi"; t_nofile "$HOME/.install/.ombi.lock"; t_nofile "$HOME/seerr"
        [[ "$out" != *"Ombi removed"* ]] || _t_die "Ombi was said to be removed"
        t_contains "$out" "$gone. An earlier run of this script had turned Ombi off: nothing is left of it to turn on again"
        # The record is in the folder of the backups, so with Backups it is that folder that tells
        if [[ "$backups" -eq 1 ]]; then t_nofile "$BACKUP_ROOT"; else t_nofile "$OMBI_OFF_FILE"; t_eq 1 "$(_t_count)"; fi
        t_eq "" "$(grep -E 'still off|sudo box (enable|start) ombi' <<< "$out" || true)" "Backups $backups: what is said of turning Ombi on"
    done

    # Without such a record nothing is said of an earlier run
    fx_ours proxy; mkdir -p "$HOME/Apps/Ombi"
    _t_tick 0 0 1
    out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 0 "$?"
    t_contains "$out" "$gone"; t_nofile "$HOME/Apps/Ombi"
    t_eq "" "$(grep 'turned Ombi off' <<< "$out" || true)"
}

# The host's removal failed and one of Ombi's files could not be removed either: Ombi can still be
# there, so what an earlier run could not say is said at once, with the commands that turn Ombi on,
# whether or not the record would go with the backups
test_uninstall_says_that_an_earlier_run_left_ombi_off_when_ombi_could_not_be_removed() {
    _t_terminal
    local backups out keep="$HOME/Apps/Ombi"
    sudo() { [[ "$*" != "box remove ombi" ]] || { _t_record "sudo $*"; return 1; }; _t_sudo "$@"; }
    for backups in 0 1; do
        fx_ours proxy
        mkdir -p "$keep" "$HOME/.config/ombi" "$BACKUP_ROOT"; echo 'enable start' > "$OMBI_OFF_FILE"
        _t_tick "$backups" 0 1
        # shellcheck disable=SC2329 # called by seerr.sh
        rm() { [[ "${!#}" == "$keep" ]] || command rm "$@"; }
        out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 1 "$?" "Backups $backups"
        unset -f rm
        t_contains "$out" "Could not remove $keep"; [[ -d "$keep" ]] || _t_die "the fixture did not keep $keep"
        t_contains "$out" "An earlier run turned Ombi off and ended before it could say so, and it is still off"
        t_contains "$out" "sudo box enable ombi"; t_contains "$out" "sudo box start ombi"
        [[ "$out" == *"it is still off"*"Seerr uninstalled"* ]] || _t_die "Backups $backups: not said before Seerr was removed"
        # The record is in the folder of the backups, so with Backups it is that folder that tells
        if [[ "$backups" -eq 1 ]]; then t_nofile "$BACKUP_ROOT"; else t_nofile "$OMBI_OFF_FILE"; fi
        t_nofile "$HOME/seerr"
        [[ "$out" != *"Ombi removed"* && "$out" != *"removed all the same"* && "$out" != *"nothing is left of it"* ]] ||
            _t_die "Backups $backups: Ombi was said to be gone"
        command rm -rf "$keep"
    done

    # Without such a record nothing is said of an earlier run
    fx_ours proxy; mkdir -p "$keep"
    _t_tick 0 0 1
    # shellcheck disable=SC2329 # called by seerr.sh
    rm() { [[ "${!#}" == "$keep" ]] || command rm "$@"; }
    out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 1 "$?"
    unset -f rm
    t_contains "$out" "Could not remove $keep"
    t_eq "" "$(grep 'turned Ombi off' <<< "$out" || true)"
}

# The card says exactly what this run removes and what it keeps, and the question names the choice
test_uninstall_card_says_what_each_option_removes_and_what_is_kept() {
    _t_terminal
    _t_running; _t_backup_of ONE
    mkdir -p "$BACKUP_ROOT/replaced-20260101-000000/config-home"
    _t_old_app "$HOME/seerr.previous"; _t_old_app "$HOME/seerr.failed-20260102-000000"
    local backup out; backup="$(_backup_describe "$BACKUP_DIR")"

    _t_tick 0 1
    out="$(_confirm_uninstall < <(printf 'n\n'))"
    t_contains "$out" "$G_BULLET ~/seerr + ~/.config/seerr + systemd units + lock/runtime logs"
    t_contains "$out" "$G_BULLET ~/seerr.previous (an older app folder)"
    t_contains "$out" "$G_BULLET ~/seerr.failed-20260102-000000 (a build that failed)"
    t_contains "$out" "$G_BULLET ~/.logs/seerr.log + ~/.logs/seerr.log.1 (the installer's logs)"
    t_contains "$out" "A backup is kept in ~/.config/seerr-backups"
    [[ "$out" != *"are kept and named afterwards"* ]] || _t_die "folders that are removed were said to be kept"
    [[ "$out" != *"$backup"* && "$out" != *"replaced-"* && "$out" != *"box remove ombi"* ]] || _t_die "more was listed than is removed"
    t_contains "$out" "Uninstall Seerr and delete its settings, together with the leftover files? [y/N]"

    _t_tick 1 0
    out="$(_confirm_uninstall < <(printf 'n\n'))"
    t_contains "$out" "These backups are removed as well:"; t_contains "$out" "$G_BULLET $backup"
    t_contains "$out" "$G_BULLET files set aside by a recovery: replaced-20260101-000000"
    t_contains "$out" "No backup is taken, and ~/.config/seerr-backups is removed."
    t_contains "$out" "An older app folder that holds settings or a database, and the"
    t_contains "$out" "folders that earlier runs left, are kept and named afterwards."
    [[ "$out" != *"A backup is kept"* ]] || _t_die "a backup was promised"
    [[ "$out" != *"seerr.failed-"* && "$out" != *"seerr.log"* && "$out" != *"box remove ombi"* ]] || _t_die "more was listed than is removed"
    t_contains "$out" "Uninstall Seerr and delete its settings, together with every backup? [y/N]"

    _t_tick 0 0 1
    out="$(_confirm_uninstall < <(printf 'n\n'))"
    t_contains "$out" "$G_BULLET sudo box remove ombi + ~/Apps/Ombi + ~/.config/ombi"
    t_contains "$out" "A backup is kept in ~/.config/seerr-backups"
    t_contains "$out" "folders that earlier runs left, are kept and named afterwards."
    [[ "$out" != *"$backup"* && "$out" != *"seerr.failed-"* && "$out" != *"seerr.log"* ]] || _t_die "more was listed than is removed"
    t_contains "$out" "Uninstall Seerr and delete its settings, together with Ombi? [y/N]"

    _t_tick 1 1 1
    out="$(_confirm_uninstall < <(printf 'n\n'))"
    t_contains "$out" "$G_BULLET $backup"; t_contains "$out" "$G_BULLET ~/seerr.failed-20260102-000000 (a build that failed)"
    t_contains "$out" "$G_BULLET sudo box remove ombi + ~/Apps/Ombi + ~/.config/ombi"
    t_contains "$out" "Uninstall Seerr and delete its settings, together with every backup, the leftover files and Ombi? [y/N]"

    _t_tick 0 0
    out="$(_confirm_uninstall < <(printf 'n\n'))"
    t_contains "$out" "Uninstall Seerr and delete its settings? [y/N]"
    [[ "$out" != *"$backup"* && "$out" != *"seerr.failed-"* && "$out" != *"seerr.log"* && "$out" != *"box remove ombi"* ]] || _t_die "more was listed than is removed"
}

# With Backups nothing is promised to be kept, so the uninstall that is refused without it is
# carried out
test_uninstall_with_backups_removes_unmanaged_data_inside_the_app_folder() {
    _t_unmanaged_data "$HOME/seerr/data"
    _t_tick 1 0
    local out; out="$(_action_uninstall 2>&1)"; t_eq 0 "$?"
    [[ "$out" != *"Seerr keeps its data in"* ]] || _t_die "the uninstall was refused"
    t_contains "$out" "Seerr uninstalled"; t_nofile "$HOME/seerr"; t_nofile "$HOME/.config/seerr"
    t_nofile "$BACKUP_ROOT"; t_eq "inactive" "$(systemctl --user is-active seerr)"
}

test_uninstall_with_backups_goes_on_when_the_unit_names_a_data_folder_that_cannot_be_read() {
    fx_ours standalone; _confirm_uninstall() { return 0; }
    sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    printf 'Environment="CONFIG_DIRECTORY=%s\n' "$HOME/seerr/data" >> "$HOME/.config/systemd/user/seerr.service"
    _t_fx_data "$HOME/seerr/data" unmanaged
    _t_tick 1 0
    local out; out="$(_action_uninstall 2>&1)"; t_eq 0 "$?"
    t_contains "$out" "Seerr uninstalled"; t_nofile "$HOME/seerr"; t_nofile "$BACKUP_ROOT"
}

# The install of _t_unmanaged_data, with the card left to ask at a terminal: Leftover files removes
# the folders that the card named  $1, $2 = as for _t_unmanaged_data
_t_unmanaged_data_at_the_card() {
    local card; card="$(declare -f _confirm_uninstall)"
    _t_unmanaged_data "$@"
    eval "$card"; _t_terminal
}

# Refused, with the option named that would remove the folder  $1 = the output  $2 = that folder
# $3 = the option
_t_refused_for_the_option() {
    t_contains "$1" "inside $2, which an uninstall with $3 ticked removes. Move it out of there first"
}

# An option removes more folders. While a backup is promised, data that is in no backup is not
# removed with one of them either: an older app folder that was kept
test_uninstall_refuses_unmanaged_data_inside_a_kept_folder_that_leftover_files_removes() {
    local folder="$HOME/seerr.previous.kept-20260101-000000"
    _t_unmanaged_data_at_the_card "$folder/config"
    _t_tick 0 1
    local out; out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 1 "$?"
    t_contains "$out" "$G_BULLET ~/seerr.previous.kept-20260101-000000 (an older app folder)"
    _t_uninstall_was_refused "$out" "$folder/config" "$folder/config"
    _t_refused_for_the_option "$out" "$folder" "Leftover files"
}

# A build that failed
test_uninstall_refuses_unmanaged_data_inside_a_failed_build_that_leftover_files_removes() {
    local folder="$HOME/seerr.failed-20260102-000000"
    _t_unmanaged_data_at_the_card "$folder/config"
    _t_tick 0 1 1
    local out; out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 1 "$?"
    _t_uninstall_was_refused "$out" "$folder/config" "$folder/config"
    _t_refused_for_the_option "$out" "$folder" "Leftover files"
    t_not_called '^(sudo|pkill) '; t_file "$HOME/.install/.ombi.lock"
}

# By its name the folder is elsewhere, but the name is a link into one of those folders
test_uninstall_refuses_unmanaged_data_that_is_in_a_leftover_folder_through_a_link() {
    local folder="$HOME/seerr.failed-20260102-000000"
    _t_unmanaged_data_at_the_card "$HOME/elsewhere" "$folder/config"
    ln -s "$folder/config" "$HOME/elsewhere"
    _t_tick 0 1
    local out; out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 1 "$?"
    _t_uninstall_was_refused "$out" "$HOME/elsewhere" "$folder/config"
    _t_refused_for_the_option "$out" "$folder" "Leftover files"
}

# One of Ombi's two folders, with Ombi ticked
test_uninstall_refuses_unmanaged_data_inside_a_folder_of_ombi_that_it_removes() {
    local folder out
    for folder in "$HOME/Apps/Ombi" "$HOME/.config/ombi"; do
        _t_unmanaged_data "$folder/data"
        _t_tick 0 0 1
        out="$(_action_uninstall 2>&1)"; t_eq 1 "$?" "$folder"
        _t_uninstall_was_refused "$out" "$folder/data" "$folder/data"
        _t_refused_for_the_option "$out" "$folder" "Ombi"
        t_not_called '^(sudo|pkill) '; t_file "$HOME/.install/.ombi.lock"
    done
}

# With Backups nothing is promised to be kept: the same uninstall is carried out
test_uninstall_with_backups_removes_unmanaged_data_inside_the_folders_its_options_remove() {
    local folder="$HOME/seerr.failed-20260102-000000"
    _t_unmanaged_data_at_the_card "$folder/config"
    _t_tick 1 1
    local out; out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 0 "$?"
    [[ "$out" != *"Seerr keeps its data in"* ]] || _t_die "the uninstall was refused"
    t_contains "$out" "$G_BULLET ~/seerr.failed-20260102-000000 (a build that failed)"
    t_contains "$out" "No backup is taken, and ~/.config/seerr-backups is removed."
    t_contains "$out" "Seerr uninstalled"; t_nofile "$folder"; t_nofile "$HOME/seerr"; t_nofile "$BACKUP_ROOT"

    _t_unmanaged_data "$HOME/Apps/Ombi/data"
    _t_tick 1 0 1
    out="$(_action_uninstall 2>&1)"; t_eq 0 "$?"
    [[ "$out" != *"Seerr keeps its data in"* ]] || _t_die "the uninstall was refused"
    t_called '^sudo box remove ombi'; t_nofile "$HOME/Apps/Ombi"; t_nofile "$HOME/seerr"; t_nofile "$BACKUP_ROOT"
}

# A folder that this run does not remove keeps the data that is in it, so nothing is refused: what
# earlier runs left without Leftover files, and Ombi's folders without Ombi
test_uninstall_leaves_unmanaged_data_inside_a_folder_that_its_options_keep() {
    local folder="$HOME/seerr.previous.kept-20260101-000000"
    _t_unmanaged_data_at_the_card "$folder/config"
    mkdir -p "$HOME/Apps/Ombi"
    _t_tick 0 0 1
    local out; out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 0 "$?"
    t_contains "$out" "Seerr uninstalled"; t_nofile "$HOME/seerr"; t_nofile "$HOME/Apps/Ombi"
    t_eq unmanaged "$(cat "$folder/config/db/db.sqlite3")"; t_file "$folder/config/settings.json"
    t_contains "$out" "Kept, remove by hand if you no longer need it: $folder"

    command rm -rf "$folder"; : > "$HOME/.fake/calls"
    _t_unmanaged_data_at_the_card "$HOME/Apps/Ombi/data"
    _t_old_app "$HOME/seerr.failed-20260102-000000"
    _t_tick 0 1
    out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 0 "$?"
    t_contains "$out" "Seerr uninstalled"; t_nofile "$HOME/seerr"; t_nofile "$HOME/seerr.failed-20260102-000000"
    t_eq unmanaged "$(cat "$HOME/Apps/Ombi/data/db/db.sqlite3")"; t_file "$HOME/Apps/Ombi/data/settings.json"
    t_not_called '^(sudo|pkill) '
}

# What is removed as a file goes with all that is in it where it is a folder. So data inside a folder
# with the name of Ombi's lock file is refused as well, with Ombi ticked
test_uninstall_refuses_unmanaged_data_inside_a_folder_named_as_the_lock_file_of_ombi() {
    local folder="$HOME/.install/.ombi.lock"
    mkdir -p "$folder"
    _t_unmanaged_data "$folder/data" 2> /dev/null    # the install cannot write its lock file there
    _t_tick 0 0 1
    local out; out="$(_action_uninstall 2>&1)"; t_eq 1 "$?"
    _t_uninstall_was_refused "$out" "$folder/data" "$folder/data"
    _t_refused_for_the_option "$out" "$folder" "Ombi"
    t_not_called '^(sudo|pkill) '
}

# Without Ombi nothing with that name is removed, so the data stays and nothing is refused
test_uninstall_leaves_unmanaged_data_inside_a_folder_named_as_the_lock_file_of_ombi_without_ombi() {
    local folder="$HOME/.install/.ombi.lock"
    mkdir -p "$folder"
    _t_unmanaged_data "$folder/data" 2> /dev/null
    local out; out="$(_action_uninstall 2>&1)"; t_eq 0 "$?"
    t_contains "$out" "Seerr uninstalled"; t_nofile "$HOME/seerr"; t_not_called '^(sudo|pkill) '
    t_eq unmanaged "$(cat "$folder/data/db/db.sqlite3")"; t_file "$folder/data/settings.json"
}

# So it is for the files that every uninstall removes: the lock file of Seerr and the logs of its
# two services
test_uninstall_refuses_unmanaged_data_inside_a_folder_named_as_a_file_it_removes() {
    local folder out
    for folder in "$HOME/.install/.seerr.lock" "$HOME/.logs/seerr-runtime.log" "$HOME/.logs/seerr-proxy.log"; do
        _t_unmanaged_data "$folder/data"
        out="$(_action_uninstall 2>&1)"; t_eq 1 "$?" "$folder"
        _t_uninstall_was_refused "$out" "$folder/data" "$folder/data"
        t_contains "$out" "inside $folder, which an uninstall removes. Move it out of there first"
        command rm -rf "$folder"
    done
}

# And, with Leftover files, for the installer's two logs
test_uninstall_refuses_unmanaged_data_inside_a_folder_named_as_a_log_that_leftover_files_removes() {
    local folder out
    for folder in "$HOME/.logs/seerr.log" "$HOME/.logs/seerr.log.1"; do
        _t_unmanaged_data_at_the_card "$folder/data"
        _t_tick 0 1
        out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 1 "$?" "$folder"
        _t_uninstall_was_refused "$out" "$folder/data" "$folder/data"
        _t_refused_for_the_option "$out" "$folder" "Leftover files"
        command rm -rf "$folder"
    done
}

# Seerr follows a link, so its data can be somewhere else than in its folder: what a link in that
# folder leads to goes with the folder it is really in. Move one part of the data in ~/elsewhere to
# another place and leave a link to it  $1 = the part: db, db/db.sqlite3 or settings.json
# $2 = where it really is
_t_data_through_a_link() {
    mkdir -p "${2%/*}"
    mv "$HOME/elsewhere/$1" "$2"; ln -s "$2" "$HOME/elsewhere/$1"
}

# Refused, with the link named and where it leads  $1 = the output  $2 = the part  $3 = where it
# really is  $4 = the path that is removed  $5 = what removes it
_t_refused_for_the_link() {
    t_contains "$1" "and $HOME/elsewhere/$2 (really $3) is inside $4, which $5 removes. Move it out of there first"
}

# The data folder is outside every folder that is removed, but its database is in the app folder
test_uninstall_refuses_unmanaged_data_whose_database_folder_is_a_link_into_the_app_folder() {
    _t_unmanaged_data "$HOME/elsewhere"; _t_data_through_a_link db "$HOME/seerr/data-db"
    local out; out="$(_action_uninstall 2>&1)"; t_eq 1 "$?"
    _t_uninstall_was_refused "$out" "$HOME/elsewhere" "$HOME/elsewhere"
    _t_refused_for_the_link "$out" db "$HOME/seerr/data-db" "$HOME/seerr" "an uninstall"
}

# In a folder that Leftover files removes. Without that option the folder is kept, and so is the
# database in it: nothing is refused.
test_uninstall_refuses_unmanaged_data_whose_database_folder_is_a_link_into_a_kept_folder_that_leftover_files_removes() {
    local folder="$HOME/seerr.previous.kept-20260101-000000"
    _t_unmanaged_data_at_the_card "$HOME/elsewhere"; _t_data_through_a_link db "$folder/db"
    _t_tick 0 1
    local out; out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 1 "$?"
    _t_uninstall_was_refused "$out" "$HOME/elsewhere" "$HOME/elsewhere"
    _t_refused_for_the_link "$out" db "$folder/db" "$folder" "an uninstall with Leftover files ticked"

    _t_tick 0 0
    out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 0 "$?"
    t_contains "$out" "Seerr uninstalled"; t_nofile "$HOME/seerr"
    t_eq unmanaged "$(cat "$HOME/elsewhere/db/db.sqlite3")"; t_file "$HOME/elsewhere/settings.json"
    t_contains "$out" "Kept, remove by hand if you no longer need it: $folder"
}

# The settings are a link to a file in the settings folder of this script
test_uninstall_refuses_unmanaged_data_whose_settings_are_a_link_into_the_settings_folder() {
    _t_unmanaged_data "$HOME/elsewhere"; _t_data_through_a_link settings.json "$HOME/.config/seerr/other.json"
    local out; out="$(_action_uninstall 2>&1)"; t_eq 1 "$?"
    _t_uninstall_was_refused "$out" "$HOME/elsewhere" "$HOME/elsewhere"
    _t_refused_for_the_link "$out" settings.json "$HOME/.config/seerr/other.json" "$HOME/.config/seerr" "an uninstall"
}

# The database file alone is a link, into a folder of Ombi with Ombi ticked
test_uninstall_refuses_unmanaged_data_whose_database_is_a_link_into_a_folder_of_ombi_that_it_removes() {
    _t_unmanaged_data "$HOME/elsewhere"; _t_data_through_a_link db/db.sqlite3 "$HOME/Apps/Ombi/seerr.sqlite3"
    _t_tick 0 0 1
    local out; out="$(_action_uninstall 2>&1)"; t_eq 1 "$?"
    _t_uninstall_was_refused "$out" "$HOME/elsewhere" "$HOME/elsewhere"
    _t_refused_for_the_link "$out" db/db.sqlite3 "$HOME/Apps/Ombi/seerr.sqlite3" "$HOME/Apps/Ombi" "an uninstall with Ombi ticked"
    t_not_called '^(sudo|pkill) '; t_file "$HOME/.install/.ombi.lock"
}

# With Backups nothing is promised to be kept: the same uninstall is carried out
test_uninstall_with_backups_removes_unmanaged_data_that_a_link_leads_to() {
    _t_unmanaged_data "$HOME/elsewhere"; _t_data_through_a_link db "$HOME/seerr/data-db"
    _t_tick 1 0
    local out; out="$(_action_uninstall 2>&1)"; t_eq 0 "$?"
    [[ "$out" != *"Seerr keeps its data in"* ]] || _t_die "the uninstall was refused"
    t_contains "$out" "Seerr uninstalled"; t_nofile "$HOME/seerr"; t_nofile "$BACKUP_ROOT"
}

# Where a link to a file leads is read with readlink. When that fails, whether the file is inside a
# folder that is removed cannot be told, so the uninstall is refused, as it is for a folder that
# cannot be read.
test_uninstall_refuses_unmanaged_data_behind_a_link_that_cannot_be_followed() {
    _t_unmanaged_data "$HOME/elsewhere"; _t_data_through_a_link settings.json "$HOME/.config/seerr/other.json"
    # shellcheck disable=SC2329 # called by seerr.sh
    readlink() { return 1; }
    local out; out="$(_action_uninstall 2>&1)"; t_eq 1 "$?"
    t_contains "$out" "Seerr keeps its data in $HOME/elsewhere, which this script does not manage: it is in no backup, and $HOME/elsewhere/settings.json is a link that this script could not follow"
    t_contains "$out" "or tick Backups to remove everything with no copy kept. Nothing was removed."
    [[ "$out" != *"Seerr uninstalled"* && "$out" != *"Backup kept at"* ]] || _t_die "the uninstall went on"
    t_file "$HOME/.config/seerr/other.json"; t_eq unmanaged "$(cat "$HOME/elsewhere/db/db.sqlite3")"
    t_file "$HOME/seerr/env.conf"; t_file "$HOME/.config/systemd/user/seerr.service"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_not_called '^systemctl --user (stop|disable)'; t_eq 0 "$(_t_count)"; t_nofile "$STOPPED_FILE"; t_nofile "$LOCK_FILE"
}

# Without a link nothing has to be followed: the same failure is no reason to refuse
test_uninstall_leaves_unmanaged_data_without_a_link_when_links_cannot_be_followed() {
    _t_unmanaged_data "$HOME/elsewhere"
    # shellcheck disable=SC2329 # called by seerr.sh
    readlink() { return 1; }
    local out; out="$(_action_uninstall 2>&1)"; t_eq 0 "$?"
    [[ "$out" != *"Seerr keeps its data in"* ]] || _t_die "the uninstall was refused"
    t_contains "$out" "Seerr uninstalled"; t_nofile "$HOME/seerr"
    t_eq unmanaged "$(cat "$HOME/elsewhere/db/db.sqlite3")"; t_file "$HOME/elsewhere/settings.json"
}

# A path of Seerr that is itself a link is removed as a link: what it leads to stays. Data in that
# place is not inside anything that is removed, so nothing is refused.
test_uninstall_leaves_unmanaged_data_in_the_place_a_link_that_it_removes_leads_to() {
    _t_unmanaged_data "$HOME/old-place/data"
    ln -s "$HOME/old-place" "$HOME/seerr.previous"
    local out; out="$(_action_uninstall 2>&1)"; t_eq 0 "$?"
    [[ "$out" != *"Seerr keeps its data in"* ]] || _t_die "the uninstall was refused"
    t_contains "$out" "Seerr uninstalled"; t_nofile "$HOME/seerr"
    [[ ! -L "$HOME/seerr.previous" && ! -e "$HOME/seerr.previous" ]] || _t_die "the link was left"
    t_eq unmanaged "$(cat "$HOME/old-place/data/db/db.sqlite3")"; t_file "$HOME/old-place/data/settings.json"
}

# Not so for a folder of Ombi: the host removes Ombi with rights of its own, and what it does with
# a link is not this script's to know. The data counts as inside it.
test_uninstall_refuses_unmanaged_data_in_the_place_a_linked_folder_of_ombi_leads_to() {
    _t_unmanaged_data "$HOME/ombi-place/data"
    mkdir -p "$HOME/Apps"; ln -s "$HOME/ombi-place" "$HOME/Apps/Ombi"
    _t_tick 0 0 1
    local out; out="$(_action_uninstall 2>&1)"; t_eq 1 "$?"
    _t_uninstall_was_refused "$out" "$HOME/ombi-place/data" "$HOME/ombi-place/data"
    _t_refused_for_the_option "$out" "$HOME/Apps/Ombi" "Ombi"
    t_not_called '^(sudo|pkill) '
}

# Data that is outside every path this run removes stays, whatever is ticked: nothing is refused,
# and a link that leads to a place that is kept is no reason either
test_uninstall_leaves_unmanaged_data_that_is_outside_every_path_its_options_remove() {
    _t_unmanaged_data_at_the_card "$HOME/elsewhere"; _t_data_through_a_link db "$HOME/elsewhere-db/db"
    _t_old_app "$HOME/seerr.failed-20260102-000000"; mkdir -p "$HOME/Apps/Ombi"
    _t_tick 0 1 1
    local out; out="$(_action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 0 "$?"
    [[ "$out" != *"Seerr keeps its data in"* ]] || _t_die "the uninstall was refused"
    t_contains "$out" "Seerr uninstalled"; t_contains "$out" "Ombi removed"; t_contains "$out" "Leftover files removed"
    t_nofile "$HOME/seerr"; t_nofile "$HOME/seerr.failed-20260102-000000"; t_nofile "$HOME/Apps/Ombi"
    t_eq unmanaged "$(cat "$HOME/elsewhere/db/db.sqlite3")"; t_file "$HOME/elsewhere/settings.json"
}

# Every path an uninstall removes is under HOME. Without a home folder it ends before its card is
# shown, and nothing is stopped, backed up or removed.
test_uninstall_is_refused_without_a_home_folder() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0
    mkdir -p "$HOME/Apps/Ombi"
    _confirm_uninstall() { echo "the card was shown"; return 0; }
    # Whatever the uninstall goes on to do, nothing is removed here: it is written down
    # shellcheck disable=SC2329 # called by seerr.sh
    rm() { echo "rm $*" >> "$T_TMP/removals"; }
    _t_tick 0 0 1
    local empty slash rc_empty rc_slash
    empty="$(HOME="" _action_uninstall 2>&1)"; rc_empty=$?
    slash="$(HOME="/" _action_uninstall 2>&1)"; rc_slash=$?
    unset -f rm
    t_eq "1 1" "$rc_empty $rc_slash"
    t_contains "$empty" "HOME does not name a home folder, so nothing was removed."
    t_contains "$slash" "HOME does not name a home folder, so nothing was removed."
    [[ "$empty$slash" != *"the card was shown"* ]] || _t_die "the uninstall went on to its card"
    t_nofile "$T_TMP/removals"
    t_file "$HOME/seerr/env.conf"; t_file "$HOME/.config/seerr/settings.json"; [[ -d "$HOME/Apps/Ombi" ]] || _t_die "Ombi was removed"
    t_eq active "$(systemctl --user is-active seerr)"; t_not_called '^(sudo|pkill|systemctl --user (stop|disable)) '
    t_eq 0 "$(_t_count)"; t_nofile "$LOCK_FILE"
}

# The backup folder is removed only where it is the one in the home folder
test_uninstall_removes_no_backup_folder_but_the_one_in_the_home_folder() {
    _t_terminal
    fx_ours standalone; _detect; _backup_create x settings
    local b="$BACKUP_DIR"
    mkdir -p "$HOME/elsewhere/.fake/units"
    _t_tick 1 0
    local elsewhere="$HOME/elsewhere"
    local out; out="$(HOME="$elsewhere" _action_uninstall < <(printf 'y\n') 2>&1)"; t_eq 1 "$?"
    t_file "$b/manifest"; t_file "$b/config-home/settings.json"
    t_contains "$out" "Could not remove $BACKUP_ROOT, which can hold API keys"
    t_eq "The uninstall is not complete: see above for what is left" "$(_t_last_line "$out")"
    t_nofile "$LOCK_FILE"
}

test_leftover_remove_refuses_any_other_path() {
    fx_ours standalone
    mkdir -p "$HOME/keep/seerr.failed-1" "$HOME/seerr.failed-1/sub" "$HOME/other"
    local path
    for path in "" "/" "$HOME" "$HOME/" "$HOME/other" "$HOME/seerr" "$HOME/.config/seerr" "$HOME/keep/seerr.failed-1" \
        "$HOME/seerr.failed-1/sub" "$HOME/seerr.failed-1/../other" "seerr.failed-1" "/seerr.failed-1" "$HOME/seerr.failed-1/"; do
        _leftover_remove "$path" > /dev/null 2>&1; t_eq 1 "$?" "[$path]"
    done
    [[ -d "$HOME/keep/seerr.failed-1" && -d "$HOME/seerr.failed-1/sub" && -d "$HOME/other" && -d "$HOME/seerr/dist" ]] || _t_die "something was removed"
    t_file "$HOME/.config/seerr/settings.json"
    _leftover_remove "$HOME/seerr.failed-1"; t_eq 0 "$?"; t_nofile "$HOME/seerr.failed-1"
}
