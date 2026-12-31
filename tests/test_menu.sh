#!/bin/bash
# The interactive menu: the three checkboxes and the keys that toggle them. The options of an uninstall.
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
    t_contains "$out" "or [o] for HTTPS"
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
    # The one request of a menu asks Seerr whether it is set up: no check makes one
    t_eq "" "$(grep '^curl ' "$HOME/.fake/calls" | grep -v '/api/v1/settings/public$')"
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
        _detect > /dev/null 2>&1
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

# The largest menu there is: the proxy, three apps to link, a backup and a problem. It lists 8 actions.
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

# Print the columns of the widest line of a drawing on stdin: without its colours, and with each
# glyph counted as the one column it takes
s_widest() {
    LC_ALL=C sed -e 's/\x1b\[[0-9;]*[A-Za-z]//g' -e 's/[\xc0-\xff][\x80-\xbf]*/?/g' |
        LC_ALL=C awk '{ if (length($0) > widest) widest = length($0) } END { print widest + 0 }'
}

# Print the columns of the widest line of the drawing the menu made last
s_widest_row() {
    s_drawing | s_widest
}

test_menu_rows_are_counted_for_both_drawings() {
    # The smallest menu lists 5 actions; the largest 8, with the proxy, an app to link and a problem.
    # Full, 20 rows of frame, of which one is the row "Media Server" and one the option "Subnet
    # Everywhere", the actions, and one row each for the apps option and the problem
    t_eq 25 "$(_menu_rows full 5 0 0 0)"
    t_eq 30 "$(_menu_rows full 8 1 1 0)"
    t_eq 32 "$(_menu_rows full 8 1 1 2)" "two actions that run on into a second row"
    # Compact, 13 rows of frame, the actions, the apps option and the problem
    t_eq 18 "$(_menu_rows compact 5 0 0 0)"
    t_eq 23 "$(_menu_rows compact 8 1 1 0)" "the largest fits 24 rows"
    t_eq 23 "$(_menu_rows compact 8 1 1 2)" "the compact drawing lets no action run on"
    t_eq 19 "$(_menu_rows compact 5 1 0 0)" "the apps option alone is one row"
    t_eq full "$(_menu_layout 25 5 0 0 0)" "the smallest fits 25 rows as it is"
    t_eq compact "$(_menu_layout 25 5 0 0 1)" "but not with an action that runs on"
    t_eq full "$(_menu_layout 26 5 0 0 1)"
    t_eq compact "$(_menu_layout 25 6 0 0 0)" "nor with one action more"
    t_eq compact "$(_menu_layout 24 8 1 1 0)"
    t_eq full "$(_menu_layout 50 5 0 0 2)"
    t_eq full "$(_menu_layout 50 8 1 1 3)"
    t_eq full "$(_menu_layout 30 8 1 1 0)" "the largest fits 30 rows as it is"
    t_eq compact "$(_menu_layout 29 8 1 1 0)"
}

test_actions_too_wide_for_the_terminal_are_counted_as_two_rows() {
    local fits="Remove Seerr; choose what else goes" wide="Update to latest release, keep settings & repair units"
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

# The disclaimer is the box of a warning under a title of its own, with one blank row above it and
# one below it, and the card above it is drawn by the same function
test_the_disclaimer_of_the_menu_is_the_box_of_a_warning() {
    fx_none; s_term 40 80
    _menu < <(printf 'q') > "$HOME/out"
    local out; out="$(s_drawing)"
    t_contains "$out" "  ${C_BORDER}${G_TL}${G_HZ}${C_RESET} ${C_ACCENT}${G_DIAMOND}  SEERR INSTALLER${C_RESET}"
    t_contains "$out" "  ${C_AMBER}${G_TL}${G_HZ}${C_RESET} ${C_AMBER}${G_WARN}  DISCLAIMER${C_RESET}"
    t_contains "$out" "  ${C_AMBER}${G_VT}${C_RESET}  ${C_TEXT}${G_BULLET} Community script"
    t_boxes_stand_alone "$out"
    _menu < <(printf 'oq') > "$HOME/out"
    out="$(s_last_drawing)"
    t_contains "$out" "  ${C_AMBER}${G_TL}${G_HZ}${C_RESET} ${C_AMBER}${G_WARN}  DISCLAIMER & OMBI NOTICE${C_RESET}"
    t_boxes_stand_alone "$out"
    # Its rows stay as they were written, also at a terminal too narrow for them: the menu counts them
    # shellcheck disable=SC2034 # read by seerr.sh
    STYLE_RICH=1
    s_term 40 50
    _menu < <(printf 'q') > "$HOME/out"
    t_contains "$(s_drawing | sed -e 's/\x1b\[[0-9;]*[A-Za-z]//g')" "  ${G_VT}  ${G_BULLET} Community script — unsupported by official Seerr / Swizzin teams."
    t_eq 25 "$(($(s_drawing | wc -l) + 1))"
}

# The smallest menu fits 26 rows of 80 columns as it is: 25 rows, and one more for the one action
# that is too wide for 80 columns
test_smallest_menu_fits_26_rows_of_80_columns() {
    fx_none
    s_term 26 80
    t_eq 25 "$(s_drawn_rows)"
    t_eq "$(_menu_rows full 5 0 0 0)" "$(s_drawn_rows)" "the rows counted are the rows drawn"
    t_contains "$(cat "$HOME/out")" "DISCLAIMER"
    # Every line but that one action fits the 80 columns
    t_eq 1 "$(s_drawing | LC_ALL=C sed -e 's/\x1b\[[0-9;]*[A-Za-z]//g' -e 's/[\xc0-\xff][\x80-\xbf]*/?/g' |
        LC_ALL=C awk 'length($0) >= 80 { wide++; if (length($0) > 160) wide++ } END { print wide + 0 }')"
    t_contains "$(s_drawing | grep -a 'Reinstall / Update')" "Update to latest release, keep settings & repair units"
}

# A terminal a row too short for that gets the compact drawing
test_smallest_menu_is_drawn_compact_on_a_terminal_that_is_too_short() {
    fx_none
    s_term 24 80
    t_eq 18 "$(s_drawn_rows)"
    t_eq "$(_menu_rows compact 5 0 0 0)" "$(s_drawn_rows)" "the rows counted are the rows drawn"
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
    t_eq 23 "$(s_drawn_rows)"
    t_eq "$(_menu_rows compact 8 1 1 0)" "$(s_drawn_rows)" "the rows counted are the rows drawn"
    (($(s_widest_row) < 80)) || _t_die "a line is $(s_widest_row) columns wide and runs on"
    (($(wc -l < "$HOME/out") <= 24)) || _t_die "more than 24 lines were printed: $(wc -l < "$HOME/out")"
    local out title
    out="$(cat "$HOME/out")"
    t_contains "$out" "SEERR INSTALLER"
    t_contains "$out" "Problems found: open Status / Help"
    for title in "Install Seerr" "Reinstall / Update" "Configure Subpath Proxy" "Auto-Configure Apps Now" \
        "Status / Help" "Restore Backup" "Uninstall Seerr" "Exit" "Use Ombi Subpath Proxy" \
        "Auto-Configure Apps " "Subnet Everywhere" " s " "Media Server" " m " "Remove Seerr; choose what else goes"; do
        t_contains "$out" "$title"
    done
    [[ "$out" != *"Clean Start"* ]] || _t_die "the menu still lists Clean Start"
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
    # One action of the smallest menu is too wide for 80 columns: 25 rows and 1 more
    s_term 25 80
    t_eq 18 "$(s_drawn_rows)" "a row short"
    s_term 26 80
    t_eq 25 "$(s_drawn_rows)"
    (($(s_drawing | wc -l) + 1 + $(_menu_wrapped_rows 80 "Build latest release on standalone URL:port" \
        "Update to latest release, keep settings & repair units" "Check every part and explain any problem" \
        "Remove Seerr; choose what else goes" "Quit installer") == 26)) || _t_die "the full drawing is not 26 rows"
    s_term 25 100
    t_eq 25 "$(s_drawn_rows)" "wide enough for every action"
    t_eq "$(_menu_rows full 5 0 0 0)" "$(s_drawn_rows)" "the rows counted are the rows drawn"
    local out
    out="$(cat "$HOME/out")"
    t_contains "$out" "DISCLAIMER"
    t_contains "$out" "or [o] for HTTPS"
    t_contains "$out" "Update to latest release, keep settings & repair units"
    s_term 50 80
    t_eq 25 "$(s_drawn_rows)" "and no taller on a tall terminal"
}

test_largest_menu_is_drawn_as_it_is_on_a_tall_terminal() {
    s_largest_menu
    s_term 50 80
    t_eq 30 "$(s_drawn_rows)"
    t_eq "$(_menu_rows full 8 1 1 0)" "$(s_drawn_rows)" "the rows counted are the rows drawn"
    local out
    out="$(cat "$HOME/out")"
    t_contains "$out" "DISCLAIMER & OMBI NOTICE"
    t_contains "$out" "shows disabled in Swizzin panel"
    t_contains "$out" "Problems found: open Status / Help"
    t_contains "$out" "Update to latest release, keep settings & repair units"
    t_contains "$out" "Sync Radarr, Sonarr, Tautulli into settings.json"
}

# --- The option "Subnet Everywhere" ------------------------------------------

# Print the row of that option in the drawing the menu made last, and nothing when it has none
s_subnet_row() {
    local drawing
    drawing="$(< "$HOME/out")"
    drawing="${drawing%$'\033[J'*}"
    printf '%s' "${drawing##*$'\033[J'}" | grep -a 'Subnet Everywhere' || true
}

# The option is always there. Each mode has a tick of its own, as it does not mean the same in both:
# without the proxy, off is open to the web; behind it, off is 127.0.0.1.
test_s_toggles_the_subnet_option_in_both_modes() {
    fx_none
    _menu < <(printf '\n') > "$HOME/out"
    t_eq "0 0" "$USE_OMBI_PROXY $USE_SUBNET_ALL" "off until it is turned on"
    t_contains "$(s_subnet_row)" "[ ]"; t_contains "$(s_subnet_row)" "(open to the web)"; t_contains "$(s_subnet_row)" " s "
    _menu < <(printf 's\n') > "$HOME/out"
    t_eq "0 1 install" "$USE_OMBI_PROXY $USE_SUBNET_ALL $MENU_ACTION"
    t_contains "$(s_subnet_row)" "[x]"; t_contains "$(s_subnet_row)" "(subnet only)"
    _menu < <(printf 'o\n') > "$HOME/out"
    t_eq "1 0" "$USE_OMBI_PROXY $USE_SUBNET_ALL"
    t_contains "$(s_subnet_row)" "[ ]"; t_contains "$(s_subnet_row)" " OFF "; t_contains "$(s_subnet_row)" " s "
    t_contains "$(s_subnet_row)" "(behind the proxy too)"
    _menu < <(printf 'os\n') > "$HOME/out"
    t_eq "1 1" "$USE_OMBI_PROXY $USE_SUBNET_ALL"
    t_contains "$(s_subnet_row)" "[x]"; t_contains "$(s_subnet_row)" " ON "
    _menu < <(printf 'oS\n') > "$HOME/out"; t_eq "1" "$USE_SUBNET_ALL" "the capital"
    _menu < <(printf 'oss\n') > "$HOME/out"; t_eq "0" "$USE_SUBNET_ALL" "the same key again takes the tick away"
    # The highlight stays where it was, and so do the other options
    _menu < <(printf 'ojs\n') > "$HOME/out"
    t_eq "1 1 reinstall" "$USE_OMBI_PROXY $USE_SUBNET_ALL $MENU_ACTION"
    # A tick of one mode is not carried to the other, and is there again on the way back
    _menu < <(printf 'oso\n') > "$HOME/out"; t_eq "0 0" "$USE_OMBI_PROXY $USE_SUBNET_ALL"
    _menu < <(printf 'osoo\n') > "$HOME/out"; t_eq "1 1" "$USE_OMBI_PROXY $USE_SUBNET_ALL"
    _menu < <(printf 'so\n') > "$HOME/out"; t_eq "1 0" "$USE_OMBI_PROXY $USE_SUBNET_ALL"
}

# Without the proxy the menu opens with what the install in use does, whatever the ledger says of the
# option: one that only the subnet reaches is not opened to the web by an update nobody thought about
test_menu_opens_with_who_can_reach_a_standalone_install() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0
    _menu < <(printf 'q') > "$HOME/out"; t_eq "0 1" "$USE_OMBI_PROXY $USE_SUBNET_ALL"
    echo 'SUBNET_ALL=0' >> "$HOME/.config/seerr/install.conf"
    _menu < <(printf 'q') > "$HOME/out"; t_eq "0 1" "$USE_OMBI_PROXY $USE_SUBNET_ALL"
    _menu < <(printf 'oq') > "$HOME/out"; t_eq "1 0" "$USE_OMBI_PROXY $USE_SUBNET_ALL" "behind the proxy it is off as ever"
    _menu < <(printf 'sq') > "$HOME/out"; t_eq "0 0" "$USE_OMBI_PROXY $USE_SUBNET_ALL"
    fx_base; fake_unit seerr.service active enabled 4242 0; fake_proc_env 4242 PORT=2725
    _menu < <(printf 'q') > "$HOME/out"; t_eq "0 0" "$USE_OMBI_PROXY $USE_SUBNET_ALL" "the original script's install is open"
}

# Who can reach a standalone Seerr is said in the warning of the menu, in both drawings
test_the_menu_warns_that_a_standalone_seerr_is_open_to_the_web() {
    fx_none
    local size
    for size in 40 24; do
        s_term "$size" 80
        _menu < <(printf 'q') > "$HOME/out"
        t_contains "$(s_last_drawing)" "${C_RED}"; t_contains "$(s_last_drawing | t_shown)" "Open to the web"
        _menu < <(printf 'sq') > "$HOME/out"
        [[ "$(s_last_drawing | t_shown)" != *"pen to the web"* ]] || _t_die "said with the option on"
        t_contains "$(s_last_drawing | t_shown)" "SSH tunnel"
        # The full drawing lets an action run on, so its box and options are what has to fit
        (($(s_last_drawing | sed '/ACTIONS/,$d' | s_widest) < 80)) || _t_die "a line is too wide"
    done
}

# The menu opens with the option as the ledger records it, and off when it records nothing
test_menu_opens_with_the_subnet_option_as_recorded() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0
    local ledger="$HOME/.config/seerr/install.conf"
    _detect; t_eq "" "$LEDGER_SUBNET_ALL"; t_eq 0 "$(_subnet_option_in_use 1)" "a ledger written before the option"
    _menu < <(printf 'q') > "$HOME/out"; t_eq "1 0" "$USE_OMBI_PROXY $USE_SUBNET_ALL"; t_contains "$(s_subnet_row)" "[ ]"
    echo 'SUBNET_ALL=1' >> "$ledger"
    _detect; t_eq "1" "$LEDGER_SUBNET_ALL"; t_eq 1 "$(_subnet_option_in_use 1)"
    _menu < <(printf 'q') > "$HOME/out"; t_eq "1 1" "$USE_OMBI_PROXY $USE_SUBNET_ALL"; t_contains "$(s_subnet_row)" "[x]"
    _menu < <(printf 's\n') > "$HOME/out"; t_eq "0" "$USE_SUBNET_ALL" "turned off at the menu"
    sed -i 's/^SUBNET_ALL=1$/SUBNET_ALL=0/' "$ledger"
    _menu < <(printf 'q') > "$HOME/out"; t_eq "0" "$USE_SUBNET_ALL"
    sed -i 's/^SUBNET_ALL=0$/SUBNET_ALL=yes/' "$ledger"
    _menu < <(printf 'q') > "$HOME/out"; t_eq "0" "$USE_SUBNET_ALL" "only 1 turns it on"
    # What the ledger wrote is what the menu reads
    _save_ledger 1 12345 10.0.0.5 5054 "$OMBI_BASE_PATH" 0 "" 1
    _menu < <(printf 'q') > "$HOME/out"; t_eq "1" "$USE_SUBNET_ALL"; t_contains "$(s_subnet_row)" "[x]"
    _save_ledger 1 12345 127.0.0.1 5054 "$OMBI_BASE_PATH" 0 "" 0
    _menu < <(printf 'q') > "$HOME/out"; t_eq "0" "$USE_SUBNET_ALL"; t_contains "$(s_subnet_row)" "[ ]"
}

