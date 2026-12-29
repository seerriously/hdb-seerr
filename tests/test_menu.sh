#!/bin/bash
# The interactive menu: the two checkboxes and the keys that toggle them.
# shellcheck source=tests/lib.sh
# shellcheck disable=SC2317,SC2329 # tests and their stubs are called by tests/run.sh, not from here

# A terminal of this size  $1 = what tput answers when asked for its rows  $2 = and for its columns
s_term() {
    S_ROWS="$1" S_COLS="${2:-}"
    tput() {
        _t_record "tput $*"
        case "${1:-}" in
            lines) printf '%s\n' "$S_ROWS" ;;
            cols) printf '%s\n' "$S_COLS" ;;
        esac
    }
}

test_o_toggles_the_proxy_option() {
    fx_none
    _menu < <(printf 'o\n') > "$HOME/out"
    t_eq "1" "$USE_OMBI_PROXY"
    t_eq "install" "$MENU_ACTION"
}

# A key that changes the list of actions leaves the highlight on the action it was on
test_highlight_stays_on_its_action_when_an_option_changes_the_list() {
    fx_none
    _menu < <(printf 'jjo\n') > "$HOME/out"
    t_eq "1 status" "$USE_OMBI_PROXY $MENU_ACTION" "the proxy's action came in above it"
    _menu < <(printf 'ojjjo\n') > "$HOME/out"
    t_eq "0 status" "$USE_OMBI_PROXY $MENU_ACTION" "the proxy's action went away above it"
    _menu < <(printf 'ojjo\n') > "$HOME/out"
    t_eq "0 install" "$USE_OMBI_PROXY $MENU_ACTION" "its own action went away: the first row"
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0
    _detect_installed_apps_label() { echo "Radarr"; }
    sed -i 's/^AUTO_CONFIG_APPS=0$/AUTO_CONFIG_APPS=1/' "$HOME/.config/seerr/install.conf"
    _menu < <(printf 'jjja\n') > "$HOME/out"
    t_eq "0 status" "$AUTO_CONFIG_APPS $MENU_ACTION" "the action for the apps went away above it"
    _menu < <(printf 'jjjaa\n') > "$HOME/out"
    t_eq "1 status" "$AUTO_CONFIG_APPS $MENU_ACTION" "and came back"
}

test_space_does_not_toggle_the_proxy_option() {
    fx_none
    _menu < <(printf ' \n') > "$HOME/out"
    t_eq "0" "$USE_OMBI_PROXY"
}

test_menu_names_o_as_the_proxy_key() {
    fx_none
    s_term 50 80
    _menu < <(printf 'q') > "$HOME/out"
    local out
    out="$(cat "$HOME/out")"
    t_contains "$out" "Press [o] below"
    [[ "$out" != *Space* ]] || _t_die "the menu still mentions Space"
}

test_menu_always_offers_status() {
    fx_none
    _menu < <(printf 'q') > "$HOME/out"
    t_contains "$(cat "$HOME/out")" "Status / Help"
    t_eq "exit" "$MENU_ACTION"
}

test_menu_shows_no_notice_without_an_install() {
    fx_none
    _menu < <(printf 'q') > "$HOME/out"
    [[ "$(cat "$HOME/out")" != *"Problems found"* ]] || _t_die "a notice without an install"
}

test_menu_shows_a_notice_when_a_quick_check_fails() {
    fx_ours standalone
    fake_unit seerr.service active enabled 4242 0
    loginctl() { echo "Linger=yes"; }
    _menu < <(printf 'q') > "$HOME/out"
    [[ "$(cat "$HOME/out")" != *"Problems found"* ]] || _t_die "a notice for a healthy install"
    fake_unit seerr.service inactive enabled
    _menu < <(printf 'q') > "$HOME/out"
    t_contains "$(cat "$HOME/out")" "Problems found: open Status / Help"
    t_not_called '^curl '
}

test_menu_offers_restore_only_with_a_backup() {
    fx_none
    _menu < <(printf 'q') > "$HOME/out"
    [[ "$(cat "$HOME/out")" != *"Restore Backup"* ]] || _t_die "offered without a backup"
    mkdir -p "$BACKUP_ROOT/20260101-000000-update"
    printf 'KIND=full\n' > "$BACKUP_ROOT/20260101-000000-update/manifest"
    _menu < <(printf 'q') > "$HOME/out"
    t_contains "$(cat "$HOME/out")" "Restore Backup"
}

