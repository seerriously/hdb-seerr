#!/bin/bash
# How messages are styled: one colour for addresses and one for files and folders, the lines of a
# step and the boxes of a warning and a notice, and the folding of a line that is too long for the
# terminal.
# shellcheck source=tests/lib.sh
# shellcheck disable=SC2317,SC2329 # tests and their stubs are called by tests/run.sh, not from here

# The styling for a terminal, at a terminal of this width  $1 = columns
s_rich() {
    STYLE_RICH=1
    S_COLS="$1"
    tput() { [[ "${1:-}" != "cols" ]] || printf '%s\n' "$S_COLS"; }
}

# What is not written to a terminal is not touched: a log, a pipe, a variable
test_text_that_does_not_go_to_a_terminal_is_left_as_it_is() {
    fx_none
    local text="Read ~/.logs/seerr.log and open https://host.test/alice/ombi, then run seerr.sh again"
    _style_text "$text" "$C_TEXT" 5
    t_eq "$text" "$REPLY"
    t_contains "$(_warn "$text")" "  ${C_AMBER}${G_VT}${C_RESET}  ${C_TEXT}${text}${C_RESET}"
    # shellcheck disable=SC2034 # read by seerr.sh
    STYLE_RICH=0
    _style_text "$text" "$C_TEXT" 5
    t_eq "$text" "$REPLY"
}

test_every_address_has_one_colour_and_every_file_and_folder_another() {
    fx_none; s_rich 200
    _style_text "Open https://host.test/alice/ombi or http://10.0.0.5:5055." "$C_TEXT" 5
    t_eq "Open ${C_URL}https://host.test/alice/ombi${C_RESET}${C_TEXT} or ${C_URL}http://10.0.0.5:5055${C_RESET}${C_TEXT}." "$REPLY"
    _style_text "Read ~/.logs/seerr.log, /home/alice/seerr (and env.conf)." "$C_MUTED" 5
    t_eq "Read ${C_PATH}~/.logs/seerr.log${C_RESET}${C_MUTED}, ${C_PATH}/home/alice/seerr${C_RESET}${C_MUTED} (and ${C_PATH}env.conf${C_RESET}${C_MUTED})." "$REPLY"
    _style_text 'Files: seerr.sh, proxy.mjs, settings.json, seerr.service, db.sqlite3-wal and "../x/y".' "" 5
    t_eq "Files: ${C_PATH}seerr.sh${C_RESET}, ${C_PATH}proxy.mjs${C_RESET}, ${C_PATH}settings.json${C_RESET}, ${C_PATH}seerr.service${C_RESET}, ${C_PATH}db.sqlite3-wal${C_RESET} and \"${C_PATH}../x/y${C_RESET}\"." "$REPLY"
}

test_words_that_only_look_like_a_file_keep_the_colour_of_the_text() {
    fx_none; s_rich 200
    local text='Run "Reinstall / Update" with Node.js v22.1.0, answer [Y/n] and/or stop/disable Ombi (1/2).'
    _style_text "$text" "$C_TEXT" 5
    t_eq "$text" "$REPLY"
}

# Every helper styles its text the same way, in the colour that helper prints in
test_every_kind_of_message_colours_its_addresses_and_files() {
    fx_none; s_rich 200
    t_eq "  ${C_ACCENT}${G_DIAMOND}${C_RESET}  ${C_TEXT}Writing ${C_PATH}env.conf${C_RESET}${C_TEXT}${C_RESET}" "$(_step "Writing env.conf")"
    t_eq "  ${C_GREEN}${G_DIAMOND}${C_RESET}  ${C_TEXT}Wrote ${C_PATH}env.conf${C_RESET}${C_TEXT}${C_RESET}" "$(_ok "Wrote env.conf")"
    t_eq "     ${C_MUTED}See ${C_URL}https://host.test/x${C_RESET}${C_MUTED}${C_RESET}" "$(_info "See https://host.test/x")"
    t_contains "$(_warn "Could not write /x/y")" "  ${C_AMBER}${G_VT}${C_RESET}  ${C_TEXT}Could not write ${C_PATH}/x/y${C_RESET}${C_TEXT}${C_RESET}"
    t_contains "$(_note "Kept in /x/y")" "  ${C_BLUE}${G_VT}${C_RESET}  ${C_TEXT}Kept in ${C_PATH}/x/y${C_RESET}${C_TEXT}${C_RESET}"
    # shellcheck disable=SC2088 # the text that is printed, not a path
    t_eq "  ${C_TEXT}Logs:          ${C_RESET} ${C_PATH}~/.logs/seerr.log${C_RESET}" "$(_field Logs "~/.logs/seerr.log")"
}