# What the menu is given when it comes back wins over what is recorded
test_menu_that_comes_back_is_given_the_subnet_option() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0
    _menu "" "" "" 1 < <(printf 'q') > "$HOME/out"; t_eq "1" "$USE_SUBNET_ALL"; t_contains "$(s_subnet_row)" "[x]"
    echo 'SUBNET_ALL=1' >> "$HOME/.config/seerr/install.conf"
    _menu "" "" "" 0 < <(printf 'q') > "$HOME/out"; t_eq "0" "$USE_SUBNET_ALL"; t_contains "$(s_subnet_row)" "[ ]"
    _menu 1 0 status < <(printf '\n') > "$HOME/out"; t_eq "1 status" "$USE_SUBNET_ALL $MENU_ACTION" "not given: as recorded"
}

# Status / Help brings the menu back with the option as it was left, turned on or turned off
test_status_returns_to_the_menu_with_the_subnet_option_as_it_was() {
    fx_none
    _menu_until_action < <(printf 'osjjj\nqk\n') > "$HOME/out"
    t_eq "1 1 proxy" "$USE_OMBI_PROXY $USE_SUBNET_ALL $MENU_ACTION" "one row up from Status / Help, both options still on"
    t_eq 1 "$(grep -c 'Seerr is not installed' "$HOME/out")"
    t_contains "$(s_subnet_row)" "[x]"
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; echo 'SUBNET_ALL=1' >> "$HOME/.config/seerr/install.conf"
    _action_status() { echo "STATUS PAGE"; }
    _menu_until_action < <(printf 'sjjj\nqk\n') > "$HOME/out"
    t_eq "1 0 proxy" "$USE_OMBI_PROXY $USE_SUBNET_ALL $MENU_ACTION" "recorded as on, turned off, and still off"
    t_eq 1 "$(grep -c 'STATUS PAGE' "$HOME/out")"; t_contains "$(s_subnet_row)" "[ ]"
}

# The smallest menu with the proxy on: 6 actions, and the row of the option
test_menu_with_the_proxy_on_fits_24_rows_of_80_columns() {
    fx_none
    s_term 24 80
    _menu < <(printf 'oq') > "$HOME/out"
    local drawing rows
    drawing="$(< "$HOME/out")"; drawing="${drawing%$'\033[J'*}"; drawing="${drawing##*$'\033[J'}"
    rows="$(($(printf '%s' "$drawing" | wc -l) + 1))"
    t_eq 19 "$rows"; t_eq "$(_menu_rows compact 6 0 0 0)" "$rows" "the rows counted are the rows drawn"
    (($(printf '%s' "$drawing" | s_widest) < 80)) || _t_die "a line is $(printf '%s' "$drawing" | s_widest) columns wide and runs on"
    t_contains "$drawing" "Subnet Everywhere"; t_contains "$drawing" "Subnet"; t_contains "$drawing" "installs Ombi if missing"
    # Ticked, it is no larger and no wider
    _menu < <(printf 'osq') > "$HOME/out"
    drawing="$(< "$HOME/out")"; drawing="${drawing%$'\033[J'*}"; drawing="${drawing##*$'\033[J'}"
    t_eq 19 "$(($(printf '%s' "$drawing" | wc -l) + 1))"
    (($(printf '%s' "$drawing" | s_widest) < 80)) || _t_die "ticked, a line is $(printf '%s' "$drawing" | s_widest) columns wide"
    # On a terminal with the rows for it the full drawing has one row more than without the option
    s_term 50 100
    _menu < <(printf 'oq') > "$HOME/out"
    drawing="$(< "$HOME/out")"; drawing="${drawing%$'\033[J'*}"; drawing="${drawing##*$'\033[J'}"
    rows="$(($(printf '%s' "$drawing" | wc -l) + 1))"
    t_eq 26 "$rows"; t_eq "$(_menu_rows full 6 0 0 0)" "$rows" "the rows counted are the rows drawn"
    t_contains "$drawing" "DISCLAIMER & OMBI NOTICE"; t_contains "$drawing" "Subnet Everywhere"
}

# The largest menu with every option ticked is as large and no wider
test_largest_menu_with_the_subnet_option_on_fits_24_rows_of_80_columns() {
    s_largest_menu; echo 'SUBNET_ALL=1' >> "$HOME/.config/seerr/install.conf"
    s_term 24 80
    t_eq 23 "$(s_drawn_rows)"
    (($(s_widest_row) < 80)) || _t_die "a line is $(s_widest_row) columns wide and runs on"
    (($(wc -l < "$HOME/out") <= 24)) || _t_die "more than 24 lines were printed: $(wc -l < "$HOME/out")"
    t_eq 3 "$(s_drawing | grep -ac '\[x\]')"; t_eq 3 "$(s_drawing | grep -ac ' ON ')"
    # The key bar names the key of every option, on one row: with all of them there is no room left
    # to say that a number jumps
    local bar; bar="$(s_drawing | tail -n 1)"
    for key in " o " " a " " s " " m " " Enter " " q "; do t_contains "$bar" "$key"; done
    [[ "$bar" != *Jump* ]] || _t_die "the key bar still says that a number jumps"
}

# Run a whole run as at a terminal with the menu as it is, in which "Configure Subpath Proxy" is a
# stand-in that writes down the option it was run with. What was printed is left in $HOME/out.
# stdin = the keys
s_run_with_the_menu() {
    eval "$(declare -f _main | sed 's/\[\[ ! -t 0 \]\]/! s_terminal/')"
    [[ "$(declare -f _main)" == *"! s_terminal"* ]] || _t_die "the run no longer asks for a terminal as it did"
    s_terminal() { return 0; }
    _preflight() { :; }
    _start_log() { :; }
    : > "$HOME/ran"
    ( trap _cleanup EXIT; _main ) > "$HOME/out" 2>&1
}

# The action is run with the option as the menu left it, and the menu that comes back after it
# shows the option as the ledger records it by then
test_the_menu_after_an_action_shows_the_subnet_option_as_recorded() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0
    # An action that records the option, as the three that apply it do
    _action_proxy() {
        echo "proxy $USE_SUBNET_ALL" >> "$HOME/ran"
        _save_ledger 1 12345 10.0.0.5 5054 "$OMBI_BASE_PATH" 0 "" "$USE_SUBNET_ALL"
    }
    s_run_with_the_menu < <(printf 'sjj\n q'); t_eq 0 "$?"
    t_eq "proxy 1" "$(cat "$HOME/ran")"
    t_eq 1 "$(grep -c '^SUBNET_ALL=1$' "$HOME/.config/seerr/install.conf")"
    t_contains "$(s_subnet_row)" "[x]"
    # Turned off again and applied: the menu comes back with it off
    s_run_with_the_menu < <(printf 'sjj\n q'); t_eq 0 "$?"
    t_eq "proxy 0" "$(cat "$HOME/ran")"; t_contains "$(s_subnet_row)" "[ ]"
    # An action that records nothing leaves the option as it was recorded, whatever the menu showed
    _action_proxy() { echo "proxy $USE_SUBNET_ALL" >> "$HOME/ran"; }
    s_run_with_the_menu < <(printf 'sjj\n q'); t_eq 0 "$?"
    t_eq "proxy 1" "$(cat "$HOME/ran")"; t_contains "$(s_subnet_row)" "[ ]"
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

# Status / Help changes nothing, so the run does not end after it: q brings the menu back, with the
# highlight still on Status / Help
test_status_returns_to_the_menu() {
    fx_none
    _menu_until_action < <(printf 'jj\nq\nqq') > "$HOME/out"
    t_eq "exit" "$MENU_ACTION"
    t_eq 2 "$(grep -c 'Seerr is not installed' "$HOME/out")" "Enter on the menu that came back ran it again"
    t_contains "$(declare -f _main)" "_menu_until_action"
}

# The menu that comes back has the options as they were set, not as they are installed
test_status_returns_to_the_menu_with_the_options_as_they_were() {
    fx_none
    _menu_until_action < <(printf 'ojjj\nqk\n') > "$HOME/out"
    t_eq "1 proxy" "$USE_OMBI_PROXY $MENU_ACTION" "one row up from Status / Help, the proxy still on"
    t_eq 1 "$(grep -c 'Seerr is not installed' "$HOME/out")"
}

# An arrow key scrolls the status page and does not bring the menu back. It is three bytes: the two
# after Esc must not reach the menu, where Esc alone quits.
test_an_arrow_key_on_the_status_page_does_not_bring_the_menu_back() {
    fx_none
    _menu_until_action < <(printf 'jj\n\033[A\033[Bqk\n') > "$HOME/out"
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

# --- The options of an uninstall ---------------------------------------------

# Show the options of an uninstall, all of them off, and press these keys. What was printed is left
# in $HOME/out.  $1 = the keys, as printf %b takes them  $2 = 1 with the menu's proxy option on
s_options() {
    # shellcheck disable=SC2034 # read by seerr.sh
    UNINSTALL_BACKUPS=0 UNINSTALL_LEFTOVERS=0 UNINSTALL_OMBI=0
    _uninstall_options "${2:-0}" < <(printf '%b' "$1") > "$HOME/out"
}

# Print the options as they are: Backups, Leftover files, Ombi
s_ticked() {
    printf '%s %s %s\n' "$UNINSTALL_BACKUPS" "$UNINSTALL_LEFTOVERS" "$UNINSTALL_OMBI"
}

# Print the drawing the options made last: what was printed between the key before it and the next
s_last_drawing() {
    local drawing
    drawing="$(< "$HOME/out")"
    [[ "$drawing" == *$'\033[J'* ]] || _t_die "the options did not end their drawing"
    drawing="${drawing%$'\033[J'*}"
    printf '%s' "${drawing##*$'\033[J'}"
}

test_each_key_ticks_its_option_of_the_uninstall() {
    fx_ours proxy
    s_options '\n'; t_eq 0 "$?"; t_eq "0 0 0" "$(s_ticked)" "every option is off until its key is pressed"
    s_options 'b\n'; t_eq 0 "$?"; t_eq "1 0 0" "$(s_ticked)"
    s_options 'l\n'; t_eq 0 "$?"; t_eq "0 1 0" "$(s_ticked)"
    s_options 'm\n'; t_eq 0 "$?"; t_eq "0 0 1" "$(s_ticked)"
    s_options 'BLM\n'; t_eq "1 1 1" "$(s_ticked)" "capitals"
    s_options 'blb\n'; t_eq "0 1 0" "$(s_ticked)" "the same key again takes the tick away"
    # Any other key does nothing, a number and a space among them
    s_options 'x1 jko\n'; t_eq 0 "$?"; t_eq "0 0 0" "$(s_ticked)"
    # The drawing shows what is ticked
    s_options 'l\n'
    t_contains "$(s_last_drawing | grep -a 'Leftover files')" "[x]"
    t_contains "$(s_last_drawing | grep -a 'Backups')" "[ ]"
    t_contains "$(s_last_drawing | grep -a 'Ombi  ')" "[ ]"
}

test_a_ticks_every_option_of_the_uninstall_that_is_shown_or_none() {
    fx_ours proxy
    s_options 'a\n'; t_eq 0 "$?"; t_eq "1 1 1" "$(s_ticked)"
    s_options 'aa\n'; t_eq "0 0 0" "$(s_ticked)"
    s_options 'A\n'; t_eq "1 1 1" "$(s_ticked)"
    s_options 'bla\n'; t_eq "1 1 1" "$(s_ticked)" "one was still off"
    s_options 'blma\n'; t_eq "0 0 0" "$(s_ticked)" "all were on"
}

# Ombi is offered with the menu's proxy option on, with Seerr installed behind the proxy, or with
# Ombi's lock file. Where it is not offered no key turns it on.
test_ombi_is_an_option_of_the_uninstall_only_where_it_can_be_there() {
    fx_none
    s_options 'ma\n'; t_eq 0 "$?"; t_eq "1 1 0" "$(s_ticked)"
    [[ "$(cat "$HOME/out")" != *"Ombi"* && "$(cat "$HOME/out")" != *"ombi"* ]] || _t_die "Ombi was offered"
    s_options 'aa\n'; t_eq "0 0 0" "$(s_ticked)" "all that are shown were on"
    s_options 'm\n' 1; t_eq "0 0 1" "$(s_ticked)" "the menu's proxy option"
    t_contains "$(cat "$HOME/out")" "(box remove ombi, ~/Apps/Ombi, ~/.config/ombi)"
    mkdir -p "$HOME/.install"; : > "$HOME/.install/.ombi.lock"
    s_options 'm\n'; t_eq "0 0 1" "$(s_ticked)" "Ombi's lock file"
    rm -f "$HOME/.install/.ombi.lock"
    s_options 'm\n'; t_eq "0 0 0" "$(s_ticked)"
    fx_ours proxy; rm -f "$HOME/.install/.ombi.lock"
    s_options 'm\n'; t_eq "0 0 1" "$(s_ticked)" "installed behind the proxy"
    fx_ours standalone
    s_options 'm\n'; t_eq "0 0 0" "$(s_ticked)" "installed without the proxy"
}

# q, Esc and input that ends (a dropped session) cancel: nothing is ticked
test_options_of_the_uninstall_are_cancelled_by_q_esc_and_closed_input() {
    fx_ours proxy
    local keys
    for keys in 'q' 'blmq' 'blmQ' 'blm\033' 'blm' ''; do
        s_options "$keys"; t_eq 1 "$?" "[$keys]"; t_eq "0 0 0" "$(s_ticked)" "[$keys]"
    done
    # Nor is what was ticked before the screen was shown changed
    UNINSTALL_BACKUPS=0 UNINSTALL_LEFTOVERS=1 UNINSTALL_OMBI=0
    _uninstall_options 0 < <(printf 'bq') > "$HOME/out"; t_eq 1 "$?"
    t_eq "0 1 0" "$(s_ticked)"
}

# An arrow key is three bytes, and with Ctrl or Shift six, the last of them a letter: none of the
# bytes after Esc is a key here, where Esc alone cancels and b, l, m and a tick
test_an_arrow_key_does_nothing_on_the_options_of_the_uninstall() {
    fx_ours proxy
    s_options '\033[A\033[B\033[C\033[D\n'; t_eq 0 "$?"; t_eq "0 0 0" "$(s_ticked)"
    s_options 'b\033[A\n'; t_eq 0 "$?"; t_eq "1 0 0" "$(s_ticked)"
    s_options '\033[1;5A\033[1;5B\033[1;2B\n'; t_eq 0 "$?"; t_eq "0 0 0" "$(s_ticked)" "Ctrl and Shift with an arrow"
    s_options '\033[3~\033[15~\033OP\n'; t_eq 0 "$?"; t_eq "0 0 0" "$(s_ticked)" "Delete, F5 and F1"
    s_options '\033[1;5Bl\n'; t_eq 0 "$?"; t_eq "0 1 0" "$(s_ticked)" "the key after it counts"
}

# The screen only draws and reads keys
test_options_of_the_uninstall_change_nothing() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0
    s_options 'blma\n'
    s_options 'blm\n'; t_eq "1 1 1" "$(s_ticked)"
    t_nofile "$BACKUP_ROOT"; t_file "$HOME/seerr/env.conf"; t_file "$HOME/.install/.ombi.lock"
    t_eq active "$(systemctl --user is-active seerr)"
    t_not_called '^(sudo|pkill|systemctl --user (stop|start|disable|restart)) '
}

