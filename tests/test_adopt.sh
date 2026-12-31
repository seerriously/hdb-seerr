#!/bin/bash
# Editing env.conf, and carrying the data of an older install from ~/seerr/config to ~/.config/seerr.

# Make $2 a link to the folder $1
_link_folder() {
    ln -s "$1" "$2" || _t_die "could not make $2 a link to $1"
    [[ -L "$2" ]] || _t_die "$2 is not a link"
}

# The name, size and checksum of every file below both data folders
_data_files() {
    local f
    find "$HOME/.config/seerr" "$HOME/seerr/config" -type f | LC_ALL=C sort |
        while IFS= read -r f; do printf '%s %s\n' "${f#"$HOME"/}" "$(cksum < "$f")"; done
}

# How many entries of the app folder match a pattern
_app_count() {
    find "$HOME/seerr" -mindepth 1 -maxdepth 1 -name "$1" | wc -l | tr -d ' '
}

# A base install with every file that is carried over
_fx_base_full() {
    fx_base
    echo '{"old":true}' > "$HOME/seerr/config/settings.old.json"
    echo wal > "$HOME/seerr/config/db/db.sqlite3-wal"
    echo shm > "$HOME/seerr/config/db/db.sqlite3-shm"
}

# Run _adopt_legacy and expect it to refuse without changing any data file  $1 = use_proxy
_expect_refused() {
    local before rc
    before="$(_data_files)"
    _adopt_legacy "${1:-0}" /usr/bin/node > "$HOME/out"
    rc=$?
    t_eq 1 "$rc"
    t_eq "$before" "$(_data_files)"
    t_eq "none" "$ADOPT_RESULT"
    t_eq "" "$ADOPT_RENAME_TO"
    t_eq "0" "$ADOPT_LISTEN_ALL"
}

# --- env.conf ----------------------------------------------------------------