# "Auto-Configure Apps Now" is listed when an app to link was found, the option is on and Seerr is
# built. Status / Help names the entry in a fix, and asks the same function the menu asks.
test_menu_lists_auto_configure_when_the_one_rule_for_it_says_so() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0
    local ledger="$HOME/.config/seerr/install.conf"
    _t_listed() {
        _menu < <(printf 'q') > "$HOME/out"
        if [[ "$(cat "$HOME/out")" == *"Auto-Configure Apps Now"* ]]; then echo listed; else echo absent; fi
    }
    _t_opens() {
        if _menu_opens_with_auto_config; then echo listed; else echo absent; fi
    }
    t_eq "absent absent" "$(_t_listed) $(_t_opens)" "no app found"
    _detect_installed_apps_label() { echo "Radarr"; }
    t_eq "absent absent" "$(_t_listed) $(_t_opens)" "the option is recorded as off"
    sed -i 's/^AUTO_CONFIG_APPS=0$/AUTO_CONFIG_APPS=1/' "$ledger"
    t_eq "listed listed" "$(_t_listed) $(_t_opens)" "the option is recorded as on"
    sed -i '/^AUTO_CONFIG_APPS=/d' "$ledger"
    t_eq "listed listed" "$(_t_listed) $(_t_opens)" "nothing is recorded"
    mv "$HOME/seerr/dist" "$HOME/seerr/dist.away"
    t_eq "absent absent" "$(_t_listed) $(_t_opens)" "not built"
    mv "$HOME/seerr/dist.away" "$HOME/seerr/dist"
    # The key that turns the option off takes the entry away
    _menu < <(printf 'j\n') > "$HOME/out"
    t_eq 2 "$(grep -c 'Auto-Configure Apps Now' "$HOME/out")" "drawn twice, listed twice"
    _menu < <(printf 'a\n') > "$HOME/out"
    t_eq "0" "$AUTO_CONFIG_APPS"; t_eq 1 "$(grep -c 'Auto-Configure Apps Now' "$HOME/out")" "not listed once the option is off"
    # One rule: what it says is what the menu lists
    _menu_has_auto_config() { return 1; }
    t_eq "absent absent" "$(_t_listed) $(_t_opens)" "the rule says no"
}

# --- The size of the drawing -------------------------------------------------

# The largest menu there is: the proxy, three apps to link, a backup and a problem. It lists 9 actions.
s_largest_menu() {
    fx_ours proxy
    fake_unit seerr.service inactive enabled
    loginctl() { echo "Linger=yes"; }
    _detect_installed_apps_label() { echo "Radarr, Sonarr, Tautulli"; }
    sed -i 's/^AUTO_CONFIG_APPS=0$/AUTO_CONFIG_APPS=1/' "$HOME/.config/seerr/install.conf"
    mkdir -p "$BACKUP_ROOT/20260101-000000-update"
    printf 'KIND=full\n' > "$BACKUP_ROOT/20260101-000000-update/manifest"
}

# Print the drawing the menu made last: all that it printed before it waited for a key
s_drawing() {
    local drawing
    drawing="$(< "$HOME/out")"
    [[ "$drawing" == *$'\033[J'* ]] || _t_die "the menu did not end its drawing"
    printf '%s' "${drawing%%$'\033[J'*}"
}

# Draw the menu once and print the lines of the drawing. What was printed is left in $HOME/out.
s_drawn_rows() {
    _menu < <(printf 'q') > "$HOME/out"
    printf '%s\n' "$(($(s_drawing | wc -l) + 1))"
}

# Print the columns of the widest line of the drawing the menu made last: without its colours, and
# with each glyph counted as the one column it takes
s_widest_row() {
    s_drawing | LC_ALL=C sed -e 's/\x1b\[[0-9;]*[A-Za-z]//g' -e 's/[\xc0-\xff][\x80-\xbf]*/?/g' |
        LC_ALL=C awk '{ if (length($0) > widest) widest = length($0) } END { print widest + 0 }'
}

test_menu_rows_are_counted_for_both_drawings() {
    # The smallest menu lists 6 actions; the largest 9, with the proxy, an app to link and a problem
    t_eq 24 "$(_menu_rows full 6 0 0 0 0)"
    t_eq 29 "$(_menu_rows full 9 1 1 1 0)"
    t_eq 31 "$(_menu_rows full 9 1 1 1 2)" "two actions that run on into a second row"
    t_eq 16 "$(_menu_rows compact 6 0 0 0 0)"
    t_eq 22 "$(_menu_rows compact 9 1 1 1 0)"
    t_eq 22 "$(_menu_rows compact 9 1 1 1 2)" "the compact drawing lets no action run on"
    t_eq full "$(_menu_layout 24 6 0 0 0 0)" "the smallest fits 24 rows as it is"
    t_eq compact "$(_menu_layout 24 6 0 0 0 1)" "but not with an action that runs on"
    t_eq compact "$(_menu_layout 24 7 0 0 0 0)" "nor with one action more"
    t_eq compact "$(_menu_layout 24 9 1 1 1 0)"
    t_eq full "$(_menu_layout 50 6 0 0 0 2)"
    t_eq full "$(_menu_layout 50 9 1 1 1 3)"
    t_eq full "$(_menu_layout 29 9 1 1 1 0)" "the largest fits 29 rows as it is"
    t_eq compact "$(_menu_layout 28 9 1 1 1 0)"
}