test_options_of_the_uninstall_fit_24_rows_of_80_columns() {
    fx_ours proxy
    local n
    for n in 01 02 03 04 05 06 07 08 09 10 11 12; do
        mkdir -p "$BACKUP_ROOT/202601$n-000000-update"; printf 'KIND=full\n' > "$BACKUP_ROOT/202601$n-000000-update/manifest"
    done
    s_term 24 80
    s_options 'q'
    t_eq 21 "$(($(s_drawing | wc -l) + 1))" "with Ombi"
    (($(s_widest_row) < 80)) || _t_die "a line is $(s_widest_row) columns wide and runs on"
    local out
    out="$(s_drawing)"
    t_contains "$out" "UNINSTALL SEERR"; t_contains "$out" "$G_BULLET ~/seerr + ~/.config/seerr + systemd units + lock/runtime logs"
    t_contains "$out" "A backup of the settings and database is kept in"
    t_contains "$out" "unless Backups is ticked below."
    t_contains "$out" "(every backup in ~/.config/seerr-backups: 12 found)"
    t_contains "$out" "(older app folders, failed builds and the installer's logs)"
    t_contains "$out" "(box remove ombi, ~/Apps/Ombi, ~/.config/ombi)"
    t_contains "$out" " OFF "; t_contains "$out" " b "; t_contains "$out" " l "; t_contains "$out" " m "
    t_contains "$out" " a "; t_contains "$out" " Enter "; t_contains "$out" " q "
    [[ "$out" != *"[x]"* && "$out" != *" ON "* ]] || _t_die "an option was on as the screen opened"
    # With everything ticked it is no larger
    s_options 'a\n'
    t_eq 21 "$(($(s_last_drawing | wc -l) + 1))" "with everything ticked"
    (($(s_last_drawing | s_widest) < 80)) || _t_die "a line is $(s_last_drawing | s_widest) columns wide and runs on"
    t_eq 3 "$(s_last_drawing | grep -ac '\[x\]')"; t_eq 3 "$(s_last_drawing | grep -ac ' ON ')"
    # Without Ombi it is two rows less
    rm -rf "$BACKUP_ROOT" "$HOME/.install/.ombi.lock"; fx_ours standalone
    s_options 'q'
    t_eq 19 "$(($(s_drawing | wc -l) + 1))" "without Ombi"
    # The notice is a box of its own, with a blank row between it and the key bar
    t_contains "$(s_drawing | sed -e 's/\x1b\[[0-9;]*[mK]//g')" "  ${G_VT}  Nothing is removed yet: the next screen lists it all and asks first."$'\n'"  ${G_BL}$(_repeat_char "$G_HZ" 70)"$'\n\n'"   b  Backups"
    (($(s_widest_row) < 80)) || _t_die "a line is $(s_widest_row) columns wide and runs on"
    t_contains "$(s_drawing)" "(every backup in ~/.config/seerr-backups: none found)"
    # At a terminal of 80 columns the notice is one row in its box there too: 19 rows, and 21 with Ombi
    # shellcheck disable=SC2034 # read by seerr.sh
    STYLE_RICH=1
    s_options 'q'
    t_eq 19 "$(($(s_drawing | wc -l) + 1))" "at a terminal, without Ombi"
    t_contains "$(s_drawing | sed -e 's/\x1b\[[0-9;]*[mK]//g')" "  ${G_VT}  Nothing is removed yet: the next screen lists it all and asks first."$'\n'"  ${G_BL}$(_repeat_char "$G_HZ" 70)"$'\n'
    (($(s_widest_row) < 80)) || _t_die "a line is $(s_widest_row) columns wide and runs on"
    s_options 'a\n' 1
    t_eq 21 "$(($(s_last_drawing | wc -l) + 1))" "at a terminal, with Ombi and everything ticked"
    (($(s_last_drawing | s_widest) < 80)) || _t_die "a line is $(s_last_drawing | s_widest) columns wide and runs on"
}

# Run a whole run in which the menu gave Uninstall Seerr with its proxy option on, as at a terminal:
# only the test for one is replaced in _main, the rest of it runs as it is. The options and the
# uninstall are stand-ins that write down in $HOME/ran that they ran. What was printed is left in
# $HOME/out.  $1 = the status of the options  $2 = the status of the uninstall
s_run_uninstall() {
    eval "$(declare -f _main | sed 's/\[\[ ! -t 0 \]\]/! s_terminal/')"
    [[ "$(declare -f _main)" == *"! s_terminal"* ]] || _t_die "the run no longer asks for a terminal as it did"
    s_terminal() { return 0; }
    _preflight() { :; }
    # shellcheck disable=SC2034 # read by seerr.sh
    _menu_until_action() { USE_OMBI_PROXY=1 AUTO_CONFIG_APPS=0 MENU_ACTION=uninstall; }
    S_OPTIONS="$1" S_UNINSTALL="${2:-0}"
    _uninstall_options() { echo "options $*" >> "$HOME/ran"; return "$S_OPTIONS"; }
    _action_uninstall() { echo "uninstall" >> "$HOME/ran"; return "$S_UNINSTALL"; }
    : > "$HOME/ran"
    ( trap _cleanup EXIT; _main ) < /dev/null > "$HOME/out" 2>&1
}

# Run a whole run as at a terminal, in which the menu gives the actions named in S_MENU one after
# the other, and then Exit. Each time the menu is shown is written down in $HOME/ran, with what
# BACKUP_DIR holds then. What was printed is left in $HOME/out.  stdin = the keys
s_run_actions() {
    eval "$(declare -f _main | sed 's/\[\[ ! -t 0 \]\]/! s_terminal/')"
    [[ "$(declare -f _main)" == *"! s_terminal"* ]] || _t_die "the run no longer asks for a terminal as it did"
    s_terminal() { return 0; }
    _preflight() { :; }
    _start_log() { :; }
    S_MENUS=0
    # shellcheck disable=SC2034 # read by seerr.sh
    _menu_until_action() {
        S_MENUS=$((S_MENUS + 1)); echo "menu [$BACKUP_DIR]" >> "$HOME/ran"
        MENU_ACTION="${S_MENU[S_MENUS - 1]:-exit}"; USE_OMBI_PROXY=1 AUTO_CONFIG_APPS=0
    }
    : > "$HOME/ran"
    ( trap _cleanup EXIT; _main ) > "$HOME/out" 2>&1
}

# An action that ends well does not end the run: any key brings the menu back, and Exit ends it
test_an_action_returns_to_the_menu_when_it_is_done() {
    fx_none
    S_MENU=(restore proxy)
    _action_restore() { echo restore >> "$HOME/ran"; }
    _action_proxy() { echo proxy >> "$HOME/ran"; }
    s_run_actions < <(printf '\n\n'); t_eq 0 "$?"
    t_eq "menu [],restore,menu [],proxy,menu []" "$(paste -sd, "$HOME/ran")"
    t_eq 2 "$(grep -c 'Press Enter to return to the menu' "$HOME/out")"
    [[ "$(cat "$HOME/out")" != *"Bye"* ]] || _t_die "a farewell was printed as the run ended"
}

# Exit ends the run with nothing said: no farewell, and no row in its place
test_exit_ends_the_run_and_says_nothing() {
    fx_none
    S_MENU=()
    s_run_actions < /dev/null; t_eq 0 "$?"
    t_eq "menu []" "$(paste -sd, "$HOME/ran")"
    t_eq "1 1" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")"
    t_eq "x" "$(s_own_screen; printf x)" "what Exit printed on the terminal's own screen"
}

# The run ends as the menu leaves the terminal: the cursor shown again, and its own screen back with
# nothing printed on it
test_exit_leaves_the_terminal_as_the_menu_left_it() {
    fx_none
    eval "$(declare -f _main | sed 's/\[\[ ! -t 0 \]\]/! s_terminal/')"
    s_terminal() { return 0; }
    _preflight() { :; }
    s_term 24 80
    ( trap _cleanup EXIT; _main ) < <(printf 'q') > "$HOME/out" 2>&1; t_eq 0 "$?"
    [[ "$(cat "$HOME/out")" != *"Bye"* ]] || _t_die "a farewell was printed after the menu"
    t_called '^tput cnorm'
    t_eq "1 1" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")"
    t_eq "x" "$(s_own_screen; printf x)" "what the run printed on the terminal's own screen"
}

# What an action set, and the lock it held, end with it: the menu that follows starts as the first
# did, also after an action that did not let go of the lock itself
test_what_an_action_leaves_does_not_reach_the_menu_that_follows() {
    fx_none
    S_MENU=(restore)
    # shellcheck disable=SC2034 # read by seerr.sh
    _action_restore() {
        BACKUP_DIR="set by the action"; _action_lock
        [[ -f "$LOCK_FILE" ]] || echo "no lock" >> "$HOME/ran"
        echo "restore [$BACKUP_DIR]" >> "$HOME/ran"
    }
    s_run_actions < <(printf '\n'); t_eq 0 "$?"
    t_eq "menu [],restore [set by the action],menu []" "$(paste -sd, "$HOME/ran")"
    t_nofile "$LOCK_FILE"
}

# The row that asks for a key stands one blank row below what the action said last, a line or a box
test_the_row_that_asks_for_a_key_stands_one_blank_row_below_what_the_action_said() {
    fx_none
    S_MENU=(restore proxy)
    _action_restore() { _ok "Restored"; }
    _action_proxy() { _warn "Careful"; }
    s_run_actions < <(printf '\n\n'); t_eq 0 "$?"
    local out; out="$(sed -e 's/\x1b\[[0-9;]*[A-Za-z]//g' "$HOME/out")"
    t_contains "$out" "Restored"$'\n\n'"  Press Enter to return to the menu"
    t_contains "$out" "Careful"$'\n'"  ${G_BL}"
    t_eq 2 "$(grep -c 'Press Enter to return to the menu' <<< "$out")"
    # The screen of the second action, as the terminal shows it: between the erase it starts with and
    # the one the run ends with
    out="$(cat "$HOME/out")"; out="${out%$'\033[2J\033[H'*}"
    t_boxes_stand_alone "$(printf '%s' "${out##*$'\033[2J\033[H'}" | t_shown)"
}

# An action that failed has said why: the run ends there with its status, and what it held is let
# go of. So does one that was interrupted.
test_an_action_that_fails_ends_the_run() {
    fx_none
    S_MENU=(restore restore)
    _action_restore() { _action_lock; echo restore >> "$HOME/ran"; exit 1; }
    s_run_actions < <(printf '\n\n'); t_eq 1 "$?"
    t_eq "menu [],restore" "$(paste -sd, "$HOME/ran")" "the menu came back after an action that failed"
    [[ "$(cat "$HOME/out")" != *"Press any key"* ]] || _t_die "a key was asked for after an action that failed"
    t_nofile "$LOCK_FILE"
    _action_restore() { echo restore >> "$HOME/ran"; exit 130; }
    s_run_actions < <(printf '\n\n'); t_eq 130 "$?"
    t_eq "menu [],restore" "$(paste -sd, "$HOME/ran")" "the menu came back after an interrupt"
}

# Input that is closed after an action (a dropped session) ends the run
test_closed_input_after_an_action_ends_the_run() {
    fx_none
    S_MENU=(restore restore)
    _action_restore() { echo restore >> "$HOME/ran"; }
    s_run_actions < /dev/null; t_eq 0 "$?"
    t_eq "menu [],restore" "$(paste -sd, "$HOME/ran")"
}

# The run shows the options before the uninstall, and ends badly when the uninstall did
test_main_shows_the_options_before_it_uninstalls() {
    s_run_uninstall 0 0; t_eq 0 "$?"
    t_eq "options 1,uninstall" "$(paste -sd, "$HOME/ran")" "the options, with the menu's proxy option, then the uninstall"
    s_run_uninstall 0 1; t_eq 1 "$?" "the uninstall ended badly"
    t_eq "options 1,uninstall" "$(paste -sd, "$HOME/ran")"
    [[ "$(declare -f _main)" != *clean_start* ]] || _t_die "the run still names an action that is gone"
    [[ "$(declare -F _clean_start)" == "" ]] || _t_die "the function of that action is still there"
}

# A cancel at the options ends the run there: it says that nothing was removed, does not reach the
# uninstall, and has not failed
test_main_ends_at_cancelled_options_without_uninstalling() {
    s_run_uninstall 1; t_eq 0 "$?"
    t_eq "options 1" "$(paste -sd, "$HOME/ran")" "the uninstall ran after its options were cancelled"
    t_contains "$(cat "$HOME/out")" "Aborted. Nothing was removed."
}

# --- The alternate screen ----------------------------------------------------

# What switches a terminal to its alternate screen, and back to its own
S_ALT_ON=$'\033[?1049h' S_ALT_OFF=$'\033[?1049l'

# Print how often a text is in $HOME/out  $1 = the text
s_count() {
    grep -aoF -- "$1" "$HOME/out" | wc -l
}

# Print what of $HOME/out was printed on the terminal's own screen: all but what stands between a
# switch to the alternate screen and the switch back
s_own_screen() {
    local out rest
    out="$(cat "$HOME/out"; printf x)"; out="${out%x}"
    while [[ "$out" == *"$S_ALT_ON"* ]]; do
        printf '%s' "${out%%"$S_ALT_ON"*}"
        rest="${out#*"$S_ALT_ON"}"
        [[ "$rest" == *"$S_ALT_OFF"* ]] || _t_die "the alternate screen was not left"
        out="${rest#*"$S_ALT_OFF"}"
    done
    printf '%s' "$out"
}

# The menu is drawn on the alternate screen, as a pager draws: the terminal's own screen keeps what
# it showed, nothing of it is pushed into the scrollback, and not a row of the menu is printed on it.
# The row above the cursor there is what it was.
test_the_menu_is_drawn_on_the_alternate_screen() {
    fx_none
    local keys
    for keys in 'q' 'o\n' 'jj\n' '\033' ''; do
        GAP_OPEN=0
        _menu < <(printf '%b' "$keys") > "$HOME/out"
        t_eq "1 1" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")" "[$keys]"
        t_eq "x" "$(s_own_screen; printf x)" "[$keys] what was printed on the terminal's own screen"
        t_eq 0 "$GAP_OPEN" "[$keys] the row above was not blank, and is not now"
    done
    # A terminal without an alternate screen ignores the switch: there the erase on the way in gives
    # the menu the screen, and the erase on the way out lets what follows start at its top
    t_contains "$(cat "$HOME/out")" "$S_ALT_ON"$'\033[2J\033[H'
    t_contains "$(cat "$HOME/out")" $'\033[2J\033[H'"$S_ALT_OFF"
    t_called '^tput civis'; t_called '^tput cnorm'
    GAP_OPEN=1
    _menu < <(printf 'q') > "$HOME/out"
    t_eq 1 "$GAP_OPEN" "the row above was blank, and still is"
}

test_the_options_of_an_uninstall_are_drawn_on_the_alternate_screen() {
    fx_ours proxy
    local keys
    for keys in '\n' 'bl\n' 'q' '\033' ''; do
        GAP_OPEN=0
        s_options "$keys"
        t_eq "1 1" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")" "[$keys]"
        t_eq "x" "$(s_own_screen; printf x)" "[$keys] what was printed on the terminal's own screen"
        t_eq 0 "$GAP_OPEN" "[$keys] the row above was not blank, and is not now"
    done
    t_contains "$(cat "$HOME/out")" "$S_ALT_ON"$'\033[2J\033[H'
    t_contains "$(cat "$HOME/out")" $'\033[2J\033[H'"$S_ALT_OFF"
    t_called '^tput civis'; t_called '^tput cnorm'
    GAP_OPEN=1
    s_options 'q'
    t_eq 1 "$GAP_OPEN" "the row above was blank, and still is"
}

# --- The status page ----------------------------------------------------------

# A status page of so many rows, each "status row N."  $1 = how many
s_long_status() {
    S_STATUS_ROWS="$1"
    _action_status() {
        local i
        for ((i = 1; i <= S_STATUS_ROWS; i++)); do echo "status row $i."; done
    }
}

# Show the status page, press these keys, and print the first and the last row of the status that
# the drawing made last shows, as 1-22. What was printed is left in $HOME/out.
# $1 = the keys, as printf %b takes them
s_page_shows() {
    _status_page < <(printf '%b' "$1") > "$HOME/out"
    s_last_drawing | grep -ao 'status row [0-9]*' | grep -o '[0-9]*$' | sed -n '1p;$p' | paste -sd-
}

# Status / Help is shown on the alternate screen, as the menu is: not a row of it is printed on the
# terminal's own screen, so that none is left there when the run ends. The menu, the page and the
# menu that comes back are one stay on the alternate screen.
test_the_status_page_is_shown_on_the_alternate_screen() {
    fx_none
    GAP_OPEN=0
    _menu_until_action < <(printf 'jj\nq\nqq') > "$HOME/out"
    t_eq "exit" "$MENU_ACTION"
    t_eq "1 1" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")" "one stay for the menu, the page and the menu after it"
    t_eq "x" "$(s_own_screen; printf x)" "what was printed on the terminal's own screen"
    t_eq 2 "$(grep -c 'Seerr is not installed' "$HOME/out")"
    t_eq 0 "$GAP_OPEN" "the row above was not blank, and is not now"
    [[ "$(cat "$HOME/out")" != *"Press any key"* ]] || _t_die "the page still asks for any key"
    # The checks can take seconds: the page says so before it runs them
    _status_page < <(printf 'q') > "$HOME/out"
    t_contains "$(cat "$HOME/out")" "Checking every part"
}

# Enter, q and Esc bring the menu back. No other key does, so that a key pressed by mistake, or a
# mouse wheel, cannot: the page stays until one of the three. Input that ends there ends the run.
test_only_enter_q_and_esc_leave_the_status_page() {
    fx_none; s_long_status 3
    local key
    for key in '\n' 'q' 'Q' '\033'; do
        _status_page < <(printf '%b' "x1 o\033[C$key") > "$HOME/out"; t_eq 0 "$?" "[$key]"
    done
    _status_page < <(printf 'x1 o') > "$HOME/out"; t_eq 1 "$?" "the input ended"
    _menu_until_action < <(printf 'jj\nxyz') > "$HOME/out"
    t_eq "exit" "$MENU_ACTION" "the input ended on the page"
}

# A page taller than the terminal is scrolled with the arrow keys, which is also what a mouse wheel
# sends on the alternate screen, by the page with Space and b or Page Down and Page Up, and to
# either end with g and G or Home and End. It stops at both ends.
test_the_status_page_scrolls_where_the_terminal_is_too_short_for_it() {
    fx_none; s_long_status 60; s_term 24 80
    t_eq "1-22" "$(s_page_shows 'q')" "22 rows of the page, a blank row and the key bar"
    t_contains "$(s_last_drawing | tail -n 1)" "1-22 of 60"
    t_contains "$(s_last_drawing | tail -n 1)" "Scroll"
    (($(s_last_drawing | tail -n 1 | s_widest) < 80)) || _t_die "the key bar runs on"
    t_eq "2-23" "$(s_page_shows '\033[Bq')"; t_eq "2-23" "$(s_page_shows 'jq')"; t_eq "2-23" "$(s_page_shows '\033OBq')"
    t_eq 24 "$(($(s_last_drawing | wc -l) + 1))" "the rows of a drawing"
    t_eq "2-23" "$(s_page_shows 'jj\033[Aq')"; t_eq "2-23" "$(s_page_shows 'jjkq')"
    t_eq "23-44" "$(s_page_shows ' q')"; t_eq "23-44" "$(s_page_shows '\033[6~q')"
    t_eq "1-22" "$(s_page_shows ' \033[5~q')"; t_eq "2-23" "$(s_page_shows 'j bq')"
    t_eq "1-22" "$(s_page_shows 'jbq')" "a page up stops at the top"
    t_eq "39-60" "$(s_page_shows 'Gq')"; t_eq "39-60" "$(s_page_shows '\033[Fq')"; t_eq "39-60" "$(s_page_shows '   q')"
    t_contains "$(s_last_drawing | tail -n 1)" "39-60 of 60"
    t_eq "1-22" "$(s_page_shows 'Ggq')"; t_eq "1-22" "$(s_page_shows 'G\033[Hq')"
    t_eq "38-59" "$(s_page_shows 'Gjjkq')" "a row down stops at the end"
    # A page that fits is drawn once, and offers no scrolling
    s_long_status 5
    t_eq "1-5" "$(s_page_shows 'jjG kq')"
    t_eq 1 "$(s_count $'\033[J')" "drawings"
    [[ "$(s_last_drawing | tail -n 1)" != *Scroll* ]] || _t_die "a page that fits offers scrolling"
}

# Print the drawing of a page that was made last, without what was printed before it
s_frame() {
    local drawing
    drawing="$(s_last_drawing; printf x)"
    drawing="${drawing%x}"
    printf '%s' "${drawing##*$'\033[H'}"
}

# A row wider than the terminal takes as many rows as it runs on into, so that all of it can be
# read, and is counted as that many
test_a_row_of_a_page_that_is_too_wide_is_folded() {
    fx_none; s_term 24 20
    _action_status() { echo "short"; printf '%bABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789%b\n' "$C_GREEN" "$C_RESET"; echo "end"; }
    _status_page < <(printf 'q') > "$HOME/out"
    local shown; shown="$(s_frame | sed -e 's/\x1b\[[?0-9;]*[A-Za-z]//g')"
    t_eq "short|ABCDEFGHIJKLMNOPQRST|UVWXYZabcdefghijklmn|opqrstuvwxyz01234567|89|end" "$(head -n 6 <<< "$shown" | paste -sd'|')"
    # The colour the row was cut in is carried into each of its rows
    t_eq 4 "$(s_frame | grep -acF -- "$C_GREEN")"
    # shellcheck disable=SC2034 # read by seerr.sh
    PAGE_ROWS=("0123456789" "" "abc"); _page_fold 4
    t_eq "0123|4567|89||abc" "$(printf '%s\n' "${PAGE_FOLDED[@]}" | paste -sd'|')"
}

# A terminal that changes its size under the page: the next key draws the page for the new size. A
# terminal of very few rows gets no more rows than it has.
test_a_page_follows_the_size_of_the_terminal() {
    fx_none; s_long_status 60
    echo 40 > "$HOME/rows"
    tput() { case "${1:-}" in lines) cat "$HOME/rows" ;; cols) echo 80 ;; esac; }
    local me="$BASHPID"
    _status_page < <(command sleep 0.3; echo 10 > "$HOME/rows"; kill -WINCH "$me"; command sleep 0.3; printf 'jq') > "$HOME/out"
    t_eq "2-9" "$(s_last_drawing | grep -ao 'status row [0-9]*' | grep -o '[0-9]*$' | sed -n '1p;$p' | paste -sd-)"
    t_eq 10 "$(($(s_last_drawing | wc -l) + 1))" "the rows of a drawing after the terminal shrank"
    local rows
    for rows in 3 2; do
        s_term "$rows" 80
        _status_page < <(printf 'q') > "$HOME/out"
        t_eq "$rows" "$(($(s_frame | wc -l) + 1))" "the rows of a drawing on a terminal of $rows"
    done
}