test_env_conf_set_keeps_other_lines() {
    fx_base; printf 'PORT=2725\nLOG_LEVEL=debug\n# mine\n' > "$HOME/seerr/env.conf"
    _env_conf_set 2725 @keep
    t_eq "$(printf 'PORT=2725\nLOG_LEVEL=debug\n# mine\nCONFIG_DIRECTORY=%s' "$HOME/.config/seerr")" "$(cat "$HOME/seerr/env.conf")"
    _env_conf_set 2725 127.0.0.1; t_eq "127.0.0.1" "$(_env_conf_get HOST)"
    _env_conf_set 2725 "";        t_eq "1" "$(_env_conf_get HOST >/dev/null; echo $?)"
    t_contains "$(cat "$HOME/seerr/env.conf")" "LOG_LEVEL=debug"
}
test_env_conf_set_leaves_one_line_per_key() {
    fx_base
    printf '%s\n' '# top' 'PORT=1' 'HOST=1.1.1.1' '' 'A=b' 'CONFIG_DIRECTORY=/a' 'PORT=2' \
        ' HOST = 2.2.2.2' '; end' 'CONFIG_DIRECTORY=/b' > "$HOME/seerr/env.conf"
    _env_conf_set 2725 127.0.0.1; t_eq 0 "$?"
    t_eq "$(printf '%s\n' '# top' 'PORT=2725' 'HOST=127.0.0.1' '' 'A=b' "CONFIG_DIRECTORY=$HOME/.config/seerr" '; end')" \
        "$(cat "$HOME/seerr/env.conf")"
}
test_env_conf_set_keep_holds_on_to_the_host_in_effect() {
    fx_base
    printf 'HOST=1.1.1.1\nPORT=1\nHOST= "2.2.2.2" \n' > "$HOME/seerr/env.conf"
    _env_conf_set 2725 @keep
    t_eq "2.2.2.2" "$(_env_conf_get HOST)"
    t_eq "$(printf 'HOST= "2.2.2.2" \nPORT=2725\nCONFIG_DIRECTORY=%s' "$HOME/.config/seerr")" "$(cat "$HOME/seerr/env.conf")"
}
test_env_conf_set_removes_every_host_line() {
    fx_base
    printf 'HOST=a\nPORT=1\nHOSTNAME=x\n#HOST=b\nHOST=c\n' > "$HOME/seerr/env.conf"
    _env_conf_set 1 ""
    t_eq "$(printf 'PORT=1\nHOSTNAME=x\n#HOST=b\nCONFIG_DIRECTORY=%s' "$HOME/.config/seerr")" "$(cat "$HOME/seerr/env.conf")"
}
test_env_conf_set_reads_loose_lines_as_env_conf_get_does() {
    fx_base
    printf '  PORT = "1" \r\nX=1\r\nlast=no newline' > "$HOME/seerr/env.conf"
    _env_conf_set 2725 @keep
    t_eq "$(printf 'PORT=2725\nX=1\r\nlast=no newline\nCONFIG_DIRECTORY=%s' "$HOME/.config/seerr")" "$(cat "$HOME/seerr/env.conf")"
}
test_env_conf_set_without_a_port_keeps_the_port_lines() {
    fx_base; printf 'PORT=1\nPORT=2\n' > "$HOME/seerr/env.conf"
    _env_conf_set "" @keep
    t_eq "$(printf 'PORT=2\nCONFIG_DIRECTORY=%s' "$HOME/.config/seerr")" "$(cat "$HOME/seerr/env.conf")"
}
test_env_conf_set_creates_a_missing_file() {
    fx_base; rm "$HOME/seerr/env.conf"
    _env_conf_set 2725 127.0.0.1; t_eq 0 "$?"
    t_eq "$(printf '# Specify on which port to listen\nPORT=2725\nCONFIG_DIRECTORY=%s\nHOST=127.0.0.1' "$HOME/.config/seerr")" \
        "$(cat "$HOME/seerr/env.conf")"
    t_eq 600 "$(stat -c %a "$HOME/seerr/env.conf")"
}
test_env_conf_set_failed_write_leaves_the_old_file() {
    fx_base; printf 'PORT=1\nA=b\n' > "$HOME/seerr/env.conf"
    # shellcheck disable=SC2329 # called by seerr.sh
    mv() { return 1; }
    _env_conf_set 2725 127.0.0.1; t_eq 1 "$?"
    t_eq "$(printf 'PORT=1\nA=b')" "$(cat "$HOME/seerr/env.conf")"
    t_eq "$HOME/seerr/env.conf" "$(echo "$HOME"/seerr/env.conf*)"
}
test_env_conf_set_refuses_what_is_not_a_file() {
    fx_base; rm "$HOME/seerr/env.conf"; mkdir "$HOME/seerr/env.conf"
    _env_conf_set 2725 @keep; t_eq 1 "$?"
    t_eq "" "$(find "$HOME/seerr/env.conf" -mindepth 1)"
}
test_env_conf_set_refuses_a_line_ending_in_a_backslash() {
    fx_base
    local file="$HOME/seerr/env.conf" text before out
    # The second line of each would swallow the line after it: kept, at the end of the file, a
    # comment, one of the three keys, and one with a CRLF ending
    for text in 'PORT=1\nOPTS=a \\\nB=2\n' 'PORT=1\nOPTS=a\\\n' 'PORT=1\n# old \\\nA=b\n' \
        'A=b\nPORT=1\\\nB=2\n' 'PORT=1\nOPTS=a\\\r\n'; do
        # shellcheck disable=SC2059 # the text is the format, for its \n and \r
        printf "$text" > "$file"
        before="$(cksum < "$file")"
        out="$(_env_conf_set 2725 127.0.0.1)"; t_eq 1 "$?"
        t_contains "$out" "Line 2 of $file"
        t_eq "$before" "$(cksum < "$file")"
        t_eq "$file" "$(echo "$file"*)"
    done
}
test_env_conf_set_allows_a_backslash_inside_a_line() {
    fx_base; printf '%s\n' 'PORT=1' 'A=b\c' 'D=e\ ' > "$HOME/seerr/env.conf"
    _env_conf_set 2725 @keep; t_eq 0 "$?"
    t_eq "$(printf '%s\n' 'PORT=2725' 'A=b\c' 'D=e\ ' "CONFIG_DIRECTORY=$HOME/.config/seerr")" "$(cat "$HOME/seerr/env.conf")"
}
test_env_conf_editable_names_the_line_systemd_would_join() {
    fx_base
    local file="$HOME/seerr/env.conf" out
    _env_conf_editable; t_eq 0 "$?" "a clean file"
    printf '%s\n' 'PORT=1' 'A=b' "C=d \\" 'E=f' > "$file"
    out="$(_env_conf_editable)"; t_eq 1 "$?"
    t_contains "$out" "Line 3 of $file ends in a backslash"
    rm "$file"
    _env_conf_editable; t_eq 0 "$?" "a missing file can be written"
    mkdir "$file"
    out="$(_env_conf_editable)"; t_eq 1 "$?" "not a file"
    t_contains "$out" "$file"
}
test_adopting_refuses_a_misread_env_conf_before_the_data_is_touched() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    printf '%s\n' "OPTS=a \\" >> "$HOME/seerr/env.conf"
    _detect; t_eq "legacy" "$DET_DATA_KIND"; _backup_create update full
    # shellcheck disable=SC2329 # called by seerr.sh
    _adopt_stage_data() { _t_record "stage"; return 1; }
    _expect_refused
    t_contains "$(< "$HOME/out")" "ends in a backslash"
    t_not_called '^stage$'
}
test_service_keeps_other_env_lines_and_writes_the_unit() {
    fx_ours standalone; printf 'LOG_LEVEL=debug\n' >> "$HOME/seerr/env.conf"
    fake_http /api/v1/status 200 '{}'
    _service 12345 10.0.0.5 > /dev/null; t_eq 0 "$?"
    t_eq "debug" "$(_env_conf_get LOG_LEVEL)"; t_eq "10.0.0.5" "$(_env_conf_get HOST)"
    t_contains "$(cat "$HOME/.config/systemd/user/seerr.service")" "ExecStart=$HOME/.fake/bin/node dist/index.js"
}
test_write_seerr_unit_names_the_node_given() {
    fx_none; _write_seerr_unit /opt/node/bin/node; t_eq 0 "$?"
    local unit; unit="$(cat "$HOME/.config/systemd/user/seerr.service")"
    t_contains "$unit" "ExecStart=/opt/node/bin/node dist/index.js"
    t_contains "$unit" "EnvironmentFile=$HOME/seerr/env.conf"
    t_contains "$unit" "WorkingDirectory=$HOME/seerr"
    t_contains "$unit" "StandardOutput=append:$HOME/.logs/seerr-runtime.log"
}

# --- The ledger ----------------------------------------------------------------

test_ledger_remembers_listen_all_only_without_the_proxy() {
    fx_none
    _save_ledger 0 1 "" "" "" 0; _load_ledger; t_eq "0" "$LEDGER_LISTEN_ALL"
    _save_ledger 0 1 "" "" "" 0 1; _load_ledger; t_eq "1" "$LEDGER_LISTEN_ALL"
    _save_ledger 0 2 "" "" "" 0; _load_ledger; t_eq "1" "$LEDGER_LISTEN_ALL"; t_eq "2" "$LEDGER_SEERR_PORT"
    _save_ledger 1 2 127.0.0.1 5054 /x/ombi 0 1; _load_ledger; t_eq "0" "$LEDGER_LISTEN_ALL"
    _save_ledger 0 2 "" "" "" 0; _load_ledger; t_eq "0" "$LEDGER_LISTEN_ALL"
    _save_ledger 0 2 "" "" "" 0 1; _save_ledger 0 2 "" "" "" 0 0; _load_ledger; t_eq "0" "$LEDGER_LISTEN_ALL"
}