test_actions_too_wide_for_the_terminal_are_counted_as_two_rows() {
    local fits="Remove Seerr services, app files & config" wide="Update to latest release, keep settings & repair units"
    t_eq 0 "$(_menu_wrapped_rows 80)" "no action"
    t_eq 0 "$(_menu_wrapped_rows 80 "$fits" "Quit installer")"
    t_eq 2 "$(_menu_wrapped_rows 80 "$fits" "$wide" "$wide")"
    t_eq 0 "$(_menu_wrapped_rows 100 "$fits" "$wide" "$wide")"
    # 33 columns, the description, and one column more on the highlighted row
    t_eq 0 "$(_menu_wrapped_rows 80 "${wide:0:46}")" "80 columns wide"
    t_eq 1 "$(_menu_wrapped_rows 80 "${wide:0:47}")" "81 columns wide"
}

test_terminal_size_is_what_tput_says_then_what_bash_keeps_then_24_by_80() {
    unset LINES COLUMNS
    t_eq "24 80" "$(_term_size lines) $(_term_size cols)" "nothing says"
    LINES=40 COLUMNS=132
    t_eq "40 132" "$(_term_size lines) $(_term_size cols)" "only bash says"
    s_term 50 100
    t_eq "50 100" "$(_term_size lines) $(_term_size cols)"
    s_term "tput: unknown terminal" -1
    t_eq "40 132" "$(_term_size lines) $(_term_size cols)" "tput answers with something else"
    s_term 0 0
    LINES="" COLUMNS=""
    t_eq "24 80" "$(_term_size lines) $(_term_size cols)" "no size that can be used"
}

test_smallest_menu_fits_24_rows_of_80_columns() {
    fx_none
    s_term 24 80
    t_eq 16 "$(s_drawn_rows)"
    t_eq "$(_menu_rows compact 6 0 0 0 0)" "$(s_drawn_rows)" "the rows counted are the rows drawn"
    (($(s_widest_row) < 80)) || _t_die "a line is $(s_widest_row) columns wide and runs on"
    local out
    out="$(cat "$HOME/out")"
    t_contains "$out" "SEERR INSTALLER"
    t_contains "$out" "unsupported by official Seerr / Swizzin teams"
    t_contains "$out" "Use Ombi Subpath Proxy"
    [[ "$out" != *DISCLAIMER* && "$out" != *"Ombi if missing"* ]] || _t_die "a frame, or an Ombi notice without the proxy"
    [[ "$out" != *Space* ]] || _t_die "the menu mentions Space"
}

test_largest_menu_fits_24_rows_of_80_columns_with_its_notice() {
    s_largest_menu
    s_term 24 80
    t_eq 22 "$(s_drawn_rows)"
    t_eq "$(_menu_rows compact 9 1 1 1 0)" "$(s_drawn_rows)" "the rows counted are the rows drawn"
    (($(s_widest_row) < 80)) || _t_die "a line is $(s_widest_row) columns wide and runs on"
    (($(wc -l < "$HOME/out") <= 24)) || _t_die "more than 24 lines were printed: $(wc -l < "$HOME/out")"
    local out title
    out="$(cat "$HOME/out")"
    t_contains "$out" "SEERR INSTALLER"
    t_contains "$out" "Problems found: open Status / Help"
    for title in "Install Seerr" "Reinstall / Update" "Configure Subpath Proxy" "Auto-Configure Apps Now" \
        "Status / Help" "Restore Backup" "Uninstall Seerr" "Clean Start" "Exit" "Use Ombi Subpath Proxy" \
        "Auto-Configure Apps " "1-9"; do
        t_contains "$out" "$title"
    done
    # The disclaimer and the Ombi notice are still there, without their frame
    [[ "$out" != *DISCLAIMER* ]] || _t_die "the disclaimer still has its frame"
    t_eq 1 "$(grep -c 'unsupported by official Seerr / Swizzin teams' "$HOME/out")"
    t_eq 1 "$(grep -c 'installs Ombi if missing' "$HOME/out")"
    # An action too wide for 80 columns is cut short, and says so
    t_contains "$out" "Update to latest release, keep settings &..."
    t_contains "$out" "Check every part and explain any problem"
}