# What an action that is done has said and that is taller than the terminal is shown by the pager,
# at its end: the alternate screen has no scrollback to find its top in. What fits is left as it is.
test_what_a_finished_action_said_is_paged_where_it_is_too_tall() {
    fx_none; s_term 24 80
    S_MENU=(restore)
    _action_restore() { local i; for ((i = 1; i <= 60; i++)); do echo "status row $i."; done; }
    s_run_recorded < <(printf 'k \033[B\n'); t_eq 0 "$?"
    [[ "$(cat "$HOME/out")" != *"Press Enter to return"* ]] || _t_die "the row that asks for Enter was printed under a page"
    t_contains "$(cat "$HOME/out")" "Back to the menu"
    # Its last screenful first, then a row up, a screenful down (the end again), a row down
    t_eq "39-60" "$(s_last_drawing | grep -ao 'status row [0-9]*' | grep -o '[0-9]*$' | sed -n '1p;$p' | paste -sd-)"
    t_eq 3 "$(s_count $'\033[J')" "drawings: the end, a row up, the end"
    t_eq "x" "$(s_own_screen; printf x)"; t_eq "" "$(find "$HOME/.logs" -name 'seerr-screen.*')"
    t_eq "menu [],menu []" "$(paste -sd, "$HOME/ran")"
    # What fits: no page
    _action_restore() { echo "one row"; }
    s_run_recorded < <(printf 'k \n'); t_eq 0 "$?"
    t_eq "0 1" "$(s_count $'\033[J') $(s_count 'Press Enter to return to the menu')"
    # The input ends on the page: the run ends
    _action_restore() { local i; for ((i = 1; i <= 60; i++)); do echo "status row $i."; done; }
    S_MENU=(restore restore)
    s_run_recorded < <(printf 'k'); t_eq 0 "$?"
    t_eq "menu []" "$(paste -sd, "$HOME/ran")"
}

# A mouse wheel sends arrow keys by the hundred. The page is drawn only when it moves, so that the
# keys are worked off at once and it stands still as soon as the wheel does.
test_a_flood_of_arrow_keys_draws_the_status_page_no_more_often_than_it_moves() {
    fx_none; s_long_status 60; s_term 24 80
    local flood
    flood="$(printf '\033[B%.0s' {1..300})"
    t_eq "39-60" "$(s_page_shows "${flood}q")"
    t_eq 39 "$(s_count $'\033[J')" "drawn once, and once for each of the 38 rows down"
    flood="$(printf '\033[A%.0s' {1..300})"
    t_eq "1-22" "$(s_page_shows "${flood}q")"
    t_eq 1 "$(s_count $'\033[J')" "at the top already: drawn once"
}

# A screen shown from inside another stays on the alternate screen until the outer one is left, and a
# run that ends inside both leaves it once
test_a_screen_inside_a_screen_leaves_the_alternate_screen_once() {
    fx_none
    { _screen_enter; _screen_enter; _screen_leave; } > "$HOME/out"
    t_eq "1 0" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")" "the inner one is left"
    _screen_leave >> "$HOME/out"
    t_eq "1 1" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")" "the outer one is left"
    _screen_leave >> "$HOME/out"
    t_eq "1 1" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")" "left already"
    ( trap _cleanup EXIT; _screen_enter; _screen_enter; printf 'drawn'; exit 130 ) > "$HOME/out" 2>&1; t_eq 130 "$?"
    t_eq "1 1" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")"
    t_eq "x" "$(s_own_screen; printf x)"
}

# --- Keys ----------------------------------------------------------------------

# Read every key of what is given and print their names, each in brackets
# $1 = the keys, as printf %b takes them
s_keys() {
    local names=""
    while _read_key; do names+="[$KEY]"; done < <(printf '%b' "$1")
    printf '%s\n' "$names"
}

# A key that sends several bytes is read whole and given a name. One the script has no use for is
# read whole all the same and has no name, so that none of its bytes is taken for a key.
test_a_key_is_read_whole_and_named() {
    t_eq "[a][Q][5][ ]" "$(s_keys 'aQ5 ')"
    t_eq "[enter][esc]" "$(s_keys '\n\033')"
    t_eq "[up][down][up][down]" "$(s_keys '\033[A\033[B\033OA\033OB')" "in either mode of the cursor keys"
    t_eq "[up][down]" "$(s_keys '\033[1;5A\033[1;2B')" "with Ctrl or Shift"
    t_eq "[pgup][pgdn][home][end][home][end][home][end]" "$(s_keys '\033[5~\033[6~\033[H\033[F\033[1~\033[4~\033OH\033OF')"
    # Delete, F5, F1, the arrow right, a mouse wheel reported in either form, Alt with a letter
    t_eq "[][][][][][][][x]" "$(s_keys '\033[3~\033[15~\033OP\033[C\033[<64;10;5M\033[M`!!\033zx')"
    _read_key < /dev/null; t_eq 1 "$?" "the input ended"
    # Alt held with a cursor key, as PuTTY sends it: the key, and no letter of it
    t_eq "[down][up][up][x]" "$(s_keys '\033\033[B\033\033[A\033\033OAx')"
    t_eq "[esc]" "$(s_keys '\033\033')"
    # A key with bytes before the one that ends it, and one longer than any terminal sends: read
    # to their end, and the key after them is the next key
    t_eq "[][x]" "$(s_keys '\033[1 qx')"
    t_eq "[][x]" "$(s_keys "\\033[$(printf '1;%.0s' {1..60})Ax")"
    # A mouse report of the older form whose last byte is the start of a character that the key
    # after it does not finish, where characters are more than one byte
    t_eq "[][x]" "$(LC_ALL=C.UTF-8; s_keys '\033[M !\0303x')"
    t_eq "[][x]" "$(s_keys '\033[M \0377\0377x')"
}

# What is thrown away is bounded: input that never pauses does not hold a screen up for ever
test_what_is_thrown_away_before_a_screen_is_bounded() {
    _keys_from_terminal() { return 0; }
    t_eq 11808 "$({ _discard_typed; wc -c; } < <(head -c 20000 /dev/zero | tr '\0' 'x'))"
}

# Only Enter, q and Esc bring the menu back after an action: the arrow keys a mouse wheel sends, and
# any other key, leave what the action said on the screen
test_only_enter_q_and_esc_bring_the_menu_back_after_an_action() {
    fx_none
    local key
    for key in '\n' 'q' 'Q' '\033'; do
        _wait_for_key < <(printf '%b' " x\033[A\033[B5$key") > "$HOME/out"; t_eq 0 "$?" "[$key]"
    done
    _wait_for_key < <(printf ' x\033[A') > "$HOME/out"; t_eq 1 "$?" "the input ended"
}

# The highlight stops at the first and at the last action. A mouse wheel then runs it to one end,
# where it stays, and a held key does not carry it round to Exit.
test_the_highlight_of_the_menu_stops_at_both_ends() {
    fx_none
    _menu < <(printf 'k\n') > "$HOME/out"; t_eq "install" "$MENU_ACTION"
    _menu < <(printf '\033[A\033[A\n') > "$HOME/out"; t_eq "install" "$MENU_ACTION"
    _menu < <(printf 'jjjjjjjjjjjj\n') > "$HOME/out"; t_eq "exit" "$MENU_ACTION"
    _menu < <(printf 'jjjjjjjjjjjjk\n') > "$HOME/out"; t_eq "uninstall" "$MENU_ACTION"
    _menu < <(printf '\033[B\033[B\033[B\033[B\033[B\033[B\033[B\033[B\033[A\n') > "$HOME/out"; t_eq "uninstall" "$MENU_ACTION"
}

# A mouse wheel sends arrow keys by the hundred. The menu is drawn only when it changes, so that the
# keys are worked off at once: a key pressed after the wheel acts on what the menu shows.
test_a_flood_of_arrow_keys_draws_the_menu_no_more_often_than_it_changes() {
    fx_none
    local flood
    flood="$(printf '\033[B%.0s' {1..300})"
    _menu < <(printf '%s\n' "$flood") > "$HOME/out"
    t_eq "exit" "$MENU_ACTION"
    t_eq 5 "$(s_count $'\033[J')" "five actions: drawn once, and once for each of the four rows down"
    # A key that changes nothing draws nothing
    _menu < <(printf 'xk \033[C1\n') > "$HOME/out"
    t_eq "install" "$MENU_ACTION"; t_eq 1 "$(s_count $'\033[J')" "drawings"
    s_options 'x1 jko\033[A\n'; t_eq 1 "$(s_count $'\033[J')" "drawings of the options"
    s_options 'bx\n'; t_eq 2 "$(s_count $'\033[J')" "drawings of the options"
}

# Every byte of a key that sends several belongs to that key: none of them is a key of the menu
test_the_bytes_of_a_long_key_are_not_keys_of_the_menu() {
    fx_none
    _menu < <(printf '\033[1;3B\n') > "$HOME/out"
    t_eq "reinstall" "$MENU_ACTION" "Alt with the arrow down is one row down: its 3 does not jump to the third"
    _menu < <(printf '\033[3~\033[15~\033[<64;10;5M\n') > "$HOME/out"
    t_eq "install" "$MENU_ACTION" "Delete, F5 and a mouse wheel report"
}

# What was typed before a screen asked for a key does not answer it: keys pressed while an action
# ran, or the hundreds a mouse wheel left behind, are thrown away as each screen is shown. Only at a
# terminal: keys that are fed in by a script are all read.
test_what_was_typed_before_a_screen_asked_is_thrown_away() {
    fx_none
    local rest="unset"
    { _discard_typed; IFS= read -r rest; } < <(printf 'abc\n')
    t_eq "abc" "$rest" "not at a terminal: kept"
    _keys_from_terminal() { return 0; }
    { _discard_typed; IFS= read -rn1 rest; t_eq 1 "$?" "something was left to read"; } < <(printf 'ab\033[B\n\ncd')
    # Each screen that reads a key, and each question
    _menu < <(printf 'jj\n') > "$HOME/out"; t_eq "exit" "$MENU_ACTION" "the menu"
    s_options 'bl\n'; t_eq 1 "$?" "the options of an uninstall"
    _wait_for_key < <(printf '\n') > "$HOME/out"; t_eq 1 "$?" "the row that asks for a key"
    s_long_status 3
    _status_page < <(printf 'q') > "$HOME/out"; t_eq 1 "$?" "the status page"
    _read_answer < <(printf 'y\n') > "$HOME/out"; t_eq 1 "$?" "a question"
    # shellcheck disable=SC2153 # set by _read_answer
    t_eq "" "$ANSWER"
}

# An action is shown on the alternate screen, as the menu is: on a screen of its own that starts
# empty, one blank row above what it says. Nothing of an action that ended well is printed on the
# terminal's own screen, and the whole run is one stay on the alternate screen.
test_an_action_is_shown_on_the_alternate_screen() {
    fx_none
    _action_install() { _ok "Done"; }
    _action_update() { _ok "Done"; }
    _action_proxy() { _ok "Done"; }
    _action_auto_config() { _ok "Done"; }
    _action_restore() { _ok "Done"; }
    _action_uninstall() { _ok "Done"; }
    _uninstall_options() { return 0; }
    local action
    for action in install reinstall proxy auto_config restore uninstall; do
        S_MENU=("$action")
        s_run_actions < <(printf '\n'); t_eq 0 "$?" "$action"
        t_eq "1 1" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")" "$action"
        t_eq "x" "$(s_own_screen; printf x)" "$action: what was printed on the terminal's own screen"
        t_contains "$(cat "$HOME/out")" $'\033[2J\033[H\033[K\n'"  ${C_GREEN}${G_DIAMOND}"
        t_eq $'\n'"  ${G_DIAMOND}  Done"$'\n\n'"  Press Enter to return to the menu" \
            "$(sed -e 's/\x1b\[[?0-9;]*[A-Za-z]//g' "$HOME/out")" "$action"
        # The cursor is shown while an action runs: its questions are answered there
        t_called '^tput cnorm'
    done
    # An uninstall that is cancelled at its options says so in the same place
    _uninstall_options() { return 1; }
    S_MENU=(uninstall)
    s_run_actions < <(printf '\n'); t_eq 0 "$?"
    t_eq $'\n'"     Aborted. Nothing was removed."$'\n\n'"  Press Enter to return to the menu" \
        "$(sed -e 's/\x1b\[[?0-9;]*[A-Za-z]//g' "$HOME/out")"
    t_eq "x" "$(s_own_screen; printf x)"
}

# A whole run with the menu and the options as they are: Uninstall Seerr, cancelled at its options,
# any key, Exit. It is one stay on the alternate screen, and leaves nothing on the terminal's own.
test_a_whole_run_is_one_stay_on_the_alternate_screen() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0
    _action_uninstall() { echo uninstall >> "$HOME/ran"; }
    s_run_with_the_menu < <(printf 'jjjjjjjjjk\nq\nq'); t_eq 0 "$?"
    t_eq "" "$(cat "$HOME/ran")" "the uninstall ran after its options were cancelled"
    t_eq "1 1" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")" "the menu, the options, what was said, the menu"
    t_contains "$(cat "$HOME/out")" "Aborted. Nothing was removed."
    t_eq "x" "$(s_own_screen; printf x)" "what was printed on the terminal's own screen"
}