# The option "Subnet Everywhere" is recorded as given, and kept when it is not given
test_ledger_records_the_subnet_option_and_keeps_it_unless_given() {
    fx_none
    local ledger="$HOME/.config/seerr/install.conf"
    _save_ledger 0 1 "" "" "" 0; _load_ledger; t_eq "0" "$LEDGER_SUBNET_ALL"; t_eq 1 "$(grep -c '^SUBNET_ALL=0$' "$ledger")"
    _save_ledger 1 1 10.0.0.5 5054 /x/ombi 0 "" 1; _load_ledger; t_eq "1" "$LEDGER_SUBNET_ALL"
    t_eq 1 "$(grep -c '^SUBNET_ALL=' "$ledger")"; t_eq "10.0.0.5 0" "$LEDGER_SEERR_HOST $LEDGER_LISTEN_ALL"
    _save_ledger 1 2 10.0.0.5 5054 /x/ombi 0; _load_ledger; t_eq "1 2" "$LEDGER_SUBNET_ALL $LEDGER_SEERR_PORT" "not given: kept"
    _save_ledger 0 2 "" "" "" 0 1; _load_ledger; t_eq "1 1" "$LEDGER_SUBNET_ALL $LEDGER_LISTEN_ALL" "kept without the proxy too"
    _save_ledger 1 2 127.0.0.1 5054 /x/ombi 0 "" 0; _load_ledger; t_eq "0" "$LEDGER_SUBNET_ALL"
    _save_ledger 1 2 127.0.0.1 5054 /x/ombi 0 "" yes; _load_ledger; t_eq "0" "$LEDGER_SUBNET_ALL" "only 1 is on"
    # A ledger written before the option has no line for it
    sed -i '/^SUBNET_ALL=/d' "$ledger"; _load_ledger; t_eq "" "$LEDGER_SUBNET_ALL"
    _save_ledger 1 2 127.0.0.1 5054 /x/ombi 0; _load_ledger; t_eq "0" "$LEDGER_SUBNET_ALL"
}

# --- Adopting ----------------------------------------------------------------