test_menu_is_drawn_as_it_is_where_it_fits() {
    fx_none
    # Two actions of the smallest menu are too wide for 80 columns: 24 rows and 2 more
    s_term 25 80
    t_eq 16 "$(s_drawn_rows)" "a row short"
    s_term 26 80
    t_eq 24 "$(s_drawn_rows)"
    (($(s_drawing | wc -l) + 1 + $(_menu_wrapped_rows 80 "Update to latest release, keep settings & repair units" \
        "Purge all Seerr services, configs, locks & logs") == 26)) || _t_die "the full drawing is not 26 rows"
    s_term 24 100
    t_eq 24 "$(s_drawn_rows)" "wide enough for every action"
    t_eq "$(_menu_rows full 6 0 0 0 0)" "$(s_drawn_rows)" "the rows counted are the rows drawn"
    local out
    out="$(cat "$HOME/out")"
    t_contains "$out" "DISCLAIMER"
    t_contains "$out" "Press [o] below"
    t_contains "$out" "Update to latest release, keep settings & repair units"
    s_term 50 80
    t_eq 24 "$(s_drawn_rows)" "and no taller on a tall terminal"
}

test_largest_menu_is_drawn_as_it_is_on_a_tall_terminal() {
    s_largest_menu
    s_term 50 80
    t_eq 29 "$(s_drawn_rows)"
    t_eq "$(_menu_rows full 9 1 1 1 0)" "$(s_drawn_rows)" "the rows counted are the rows drawn"
    local out
    out="$(cat "$HOME/out")"
    t_contains "$out" "DISCLAIMER & OMBI NOTICE"
    t_contains "$out" "shows disabled in Swizzin panel"
    t_contains "$out" "Problems found: open Status / Help"
    t_contains "$out" "Update to latest release, keep settings & repair units"
    t_contains "$out" "Sync Radarr, Sonarr, Tautulli into settings.json"
}

test_checkboxes_use_a_one_cell_mark() {
    fx_none
    _detect_installed_apps_label() { echo "Radarr"; }
    _menu < <(printf 'o\n') > "$HOME/out"
    local out
    out="$(cat "$HOME/out")"
    t_contains "$out" "[x]"
    [[ "$out" != *"[$G_CHECK]"* ]] || _t_die "the wide tick is still drawn inside a checkbox"
}

# Status / Help changes nothing, so the run does not end after it: any key brings the menu back,
# with the highlight still on Status / Help
test_status_returns_to_the_menu() {
    fx_none
    _menu_until_action < <(printf 'jj\n \n q') > "$HOME/out"
    t_eq "exit" "$MENU_ACTION"
    t_eq 2 "$(grep -c 'Seerr is not installed' "$HOME/out")" "Enter on the menu that came back ran it again"
    t_eq 2 "$(grep -c 'Press any key to return to the menu' "$HOME/out")"
    t_contains "$(declare -f _main)" "_menu_until_action"
}

# The menu that comes back has the options as they were set, not as they are installed
test_status_returns_to_the_menu_with_the_options_as_they_were() {
    fx_none
    _menu_until_action < <(printf 'ojjj\n k\n') > "$HOME/out"
    t_eq "1 proxy" "$USE_OMBI_PROXY $MENU_ACTION" "one row up from Status / Help, the proxy still on"
    t_eq 1 "$(grep -c 'Seerr is not installed' "$HOME/out")"
}

# An arrow key is three bytes: the two after Esc must not reach the menu, where Esc alone quits
test_an_arrow_key_on_the_status_page_only_brings_the_menu_back() {
    fx_none
    _menu_until_action < <(printf 'jj\n\033[Ak\n') > "$HOME/out"
    t_eq "reinstall" "$MENU_ACTION" "one row up from Status / Help"
}

# Input that ends on the status page (a dropped session) ends the run, and runs no action
test_status_page_ends_the_run_when_the_input_is_closed() {
    fx_none
    _menu_until_action < <(printf 'jj\n') > "$HOME/out"
    t_eq "exit" "$MENU_ACTION"
    t_eq 1 "$(grep -c 'Seerr is not installed' "$HOME/out")"
}

# Any other action is handed back at once, for the run to carry out and end with
test_another_action_does_not_show_the_status_page() {
    fx_none
    _action_status() { _t_die "Status / Help ran"; }
    _menu_until_action < <(printf '\n') > "$HOME/out"
    t_eq "install" "$MENU_ACTION"
}