# 40 columns with the text from column 5 leave it 34
test_a_long_line_is_folded_and_goes_on_under_where_the_text_starts() {
    fx_none; s_rich 40
    local out; out="$(_step "one two three four five six seven eight nine ten eleven twelve")"
    t_eq "  ${C_ACCENT}${G_DIAMOND}${C_RESET}  ${C_TEXT}one two three four five six seven"$'\n'"     eight nine ten eleven twelve${C_RESET}" "$out"
    out="$(_info "one two three four five six seven eight")"
    t_eq "     ${C_MUTED}one two three four five six seven"$'\n'"     eight${C_RESET}" "$out"
    # A word longer than the line is not cut
    out="$(_ok "see /a/very/long/folder/name/that/does/not/fit/on/a/line now")"
    t_eq "  ${C_GREEN}${G_DIAMOND}${C_RESET}  ${C_TEXT}see"$'\n'"     ${C_PATH}/a/very/long/folder/name/that/does/not/fit/on/a/line${C_RESET}${C_TEXT}"$'\n'"     now${C_RESET}" "$out"
}

# One mark for every line of a step, and its colour says what the line is
test_the_mark_of_a_step_is_one_diamond_whose_colour_says_what_the_line_is() {
    fx_none; s_rich 200
    t_eq "  ${C_ACCENT}${G_DIAMOND}${C_RESET}  ${C_TEXT}Building${C_RESET}" "$(_step_line step "Building")"
    t_eq "  ${C_GREEN}${G_DIAMOND}${C_RESET}  ${C_TEXT}Built${C_RESET}" "$(_step_line ok "Built")"
    t_eq "$(_step_line step "Building")" "$(_step "Building")" "_step is the short form of a step that begins"
    t_eq "$(_step_line ok "Built")" "$(_ok "Built")" "_ok is the short form of a step that went well"
    [[ "$(_ok "Built")" != *"$G_CHECK"* ]] || _t_die "a step that went well is still marked with a tick"
    # A heading is in the colour of its mark, and what follows it is printed as it is
    t_eq "  ${C_ACCENT}${G_DIAMOND}  Proxy Setup${C_RESET}" "$(_step_head step "Proxy Setup")"
    t_eq "  ${C_GREEN}${G_DIAMOND}  Ready:${C_RESET} there" "$(_step_head ok "Ready:" " there")"
}

test_a_heading_of_a_step_closes_the_gap_above_the_next_row() {
    fx_none; s_rich 200
    GAP_OPEN=1; _step_head step "Proxy Setup" > /dev/null
    t_eq 0 "$GAP_OPEN"
}

# The mark is drawn in one place: _step_line and _step_head, and nothing else in the script
test_no_line_draws_the_mark_of_a_step_by_itself() {
    local src="$T_ROOT/seerr.sh"
    t_eq 1 "$(grep -c '_say .*G_DIAMOND' "$src" || true)" "only _step_line passes the diamond to _say"
    t_eq 1 "$(grep -c 'printf .*G_DIAMOND' "$src" || true)" "only _step_head prints the diamond itself"
    # The tick is left to the row of a check that passed in Status / Help
    t_eq 1 "$(grep -v '^readonly G_CHECK=' "$src" | grep -c 'G_CHECK' || true)" "the tick marks nothing but a check"
    t_contains "$(declare -f _print_ready)" '_step_head ok "Ready:"'
}