test_carry_over_base_install_standalone() {
    fx_base; _detect; _backup_create update full
    _adopt_legacy 0 /usr/bin/node; t_eq 0 "$?"; t_eq "carried" "$ADOPT_RESULT"
    t_same "$HOME/seerr/config/db/db.sqlite3" "$HOME/.config/seerr/db/db.sqlite3"
    t_same "$HOME/seerr/config/settings.json" "$HOME/.config/seerr/settings.json"
    t_eq "2725" "$(_env_conf_get PORT)"; t_eq "$HOME/.config/seerr" "$(_env_conf_get CONFIG_DIRECTORY)"
    t_eq "1" "$(_env_conf_get HOST >/dev/null; echo $?)"; t_eq "1" "$ADOPT_LISTEN_ALL"
    t_contains "$(cat "$HOME/.config/systemd/user/seerr.service")" "ExecStart=/usr/bin/node dist/index.js"
    t_file "$HOME/seerr/config/settings.json"             # untouched until the finish
    _adopt_finish
    t_nofile "$HOME/seerr/config/settings.json"; t_eq "1" "$(_app_count 'config.adopted-*')"
    t_eq "" "$(find "$HOME/seerr/config" -type f)"
    t_eq "2" "$(find "$HOME/seerr/config/db" "$HOME/seerr/config/logs" -maxdepth 0 -type d | wc -l | tr -d ' ')"
    _detect; t_eq "0" "$DET_LEGACY_HAS_DATA"; t_eq "home" "$DET_DATA_KIND"
}
test_carry_over_copies_every_file() {
    _fx_base_full; _detect; _backup_create update full
    local before name; before="$(_data_files | grep '^seerr/config/')"
    _adopt_legacy 0 /usr/bin/node; t_eq 0 "$?"
    for name in settings.json settings.old.json db/db.sqlite3 db/db.sqlite3-wal db/db.sqlite3-shm; do
        t_same "$HOME/seerr/config/$name" "$HOME/.config/seerr/$name"
    done
    t_eq "$before" "$(_data_files | grep '^seerr/config/')"      # the legacy folder is not modified
    t_eq "" "$(find "$HOME/.config/seerr" -name '*tmp*')"
}
test_carry_over_drops_a_wal_the_legacy_data_does_not_have() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    echo newer > "$HOME/.config/seerr/db/db.sqlite3-wal"
    echo newer > "$HOME/.config/seerr/db/db.sqlite3-shm"
    echo '{}' > "$HOME/.config/seerr/settings.old.json"
    _detect; _backup_create update full
    _adopt_legacy 0 /usr/bin/node; t_eq 0 "$?"
    t_nofile "$HOME/.config/seerr/db/db.sqlite3-wal"
    t_nofile "$HOME/.config/seerr/db/db.sqlite3-shm"
    t_nofile "$HOME/.config/seerr/settings.old.json"
    t_file "$BACKUP_DIR/config-home/db/db.sqlite3-wal"
}
test_carry_over_in_proxy_mode_sets_loopback() {
    fx_base; _detect; _backup_create proxy full; _adopt_legacy 1 /usr/bin/node
    t_eq "127.0.0.1" "$(_env_conf_get HOST)"; t_eq "2725" "$(_env_conf_get PORT)"; t_eq "0" "$ADOPT_LISTEN_ALL"
}
test_carry_over_keeps_a_standalone_host() {
    fx_base; echo 'HOST=10.0.0.5' >> "$HOME/seerr/env.conf"; _detect; _backup_create update full
    _adopt_legacy 0 /usr/bin/node; t_eq "10.0.0.5" "$(_env_conf_get HOST)"; t_eq "0" "$ADOPT_LISTEN_ALL"
}
test_carry_over_treats_an_empty_host_as_none() {
    fx_base; _detect; _backup_create update full
    local line
    for line in 'HOST=' 'HOST=""' ' HOST =  '; do
        printf 'PORT=2725\n%s\n' "$line" > "$HOME/seerr/env.conf"
        rm -rf "$HOME/.config/seerr/settings.json" "$HOME/.config/seerr/db"    # as the backup found it
        _adopt_legacy 0 /usr/bin/node > /dev/null; t_eq 0 "$?"; t_eq "1" "$ADOPT_LISTEN_ALL" "listen all for [$line]"
    done
}
test_legacy_in_use_replaces_stale_home_data() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"      # the old script was run again
    _detect; t_eq "legacy" "$DET_DATA_KIND"; _backup_create update full
    _adopt_legacy 0 /usr/bin/node; t_eq "carried" "$ADOPT_RESULT"
    t_same "$HOME/seerr/config/db/db.sqlite3" "$HOME/.config/seerr/db/db.sqlite3"
    t_file "$BACKUP_DIR/config-home/db/db.sqlite3"        # what was replaced is in the backup
}
test_replaced_home_data_is_reported() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    _detect; _backup_create update full; _adopt_legacy 0 /usr/bin/node
    _adopt_finish > "$HOME/out"; t_eq 0 "$?"
    local out; out="$(< "$HOME/out")"
    t_contains "$out" "in $HOME/.config/seerr that was not in use"
    t_contains "$out" "$BACKUP_DIR"; t_contains "$out" "Restore Backup"
    t_eq "" "$(_adopt_finish)"                              # said once
}
test_replaced_home_data_is_reported_when_the_rename_fails() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    _detect; _backup_create update full; _adopt_legacy 0 /usr/bin/node
    # shellcheck disable=SC2329 # called by seerr.sh
    mv() { return 1; }
    _adopt_finish > "$HOME/out"; t_eq 1 "$?"
    t_contains "$(< "$HOME/out")" "in $HOME/.config/seerr that was not in use"
    t_contains "$(< "$HOME/out")" "$BACKUP_DIR"
}
test_plain_base_install_reports_nothing() {
    fx_base; _detect; _backup_create update full; _adopt_legacy 0 /usr/bin/node
    t_eq "" "$(_adopt_finish)"
    t_eq "1" "$(_app_count 'config.adopted-*')"
}
test_home_in_use_sets_legacy_aside() {
    fx_base_after_proxy; _detect; _backup_create proxy full; local before out
    before="$(cksum < "$HOME/.config/seerr/db/db.sqlite3")"
    _adopt_legacy 1 /usr/bin/node; t_eq "set-aside" "$ADOPT_RESULT"
    out="$(_adopt_finish)"
    t_eq "$before" "$(cksum < "$HOME/.config/seerr/db/db.sqlite3")"
    t_eq "1" "$(_app_count 'config.unused-*')"
    t_contains "$out" "not in use"; t_contains "$out" "$BACKUP_DIR"; t_contains "$out" "Restore Backup"
}
test_our_install_is_never_adopted() {
    fx_ours proxy; _detect; _adopt_legacy 1 /usr/bin/node; t_eq "none" "$ADOPT_RESULT"; t_eq "" "${ADOPT_RENAME_TO:-}"
    _adopt_finish; t_eq 0 "$?"
    t_file "$HOME/seerr/config/db/.gitkeep"
}
test_nothing_is_adopted_from_refused_folders() {
    fx_base; _detect; _backup_create update full
    local before kind; before="$(_data_files)"
    for kind in other linked; do
        DET_DATA_KIND="$kind"
        _adopt_legacy 0 /usr/bin/node; t_eq 0 "$?"; t_eq "none" "$ADOPT_RESULT"; t_eq "" "$ADOPT_RENAME_TO"
    done
    # shellcheck disable=SC2034 # read by seerr.sh
    DET_DATA_KIND=legacy DET_UNREADABLE="$HOME/.config/seerr"
    _adopt_legacy 0 /usr/bin/node; t_eq 0 "$?"; t_eq "none" "$ADOPT_RESULT"
    t_eq "$before" "$(_data_files)"
    t_eq "PORT=2725" "$(cat "$HOME/seerr/env.conf")"
}
test_adopting_needs_a_full_backup() {
    fx_base; _detect
    BACKUP_DIR=""; _expect_refused
    BACKUP_DIR="$HOME/no-such-folder"; _expect_refused
    _backup_create update settings; _expect_refused
    _backup_create update full; rm "$BACKUP_DIR/manifest"; _expect_refused
    t_eq "PORT=2725" "$(cat "$HOME/seerr/env.conf")"
}
test_adopting_needs_seerr_stopped() {
    fx_base; _detect; _backup_create update full
    fake_unit seerr active enabled
    _expect_refused
}
test_adopting_needs_a_node_for_the_unit() {
    fx_base; _detect; _backup_create update full
    local before; before="$(_data_files)"
    _adopt_legacy 0 "" > /dev/null; t_eq 1 "$?"; t_eq "$before" "$(_data_files)"
}
# The copies into ~/.config/seerr are compared with what they were copied from before anything that
# lies there is removed. A copy that differs ends it: the data of both folders is as it was, and no
# copy is left. Only that comparison fails here: the ones before it, of the data with its backup,
# are real, so that this is where it ends.
test_failed_comparison_removes_nothing() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    _detect; _backup_create update full
    # shellcheck disable=SC2329 # called by seerr.sh
    cmp() {
        if [[ "${!#}" == *.adopt-tmp ]]; then
            _t_record "cmp of a copy"
            return 1
        fi
        command cmp "$@"
    }
    _expect_refused
    t_called '^cmp of a copy$'
    t_contains "$(cat "$HOME/out")" "Could not copy $HOME/seerr/config/"; t_contains "$(cat "$HOME/out")" ".adopt-tmp"
    t_eq "" "$(find "$HOME/.config/seerr" "$HOME/seerr/config" -name '*.adopt-tmp')" "copies left behind"
    t_file "$HOME/.config/seerr/db/db.sqlite3"; t_file "$HOME/seerr/config/db/db.sqlite3"
}
test_legacy_file_changed_since_the_backup() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    _detect; _backup_create update full
    echo changed >> "$HOME/seerr/config/db/db.sqlite3"
    _expect_refused
}
test_legacy_file_new_since_the_backup() {
    fx_base; _detect; _backup_create update full
    echo wal > "$HOME/seerr/config/db/db.sqlite3-wal"
    _expect_refused
}
test_legacy_file_gone_since_the_backup() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    _detect; _backup_create update full
    rm "$HOME/seerr/config/settings.json"
    _expect_refused
}
test_home_file_changed_since_the_backup() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    _detect; _backup_create update full
    echo changed >> "$HOME/.config/seerr/db/db.sqlite3"    # settings.json comes first and still matches
    _expect_refused
}
test_home_file_the_backup_lists_as_absent() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    _detect; _backup_create update full
    t_contains "$(_manifest_absent "$BACKUP_DIR")" "config-home/db/db.sqlite3-wal"
    echo wal > "$HOME/.config/seerr/db/db.sqlite3-wal"
    _expect_refused
}
test_data_to_set_aside_must_be_in_the_backup() {
    fx_base_after_proxy; _detect; _backup_create proxy full
    echo changed >> "$HOME/seerr/config/db/db.sqlite3"
    _expect_refused 1
}
test_one_data_folder_linked_into_the_other_is_refused() {
    fx_base; rm -r "$HOME/.config/seerr/db" 2>/dev/null
    _link_folder "$HOME/seerr/config/db" "$HOME/.config/seerr/db"
    _detect; _backup_create update full; t_eq 0 "$?"
    _expect_refused
    t_file "$HOME/seerr/config/db/db.sqlite3"
}
test_failed_copy_leaves_the_legacy_folder() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    _detect; _backup_create update full
    local before; before="$(_data_files | grep '^seerr/config/')"
    # shellcheck disable=SC2329 # called by seerr.sh
    cp() { [[ "$2" != */db/db.sqlite3 ]] || return 1; command cp "$@"; }
    _adopt_legacy 0 /usr/bin/node > /dev/null; t_eq 1 "$?"
    t_eq "$before" "$(_data_files | grep '^seerr/config/')"
    t_eq "none" "$ADOPT_RESULT"; t_eq "" "$ADOPT_RENAME_TO"
    t_eq "PORT=2725" "$(cat "$HOME/seerr/env.conf")"
    t_eq "" "$(find "$HOME/.config/seerr" -name '*tmp*')"
}
test_failed_copy_leaves_the_home_data() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    _detect; _backup_create update full
    # shellcheck disable=SC2329 # called by seerr.sh
    cp() { [[ "$2" != */db/db.sqlite3 ]] || return 1; command cp "$@"; }
    _expect_refused                                         # both folders as before, no *.adopt-tmp
}
test_copy_that_differs_leaves_both_folders() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    _detect; _backup_create update full
    # shellcheck disable=SC2329 # called by seerr.sh
    cmp() { [[ "$*" != *.adopt-tmp* ]] || return 1; command cmp "$@"; }
    _expect_refused
    t_contains "$(< "$HOME/out")" "Could not copy"
}
test_failed_rename_into_the_home_folder_is_undone_by_the_backup() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    _detect; _backup_create update full
    local before legacy; before="$(_data_files)"; legacy="$(_data_files | grep '^seerr/config/')"
    # the home folder is empty by now, and the database is the second file to get its name
    # shellcheck disable=SC2329 # called by seerr.sh
    mv() { [[ "$2" != */db/db.sqlite3.adopt-tmp ]] || return 1; command mv "$@"; }
    _adopt_legacy 0 /usr/bin/node > "$HOME/out"; t_eq 1 "$?"
    t_contains "$(< "$HOME/out")" "Could not move"
    t_eq "none" "$ADOPT_RESULT"; t_eq "" "$ADOPT_RENAME_TO"
    t_eq "$legacy" "$(_data_files | grep '^seerr/config/')"
    t_nofile "$HOME/.config/seerr/db/db.sqlite3"
    t_eq "" "$(find "$HOME/.config/seerr" -name '*tmp*')"
    unset -f mv
    _backup_restore_all "$BACKUP_DIR" > /dev/null; t_eq 0 "$?"
    t_eq "$before" "$(_data_files)"
}
test_temporary_files_of_a_killed_run_are_not_used() {
    fx_base; mkdir -p "$HOME/.config/seerr/db"
    echo stale > "$HOME/.config/seerr/db/db.sqlite3-wal.adopt-tmp"    # the legacy data has no wal
    _detect; _backup_create update full
    _adopt_legacy 0 /usr/bin/node > /dev/null; t_eq 0 "$?"
    t_nofile "$HOME/.config/seerr/db/db.sqlite3-wal"
    t_eq "" "$(find "$HOME/.config/seerr" -name '*tmp*')"
}
test_failed_unit_write_stops_the_adoption() {
    fx_base; _detect; _backup_create update full
    local before; before="$(_data_files | grep '^seerr/config/')"
    # shellcheck disable=SC2329 # called by seerr.sh
    _write_seerr_unit() { return 1; }
    _adopt_legacy 0 /usr/bin/node > /dev/null; t_eq 1 "$?"
    t_eq "$before" "$(_data_files | grep '^seerr/config/')"
    t_eq "none" "$ADOPT_RESULT"; t_eq "" "$ADOPT_RENAME_TO"; t_eq "0" "$ADOPT_LISTEN_ALL"
}
test_failed_env_conf_write_stops_the_adoption() {
    fx_base; _detect; _backup_create update full
    # shellcheck disable=SC2329 # called by seerr.sh
    _env_conf_set() { return 1; }
    _adopt_legacy 0 /usr/bin/node > /dev/null; t_eq 1 "$?"
    t_eq "" "$ADOPT_RENAME_TO"; t_eq "0" "$ADOPT_LISTEN_ALL"
    t_file "$HOME/seerr/config/db/db.sqlite3"
}
test_legacy_logs_are_copied_without_overwriting() {
    fx_base; mkdir -p "$HOME/.config/seerr/logs"
    echo old > "$HOME/seerr/config/logs/a.log"; echo legacy > "$HOME/seerr/config/logs/b.log"
    echo mine > "$HOME/.config/seerr/logs/b.log"
    _detect; _backup_create update full
    _adopt_legacy 0 /usr/bin/node > /dev/null; t_eq 0 "$?"
    t_eq "old" "$(cat "$HOME/.config/seerr/logs/a.log")"
    t_eq "mine" "$(cat "$HOME/.config/seerr/logs/b.log")"
}
test_legacy_without_database_is_carried() {
    fx_base; rm "$HOME/seerr/config/db/db.sqlite3"; _detect; _backup_create update full
    _adopt_legacy 0 /usr/bin/node; t_eq 0 "$?"; t_file "$HOME/.config/seerr/settings.json"; t_nofile "$HOME/.config/seerr/db/db.sqlite3"
}
test_planted_legacy_files_never_override_home() {
    fx_ours proxy; echo '{"planted":true}' > "$HOME/seerr/config/settings.json"; echo PLANTED > "$HOME/seerr/config/db/db.sqlite3"
    _detect; t_eq "home" "$DET_DATA_KIND"; _backup_create update full; local before; before="$(cksum < "$HOME/.config/seerr/settings.json")"
    _adopt_legacy 1 /usr/bin/node; _adopt_finish >/dev/null; t_eq "set-aside" "$ADOPT_RESULT"
    t_eq "$before" "$(cksum < "$HOME/.config/seerr/settings.json")"
}

