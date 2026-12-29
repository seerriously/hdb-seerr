#!/bin/bash
# How messages are styled: one colour for addresses and one for files and folders, the two
# admonitions, and the folding of a line that is too long for the terminal.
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
    t_eq "  ${C_AMBER}${G_WARN}${C_RESET}  ${C_AMBER}${text}${C_RESET}" "$(_warn "$text")"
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
    t_eq "  ${C_GREEN}${G_CHECK}${C_RESET}  ${C_TEXT}Wrote ${C_PATH}env.conf${C_RESET}${C_TEXT}${C_RESET}" "$(_ok "Wrote env.conf")"
    t_eq "     ${C_MUTED}See ${C_URL}https://host.test/x${C_RESET}${C_MUTED}${C_RESET}" "$(_info "See https://host.test/x")"
    t_eq "  ${C_AMBER}${G_WARN}${C_RESET}  ${C_AMBER}Could not write ${C_PATH}/x/y${C_RESET}${C_AMBER}${C_RESET}" "$(_warn "Could not write /x/y")"
    t_eq "  ${C_CYAN}${G_INFO}${C_RESET}  ${C_TEXT}Kept in ${C_PATH}/x/y${C_RESET}${C_TEXT}${C_RESET}" "$(_note "Kept in /x/y")"
    # shellcheck disable=SC2088 # the text that is printed, not a path
    t_eq "  ${C_TEXT}Logs:          ${C_RESET} ${C_PATH}~/.logs/seerr.log${C_RESET}" "$(_field Logs "~/.logs/seerr.log")"
}

# 40 columns with the text from column 5 leave it 34
test_a_long_line_is_folded_and_goes_on_under_where_the_text_starts() {
    fx_none; s_rich 40
    local out; out="$(_note "one two three four five six seven eight nine ten eleven twelve")"
    t_eq "  ${C_CYAN}${G_INFO}${C_RESET}  ${C_TEXT}one two three four five six seven"$'\n'"     eight nine ten eleven twelve${C_RESET}" "$out"
    out="$(_info "one two three four five six seven eight")"
    t_eq "     ${C_MUTED}one two three four five six seven"$'\n'"     eight${C_RESET}" "$out"
    # A word longer than the line is not cut
    out="$(_warn "see /a/very/long/folder/name/that/does/not/fit/on/a/line now")"
    t_eq "  ${C_AMBER}${G_WARN}${C_RESET}  ${C_AMBER}see"$'\n'"     ${C_PATH}/a/very/long/folder/name/that/does/not/fit/on/a/line${C_RESET}${C_AMBER}"$'\n'"     now${C_RESET}" "$out"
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

# "ERROR: " takes 7 of the first line's columns, and the lines after it start under the mark's text
test_an_error_is_folded_with_room_for_its_label() {
    fx_none; s_rich 40
    local out; out="$( (_fail "one two three four five six seven eight") 2>&1 )"
    t_contains "$out" "ERROR:${C_RESET} ${C_TEXT}one two three four five six"$'\n'"     seven eight${C_RESET}"
}

# The lines of a text that has several are each set in
test_a_text_of_several_lines_keeps_them() {
    fx_none; s_rich 200
    _style_text "first"$'\n'"second /x/y" "" 5
    t_eq "first"$'\n'"     second ${C_PATH}/x/y${C_RESET}" "$REPLY"
}

# A card is as wide as it was drawn: its lines are coloured, in the colour each begins in, not folded
test_a_card_colours_its_files_and_is_not_folded() {
    fx_none; s_rich 20
    local out
    out="$(_draw_card "$C_BORDER" "$C_ACCENT" "TITLE" "${C_TEXT}A backup is kept in ~/.config/seerr-backups and more words follow here${C_RESET}")"
    t_contains "$out" "${C_TEXT}A backup is kept in ${C_PATH}~/.config/seerr-backups${C_RESET}${C_TEXT} and more words follow here${C_RESET}"
    t_eq 3 "$(wc -l <<< "$out")"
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
