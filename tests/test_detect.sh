#!/bin/bash
# Detecting an existing install and the data folder it is really using.

# Run _detect and check: installed, data kind, data source, legacy folder holds data
_expect() {
    _detect
    t_eq "$1" "$DET_INSTALLED" "DET_INSTALLED"
    t_eq "$2" "$DET_DATA_KIND" "DET_DATA_KIND"
    t_eq "$3" "$DET_DATA_SOURCE" "DET_DATA_SOURCE"
    t_eq "$4" "$DET_LEGACY_HAS_DATA" "DET_LEGACY_HAS_DATA"
}

test_detect_none() {
    fx_none
    _expect 0 none none 0
    t_eq "0 " "$DET_HOME_HAS_DATA $DET_DATA_DIR"
    t_eq "0|||" "$DET_MODE|$DET_PORT|$DET_HOST|$DET_VERSION"
    t_eq "0 0" "$DET_SEERR_ACTIVE $DET_PROXY_ACTIVE"
}
test_detect_ours_running() {
    fx_ours proxy
    fake_unit seerr.service active enabled 4242
    fake_proc_env 4242 PORT=12345 "CONFIG_DIRECTORY=$HOME/.config/seerr"
    _expect 1 home process 0
    t_eq "$HOME/.config/seerr" "$DET_DATA_DIR"
    t_eq "1 0" "$DET_SEERR_ACTIVE $DET_PROXY_ACTIVE"
}
test_detect_ours_not_adoptable() {
    fx_ours standalone
    fake_unit seerr.service inactive enabled
    _expect 1 home config 0
}
test_detect_base_running() {
    fx_base
    fake_unit seerr.service active enabled 4242
    fake_proc_env 4242 PORT=2725 NODE_ENV=production
    _expect 1 legacy process 1
    t_eq "$HOME/seerr/config" "$DET_DATA_DIR"
}
test_detect_base_stopped() {
    fx_base
    fake_unit seerr.service inactive enabled
    _expect 1 legacy config 1
}
test_detect_both_folders() {
    fx_base_after_proxy
    fake_unit seerr.service inactive enabled
    _expect 1 home config 1
    t_eq "1" "$DET_HOME_HAS_DATA"
}
test_detect_from_unit_file() {
    fx_base
    rm "$HOME/seerr/env.conf"
    sed -i "s|^\[Service\]|[Service]\nEnvironment=CONFIG_DIRECTORY=$HOME/.config/seerr|" "$HOME/.config/systemd/user/seerr.service"
    _t_fx_data "$HOME/.config/seerr" unit-file
    _expect 1 home config 1
}
test_detect_data_only() {
    fx_data_only
    _expect 1 home disk 0
}
test_detect_custom_folder() {
    fx_ours standalone
    sed -i "s|^CONFIG_DIRECTORY=.*|CONFIG_DIRECTORY=$HOME/elsewhere|" "$HOME/seerr/env.conf"
    _expect 1 other config 0
    t_eq "$HOME/elsewhere" "$DET_DATA_DIR"
}
test_detect_unreadable_proc() {
    fx_ours proxy
    fake_unit seerr.service active enabled 4242
    _expect 1 home config 0
}
test_detect_loose_env_conf() {
    fx_ours standalone
    printf 'PORT= "12345" \r\nCONFIG_DIRECTORY="%s/"\r\n' "$HOME/.config/seerr" > "$HOME/seerr/env.conf"
    _expect 1 home config 0
    t_eq "12345" "$DET_PORT"
    t_eq "$HOME/.config/seerr" "$DET_DATA_DIR"
}
test_detect_reads_port_from_env_conf_first() {
    fx_ours proxy
    sed -i 's/^SEERR_PORT=.*/SEERR_PORT=11111/' "$HOME/.config/seerr/install.conf"
    _detect
    t_eq "12345" "$DET_PORT"
    t_eq "127.0.0.1" "$DET_HOST"
    t_eq "1" "$DET_MODE"
    t_eq "v3.5.2" "$DET_VERSION"
}
test_detect_changes_nothing() {
    fx_base
    fake_unit seerr.service active enabled 4242
    local before
    before="$(cd "$HOME" && find . -type f -not -path './.fake/*' | sort | xargs cksum)"
    _detect
    t_eq "$before" "$(cd "$HOME" && find . -type f -not -path './.fake/*' | sort | xargs cksum)"
    t_not_called ' (start|stop|restart|enable|disable|daemon-reload|reset-failed)( |$)'
}
test_refuse_other_data_dir() {
    fx_ours standalone
    sed -i "s|^CONFIG_DIRECTORY=.*|CONFIG_DIRECTORY=$HOME/elsewhere|" "$HOME/seerr/env.conf"
    _detect
    local out
    out="$( (_refuse_other_data_dir) 2>&1 )"
    t_eq 1 "$?"
    t_contains "$out" "does not manage"
}
test_refuse_other_data_dir_allows_the_managed_folders() {
    fx_base
    _detect
    _refuse_other_data_dir
    t_eq "legacy" "$DET_DATA_KIND"
}
# An exiting process gives an empty environ: that is unreadable, not "CONFIG_DIRECTORY unset"
test_detect_empty_proc_environ() {
    fx_ours proxy
    fake_unit seerr.service active enabled 4242
    fake_proc_env 4242
    _expect 1 home config 0
}
test_detect_quoted_assignment_in_unit_file() {
    fx_base
    rm "$HOME/seerr/env.conf"
    printf 'Environment="CONFIG_DIRECTORY=%s"\r\n' "$HOME/elsewhere" >> "$HOME/.config/systemd/user/seerr.service"
    _expect 1 other config 1
    t_eq "$HOME/elsewhere" "$DET_DATA_DIR"
}
# Seerr treats an empty CONFIG_DIRECTORY as not set
test_detect_empty_config_directory() {
    fx_base
    printf 'CONFIG_DIRECTORY=\n' >> "$HOME/seerr/env.conf"
    _expect 1 legacy config 1
}
test_env_conf_get_and_proc_env_get_status() {
    local out rc
    printf 'A = "x y" \r\nA=second\n#B=1\n' > "$HOME/conf"
    t_eq "second" "$(_env_conf_get A "$HOME/conf")"
    printf 'A = "x y" \r\n' >> "$HOME/conf"
    t_eq "x y" "$(_env_conf_get A "$HOME/conf")"
    out="$(_env_conf_get B "$HOME/conf")"; rc=$?
    t_eq "1:" "$rc:$out"
    _env_conf_get A "$HOME/missing"; t_eq 1 "$?"
    fake_proc_env 7 "K=a b=c"
    out="$(_proc_env_get 7 K)"; rc=$?
    t_eq "0:a b=c" "$rc:$out"
    _proc_env_get 7 L; t_eq 1 "$?"
    _proc_env_get 8 K; t_eq 2 "$?"
}
# systemd lets a later assignment in EnvironmentFile override an earlier one
test_detect_last_env_conf_line_wins() {
    fx_ours standalone
    fake_unit seerr.service inactive enabled
    printf 'CONFIG_DIRECTORY=%s\nPORT=13000\n' "$HOME/elsewhere" >> "$HOME/seerr/env.conf"
    _detect
    t_eq "other" "$DET_DATA_KIND"
    t_eq "config" "$DET_DATA_SOURCE"
    t_eq "13000" "$DET_PORT"
}
# One Environment= line may hold several assignments
test_detect_unit_config_directory_later_on_the_line() {
    fx_base
    rm "$HOME/seerr/env.conf"
    printf 'Environment=NODE_ENV=production CONFIG_DIRECTORY=%s\n' "$HOME/elsewhere" >> "$HOME/.config/systemd/user/seerr.service"
    _expect 1 other config 1
    t_eq "$HOME/elsewhere" "$DET_DATA_DIR"
}
test_detect_unit_config_directory_among_quoted_assignments() {
    fx_base
    rm "$HOME/seerr/env.conf"
    printf 'Environment="A=1" "CONFIG_DIRECTORY=%s"\n' "$HOME/else where" >> "$HOME/.config/systemd/user/seerr.service"
    _expect 1 other config 1
    t_eq "$HOME/else where" "$DET_DATA_DIR"
}
test_detect_unit_config_directory_value_ends_at_space() {
    fx_base
    rm "$HOME/seerr/env.conf"
    printf 'Environment=CONFIG_DIRECTORY=%s FOO=1\n' "$HOME/x" >> "$HOME/.config/systemd/user/seerr.service"
    _expect 1 other config 1
    t_eq "$HOME/x" "$DET_DATA_DIR"
}
# A value that cannot be read must not let detection guess from the disk
test_detect_unreadable_unit_line() {
    fx_base
    rm "$HOME/seerr/env.conf"
    printf 'Environment="CONFIG_DIRECTORY=%s\n' "$HOME/elsewhere" >> "$HOME/.config/systemd/user/seerr.service"
    _expect 1 other config 1
    t_eq "" "$DET_DATA_DIR"
    local out
    out="$( (_refuse_other_data_dir) 2>&1 )"
    t_eq 1 "$?"
    t_contains "$out" "cannot read"
}
# systemd: an empty Environment= drops every assignment made before it
test_detect_empty_environment_line_clears_the_unit_folder() {
    fx_base
    rm "$HOME/seerr/env.conf"
    printf 'Environment=CONFIG_DIRECTORY=%s\nEnvironment=\r\n' "$HOME/elsewhere" >> "$HOME/.config/systemd/user/seerr.service"
    _expect 1 legacy disk 1
}
test_detect_unit_folder_set_again_after_an_empty_line() {
    fx_base
    rm "$HOME/seerr/env.conf"
    printf 'Environment="CONFIG_DIRECTORY=/open\nEnvironment=\nEnvironment=CONFIG_DIRECTORY=%s\n' "$HOME/elsewhere" >> "$HOME/.config/systemd/user/seerr.service"
    _expect 1 other config 1
    t_eq "$HOME/elsewhere" "$DET_DATA_DIR"
}
test_detect_unit_folder_with_the_home_specifier() {
    fx_base
    rm "$HOME/seerr/env.conf"
    printf 'Environment=CONFIG_DIRECTORY=%%h/.config/seerr\n' >> "$HOME/.config/systemd/user/seerr.service"
    _expect 1 home config 1
    t_eq "$HOME/.config/seerr" "$DET_DATA_DIR"
}
test_detect_unit_folder_with_an_unknown_specifier() {
    fx_base
    rm "$HOME/seerr/env.conf"
    printf 'Environment=CONFIG_DIRECTORY=%%E/seerr\n' >> "$HOME/.config/systemd/user/seerr.service"
    _expect 1 other config 1
    t_eq "" "$DET_DATA_DIR"
}
# Make $2 a link to the folder $1. Git Bash copies on "ln -s", so a junction is used there.
_link_dir() {
    ln -s "$1" "$2" 2>/dev/null
    [[ -L "$2" ]] && return 0
    rm -rf "$2"
    command -v cygpath >/dev/null 2>&1 || return 1
    cmd /c "mklink /J $(cygpath -w "$2") $(cygpath -w "$1")" > /dev/null 2>&1
    [[ -L "$2" ]]
}
test_detect_link_to_the_data_folder_is_not_a_second_folder() {
    fx_ours standalone
    _link_dir "$HOME/.config/seerr" "$HOME/alias" || { echo "skip: cannot link folders here"; return 0; }
    sed -i "s|^CONFIG_DIRECTORY=.*|CONFIG_DIRECTORY=$HOME/alias|" "$HOME/seerr/env.conf"
    _expect 1 home config 0
}
# Run with: the folder that is real, the folder that links to it
_expect_linked() {
    _detect
    t_eq "linked" "$DET_DATA_KIND"
    [[ "$DET_DATA_DIR" -ef "$1" && ! -L "$DET_DATA_DIR" ]] || _t_die "DET_DATA_DIR is not the real folder: $DET_DATA_DIR"
    local out
    out="$( (_refuse_other_data_dir) 2>&1 )"
    t_eq 1 "$?"
    t_contains "$out" "one folder through a link"
    t_contains "$out" "remove the link"
    t_contains "$out" "run this script again before starting Seerr"
}
test_detect_legacy_linked_to_home() {
    fx_ours standalone
    rm -rf "$HOME/seerr/config"
    _link_dir "$HOME/.config/seerr" "$HOME/seerr/config" || { echo "skip: cannot link folders here"; return 0; }
    _expect_linked "$HOME/.config/seerr"
}
test_detect_home_linked_to_legacy() {
    fx_base
    rm -rf "$HOME/.config/seerr"
    _link_dir "$HOME/seerr/config" "$HOME/.config/seerr" || { echo "skip: cannot link folders here"; return 0; }
    _expect_linked "$HOME/seerr/config"
}
test_detect_legacy_data_only_on_disk() {
    fx_base
    rm "$HOME/seerr/env.conf"
    _expect 1 legacy disk 1
}
test_detect_both_folders_nothing_else_known() {
    fx_base_after_proxy
    rm "$HOME/seerr/env.conf"
    _expect 1 home disk 1
}
test_detect_port_and_host_from_ledger() {
    fx_ours standalone
    printf 'CONFIG_DIRECTORY=%s\n' "$HOME/.config/seerr" > "$HOME/seerr/env.conf"
    _detect
    t_eq "12345" "$DET_PORT"
    t_eq "10.0.0.5" "$DET_HOST"
}
test_detect_process_wins_over_env_conf() {
    fx_ours standalone
    fake_unit seerr.service active enabled 4242
    fake_proc_env 4242 "CONFIG_DIRECTORY=$HOME/elsewhere"
    _expect 1 other process 0
    t_eq "$HOME/elsewhere" "$DET_DATA_DIR"
}
test_detect_env_conf_overrides_the_unit() {
    fx_ours standalone
    sed -i "s|^\[Service\]|[Service]\nEnvironment=CONFIG_DIRECTORY=$HOME/elsewhere|" "$HOME/.config/systemd/user/seerr.service"
    _expect 1 home config 0
}
# A data folder that cannot be examined must not read as one without data
_expect_unreadable_refusal() {
    t_eq "$1" "$DET_UNREADABLE" "DET_UNREADABLE"
    local out
    out="$( (_refuse_other_data_dir) 2>&1 )"
    t_eq 1 "$?"
    t_contains "$out" "$1"
    t_contains "$out" "cannot be read"
    t_contains "$out" "Nothing was changed"
}
test_detect_readable_folders_are_not_reported_as_unreadable() {
    fx_base_after_proxy
    _detect
    t_eq "" "$DET_UNREADABLE"
}
test_detect_dangling_database_folder_is_unreadable() {
    fx_base
    rm -rf "$HOME/seerr/config/db"
    mkdir -p "$HOME/.fake/gone"
    _link_dir "$HOME/.fake/gone" "$HOME/seerr/config/db" || { echo "skip: cannot link folders here"; return 0; }
    rmdir "$HOME/.fake/gone"
    _detect; t_eq 0 "$?"
    # settings.json can still be seen, so the folder is known to hold data
    t_eq "1" "$DET_LEGACY_HAS_DATA"
    _expect_unreadable_refusal "$LEGACY_CONFIG_DIR"
}
test_detect_two_unreadable_folders_names_the_first() {
    fx_ours standalone
    rm -rf "$HOME/.config/seerr/db" "$HOME/seerr/config/db"
    mkdir -p "$HOME/.fake/gone"
    _link_dir "$HOME/.fake/gone" "$HOME/.config/seerr/db" || { echo "skip: cannot link folders here"; return 0; }
    _link_dir "$HOME/.fake/gone" "$HOME/seerr/config/db" || { echo "skip: cannot link folders here"; return 0; }
    rmdir "$HOME/.fake/gone"
    _detect
    _expect_unreadable_refusal "$CONFIG_DIR"
}
test_detect_locked_data_folder_is_unreadable() {
    if command -v cygpath >/dev/null 2>&1 || [[ "$EUID" -eq 0 ]]; then
        echo "skip: chmod 000 does not take away access here"
        return 0
    fi
    fx_base
    chmod 000 "$HOME/seerr/config"
    _detect
    local rc=$?
    _expect_unreadable_refusal "$LEGACY_CONFIG_DIR"
    chmod 700 "$HOME/seerr/config"
    t_eq 0 "$rc"
}