# --- What an action that ended badly leaves in the terminal ------------------

# Run a whole run as at a terminal whose screen is one too, so that what an action prints is
# recorded: s_run_actions with that said.  stdin = the keys
s_run_recorded() {
    _screen_is_terminal() { return 0; }
    s_run_actions
}

# An action that fails or is interrupted ends the run, and what it had on its screen is then printed
# on the terminal's own, where it stays: the alternate screen takes it along when it is left. All of
# it, as an error can point at what was said before it.
test_what_a_failed_action_said_is_left_in_the_terminal() {
    fx_none
    S_MENU=(restore)
    _action_restore() { _ok "Step one"; _fail "It broke"; }
    s_run_recorded < <(printf '\n'); t_eq 1 "$?"
    t_eq "1 1" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")" "the process of the action does not switch screens"
    local own; own="$(s_own_screen | t_shown)"
    t_contains "$own" $'\n'"  ${G_DIAMOND}  Step one"$'\n'; t_contains "$own" "ERROR"; t_contains "$own" "It broke"
    t_boxes_stand_alone "$own"
    t_eq 2 "$(grep -c 'Step one' "$HOME/out")" "shown as it happened, and left in the terminal"
    t_eq "" "$(find "$HOME/.logs" -name 'seerr-screen.*')" "the record is removed"
    # One that ends badly without an error box: a warning, and status 1
    S_MENU=(proxy)
    _action_proxy() { _info "The checks, listed"; _warn "What is wrong is listed above."; return 1; }
    s_run_recorded < <(printf '\n'); t_eq 1 "$?"
    own="$(s_own_screen | t_shown)"
    t_contains "$own" "The checks, listed"; t_contains "$own" "What is wrong is listed above."
    # One that is interrupted, with what it says as it ends
    S_MENU=(restore)
    # shellcheck disable=SC2034 # read by seerr.sh
    _action_restore() { _ok "Halfway"; UNINSTALL_OMBI_GONE=1; exit 130; }
    s_run_recorded < <(printf '\n'); t_eq 130 "$?"
    own="$(s_own_screen | t_shown)"
    t_contains "$own" "Halfway"; t_contains "$own" "The uninstall was interrupted"
    # One that is interrupted at a question: the row of the question is ended, so that the prompt of
    # the user's shell starts on a row of its own
    _action_restore() { printf '  Sure? [y/N]: '; exit 130; }
    s_run_recorded < <(printf '\n'); t_eq 130 "$?"
    t_eq "  Sure? [y/N]: "$'\n'"x" "$(s_own_screen | t_shown | tail -n 1; printf x)"
    t_eq "" "$(find "$HOME/.logs" -name 'seerr-screen.*')" "the record is removed"
}

# What an action that ended well said is not left in the terminal, and its record is removed
test_what_an_action_that_ended_well_said_is_not_left_in_the_terminal() {
    fx_none
    S_MENU=(restore proxy)
    _action_restore() { _ok "Restored"; }
    _action_proxy() { _warn "Careful"; }
    s_run_recorded < <(printf '\n\n'); t_eq 0 "$?"
    t_eq "x" "$(s_own_screen; printf x)"
    t_eq 1 "$(grep -c 'Restored' "$HOME/out")"
    t_eq "" "$(find "$HOME/.logs" -name 'seerr-screen.*')" "the records are removed"
    t_eq "menu [],menu [],menu []" "$(paste -sd, "$HOME/ran")"
}

# What is recorded goes through a pipe. The action must not notice: what it prints is styled as at
# a terminal, and the host's box command, which may ask or draw, still has the terminal itself as
# its output, so that nothing of it is in the record.
test_an_action_that_is_recorded_runs_as_at_a_terminal() {
    fx_none
    S_MENU=(restore)
    sudo() { _t_record "sudo $*"; echo "BOX SAYS"; }
    _action_restore() {
        if _style_rich 1; then echo "STYLED"; else echo "PLAIN"; fi
        _host_box install ombi
        exit 1
    }
    s_run_recorded < <(printf '\n'); t_eq 1 "$?"
    t_called '^sudo box install ombi$'
    t_contains "$(s_own_screen)" "STYLED"
    t_eq 1 "$(grep -c 'BOX SAYS' "$HOME/out")" "what box said was shown once"
    [[ "$(s_own_screen)" != *"BOX SAYS"* ]] || _t_die "what box said is in the record"
    # Not at a terminal nothing is recorded, and the action is run as it always was
    _screen_is_terminal() { return 1; }
    s_run_actions < <(printf '\n'); t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "PLAIN"; t_eq 1 "$(grep -c 'BOX SAYS' "$HOME/out")"
    t_eq "" "$(find "$HOME/.logs" -name 'seerr-screen.*')"
}

# Without a record the host's box command is run as it was, with what it prints and what it says of
# an error where the caller's go. With one, output that the caller sent elsewhere stays there.
test_the_box_command_of_the_host_is_run_with_its_output_as_it_was() {
    fx_none
    sudo() { _t_record "sudo $*"; echo "said"; echo "an error" >&2; return 3; }
    _host_box stop ombi > "$HOME/out" 2> "$HOME/err"; t_eq 3 "$?"
    t_called '^sudo box stop ombi$'
    t_eq "said|an error" "$(cat "$HOME/out")|$(cat "$HOME/err")"
    S_MENU=(restore)
    _action_restore() { _host_box stop ombi 2> "$HOME/err" | sed 's/^/kept: /'; echo "status ${PIPESTATUS[0]}"; exit 1; }
    s_run_recorded < <(printf '\n'); t_eq 1 "$?"
    t_contains "$(s_own_screen)" "kept: said"; t_contains "$(s_own_screen)" "status 3"
    t_eq "an error" "$(cat "$HOME/err")"
}

# box ended with an error. What it said is on the alternate screen alone, which the action may leave
# with its next step: so the user is asked to read it first, on the terminal itself. Not where the
# caller did not want box's errors, nor where nothing may be asked.
test_what_box_said_of_an_error_is_held_on_the_screen_until_it_was_read() {
    fx_none
    S_MENU=(restore)
    sudo() { _t_record "sudo $*"; echo "nginx: the test failed" >&2; return 3; }
    _can_ask() { return 0; }
    _action_restore() { _host_box install ombi || _fail "'box install ombi' failed"; }
    s_run_recorded < <(printf 'x \n'); t_eq 1 "$?"
    local out; out="$(cat "$HOME/out")"
    t_eq 1 "$(s_count 'read it, then press Enter to go on')"
    [[ "${out#*nginx: the test failed}" == *"read it, then press Enter"*"ERROR"* ]] || _t_die "asked before box spoke, or after the error"
    [[ "$(s_own_screen)" != *"press Enter to go on"* ]] || _t_die "the row that asked is in the record"
    t_contains "$(s_own_screen)" "'box install ombi' failed"
    _action_restore() { _host_box stop ombi 2> /dev/null || true; ROLLBACK_INTERACTIVE=0 _host_box start ombi || true; exit 1; }
    s_run_recorded < /dev/null; t_eq 1 "$?"
    t_eq 0 "$(s_count 'press Enter to go on')"
    _can_ask() { return 1; }
    _action_restore() { _host_box install ombi || exit 1; }
    s_run_recorded < /dev/null; t_eq 1 "$?"
    t_eq 0 "$(s_count 'press Enter to go on')"
}

# The terminal shows an answer as it is typed, and the Enter ends the row of its question. Neither
# comes through the pipe, so both are written to the record: what follows the question there stands
# under it, as it did on the screen.
test_an_answer_that_was_typed_is_in_the_record() {
    fx_none
    SCREEN_RECORD="$HOME/record"; : > "$SCREEN_RECORD"
    _read_answer <<< "yes" > "$HOME/out"; t_eq 0 "$?"
    t_eq "yes|" "$ANSWER|$(cat "$SCREEN_RECORD")" "outside the process of an action nothing is recorded"
    # shellcheck disable=SC2034 # read by seerr.sh
    SCREEN_RECORDED=1
    _read_answer <<< "  no way " > "$HOME/out"; t_eq 0 "$?"
    t_eq "no way" "$(cat "$SCREEN_RECORD")"
}

# What writes the record is not ended by what ends a run: Ctrl-C, and a terminate or a hangup that
# the whole run is sent. The action then still has where to print, and so lives to undo its change.
test_what_writes_the_record_outlives_the_signals_that_end_a_run() {
    fx_none
    S_MENU=(restore)
    _action_restore() {
        _ok "Before"
        command pkill "-$S_SIG" -f "tee -ia $SCREEN_RECORD" || _t_die "nothing writes the record"
        command sleep 0.3
        _ok "After the signal"
        exit 1
    }
    for S_SIG in INT TERM HUP; do
        s_run_recorded < /dev/null; t_eq 1 "$?" "$S_SIG"
        t_contains "$(s_own_screen)" "After the signal"
    done
}

# A process that prints where nothing reads any more is not ended by that as it ends: what it has to
# undo and to let go of is still done
test_a_run_that_ends_goes_on_when_nothing_reads_what_it_prints() {
    fx_none
    (
        trap _cleanup EXIT
        _lock_release() { : > "$HOME/released"; }
        # shellcheck disable=SC2034 # read by seerr.sh
        UNINSTALL_OMBI_GONE=1
        command sleep 0.3
        exit 1
    ) 2>&1 | true
    [[ -e "$HOME/released" ]] || _t_die "the run ended before it let go"
}

# A program that an action started and that lives on with the action's output open does not hold
# the run up: the menu comes back when the action is done
test_a_program_that_lives_on_with_the_output_open_does_not_hold_the_run_up() {
    fx_none
    S_MENU=(restore)
    _action_restore() { command sleep 7.31 & _ok "Done"; }
    # The clock of these tests stands still, so the real one is read
    local began=$EPOCHSECONDS
    s_run_recorded < <(printf '\n'); t_eq 0 "$?"
    command pkill -f 'sleep 7.31' || true
    ((EPOCHSECONDS - began < 6)) || _t_die "the run waited $((EPOCHSECONDS - began)) s for the program to end"
    t_eq "menu [],menu []" "$(paste -sd, "$HOME/ran")"
}

# The record is readable by its user alone, and one that a killed run left a day ago is removed
test_the_record_is_private_and_old_ones_are_removed() {
    fx_none
    mkdir -p "$HOME/.logs"
    : > "$HOME/.logs/seerr-screen.old"; touch -d '2 days ago' "$HOME/.logs/seerr-screen.old"
    : > "$HOME/.logs/seerr-screen.other"
    S_MENU=(restore)
    _action_restore() { stat -c %a "$SCREEN_RECORD" > "$HOME/mode"; }
    s_run_recorded < <(printf '\n'); t_eq 0 "$?"
    t_eq 600 "$(cat "$HOME/mode")"
    t_eq "seerr-screen.other" "$(find "$HOME/.logs" -name 'seerr-screen.*' -printf '%f\n')"
}

# Where no record can be made, an action is printed on the terminal's own screen, where what it
# says stays whatever its end: the alternate screen is left for it, and entered again for the menu
test_without_a_record_an_action_is_printed_on_the_terminals_own_screen() {
    fx_none
    mktemp() { return 1; }
    S_MENU=(restore)
    _action_restore() { _ok "Said"; }
    s_run_recorded < <(printf '\n'); t_eq 0 "$?"
    t_eq "2 2" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")"
    t_contains "$(s_own_screen)" "Said"
    _action_restore() { _fail "It broke"; }
    s_run_recorded < <(printf '\n'); t_eq 1 "$?"
    t_eq "1 1" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")"
    t_contains "$(s_own_screen)" "It broke"
}