# --- Finishing ----------------------------------------------------------------

test_finish_never_renames_onto_something_there() {
    fx_base; _detect; _backup_create update full; _adopt_legacy 0 /usr/bin/node
    local to="$ADOPT_RENAME_TO"
    mkdir "$to"; echo first > "$to/keep"; echo second > "$to-2"
    _adopt_finish; t_eq 0 "$?"
    t_eq "first" "$(cat "$to/keep")"; t_eq "second" "$(cat "$to-2")"
    t_file "$to-3/settings.json"
}
test_finish_reports_a_failed_rename() {
    fx_base; _detect; _backup_create update full; _adopt_legacy 0 /usr/bin/node
    # shellcheck disable=SC2329 # called by seerr.sh
    mv() { return 1; }
    _adopt_finish > "$HOME/out"; t_eq 1 "$?"
    t_contains "$(< "$HOME/out")" "Could not rename $HOME/seerr/config"
    t_file "$HOME/seerr/config/settings.json"; t_file "$HOME/seerr/config/db/db.sqlite3"
}
test_finishing_twice_renames_once() {
    fx_base; _detect; _backup_create update full; _adopt_legacy 0 /usr/bin/node
    _adopt_finish; _adopt_finish; t_eq 0 "$?"
    t_eq "1" "$(_app_count 'config.adopted-*')"
}