# In a box the text is in the same column, and what is folded of it stays behind the border
test_a_long_warning_or_notice_is_folded_inside_its_box() {
    fx_none; s_rich 40
    local out; out="$(_note "one two three four five six seven eight nine ten eleven twelve")"
    t_contains "$out" "  ${C_BLUE}${G_VT}${C_RESET}  ${C_TEXT}one two three four five six seven"$'\033[K\n'"  ${C_BLUE}${G_VT}${C_RESET}  ${C_TEXT}eight nine ten eleven twelve${C_RESET}"
    out="$(_warn "see /a/very/long/folder/name/that/does/not/fit/on/a/line now")"
    t_contains "$out" "  ${C_AMBER}${G_VT}${C_RESET}  ${C_TEXT}see"$'\033[K\n'"  ${C_AMBER}${G_VT}${C_RESET}  ${C_TEXT}${C_PATH}/a/very/long/folder/name/that/does/not/fit/on/a/line${C_RESET}${C_TEXT}"$'\033[K\n'"  ${C_AMBER}${G_VT}${C_RESET}  ${C_TEXT}now${C_RESET}"
}

test_a_terminal_wider_than_110_columns_is_used_up_to_110() {
    fx_none; s_rich 300
    local text="" i out
    for ((i = 0; i < 30; i++)); do text+="word "; done
    out="$(_info "${text% }")"
    # 104 columns for the text: 21 words of 4 letters with the spaces between them take just that
    t_eq 2 "$(wc -l <<< "$out")"
    t_eq "     ${C_MUTED}$(printf 'word %.0s' {1..21} | sed 's/ $//')" "$(head -n 1 <<< "$out")"
}

# An error is in a box titled ERROR, and what is folded of it stays behind the border
test_an_error_is_folded_inside_its_box() {
    fx_none; s_rich 40
    local out; out="$( (_fail "one two three four five six seven eight") 2>&1 )"
    t_contains "$out" "  ${C_RED}${G_TL}${G_HZ}${C_RESET} ${C_RED}${G_DANGER}  ERROR${C_RESET}"
    t_contains "$out" "  ${C_RED}${G_VT}${C_RESET}  ${C_TEXT}one two three four five six seven"$'\033[K\n'"  ${C_RED}${G_VT}${C_RESET}  ${C_TEXT}eight${C_RESET}"
}

# The lines of a text that has several are each set in
test_a_text_of_several_lines_keeps_them() {
    fx_none; s_rich 200
    _style_text "first"$'\n'"second /x/y" "" 5
    t_eq "first"$'\n'"     second ${C_PATH}/x/y${C_RESET}" "$REPLY"
}

# A box whose rows stay as they were written, as the card at the top of the menu: its lines are
# coloured, in the colour each begins in, not folded
test_a_box_with_rows_as_written_colours_its_files_and_is_not_folded() {
    fx_none; s_rich 20
    local out
    out="$(_box "$C_BORDER" "$C_ACCENT" "TITLE" 0 "${C_TEXT}A backup is kept in ~/.config/seerr-backups and more words follow here${C_RESET}")"
    t_contains "$out" "${C_TEXT}A backup is kept in ${C_PATH}~/.config/seerr-backups${C_RESET}${C_TEXT} and more words follow here${C_RESET}"
    t_eq 3 "$(wc -l <<< "$out")"
    # Folded, it is the box of every card, never wider than the terminal
    out="$(_box "$C_BORDER" "$C_ACCENT" "TITLE" 1 "${C_TEXT}A backup is kept in ~/.config/seerr-backups and more words follow here${C_RESET}")"
    t_eq 6 "$(wc -l <<< "$out")"
}

test_a_question_colours_its_files() {
    fx_none; s_rich 200
    _can_ask() { return 0; }
    local out; out="$(_confirm "Remove /x/y?" <<< "n")"
    t_contains "$out" "  Remove ${C_PATH}/x/y${C_RESET}? [y/N]: "
    out="$(_ask_yes "Restore /x/y?" <<< "y")"
    t_contains "$out" "  Restore ${C_PATH}/x/y${C_RESET}? [Y/n] "
}