# An error that is said while the alternate screen is shown, outside an action, is said on the
# terminal's own screen, where it stays
test_an_error_outside_an_action_is_said_on_the_terminals_own_screen() {
    fx_none
    ( trap _cleanup EXIT; _screen_enter; _screen_enter; printf 'the menu'; _fail "It broke" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "1 1" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")"
    t_contains "$(s_own_screen)" "It broke"
    [[ "$(s_own_screen)" != *"the menu"* ]] || _t_die "the menu was printed on the terminal's own screen"
}

# A key is read with the terminal's echo turned off. bash turns it on again when the run ends there,
# but not when the process of an action does (Ctrl-C at the options of an uninstall): the prompt
# then shows nothing that is typed. So every process of the run puts the terminal's modes back as
# it ends, as they were when the run started.
test_a_run_puts_the_modes_of_the_terminal_back_when_it_ends() {
    fx_none
    stty() { _t_record "stty $*"; [[ "${1:-}" != "-g" ]] || echo "saved:modes"; }
    _tty_in_foreground() { return 0; }
    ( trap _cleanup EXIT; _tty_save; exit 130 ) > "$HOME/out" 2>&1; t_eq 130 "$?"
    t_called '^stty saved:modes$'
    # The run reads them as it starts, and the process of an action puts them back
    rm -f "$HOME/.fake/calls"
    S_MENU=(restore)
    _action_restore() { t_not_called '^stty saved:modes$'; exit 130; }
    s_run_actions < /dev/null; t_eq 130 "$?"
    t_called '^stty -g$'; t_called '^stty saved:modes$'
    # Where they cannot be read (no terminal) nothing is put back
    rm -f "$HOME/.fake/calls"
    stty() { _t_record "stty $*"; return 1; }
    ( trap _cleanup EXIT; _tty_save; exit 0 ) > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_called '^stty -g$'; t_not_called '^stty [^-]'
}

# The modes are put back last, after all a run undoes and lets go of as it ends: stty stops a
# process that is in the background (Ctrl-Z, then a kill), which must have undone its change by
# then. In the background they are not put back at all: the terminal is the user's shell's there.
test_the_modes_of_the_terminal_are_put_back_last_and_only_in_the_foreground() {
    fx_none
    stty() { _t_record "stty $*"; }
    _lock_release() { _t_record "lock release"; }
    _tty_in_foreground() { return 0; }
    # shellcheck disable=SC2034 # read by seerr.sh
    ( trap _cleanup EXIT; TTY_MODES="saved"; exit 0 ) > "$HOME/out" 2>&1
    t_eq "lock release,stty saved" "$(grep -E '^(lock|stty)' "$HOME/.fake/calls" | paste -sd,)"
    rm -f "$HOME/.fake/calls"
    _tty_in_foreground() { return 1; }
    # shellcheck disable=SC2034 # read by seerr.sh
    ( trap _cleanup EXIT; TTY_MODES="saved"; exit 0 ) > "$HOME/out" 2>&1
    t_not_called '^stty'
}

# The calls of stty so far, in their order
s_stty_calls() {
    grep '^stty' "$HOME/.fake/calls" 2> /dev/null | paste -sd,
}

# A terminal whose modes read "saved", with the run in its foreground
s_tty() {
    stty() { _t_record "stty $*"; [[ "${1:-}" != "-g" ]] || echo "saved"; }
    _tty_in_foreground() { return 0; }
    rm -f "$HOME/.fake/calls"
}

# While an action runs nothing reads the keyboard, and a terminal that echoes prints what is typed
# between the action's lines: on the alternate screen a mouse wheel is arrow keys by the hundred.
# So the run turns the echo off as it starts, for all of it. The process of an action puts the
# modes back as it ends, as every process of the run does, so the echo is turned off again for the
# menu that follows; the run puts them back as it ends.
test_a_run_keeps_the_terminal_from_showing_what_is_typed() {
    fx_none
    s_tty
    S_MENU=(restore)
    _action_restore() { echo "$TTY_SILENT $(s_stty_calls)" > "$HOME/in-the-action"; }
    s_run_actions < <(printf '\n'); t_eq 0 "$?"
    t_eq "1 stty -g,stty -echo" "$(cat "$HOME/in-the-action")"
    t_eq "stty -g,stty -echo,stty saved,stty -echo,stty saved" "$(s_stty_calls)"
    # An action that fails ends the run: the modes are put back, and the echo is not turned off again
    rm -f "$HOME/.fake/calls"
    _action_restore() { return 0; }
    _action_proxy() { return 1; }
    S_MENU=(proxy)
    s_run_actions < /dev/null; t_eq 1 "$?"
    t_eq "stty -g,stty -echo,stty saved,stty saved" "$(s_stty_calls)"
    # A terminal whose modes cannot be read is left alone
    stty() { _t_record "stty $*"; return 1; }
    rm -f "$HOME/.fake/calls"
    S_MENU=(restore)
    s_run_actions < <(printf '\n'); t_eq 0 "$?"
    t_eq "stty -g" "$(s_stty_calls)"
}

# In the background the terminal is the user's shell's: nothing of it is changed from there, and
# stty would stop the run
test_the_echo_is_not_turned_off_from_the_background() {
    fx_none
    s_tty
    _tty_in_foreground() { return 1; }
    # shellcheck disable=SC2034 # read by seerr.sh
    TTY_MODES="saved"
    _tty_silence
    t_eq "0|" "$TTY_SILENT|$(s_stty_calls)"
    # Nor where the modes could not be read
    _tty_in_foreground() { return 0; }
    # shellcheck disable=SC2034 # read by seerr.sh
    TTY_MODES=""
    _tty_silence
    t_eq "0|" "$TTY_SILENT|$(s_stty_calls)"
    # shellcheck disable=SC2034 # read by seerr.sh
    TTY_MODES="saved"
    _tty_silence
    t_eq "1|stty -echo" "$TTY_SILENT|$(s_stty_calls)"
}

# A question is answered with the terminal as it was when the run started: what is typed is shown.
# The modes are put back before what was typed ahead is thrown away, so that nothing is typed unseen
# in between, and the echo is off again once the answer is read, also when none could be.
test_a_question_shows_what_is_typed_and_only_a_question() {
    fx_none
    s_tty
    _discard_typed() { _t_record "stty: typed ahead thrown away"; }
    # shellcheck disable=SC2162 # read is given the options of its caller
    read() { _t_record "stty: read"; builtin read "$@"; }
    # shellcheck disable=SC2034 # read by seerr.sh
    TTY_MODES="saved" TTY_SILENT=1
    _read_answer <<< "yes" > "$HOME/out"; t_eq 0 "$?"
    t_eq "yes 1" "$ANSWER $TTY_SILENT"
    t_eq "stty saved,stty: typed ahead thrown away,stty: read,stty -echo" "$(s_stty_calls)"
    rm -f "$HOME/.fake/calls"
    _read_answer < /dev/null > "$HOME/out"; t_eq 1 "$?"
    t_eq "1 stty saved,stty: typed ahead thrown away,stty: read,stty -echo" "$TTY_SILENT $(s_stty_calls)"
    # A run that does not keep the echo off changes nothing for a question
    rm -f "$HOME/.fake/calls"
    TTY_SILENT=0
    _read_answer <<< "yes" > "$HOME/out"; t_eq 0 "$?"
    t_eq "0 stty: typed ahead thrown away,stty: read" "$TTY_SILENT $(s_stty_calls)"
}

# The host's box command can run for minutes, and a mouse wheel prints between its lines as between
# an action's: the echo stays off while it runs. sudo asks for a password without echo anyway. What
# was typed before box started does not answer what it asks: that is thrown away, in the foreground
# only, as reading the terminal from the background would stop the run.
test_the_box_command_of_the_host_runs_with_the_echo_off() {
    fx_none
    s_tty
    sudo() { _t_record "stty: sudo $* [$TTY_SILENT]"; return 3; }
    _discard_typed() { _t_record "stty: typed ahead thrown away"; }
    # shellcheck disable=SC2034 # read by seerr.sh
    TTY_MODES="saved" TTY_SILENT=1
    _host_box remove ombi > "$HOME/out" 2>&1; t_eq 3 "$?"
    t_eq "stty: typed ahead thrown away,stty: sudo box remove ombi [1]" "$(s_stty_calls)"
    t_eq 1 "$TTY_SILENT"
    rm -f "$HOME/.fake/calls"
    TTY_SILENT=0
    _host_box stop ombi > "$HOME/out" 2>&1; t_eq 3 "$?"
    t_eq "stty: typed ahead thrown away,stty: sudo box stop ombi [0]" "$(s_stty_calls)"
    rm -f "$HOME/.fake/calls"
    _tty_in_foreground() { return 1; }
    _host_box stop ombi > "$HOME/out" 2>&1; t_eq 3 "$?"
    t_eq "stty: sudo box stop ombi [0]" "$(s_stty_calls)"
}

# What was typed unseen while the run kept the echo off is thrown away as the run ends, before the
# modes are put back: the user's shell would take it for a command, and the arrow keys of a mouse
# wheel for a walk through its history. In the foreground only, and not where the run did not keep
# the echo off, nor at a question, where what is typed was shown.
test_what_was_typed_unseen_is_not_left_for_the_shell() {
    fx_none
    s_tty
    _discard_typed() { _t_record "stty: typed ahead thrown away"; }
    # shellcheck disable=SC2034 # read by seerr.sh
    ( trap _cleanup EXIT; TTY_MODES="saved" TTY_SILENT=1; exit 1 ) > "$HOME/out" 2>&1
    t_eq "stty: typed ahead thrown away,stty saved" "$(s_stty_calls)"
    rm -f "$HOME/.fake/calls"
    # shellcheck disable=SC2034 # read by seerr.sh
    ( trap _cleanup EXIT; TTY_MODES="saved" TTY_SILENT=0; exit 1 ) > "$HOME/out" 2>&1
    t_eq "stty saved" "$(s_stty_calls)"
    rm -f "$HOME/.fake/calls"
    _tty_in_foreground() { return 1; }
    # shellcheck disable=SC2034 # read by seerr.sh
    ( trap _cleanup EXIT; TTY_MODES="saved" TTY_SILENT=1; exit 1 ) > "$HOME/out" 2>&1
    t_eq "" "$(s_stty_calls)"
}

# A run that was stopped (Ctrl-Z) and is brought back finds the terminal as the user's shell has
# it, which shows what is typed: the echo is turned off again, unless a question is being answered.
# Every process of the run does so, the one of an action too.
test_a_run_that_is_brought_back_turns_the_echo_off_again() {
    fx_none
    s_tty
    # shellcheck disable=SC2034 # read by seerr.sh
    TTY_MODES="saved" TTY_SILENT=0
    _tty_resumed
    t_eq "" "$(s_stty_calls)" "at a question, or in a run that does not keep the echo off"
    TTY_SILENT=1
    _tty_resumed
    t_eq "stty -echo" "$(s_stty_calls)"
    t_contains "$(trap -p CONT)" "_tty_resumed"
    S_MENU=(restore)
    _action_restore() { trap -p CONT > "$HOME/trap"; }
    s_run_actions < <(printf '\n'); t_eq 0 "$?"
    t_contains "$(cat "$HOME/trap")" "_tty_resumed"
}

# A run that ends while the alternate screen is shown (Ctrl-C at the menu) leaves it first: the
# terminal's own screen is back, with the cursor. A run that ends anywhere else does not switch,
# which would move the cursor to where an earlier switch had found it.
test_a_run_that_ends_on_the_alternate_screen_leaves_it() {
    fx_none
    ( trap _cleanup EXIT; _screen_enter; printf 'drawn'; exit 130 ) > "$HOME/out" 2>&1; t_eq 130 "$?"
    t_eq "1 1" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")"
    t_eq "x" "$(s_own_screen; printf x)"
    t_called '^tput cnorm'
    ( trap _cleanup EXIT; exit 130 ) > "$HOME/out" 2>&1; t_eq 130 "$?"
    t_eq "0 0" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")" "not on the alternate screen"
    ( trap _cleanup EXIT; _menu < <(printf 'q'); exit 0 ) > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "1 1" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")" "left once, by the menu"
}

# --- The media server ----------------------------------------------------------

# A media server of the host that runs  $1 = plex | jellyfin | emby
s_media_ready() {
    fake_media "$1" 9030 active enabled
}

# Plex's settings with the token of its account in them
s_plex_token() {
    mkdir -p "$HOME/.plex/config"
    printf '<?xml version="1.0" encoding="utf-8"?>\n<Preferences MachineIdentifier="abc-123" PlexOnlineToken="abcdefghij0123456789" AcceptedEULA="1"/>\n' \
        > "$HOME/.plex/config/Preferences.xml"
}

# An install of this script whose Seerr nobody has set up, with an app to link and the option to
# link the apps recorded as on
s_not_set_up_with_an_app() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; fake_seerr_listens
    printf '%s\n' '{"main":{"apiKey":"SEERRKEY"},"public":{"initialized":false}}' > "$HOME/.config/seerr/settings.json"
    _detect_installed_apps_label() { echo "Radarr"; }
    sed -i 's/^AUTO_CONFIG_APPS=0$/AUTO_CONFIG_APPS=1/' "$HOME/.config/seerr/install.conf"
}

# Print the row "Media Server" of the drawing the menu made last, as a terminal shows it
s_media_row() {
    s_last_drawing | t_shown | grep -a 'Media Server' || true
}

# Print the key bar of the drawing the menu made last, as a terminal shows it
s_key_bar() {
    s_last_drawing | t_shown | tail -n 1
}

# Print what the drawing the menu made last shows of the apps: its option, its key and its action
s_apps_shown() {
    local drawing shown=""
    drawing="$(s_last_drawing | t_shown)"
    [[ "$drawing" != *"Auto-Configure Apps  "* ]] || shown+="option "
    [[ "$(tail -n 1 <<< "$drawing")" != *" a  Apps"* ]] || shown+="key "
    [[ "$drawing" != *"Auto-Configure Apps Now"* ]] || shown+="action "
    printf '%s\n' "${shown% }"
}

# The row is the last under OPTIONS in both drawings, and says what will happen
test_the_menu_has_a_row_for_the_media_server_in_both_drawings() {
    local size
    for size in 50 20; do
        s_term "$size" 80
        fx_none
        _menu < <(printf 'q') > "$HOME/out"
        t_eq "     $G_RING  Media Server   none found: apps wait for your setup     m " "$(s_media_row)" "$size rows, nothing installed"
        t_contains "$(s_last_drawing)" "${C_AMBER} $G_RING ${C_RESET}"
        # Under the last option, above the actions
        t_contains "$(s_last_drawing | t_shown)" "  OFF   o "$'\n'"    [ ] Subnet Everywhere       ("
        t_contains "$(s_last_drawing | t_shown)" "  s "$'\n'"     $G_RING  Media Server"
        t_contains "$(s_last_drawing | t_shown)" "    m "$'\n\n'"  ACTIONS"
        _menu < <(printf 'oq') > "$HOME/out"
        t_contains "$(s_last_drawing | t_shown)" "  s "$'\n'"     $G_RING  Media Server"
    done
    for size in 50 20; do
        s_term "$size" 80
        # shellcheck disable=SC2034 # read by seerr.sh
        MEDIA_DETECTED=0
        s_media_ready plex; s_plex_token
        _menu < <(printf 'q') > "$HOME/out"
        t_eq "     $G_DOT  Media Server            Plex  signs in by itself        m " "$(s_media_row)" "$size rows, Plex with its token"
        t_contains "$(s_last_drawing)" "${C_GREEN} $G_DOT ${C_RESET}"
        t_contains "$(s_last_drawing)" "${C_BOLD}${C_GREEN}Plex${C_RESET}"
        [[ "$(cat "$HOME/out")" != *abcdefghij0123456789* ]] || _t_die "the token was printed"
    done
    rm -rf "$HOME/.plex" "$HOME/.install"
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_DETECTED=0
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; fake_seerr_listens
    for size in 50 20; do
        s_term "$size" 80
        _menu < <(printf 'q') > "$HOME/out"
        t_eq "     $G_DOT  Media Server            Seerr is set up                 m " "$(s_media_row)" "$size rows, Seerr is set up"
    done
    # Seerr names its server itself
    fake_http /api/v1/settings/public 200 '{"initialized":true,"mediaServerType":2}'
    _menu < <(printf 'q') > "$HOME/out"
    t_eq "     $G_DOT  Media Server            Jellyfin  Seerr is set up       m " "$(s_media_row)"
}

# The longest thing the row says leaves it short of the last column
test_the_row_for_the_media_server_is_never_wider_than_77_columns() {
    fx_none; s_term 24 80
    _media_menu_label() {
        # shellcheck disable=SC2034 # read by seerr.sh
        MEDIA_LABEL_NAME="Existing setup" MEDIA_LABEL_TEXT="not finished: Jellyfin signs in." MEDIA_LABEL_OK=1
    }
    _menu < <(printf 'q') > "$HOME/out"
    t_contains "$(s_media_row)" "Existing setup  not finished: Jellyfin signs in.    m "
    t_eq 77 "$(s_media_row | s_widest)"
}

# Print, for each row under OPTIONS of the drawing the menu made last, the column its note begins
# at, the column its badge begins at and the column its key begins at, each glyph counted as the one
# column it takes. The row "Media Server" has no badge ("-"), and what it says stands for its note.
s_option_columns() {
    local row before note
    while IFS= read -r row; do
        case "$row" in
            "    ["?"] "*)
                before="${row%% ON *}"
                [[ $before != "$row" ]] || before="${row%% OFF *}"
                note="${row%%(*}"
                printf '%s %s %s\n' "${#note}" "${#before}" "$((${#row} - 3))"
                ;;
            *"Media Server  "*)
                note="${row%%Media Server*}"
                note="${row:0:${#note}+12}"
                before="${row#"$note"}"
                before="${before%%[! ]*}"
                printf '%s - %s\n' "$((${#note} + ${#before}))" "$((${#row} - 3))"
                ;;
        esac
    done < <(s_last_drawing | t_shown | LC_ALL=C sed 's/[\xc0-\xff][\x80-\xbf]*/?/g')
}

# The options are a table: the notes begin in one column, the badges in another and the keys in a
# third, whatever is ticked, and the row "Media Server" keeps to the same columns
test_the_options_of_the_menu_are_aligned_in_columns() {
    local keys first="" columns
    s_term 50 80
    s_not_set_up_with_an_app; s_media_ready jellyfin
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_USER="admin" MEDIA_PASSWORD="secret"
    for keys in q oq sq aq osq oaq; do
        _menu < <(printf '%s' "$keys") > "$HOME/out"
        columns="$(s_option_columns)"
        t_eq 4 "$(grep -c '' <<< "$columns")" "rows under OPTIONS after $keys"
        t_eq 1 "$(grep -v ' - ' <<< "$columns" | cut -d ' ' -f 1 | sort -u | grep -c '')" "one column for the notes after $keys: $columns"
        t_eq 2 "$(cut -d ' ' -f 2 <<< "$columns" | sort -u | grep -c '')" "one column for the badges after $keys: $columns"
        t_eq 1 "$(cut -d ' ' -f 3 <<< "$columns" | sort -u | grep -c '')" "one column for the keys after $keys: $columns"
        # A key that ticks an option moves no column
        [[ -n $first ]] || first="$columns"
        t_eq "$first" "$columns" "the columns after $keys"
    done
    # Where the row "Media Server" says more than the column of the notes holds, its key keeps its column
    fx_none
    _menu < <(printf 'q') > "$HOME/out"
    columns="$(s_option_columns)"
    t_eq 1 "$(cut -d ' ' -f 3 <<< "$columns" | sort -u | grep -c '')" "one column for the keys: $columns"
    # Where it says little enough, that begins in the column of the notes
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_DETECTED=0
    s_media_ready plex; s_plex_token
    _menu < <(printf 'q') > "$HOME/out"
    columns="$(s_option_columns)"
    t_eq 1 "$(cut -d ' ' -f 1 <<< "$columns" | sort -u | grep -c '')" "one column for the notes: $columns"
    t_eq 1 "$(cut -d ' ' -f 3 <<< "$columns" | sort -u | grep -c '')" "one column for the keys: $columns"
}