# --- Finishing after an update has moved the app folder ------------------------

# What an update does to the app folder: the old one, data and all, becomes ~/seerr.previous
_new_build() {
    mv "$HOME/seerr" "$HOME/seerr.previous"
    mkdir -p "$HOME/seerr/config"
    cp "$HOME/seerr.previous/env.conf" "$HOME/seerr/env.conf"
}

test_finish_renames_the_old_data_from_the_folder_named() {
    fx_base; _detect; _backup_create update full; _adopt_legacy 0 /usr/bin/node
    _new_build
    local before to; before="$(cksum < "$HOME/seerr.previous/config/db/db.sqlite3")"
    _adopt_finish "$HOME/seerr.previous/config"; t_eq 0 "$?"
    t_eq "1" "$(_app_count 'config.adopted-*')"
    to="$(find "$HOME/seerr" -maxdepth 1 -name 'config.adopted-*')"
    t_eq "$before" "$(cksum < "$to/db/db.sqlite3")"; t_file "$to/settings.json"
    t_nofile "$HOME/seerr.previous/config"
    t_eq "2" "$(find "$HOME/seerr/config/db" "$HOME/seerr/config/logs" -maxdepth 0 -type d | wc -l | tr -d ' ')"
    t_eq "" "$(find "$HOME/seerr/config" -type f)"
    _detect; t_eq "home" "$DET_DATA_KIND"; t_eq "0" "$DET_LEGACY_HAS_DATA"
}
test_finish_names_where_set_aside_data_ended_up() {
    fx_base_after_proxy; _detect; _backup_create proxy full; _adopt_legacy 1 /usr/bin/node
    _new_build
    _adopt_finish "$HOME/seerr.previous/config" > "$HOME/out"; t_eq 0 "$?"
    local out to; out="$(< "$HOME/out")"
    to="$(find "$HOME/seerr" -maxdepth 1 -name 'config.unused-*')"
    t_file "$to/db/db.sqlite3"
    t_contains "$out" "$to"; t_contains "$out" "$BACKUP_DIR"; t_contains "$out" "Restore Backup"
    [[ "$out" != *seerr.previous* ]] || _t_die "the old data is no longer there: [$out]"
}
test_finish_with_a_named_folder_without_data_renames_nothing() {
    fx_base_after_proxy; _detect; _backup_create proxy full
    local before source out
    mkdir -p "$HOME/empty/db" "$HOME/empty/logs"
    cp -pR "$HOME/seerr/config" "$HOME/kept"
    for source in "$HOME/no-such-folder" "$HOME/empty"; do
        cp -pR "$HOME/kept/." "$HOME/seerr/config/"
        _adopt_legacy 1 /usr/bin/node
        # as after a build: nothing is left in the app folder
        rm "$HOME/seerr/config/settings.json" "$HOME/seerr/config/db/db.sqlite3"
        before="$(_data_files)"
        _adopt_finish "$source" > "$HOME/out"; t_eq 0 "$?"
        out="$(< "$HOME/out")"
        t_contains "$out" "not in use"; t_contains "$out" "$BACKUP_DIR"; t_contains "$out" "Restore Backup"
        [[ "$out" != *config.unused-* && "$out" != *"$source"* ]] || _t_die "only the backup holds it: [$out]"
        t_eq "0" "$(_app_count 'config.unused-*')"
        t_eq "$before" "$(_data_files)"
        t_eq "" "$ADOPT_RENAME_TO"
    done
    [[ -d "$HOME/empty/db" ]] || _t_die "the folder named was moved"
}
test_finish_with_a_missing_folder_says_that_the_app_folder_still_holds_data() {
    fx_base; _detect; _backup_create update full; _adopt_legacy 0 /usr/bin/node
    local before; before="$(_data_files)"
    # the moved path, given although no build ran
    _adopt_finish "$HOME/seerr.previous/config" > "$HOME/out"; t_eq 1 "$?"
    t_contains "$(< "$HOME/out")" "settings or a database in $HOME/seerr/config"
    t_eq "$before" "$(_data_files)"
    t_eq "0" "$(_app_count 'config.adopted-*')"
}
test_finish_reports_replaced_data_without_a_folder_to_rename() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    _detect; _backup_create update full; _adopt_legacy 0 /usr/bin/node
    rm "$HOME/seerr/config/settings.json" "$HOME/seerr/config/db/db.sqlite3"
    _adopt_finish "$HOME/no-such-folder" > "$HOME/out"; t_eq 0 "$?"
    t_contains "$(< "$HOME/out")" "in $HOME/.config/seerr that was not in use"
    t_contains "$(< "$HOME/out")" "$BACKUP_DIR"
    t_eq "0" "$(_app_count 'config.adopted-*')"
}
test_finish_leaves_data_that_turns_up_in_the_app_folder() {
    fx_base; _detect; _backup_create update full; _adopt_legacy 0 /usr/bin/node
    _new_build
    mkdir -p "$HOME/seerr/config/db"; echo NEW > "$HOME/seerr/config/db/db.sqlite3"
    _adopt_finish "$HOME/seerr.previous/config" > "$HOME/out"; t_eq 1 "$?"
    t_eq "NEW" "$(cat "$HOME/seerr/config/db/db.sqlite3")"
    t_contains "$(< "$HOME/out")" "settings or a database in $HOME/seerr/config"
    t_eq "1" "$(_app_count 'config.adopted-*')"
}
test_finish_leaves_a_named_folder_it_cannot_read() {
    fx_base; _detect; _backup_create update full; _adopt_legacy 0 /usr/bin/node
    # shellcheck disable=SC2329 # called by seerr.sh
    _data_state() { return 2; }
    _adopt_finish "$HOME/seerr/config" > /dev/null; t_eq 1 "$?"
    t_eq "0" "$(_app_count 'config.adopted-*')"
    t_file "$HOME/seerr/config/db/db.sqlite3"
}