# Where Seerr is reached is an address like any other
test_the_ready_line_shows_its_address_in_the_colour_of_addresses() {
    fx_ours standalone
    local out; out="$(_print_ready 0)"
    t_contains "$out" "Ready:${C_RESET} ${C_URL}http://"
}

# Standalone, Seerr is reached over plain HTTP. That is said at "Ready", once, as a NOTICE. Not
# behind the proxy, whose address is HTTPS, and not for an address of this machine alone, which no
# network is crossed to reach.
test_ready_says_once_that_a_standalone_address_is_not_encrypted() {
    fx_ours standalone
    local out said="http://10.0.0.5:12345 is plain HTTP, which is not encrypted: a password typed there crosses the network in the clear, as does everything else."
    out="$(_print_ready 0 | t_shown)"
    t_contains "$out" "$said"
    t_contains "$out" 'Behind the subpath proxy ("Use Ombi Subpath Proxy" in the menu) Seerr is reached over HTTPS instead.'
    t_eq 1 "$(grep -c 'NOTICE' <<< "$out")" "$out"
    t_eq 1 "$(grep -c 'not encrypted' <<< "$out")" "$out"
    # Under the address, not above it
    [[ "${out%%NOTICE*}" == *"Ready:"* ]] || _t_die "the notice came before the address: $out"
    t_boxes_stand_alone "$(_print_ready 0)"
    # Only the subnet reaches it, so the way in from elsewhere is said
    t_contains "$out" "ssh -L 12345:10.0.0.5:12345 $(whoami)@host.test"
    t_contains "$out" "http://localhost:12345"
    sed -i '/^HOST=/d' "$HOME/seerr/env.conf"
    local host
    for host in 127.0.0.1 localhost ::1; do
        echo "HOST=$host" >> "$HOME/seerr/env.conf"
        out="$(_print_ready 0)"
        [[ "$out" != *"NOTICE"* && "$out" != *"encrypted"* ]] || _t_die "said of $host, which no network is crossed to reach"
        sed -i '/^HOST=/d' "$HOME/seerr/env.conf"
    done
    fx_ours proxy
    out="$(_print_ready 1)"
    t_contains "$out" "https://host.test$OMBI_BASE_PATH"
    [[ "$out" != *"NOTICE"* && "$out" != *"encrypted"* ]] || _t_die "said of an HTTPS address"
}

# On every interface Seerr is open to the web: a WARNING at "Ready", and a DANGER box while nobody
# has signed in, as the first who does becomes its administrator
test_ready_warns_of_a_seerr_that_is_open_to_the_web() {
    fx_ours standalone; sed -i '/^HOST=/d' "$HOME/seerr/env.conf"
    local out state
    for state in 1 unknown; do
        MEDIA_SEERR_SET_UP="$state"
        out="$(_print_ready 0 | t_shown)"
        t_contains "$out" "Seerr is open to the web: anyone can reach http://host.test:12345"
        t_contains "$out" "not encrypted"; t_contains "$out" "Subnet Everywhere"
        t_eq "1 0 0" "$(grep -c WARNING <<< "$out") $(grep -c DANGER <<< "$out") $(grep -c NOTICE <<< "$out")" "$out"
        t_boxes_stand_alone "$(_print_ready 0)"
    done
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_SEERR_SET_UP=0
    out="$(_print_ready 0 | t_shown)"
    t_contains "$out" "Seerr is open to the web and nobody has signed in to it yet: the first who does becomes its administrator."
    t_contains "$out" "Sign in now at http://host.test:12345"; t_contains "$out" "not encrypted"
    t_eq "0 1 0" "$(grep -c WARNING <<< "$out") $(grep -c DANGER <<< "$out") $(grep -c NOTICE <<< "$out")" "$out"
}