# Off is a faded red where on is green, in the menu and in the options of an uninstall
test_the_badge_of_an_option_that_is_off_is_a_faded_red() {
    t_eq $'\033[48;5;52;38;5;174m' "$C_BADGE_OFF"
    fx_none
    _menu < <(printf 'q') > "$HOME/out"
    t_contains "$(s_last_drawing)" "${C_BADGE_OFF} OFF ${C_RESET}"
    _menu < <(printf 'sq') > "$HOME/out"
    t_contains "$(s_last_drawing)" "${C_BADGE_ON} ON ${C_RESET}"
    s_options 'q'
    t_contains "$(s_last_drawing)" "${C_BADGE_OFF} OFF ${C_RESET}"
}

# The apps are linked only once Seerr has an administrator. Until one is there or will be made, the
# option, its key and its action are not in the menu, and the row for the media server says why.
test_the_apps_option_is_hidden_until_the_apps_may_be_linked() {
    s_not_set_up_with_an_app
    s_media_ready jellyfin
    _menu < <(printf 'q') > "$HOME/out"
    t_eq "" "$(s_apps_shown)" "Seerr is not set up, and there is no password"
    t_contains "$(s_media_row)" "Jellyfin  no password: apps wait for your setup"
    t_eq "1" "$AUTO_CONFIG_APPS" "the tick is kept while its row is hidden"
    # Its key does nothing: nothing is drawn again, and the tick stays
    _menu < <(printf 'aA\n') > "$HOME/out"
    t_eq "1 install" "$AUTO_CONFIG_APPS $MENU_ACTION"; t_eq 1 "$(s_count $'\033[J')" "drawings"
    _menu "" 0 < <(printf 'a\n') > "$HOME/out"
    t_eq "0" "$AUTO_CONFIG_APPS" "nor does it tick"
    # A sign-in that is ready: a password
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_USER="admin" MEDIA_PASSWORD="secret"
    _menu < <(printf 'q') > "$HOME/out"
    t_eq "option key action" "$(s_apps_shown)" "a sign-in is ready"
    t_contains "$(s_media_row)" "Jellyfin  signs in with your password"
    t_contains "$(s_last_drawing | t_shown | grep -a 'Auto-Configure Apps  ')" "[x]"
    _menu < <(printf 'a\n') > "$HOME/out"
    t_eq "0" "$AUTO_CONFIG_APPS" "and its key ticks"; t_eq "option key" "$(s_apps_shown)"
    # Seerr is set up: the password is not needed, and is not kept
    fake_http /api/v1/settings/public 200 '{"initialized":true,"mediaServerType":2}'
    _menu < <(printf 'q') > "$HOME/out"
    t_eq "" "$MEDIA_PASSWORD"
    t_eq "option key action" "$(s_apps_shown)" "Seerr is set up"
    t_contains "$(s_media_row)" "Jellyfin  Seerr is set up"
}

# A Plex that is ready and whose token can be read is a sign-in that is ready
test_the_apps_option_is_shown_when_plex_signs_in_by_itself() {
    s_not_set_up_with_an_app
    s_media_ready plex
    _menu < <(printf 'q') > "$HOME/out"
    t_eq "" "$(s_apps_shown)" "no token"
    t_contains "$(s_media_row)" "Plex  no token found: apps wait for your setup"
    s_plex_token
    _menu < <(printf 'q') > "$HOME/out"
    t_eq "option key action" "$(s_apps_shown)"
    # Without an app to link there is nothing to show, whatever the sign-in
    _detect_installed_apps_label() { :; }
    _menu < <(printf 'a\n') > "$HOME/out"
    t_eq "" "$(s_apps_shown)"; t_eq "0" "$AUTO_CONFIG_APPS"
}

# The tick comes back as it was when the row does: what the menu hands on is the tick
test_the_tick_of_the_apps_option_survives_while_its_row_is_hidden() {
    s_not_set_up_with_an_app
    s_media_ready jellyfin
    _action_status() { echo "STATUS PAGE"; }
    _menu_until_action < <(printf 'ajj\nqk\n') > "$HOME/out"
    t_eq "1 reinstall" "$AUTO_CONFIG_APPS $MENU_ACTION" "over Status / Help and back"
    _menu "" 0 < <(printf '\n') > "$HOME/out"; t_eq "0" "$AUTO_CONFIG_APPS" "a tick that was taken away stays away"
    # The menu comes back with the row: ticked as it was
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_USER="admin" MEDIA_PASSWORD="secret"
    _menu "" 1 < <(printf 'q') > "$HOME/out"
    t_contains "$(s_last_drawing | t_shown | grep -a 'Auto-Configure Apps  ')" "[x]"
    _menu "" 0 < <(printf 'q') > "$HOME/out"
    t_contains "$(s_last_drawing | t_shown | grep -a 'Auto-Configure Apps  ')" "[ ]"
}

# Status / Help names "Auto-Configure Apps Now" only while the menu lists it
test_what_names_the_action_for_the_apps_follows_the_gate() {
    s_not_set_up_with_an_app; _detect
    s_media_ready plex
    if _menu_opens_with_auto_config; then _t_die "named while the apps wait for the setup"; fi
    t_eq 'run "Reinstall / Update", which offers to use settings.old.json in place of settings.json' "$(_chk_fix_old_settings)"
    s_plex_token
    _menu_opens_with_auto_config || _t_die "not named though a sign-in is ready"
    t_contains "$(_chk_fix_old_settings)" 'run "Auto-Configure Apps Now"'
    rm -rf "$HOME/.plex"
    if _menu_opens_with_auto_config; then _t_die "named without a token"; fi
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
    _menu_opens_with_auto_config || _t_die "not named though Seerr is set up"
}

# m opens the screen for the media server inside the menu's screen. Whatever is done there, the
# menu comes back, with the highlight where it was and the row saying what was chosen.
test_m_opens_the_screen_for_the_media_server_and_the_menu_comes_back() {
    s_not_set_up_with_an_app
    s_media_ready plex; s_media_ready jellyfin; s_plex_token
    # Down to "Reinstall / Update", the screen, down to Jellyfin, Space, Tab to the password, the
    # password, Enter for the screen, Enter for the menu
    _menu < <(printf 'jm\033[B \t\tsecret\n\n') > "$HOME/out"
    t_eq "reinstall" "$MENU_ACTION" "the highlight is on the action it was on"
    # shellcheck disable=SC2153 # set by seerr.sh
    t_eq "jellyfin 1 secret" "$MEDIA_CHOICE $MEDIA_CHOICE_BY_USER $MEDIA_PASSWORD"
    t_contains "$(cat "$HOME/out")" "Seerr's first sign-in becomes its administrator"
    t_contains "$(s_media_row)" "Jellyfin  signs in with your password"
    t_eq "1 1" "$(s_count "$S_ALT_ON") $(s_count "$S_ALT_OFF")" "a screen inside the menu's screen"
    [[ "$(cat "$HOME/out")" != *secret* ]] || _t_die "the password was printed"
    # The capital, and a cancel: the menu comes back all the same, with everything as it was. (A
    # newline that comes with Esc is read as part of that key, so one more is the Enter.)
    _menu < <(printf 'jjM \033\n\n') > "$HOME/out"
    t_eq "auto_config jellyfin secret" "$MENU_ACTION $MEDIA_CHOICE $MEDIA_PASSWORD"
    t_contains "$(s_media_row)" "Jellyfin  signs in with your password"
    # The server switched off on the screen: the row says so
    _menu < <(printf 'm \nq') > "$HOME/out"
    t_eq "none" "$MEDIA_CHOICE"
    t_eq "     $G_RING  Media Server   none chosen: apps wait for your setup    m " "$(s_media_row)"
    # Input that ends on the screen ends the menu through Exit
    _menu < <(printf 'm') > "$HOME/out"
    t_eq "exit" "$MENU_ACTION"
}

# A password typed on the screen opens the gate at once: the option for the apps is in the menu
# that comes back
test_a_password_typed_on_the_screen_opens_the_gate_at_once() {
    s_not_set_up_with_an_app
    s_media_ready jellyfin
    _menu < <(printf 'jjmsecret\nq') > "$HOME/out"
    t_eq "option key action" "$(s_apps_shown)"
    t_contains "$(s_media_row)" "Jellyfin  signs in with your password"
    # The first drawing had none of it, and the highlight was on Status / Help, which is now a row down
    t_eq "" "$(s_drawing | t_shown | grep -a 'Auto-Configure Apps' || true)"
    MEDIA_PASSWORD=""
    _menu < <(printf 'jjmsecret\n\n') > "$HOME/out"
    t_eq "status" "$MENU_ACTION" "the highlight stays on its action when the list grows"
    # Taken away again on the screen (Tab to the field, Ctrl-U), the gate closes
    _menu < <(printf 'm\t\t\x15\nq') > "$HOME/out"
    t_eq "" "$(s_apps_shown)"; t_eq "" "$MEDIA_PASSWORD"
}

# The password is needed until Seerr has its administrator, and is not kept a menu longer
test_the_password_is_emptied_once_seerr_is_set_up() {
    fx_none
    MEDIA_PASSWORD="secret"
    _menu < <(printf 'q') > "$HOME/out"; t_eq "secret" "$MEDIA_PASSWORD" "nothing installed"
    s_not_set_up_with_an_app
    _menu < <(printf 'q') > "$HOME/out"; t_eq "secret" "$MEDIA_PASSWORD" "Seerr is not set up"
    fake_http /api/v1/settings/public 200 '{"initialized":true,"mediaServerType":2}'
    _menu < <(printf 'q') > "$HOME/out"; t_eq "" "$MEDIA_PASSWORD" "Seerr reports that it is set up"
}

# A Seerr that is set up but will be set aside for an empty one still needs the sign-in
test_the_password_is_kept_for_a_seerr_that_will_be_set_aside() {
    fx_base; fake_unit seerr.service inactive enabled
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_PASSWORD="secret" MEDIA_USE_EXISTING=0
    _menu < <(printf 'q') > "$HOME/out"
    t_eq "1 1 0 secret" "$MEDIA_HAS_EXISTING $MEDIA_SEERR_SET_UP $MEDIA_USE_EXISTING $MEDIA_PASSWORD"
    MEDIA_USE_EXISTING=1
    _menu < <(printf 'q') > "$HOME/out"
    t_eq "" "$MEDIA_PASSWORD" "kept in use: not needed"
    t_contains "$(s_media_row)" "Existing setup  kept: Seerr is set up there"
}

# The host is asked for its media servers once in a run, and Seerr once each time the menu opens.
# No key makes a request.
test_the_menu_asks_the_host_once_and_seerr_once_each_time_it_opens() {
    s_not_set_up_with_an_app
    s_media_ready plex; s_plex_token
    _s_asked() {
        printf '%s %s\n' "$(grep -c '^sudo -n box status plex$' "$HOME/.fake/calls")" "$(grep -c '^curl ' "$HOME/.fake/calls")"
    }
    _menu < <(printf 'jjkoasxq') > "$HOME/out"
    t_eq "1 1" "$(_s_asked)" "one menu, eight keys"
    t_called '^curl .*http://10\.0\.0\.5:12345/api/v1/settings/public$'
    _menu < <(printf 'oajj\n') > "$HOME/out"
    t_eq "1 2" "$(_s_asked)" "a second menu"
    # The screen asks the host again each time it opens, and Seerr never
    _menu < <(printf 'm\033\nq') > "$HOME/out"
    t_eq "2 3" "$(_s_asked)" "a third menu, and the screen"
    t_not_called '^sleep '
}

# The rows counted are the rows drawn, for the smallest and for the largest menu
test_the_rows_of_the_menu_are_counted_with_the_row_for_the_media_server() {
    fx_none
    s_term 24 80; t_eq 18 "$(s_drawn_rows)"; t_eq "$(_menu_rows compact 5 0 0 0)" "$(s_drawn_rows)" "the smallest, 24 rows"
    s_term 50 80; t_eq 25 "$(s_drawn_rows)"; t_eq "$(_menu_rows full 5 0 0 0)" "$(s_drawn_rows)" "the smallest, 50 rows"
    s_largest_menu
    s_term 24 80; t_eq 23 "$(s_drawn_rows)"; t_eq "$(_menu_rows compact 8 1 1 0)" "$(s_drawn_rows)" "the largest, 24 rows"
    (($(s_widest_row) < 80)) || _t_die "a line is $(s_widest_row) columns wide and runs on"
    s_term 50 80; t_eq 30 "$(s_drawn_rows)"; t_eq "$(_menu_rows full 8 1 1 0)" "$(s_drawn_rows)" "the largest, 50 rows"
}

# With an app found whose option is hidden, its row is not counted either
test_a_hidden_apps_option_takes_no_row() {
    s_not_set_up_with_an_app
    loginctl() { echo "Linger=yes"; }
    s_term 24 80; t_eq 18 "$(s_drawn_rows)"; t_eq "$(_menu_rows compact 5 0 0 0)" "$(s_drawn_rows)" "24 rows"
    [[ "$(cat "$HOME/out")" != *"Problems found"* ]] || _t_die "the fixture has a problem of its own"
    s_term 50 80; t_eq 25 "$(s_drawn_rows)"; t_eq "$(_menu_rows full 5 0 0 0)" "$(s_drawn_rows)" "50 rows"
}

# One key bar for every menu: the keys of the options that are drawn, two spaces apart, and never
# as wide as the terminal. With the key for the apps in it, it does not say
# that a number jumps.
test_the_key_bar_names_the_keys_of_the_options_that_are_drawn() {
    s_term 24 80
    _s_bar() {
        (($(s_key_bar | s_widest) < 80)) || _t_die "the key bar is $(s_key_bar | s_widest) columns wide: [$(s_key_bar)]"
        s_key_bar | tr -s ' '
    }
    fx_none
    _menu < <(printf 'q') > "$HOME/out"
    t_eq "   $G_UD  Move   o  Proxy   s  Subnet   m  Media   Enter  Run   1-5  Jump   q  Quit" "$(s_key_bar)" "two spaces apart"
    _menu < <(printf 'oq') > "$HOME/out"
    t_eq " $G_UD Move o Proxy s Subnet m Media Enter Run 1-6 Jump q Quit" "$(_s_bar)" "the proxy"
    t_eq 79 "$(s_key_bar | s_widest)" "the widest"
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0
    _detect_installed_apps_label() { echo "Radarr, Sonarr, Tautulli"; }
    sed -i 's/^AUTO_CONFIG_APPS=0$/AUTO_CONFIG_APPS=1/' "$HOME/.config/seerr/install.conf"
    _menu < <(printf 'q') > "$HOME/out"
    t_eq " $G_UD Move o Proxy a Apps s Subnet m Media Enter Run q Quit" "$(_s_bar)" "the apps"
    _menu < <(printf 'oq') > "$HOME/out"
    t_eq " $G_UD Move o Proxy a Apps s Subnet m Media Enter Run q Quit" "$(_s_bar)" "the proxy and the apps"
    # The digits still jump
    _menu < <(printf 'o5\n') > "$HOME/out"; t_eq "status" "$MENU_ACTION"
}

# --- A password that the media server refused ----------------------------------
# The action is a process of its own. The password it was given is emptied there when the server
# refuses it, and the menu that comes back has emptied its own: its row says that the password was
# refused, and the option for the apps is gone until one is typed again.

# A Seerr that is not set up, an app to link, and Jellyfin with a name and a password. Seerr answers
# the sign-in as it is told to.  $1 = the status of the sign-in  $2 = its reply
s_jellyfin_signin_answers() {
    s_not_set_up_with_an_app
    s_media_ready jellyfin
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_USER="someone" MEDIA_PASSWORD="pass-WORD-123"
    fake_http ":9030/System/Info/Public" 302 "http://127.0.0.1:9030/$(whoami)/jellyfin/System/Info/Public"
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
    fake_http 'POST /api/v1/auth/jellyfin$' "$1" "$2"
}

# Print the menu that a whole run drew last, as a terminal shows it, without what the action before
# it printed
s_menu_after_the_action() {
    local drawing
    drawing="$(s_last_drawing)"
    printf '%s' "${drawing##*$'\033[H'}" | t_shown
}

# Print the files of the home folder that hold a text, but for what the stand-in for curl keeps of
# the requests it was sent  $1 = the text
s_files_with() {
    grep -rlF -- "$1" "$HOME" 2> /dev/null | grep -v "^$HOME/.fake/sent/" || true
}