# --- An existing setup that is set aside by choice ----------------------------
# With "Use the existing setup" not ticked, data in the app folder that Seerr uses is not carried
# over: ~/.config/seerr is emptied of settings and database, each once the backup holds it, and Seerr
# is pointed there.

# A base install in use beside settings and a database that lie unused in ~/.config/seerr, backed up
_fx_set_aside() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"
    echo '{"older":true}' > "$HOME/.config/seerr/settings.old.json"
    echo wal > "$HOME/.config/seerr/db/db.sqlite3-wal"
    _detect; t_eq "legacy" "$DET_DATA_KIND"; _backup_create update full
    MEDIA_USE_EXISTING=0
}

test_set_aside_by_choice_empties_the_home_folder_and_copies_nothing() {
    _fx_set_aside
    local legacy home rel; legacy="$(_data_files | grep '^seerr/config/')"; home="$(_data_files | grep '^\.config/seerr/')"
    _adopt_legacy 0 /usr/bin/node; t_eq 0 "$?"
    t_eq "set-aside 0 1 1" "$ADOPT_RESULT $ADOPT_LISTEN_ALL $ADOPT_REPLACED_HOME $ADOPT_NOT_USED_BY_CHOICE"
    [[ "$ADOPT_RENAME_TO" == "$HOME"/seerr/config.unused-* ]] || _t_die "the folder is to become [$ADOPT_RENAME_TO]"
    for rel in "${ADOPT_FILES[@]}"; do t_nofile "$HOME/.config/seerr/$rel"; t_nofile "$HOME/.config/seerr/$rel.adopt-tmp"; done
    # What was removed is in the backup as it was, and the app folder's data is untouched until the finish
    t_eq "$home" "$(cd "$BACKUP_DIR/config-home" && find . -type f ! -name install.conf | LC_ALL=C sort |
        while IFS= read -r rel; do printf '.config/seerr/%s %s\n' "${rel#./}" "$(cksum < "$rel")"; done)"
    t_eq "$legacy" "$(_data_files | grep '^seerr/config/')"
    # Seerr is pointed at the folder that is now empty, as a carry-over points it there
    t_eq "2725" "$(_env_conf_get PORT)"; t_eq "$HOME/.config/seerr" "$(_env_conf_get CONFIG_DIRECTORY)"
    t_contains "$(cat "$HOME/.config/systemd/user/seerr.service")" "ExecStart=/usr/bin/node dist/index.js"
}

# An install of the original script has no ~/.config/seerr at all: nothing is there to remove, and
# nothing is said of data that made way
test_set_aside_by_choice_of_a_plain_base_install_reports_no_replaced_data() {
    fx_base; rmdir "$HOME/.config/seerr"; _detect; _backup_create update full
    MEDIA_USE_EXISTING=0
    _adopt_legacy 0 /usr/bin/node; t_eq 0 "$?"
    t_eq "set-aside 0 0 1" "$ADOPT_RESULT $ADOPT_LISTEN_ALL $ADOPT_REPLACED_HOME $ADOPT_NOT_USED_BY_CHOICE"
    t_nofile "$HOME/.config/seerr/settings.json"; t_nofile "$HOME/.config/seerr/db/db.sqlite3"
    t_file "$HOME/seerr/config/settings.json"; t_eq "$HOME/.config/seerr" "$(_env_conf_get CONFIG_DIRECTORY)"
    local out; out="$(_adopt_finish | t_shown)"
    t_contains "$out" "The existing setup in $HOME/seerr/config was not used"
    t_eq "" "$(grep -F 'that was not in use' <<< "$out" || true)"
}