test_a_refused_password_is_forgotten_by_the_menu_that_comes_back() {
    s_jellyfin_signin_answers 401 '{"message":"INVALID_CREDENTIALS"}'
    # The third action is "Auto-Configure Apps Now"; Enter runs it, Enter brings the menu back
    s_run_with_the_menu < <(printf '3\n\n'); t_eq 0 "$?" "$(tail -n 20 "$HOME/out" | t_shown)"
    local out menu
    out="$(t_shown < "$HOME/out")"
    t_contains "$out" "Auto-Configure Apps Now"
    t_contains "$out" "Jellyfin did not accept the name or the password (HTTP 401: INVALID_CREDENTIALS)"
    t_contains "$out" "Open Media Server on the menu and type the password again."
    t_eq 1 "$(grep -c '^curl .*/api/v1/auth/jellyfin$' "$HOME/.fake/calls")" "sign-ins sent"
    menu="$(s_menu_after_the_action)"
    t_eq "     $G_RING  Media Server   Jellyfin  password refused: type it again    m " "$(grep -a 'Media Server' <<< "$menu")"
    [[ "$menu" != *"Auto-Configure Apps"* && "$(tail -n 1 <<< "$menu")" != *" a  Apps"* ]] ||
        _t_die "the menu that came back still has the apps: [$menu]"
    t_contains "$menu" "Reinstall / Update"
    # Nothing of the password is left anywhere, and the file that told the menu is gone
    t_eq "" "$(s_files_with pass-WORD-123)" "files that hold the password"
    t_eq "" "$(find "$HOME/.logs" -name 'seerr-signin.*')" "the file that told the menu"
}

test_a_refused_password_is_typed_again_on_the_screen() {
    s_jellyfin_signin_answers 401 '{"message":"INVALID_CREDENTIALS"}'
    # The action, Enter for the menu, the screen, the password and Enter, and Exit
    s_run_with_the_menu < <(printf '3\n\nmnew-PASS-9\nq'); t_eq 0 "$?" "$(tail -n 20 "$HOME/out" | t_shown)"
    local out menu
    out="$(t_shown < "$HOME/out")"
    t_contains "$out" "Jellyfin did not accept the name or the password, and the password was forgotten."
    menu="$(s_menu_after_the_action)"
    t_eq "     $G_DOT  Media Server   Jellyfin  signs in with your password    m " "$(grep -a 'Media Server' <<< "$menu")"
    t_contains "$menu" "Auto-Configure Apps Now"
    t_eq "" "$(s_files_with pass-WORD-123)$(s_files_with new-PASS-9)" "files that hold a password"
}

test_a_password_is_kept_by_the_menu_when_the_sign_in_fails_otherwise() {
    local reply
    for reply in '403 {"message":"NOT_ADMIN"}' '500 {"message":"CONNECTION_ERROR"}' '500 {"message":"boom"}'; do
        rm -rf "$HOME/.fake/http" "$HOME/.fake/sent"
        # shellcheck disable=SC2034 # read by seerr.sh
        MEDIA_DETECTED=0
        s_jellyfin_signin_answers "${reply%% *}" "${reply#* }"
        s_run_with_the_menu < <(printf '3\n\n'); t_eq 0 "$?" "$(tail -n 20 "$HOME/out" | t_shown)"
        t_contains "$(t_shown < "$HOME/out")" "Seerr was not set up by this script, and the apps were not linked. The install is kept."
        local menu
        menu="$(s_menu_after_the_action)"
        t_eq "     $G_DOT  Media Server   Jellyfin  signs in with your password    m " "$(grep -a 'Media Server' <<< "$menu")" "after [$reply]"
        t_contains "$menu" "Auto-Configure Apps Now"
        t_eq "" "$(find "$HOME/.logs" -name 'seerr-signin.*')" "the file that told the menu, after [$reply]"
        # Only the stand-in for curl was given the password
        t_eq "" "$(s_files_with pass-WORD-123)" "files that hold the password"
    done
}

# What the menu's own process keeps, read where it ends: the run is one process, the action another
test_a_refused_password_is_emptied_in_the_process_of_the_menu() {
    s_jellyfin_signin_answers 401 '{"message":"INVALID_CREDENTIALS"}'
    _detect; _menu_media_facts
    # shellcheck disable=SC2034 # read by seerr.sh
    MENU_ACTION=auto_config
    _start_log() { :; }
    _action_shown > "$HOME/out" 2>&1; t_eq 0 "$?" "$(tail -n 20 "$HOME/out" | t_shown)"
    t_contains "$(t_shown < "$HOME/out")" "Jellyfin did not accept the name or the password"
    t_eq "|someone|jellyfin|" "$MEDIA_PASSWORD|$MEDIA_USER|$MEDIA_PASSWORD_REFUSED|$MEDIA_REFUSED_FILE"
    t_eq "" "$(find "$HOME/.logs" -name 'seerr-signin.*')" "the file that told the menu"
    ! _media_links_allowed || _t_die "the apps may still be linked"
    # An action that is interrupted leaves no file either, and a password that was not refused stays
    MEDIA_PASSWORD="another" MEDIA_PASSWORD_REFUSED=""
    _action_auto_config() { exit 130; }
    _action_shown > "$HOME/out" 2>&1; t_eq 130 "$?"
    t_eq "another||" "$MEDIA_PASSWORD|$MEDIA_PASSWORD_REFUSED|$MEDIA_REFUSED_FILE"
    t_eq "" "$(find "$HOME/.logs" -name 'seerr-signin.*')" "the file after an interrupt"
    # A run that ends while the action runs removes it as it ends
    _action_auto_config() {
        find "$HOME/.logs" -name 'seerr-signin.*' > "$HOME/file-during"
        builtin kill -TERM "$(< "$HOME/run-pid")"
    }
    (
        trap _cleanup EXIT
        trap 'exit 143' TERM
        printf '%s\n' "$BASHPID" > "$HOME/run-pid"
        _action_shown
    ) > "$HOME/out" 2>&1
    t_eq 143 "$?"
    [[ -s "$HOME/file-during" ]] || _t_die "there was no file while the action ran"
    t_eq "" "$(find "$HOME/.logs" -name 'seerr-signin.*')" "the file after the run was ended"
}

# --- The two actions about the Seerr in use, while that one is to be set aside ---
# "Configure Subpath Proxy" and "Auto-Configure Apps Now" refuse while "Use the existing setup" is
# not ticked, so the menu does not list them then: not by name, and not by number.

# An install of the original script that is set up, with the proxy option to be turned on, an app
# to link and a sign-in that is ready
s_existing_setup_with_an_app() {
    fx_base; fake_unit seerr.service inactive enabled
    _detect_installed_apps_label() { echo "Radarr"; }
    s_media_ready plex; s_plex_token
}

# Print the actions the menu drew last lists, in their order, as "Install Seerr,Reinstall / Update,..."
s_actions_listed() {
    s_last_drawing | t_shown | sed -n '/^  ACTIONS/,$p' |
        grep -aoE '(Install Seerr|Reinstall / Update|Configure Subpath Proxy|Auto-Configure Apps Now|Status / Help|Restore Backup|Uninstall Seerr|Exit)' |
        paste -sd,
}

test_the_two_actions_about_the_seerr_in_use_are_listed_while_the_existing_setup_is_used() {
    s_existing_setup_with_an_app
    _menu 1 1 < <(printf 'q') > "$HOME/out"
    t_eq "1 1" "$MEDIA_HAS_EXISTING $MEDIA_USE_EXISTING"
    t_eq "Install Seerr,Reinstall / Update,Configure Subpath Proxy,Auto-Configure Apps Now,Status / Help,Uninstall Seerr,Exit" "$(s_actions_listed)"
    t_eq "option key action" "$(s_apps_shown)"
    _menu 1 1 < <(printf '3\n') > "$HOME/out"; t_eq "proxy" "$MENU_ACTION"
    _menu 1 1 < <(printf '4\n') > "$HOME/out"; t_eq "auto_config" "$MENU_ACTION"
    _menu 1 1 < <(printf '5\n') > "$HOME/out"; t_eq "status" "$MENU_ACTION"
}

test_the_two_actions_about_the_seerr_in_use_are_hidden_while_the_existing_setup_is_set_aside() {
    s_existing_setup_with_an_app
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_USE_EXISTING=0
    _menu 1 1 < <(printf 'q') > "$HOME/out"
    t_eq "1 0" "$MEDIA_HAS_EXISTING $MEDIA_USE_EXISTING"
    t_eq "Install Seerr,Reinstall / Update,Status / Help,Uninstall Seerr,Exit" "$(s_actions_listed)"
    local drawing
    drawing="$(s_last_drawing | t_shown)"
    [[ "$drawing" != *"Configure Subpath Proxy"* && "$drawing" != *"Auto-Configure Apps Now"* ]] ||
        _t_die "an action that refuses is named: [$drawing]"
    # The options stay: the proxy with its subnet row, and the apps with their tick and their key
    t_eq "option key" "$(s_apps_shown)"
    t_contains "$drawing" "Use Ombi Subpath Proxy"; t_contains "$drawing" "Subnet Everywhere"
    t_contains "$(s_key_bar)" " o  Proxy"; t_contains "$(s_key_bar)" " s  Subnet"
    # The numbers are those of the actions that are left, and none reaches an action that is hidden
    _menu 1 1 < <(printf '3\n') > "$HOME/out"; t_eq "status" "$MENU_ACTION"
    _menu 1 1 < <(printf '4\n') > "$HOME/out"; t_eq "uninstall" "$MENU_ACTION"
    _menu 1 1 < <(printf '5\n') > "$HOME/out"; t_eq "exit" "$MENU_ACTION"
    _menu 1 1 < <(printf 'jj\n') > "$HOME/out"; t_eq "status" "$MENU_ACTION"
    local n
    for n in 1 2 3 4 5 6 7 8 9; do
        _menu 1 1 < <(printf '%s\n' "$n") > "$HOME/out"
        [[ "$MENU_ACTION" != "proxy" && "$MENU_ACTION" != "auto_config" ]] || _t_die "number $n runs $MENU_ACTION"
    done
    # With the options off there was nothing to hide
    _menu 0 0 < <(printf 'q') > "$HOME/out"
    t_eq "Install Seerr,Reinstall / Update,Status / Help,Uninstall Seerr,Exit" "$(s_actions_listed)"
}

# The tick is taken away on the screen for the media server: the menu that comes back has neither
# action, and has both again once the tick is given back
test_the_two_actions_go_and_come_back_with_the_tick_on_the_screen() {
    s_existing_setup_with_an_app
    # The screen opens on the row of the existing setup: Space takes the tick away, Enter keeps that
    _menu 1 1 < <(printf 'm \nq') > "$HOME/out"
    t_eq "0" "$MEDIA_USE_EXISTING"
    t_contains "$(t_shown < "$HOME/out")" '"Configure Subpath Proxy" and "Auto-Configure Apps Now" are off the menu'
    t_eq "Install Seerr,Reinstall / Update,Status / Help,Uninstall Seerr,Exit" "$(s_actions_listed)"
    # The highlight was on an action that went: it goes to the first row
    MEDIA_USE_EXISTING=1
    _menu 1 1 < <(printf 'jjm \n\n') > "$HOME/out"; t_eq "0 install" "$MEDIA_USE_EXISTING $MENU_ACTION"
    # And stays on one that is still listed
    MEDIA_USE_EXISTING=1
    _menu 1 1 < <(printf 'jm \n\n') > "$HOME/out"; t_eq "0 reinstall" "$MEDIA_USE_EXISTING $MENU_ACTION"
    # With the tick away the screen opens on the server that is chosen: one row up is the tick
    _menu 1 1 < <(printf 'm\033[A \nq') > "$HOME/out"
    t_eq "1 plex" "$MEDIA_USE_EXISTING $MEDIA_CHOICE"
    t_eq "Install Seerr,Reinstall / Update,Configure Subpath Proxy,Auto-Configure Apps Now,Status / Help,Uninstall Seerr,Exit" "$(s_actions_listed)"
}

# The rows counted are the rows drawn, with both actions hidden
test_the_rows_of_the_menu_are_counted_without_the_actions_that_are_hidden() {
    s_existing_setup_with_an_app
    loginctl() { echo "Linger=yes"; }
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_USE_EXISTING=0
    local size layout problems rows
    for size in 24 50; do
        s_term "$size" 80
        layout=compact; [[ "$size" -eq 24 ]] || layout=full
        _menu 1 1 < <(printf 'q') > "$HOME/out"
        rows="$(($(s_drawing | wc -l) + 1))"
        problems=0; [[ "$(cat "$HOME/out")" != *"Problems found"* ]] || problems=1
        t_eq "$(_menu_rows "$layout" 5 1 "$problems" 0)" "$rows" "$size rows, set aside"
        # The compact drawing cuts an action short that is too wide; the full one lets it run on
        [[ "$layout" == "full" ]] || (($(s_widest_row) < 80)) || _t_die "a line is $(s_widest_row) columns wide and runs on"
        MEDIA_USE_EXISTING=1
        _menu 1 1 < <(printf 'q') > "$HOME/out"
        rows="$(($(s_drawing | wc -l) + 1))"
        t_eq "$(_menu_rows "$layout" 7 1 "$problems" 0)" "$rows" "$size rows, in use"
        MEDIA_USE_EXISTING=0
    done
}

# Status / Help and the checks of a change name an action only while the menu lists it
test_what_names_the_two_actions_follows_the_tick_of_the_existing_setup() {
    s_existing_setup_with_an_app; _detect
    t_eq 'run "Configure Subpath Proxy"' "$(_chk_fix_proxy)"
    _menu_opens_with_auto_config || _t_die "not named though the existing setup is used"
    t_contains "$(_chk_fix_old_settings)" 'run "Auto-Configure Apps Now"'
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_USE_EXISTING=0
    t_eq 'run "Reinstall / Update"' "$(_chk_fix_proxy)"
    if _menu_opens_with_auto_config; then _t_die "named while the existing setup is to be set aside"; fi
    t_eq 'run "Reinstall / Update", which offers to use settings.old.json in place of settings.json' "$(_chk_fix_old_settings)"
    # Every check of the proxy, each as it is when it fails
    local check
    for check in _chk_ombi_route _chk_ombi_stopped _chk_proxy_service _chk_proxy_config _chk_port_owner _chk_trust_proxy _chk_proxy_answers; do
        _chk_reset
        "$check" > /dev/null 2>&1
        t_eq 1 "${#CHK_FIX[@]}" "results of $check"
        [[ "${CHK_FIX[0]}" != *"Configure Subpath Proxy"* ]] || _t_die "$check names an action that is not listed: [${CHK_FIX[0]}]"
        MEDIA_USE_EXISTING=1
        _chk_reset
        "$check" > /dev/null 2>&1
        [[ "${CHK_FIX[0]}" != 'run "Reinstall / Update"' ]] || _t_die "$check names the update while the action is listed"
        MEDIA_USE_EXISTING=0
    done
    # The whole of Status / Help, with the install recorded as behind the proxy
    mkdir -p "$HOME/.config/seerr"
    printf '%s\n' USE_OMBI_PROXY=1 AUTO_CONFIG_APPS=1 SEERR_PORT=2725 SEERR_HOST=127.0.0.1 PROXY_PORT=5054 \
        "BASE_PATH=$OMBI_BASE_PATH" > "$HOME/.config/seerr/install.conf"
    local out
    out="$(_action_status 2>&1 | t_shown)"
    t_contains "$out" "Reinstall / Update"
    [[ "$out" != *"Configure Subpath Proxy"* && "$out" != *"Auto-Configure Apps Now"* ]] ||
        _t_die "Status / Help names an action that is not listed: [$out]"
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_USE_EXISTING=1
    out="$(_action_status 2>&1 | t_shown)"
    t_contains "$out" 'run "Configure Subpath Proxy"'
}

# Without an existing setup the tick says nothing, whatever it was left as: both actions are listed
test_the_two_actions_are_listed_where_there_is_no_existing_setup() {
    s_not_set_up_with_an_app
    s_media_ready plex; s_plex_token
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_USE_EXISTING=0
    _menu 1 1 < <(printf 'q') > "$HOME/out"
    t_eq "0 1" "$MEDIA_HAS_EXISTING $MEDIA_USE_EXISTING"
    t_eq "Install Seerr,Reinstall / Update,Configure Subpath Proxy,Auto-Configure Apps Now,Status / Help,Uninstall Seerr,Exit" "$(s_actions_listed)"
    t_eq 'run "Configure Subpath Proxy"' "$(_chk_fix_proxy)"
}