test_set_aside_by_choice_in_proxy_mode_sets_loopback() {
    fx_base; _detect; _backup_create update full
    MEDIA_USE_EXISTING=0
    _adopt_legacy 1 /usr/bin/node; t_eq 0 "$?"
    t_eq "127.0.0.1" "$(_env_conf_get HOST)"; t_eq "0" "$ADOPT_LISTEN_ALL"
}

test_set_aside_by_choice_says_where_the_setup_is_and_how_to_get_it_back() {
    _fx_set_aside; _adopt_legacy 0 /usr/bin/node
    _adopt_finish > "$HOME/out"; t_eq 0 "$?"
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "The existing setup in $HOME/seerr/config was not used"; t_contains "$out" '"Media Server"'
    t_contains "$out" "$BACKUP_DIR"; t_contains "$out" "Restore Backup"
    t_contains "$out" "The folder is now $HOME/seerr/config.unused-"
    # The data that lay unused in ~/.config/seerr made way for an empty Seerr, not for the old data
    t_contains "$out" "in $HOME/.config/seerr that was not in use"
    t_eq "" "$(grep -F 'has replaced it' <<< "$out" || true)"; t_eq "" "$(grep -F 'keeps using' <<< "$out" || true)"
    t_eq "1|0" "$(_app_count 'config.unused-*')|$(_app_count 'config.adopted-*')"
    t_eq "" "$(find "$HOME/seerr/config" -type f)"
    t_eq "" "$(_adopt_finish)"; t_eq "0" "$ADOPT_NOT_USED_BY_CHOICE"        # said once
}

# What a carry-over needs before it touches anything, this needs too
test_set_aside_by_choice_removes_nothing_that_the_backup_does_not_hold() {
    _fx_set_aside
    echo changed >> "$HOME/.config/seerr/db/db.sqlite3"     # settings.json comes first and still matches
    _expect_refused
    t_contains "$(< "$HOME/out")" "is not what the backup holds"
}
test_set_aside_by_choice_removes_nothing_that_came_after_the_backup() {
    _fx_set_aside
    t_contains "$(_manifest_absent "$BACKUP_DIR")" "config-home/db/db.sqlite3-shm"
    echo shm > "$HOME/.config/seerr/db/db.sqlite3-shm"
    _expect_refused
}
test_set_aside_by_choice_needs_the_setup_to_be_in_the_backup() {
    _fx_set_aside
    echo changed >> "$HOME/seerr/config/settings.json"
    _expect_refused
}
test_set_aside_by_choice_needs_a_full_backup_a_stopped_seerr_and_a_node() {
    fx_base_after_proxy; sed -i '/^CONFIG_DIRECTORY=/d' "$HOME/seerr/env.conf"; _detect
    MEDIA_USE_EXISTING=0
    _backup_create update settings; _expect_refused
    _backup_create update full
    local before; before="$(_data_files)"
    _adopt_legacy 0 "" > /dev/null; t_eq 1 "$?"; t_eq "$before" "$(_data_files)"
    fake_unit seerr active enabled; _expect_refused
}
test_set_aside_by_choice_refuses_a_misread_env_conf_before_the_data_is_touched() {
    _fx_set_aside; printf '%s\n' "OPTS=a \\" >> "$HOME/seerr/env.conf"
    _expect_refused
    t_contains "$(< "$HOME/out")" "ends in a backslash"
}
test_set_aside_by_choice_that_cannot_remove_a_file_stops_there() {
    _fx_set_aside
    # shellcheck disable=SC2329 # called by seerr.sh
    rm() { return 1; }
    _adopt_legacy 0 /usr/bin/node > "$HOME/out"; t_eq 1 "$?"
    unset -f rm
    t_contains "$(< "$HOME/out")" "Could not remove"; t_eq "none" "$ADOPT_RESULT"; t_eq "" "$ADOPT_RENAME_TO"
    t_file "$HOME/.config/seerr/db/db.sqlite3"; t_eq "PORT=2725" "$(cat "$HOME/seerr/env.conf")"
}

# Data in the app folder that Seerr does not use is set aside as it always was, whatever was chosen:
# the data in use stays where it is
test_home_in_use_sets_legacy_aside_whatever_was_chosen() {
    fx_base_after_proxy; _detect; _backup_create proxy full; local before out
    MEDIA_USE_EXISTING=0
    before="$(_data_files)"
    _adopt_legacy 1 /usr/bin/node; t_eq 0 "$?"
    t_eq "set-aside 0 0" "$ADOPT_RESULT $ADOPT_REPLACED_HOME $ADOPT_NOT_USED_BY_CHOICE"; t_eq "$before" "$(_data_files)"
    out="$(_adopt_finish)"
    t_eq "$(grep '^\.config/seerr/' <<< "$before")" "$(_data_files | grep '^\.config/seerr/')"
    t_contains "$out" "that was not in use"; t_contains "$out" "Seerr keeps using $HOME/.config/seerr"
    t_eq "" "$(grep -E 'was not used|Media Server' <<< "$out" || true)"
}

# Ticked, which is what a run starts with, the setup is carried over
test_carry_over_is_what_a_run_does_until_the_choice_is_taken_away() {
    t_eq "1" "$MEDIA_USE_EXISTING" "the choice a run starts with"
    fx_base; _detect; _backup_create update full
    _adopt_legacy 0 /usr/bin/node; t_eq 0 "$?"
    t_eq "carried 1 0" "$ADOPT_RESULT $ADOPT_LISTEN_ALL $ADOPT_NOT_USED_BY_CHOICE"
    t_same "$HOME/seerr/config/db/db.sqlite3" "$HOME/.config/seerr/db/db.sqlite3"
}
