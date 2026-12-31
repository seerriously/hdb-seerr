#!/bin/bash
# The one box that every notice, tip, warning and danger message is drawn in: its five kinds, each
# with a title, a mark and a colour of its own, the one indent, the folding inside the box, and the
# one blank row that stands above and below it.
# shellcheck source=tests/lib.sh
# shellcheck disable=SC2317,SC2329 # tests and their stubs are called by tests/run.sh, not from here

# The styling for a terminal, at a terminal of this width  $1 = columns
a_rich() {
    STYLE_RICH=1
    A_COLS="$1"
    tput() { [[ "${1:-}" != "cols" ]] || printf '%s\n' "$A_COLS"; }
}

# What is read on the screen: without the colours and without the codes that clear a row
a_plain() {
    sed -e 's/\x1b\[[0-9;]*[mK]//g'
}

# Everything a command printed, the blank rows at its end as well, as it is read  $1... = the command
a_shown() {
    "$@" | a_plain
    printf 'END\n'
}

# The rule that closes a box  $1 = how many columns it is long
a_rule() {
    local out="" i
    for ((i = 0; i < $1; i++)); do out+="$G_HZ"; done
    printf '%s' "$out"
}

# Fails unless every row of a box starts in the one column: the border in column 3, the text in
# column 6. The blank rows are left out.  $1 = the box as it is read  $2 = the widest a row may be
a_check_columns() {
    local row n=0
    local LC_ALL=C.UTF-8
    while IFS= read -r row; do
        [[ -n "$row" ]] || continue
        n=$((n + 1))
        ((${#row} <= $2)) || _t_die "a row of ${#row} columns, wider than $2: [$row]"
        case "$row" in
            "  ${G_TL}${G_HZ} "*) ((n == 1)) || _t_die "a second title row: [$row]" ;;
            "  ${G_BL}${G_HZ}"*) ;;
            "  ${G_VT}  "[![:space:]]*) ;;
            "  ${G_VT}    "[![:space:]]*) ;; # under the text of a bullet
            *) _t_die "a row that does not start in the columns of the box: [$row]" ;;
        esac
    done <<< "$1"
    ((n >= 3)) || _t_die "a box has at least three rows, this one has $n"
}

test_the_five_marks_are_five_characters_of_their_own() {
    fx_none
    t_eq $'\xe2\x84\xb9' "$G_INFO" "U+2139"
    t_eq $'\xe2\x98\xbc' "$G_TIP" "U+263C"
    t_eq $'\xe2\x80\xbc' "$G_NOTICE" "U+203C"
    t_eq $'\xe2\x9a\xa0' "$G_WARN" "U+26A0"
    t_eq $'\xe2\x9c\x98' "$G_DANGER" "U+2718"
}

# Each kind in full, as it is written where there is no terminal: a blank row, the title behind its
# mark, the text behind the border, the rule, a blank row
test_each_kind_has_its_title_its_mark_and_its_colour() {
    fx_none
    local kind color mark title
    while read -r kind color mark title; do
        t_eq $'\033[K\n'"  ${color}${G_TL}${G_HZ}${C_RESET} ${color}${mark}  ${title}${C_RESET}"$'\033[K\n'"  ${color}${G_VT}${C_RESET}  ${C_TEXT}Some text${C_RESET}"$'\033[K\n'"  ${color}${G_BL}$(a_rule 70)${C_RESET}"$'\033[K\n\033[K\nEND' \
            "$(_admonition "$kind" "Some text"; printf 'END')" "$kind"
    done << EOF
info $C_BLUE $G_INFO INFO
tip $C_GREEN $G_TIP TIP
notice $C_ACCENT $G_NOTICE NOTICE
warning $C_AMBER $G_WARN WARNING
danger $C_RED $G_DANGER DANGER
EOF
}

test_the_five_kinds_have_five_colours() {
    fx_none
    t_eq 5 "$(printf '%s\n' "$C_BLUE" "$C_GREEN" "$C_ACCENT" "$C_AMBER" "$C_RED" | sort -u | wc -l | tr -d ' ')"
}

test_every_further_text_is_a_row_of_its_own() {
    fx_none
    t_eq $'\n'"  ${G_TL}${G_HZ} ${G_WARN}  WARNING"$'\n'"  ${G_VT}  first"$'\n'"  ${G_VT}  ${G_BULLET} second"$'\n'"  ${G_VT}  third"$'\n'"  ${G_BL}$(a_rule 70)"$'\n\nEND' \
        "$(a_shown _admonition warning "first" "${G_BULLET} second" "third")"
}

# A text of several lines gets a row for each of them, each behind the border
test_a_text_of_several_lines_has_each_behind_the_border() {
    fx_none
    local out; out="$(a_shown _admonition info "first"$'\n'"second")"
    t_contains "$out" "  ${G_VT}  first"$'\n'"  ${G_VT}  second"$'\n'"  ${G_BL}"
    a_rich 80
    out="$(a_shown _admonition info "first"$'\n'"second")"
    t_contains "$out" "  ${G_VT}  first"$'\n'"  ${G_VT}  second"$'\n'"  ${G_BL}"
}

# -t gives the box a title of its own; the mark and the colour stay those of the kind
test_a_box_can_have_a_title_of_its_own() {
    fx_none
    local out; out="$(_admonition danger -t "UNINSTALL SEERR" "This removes Seerr")"
    t_contains "$out" "  ${C_RED}${G_TL}${G_HZ}${C_RESET} ${C_RED}${G_DANGER}  UNINSTALL SEERR${C_RESET}"
    [[ "$out" != *DANGER* ]] || _t_die "the title of the kind is there as well"
    # What follows -- is text, whatever it looks like
    out="$(a_shown _admonition info -- "-t")"
    t_contains "$out" "  ${G_VT}  -t"$'\n'
    t_contains "$out" "INFO"
}

# A row that begins in a colour keeps it, as the rows of the cards do
test_a_row_keeps_the_colour_it_begins_in() {
    fx_none; a_rich 200
    local out; out="$(_admonition danger "${C_MUTED}${G_BULLET} ~/seerr + units${C_RESET}" "Kept in /x/y")"
    t_contains "$out" "  ${C_RED}${G_VT}${C_RESET}  ${C_MUTED}${G_BULLET} ${C_PATH}~/seerr${C_RESET}${C_MUTED} + units${C_RESET}"
    t_contains "$out" "  ${C_RED}${G_VT}${C_RESET}  ${C_TEXT}Kept in ${C_PATH}/x/y${C_RESET}${C_TEXT}${C_RESET}"
}

test_a_long_text_is_folded_inside_the_box_at_80_columns() {
    fx_none; a_rich 80
    local text="" i out
    for ((i = 1; i <= 30; i++)); do text+="word$i "; done
    out="$(_admonition warning "${text% }" | a_plain)"
    # 68 columns of text: from column 6 to the end of the rule
    t_contains "$out" "  ${G_VT}  word1 word2 word3 word4 word5 word6 word7 word8 word9 word10 word11"$'\n'"  ${G_VT}  word12 word13"
    t_contains "$out" "  ${G_BL}$(a_rule 70)"
    t_eq 7 "$(wc -l <<< "$out" | tr -d ' ')" "a blank row, the title, four rows of text and the rule; the blank row at the end is not kept"
    a_check_columns "$out" 73
    # A text of 68 columns is one row, and one of 69 is two
    t_eq 5 "$(_admonition info "$(printf 'x%.0s' {1..30}) $(printf 'y%.0s' {1..37})" | a_plain | wc -l | tr -d ' ')"
    t_eq 6 "$(_admonition info "$(printf 'x%.0s' {1..30}) $(printf 'y%.0s' {1..38})" | a_plain | wc -l | tr -d ' ')"
    # A wider terminal does not make the box wider
    a_rich 200
    t_eq "$out" "$(_admonition warning "${text% }" | a_plain)"
}

test_a_long_text_is_folded_inside_the_box_at_40_columns() {
    fx_none; a_rich 40
    local out kind
    for kind in info tip notice warning danger; do
        out="$(_admonition "$kind" "one two three four five six seven eight nine ten eleven twelve" | a_plain)"
        # 40 columns leave the text 34
        t_contains "$out" "  ${G_VT}  one two three four five six seven"$'\n'"  ${G_VT}  eight nine ten eleven twelve"$'\n'"  ${G_BL}$(a_rule 36)"
        a_check_columns "$out" 39
    done
    # A word longer than the row is not cut
    out="$(_admonition warning "see /a/very/long/folder/name/that/does/not/fit/on/a/line now" | a_plain)"
    t_contains "$out" "  ${G_VT}  see"$'\n'"  ${G_VT}  /a/very/long/folder/name/that/does/not/fit/on/a/line"$'\n'"  ${G_VT}  now"
}

# The rows after the first of a folded bullet start under its text, not under its mark
test_a_folded_bullet_goes_on_under_its_text() {
    fx_none; a_rich 40
    local out
    out="$(_admonition warning "Start with:" "${G_BULLET} one two three four five six seven eight nine" "- one two three four five six seven eight nine" | a_plain)"
    t_contains "$out" "  ${G_VT}  ${G_BULLET} one two three four five six"$'\n'"  ${G_VT}    seven eight nine"$'\n'"  ${G_VT}  - one two three four five six"$'\n'"  ${G_VT}    seven eight nine"$'\n'"  ${G_BL}"
    a_check_columns "$out" 39
}

test_the_colour_of_a_row_goes_on_after_a_fold() {
    fx_none; a_rich 40
    local out; out="$(_admonition notice "one two three four five six seven eight")"
    t_contains "$out" "  ${C_ACCENT}${G_VT}${C_RESET}  ${C_TEXT}one two three four five six seven"$'\033[K\n'"  ${C_ACCENT}${G_VT}${C_RESET}  ${C_TEXT}eight${C_RESET}"$'\033[K\n'
}

test_nothing_is_folded_where_there_is_no_terminal() {
    fx_none
    local text="" i out
    for ((i = 1; i <= 40; i++)); do text+="word$i "; done
    out="$(_admonition warning "${text% } ~/.logs/seerr.log")"
    t_contains "$out" "  ${C_AMBER}${G_VT}${C_RESET}  ${C_TEXT}${text% } ~/.logs/seerr.log${C_RESET}"
    t_eq 5 "$(wc -l <<< "$out" | tr -d ' ')"
    # shellcheck disable=SC2034 # read by seerr.sh
    STYLE_RICH=0
    t_eq "$out" "$(_admonition warning "${text% } ~/.logs/seerr.log")"
}

# -r leaves the rows as they were written, for a screen that counts its rows
test_rows_as_written_are_not_folded_at_a_terminal() {
    fx_none; a_rich 40
    local out; out="$(_admonition warning -r -t "DISCLAIMER" "one two three four five six seven eight nine ten in ~/seerr" | a_plain)"
    t_contains "$out" "  ${G_VT}  one two three four five six seven eight nine ten in ~/seerr"$'\n'"  ${G_BL}"
    t_eq 4 "$(wc -l <<< "$out" | tr -d ' ')"
}

test_a_box_has_one_blank_row_above_it_and_one_below() {
    fx_none
    local out; out="$(a_shown _admonition tip "Some text")"
    t_eq $'\n'"  ${G_TL}${G_HZ} ${G_TIP}  TIP"$'\n'"  ${G_VT}  Some text"$'\n'"  ${G_BL}$(a_rule 70)"$'\n\nEND' "$out"
}

s_two_boxes() {
    _step "Before"
    _admonition warning "First"
    _admonition info "Second"
    _ok "After"
}

test_two_boxes_have_one_blank_row_between_them() {
    fx_none
    local out; out="$(a_shown s_two_boxes)"
    t_eq "  ${G_DIAMOND}  Before"$'\n\n'"  ${G_TL}${G_HZ} ${G_WARN}  WARNING"$'\n'"  ${G_VT}  First"$'\n'"  ${G_BL}$(a_rule 70)"$'\n\n'"  ${G_TL}${G_HZ} ${G_INFO}  INFO"$'\n'"  ${G_VT}  Second"$'\n'"  ${G_BL}$(a_rule 70)"$'\n\n'"  ${G_DIAMOND}  After"$'\nEND' "$out"
}

s_box_between_gaps() {
    _heading "Before"
    _gap
    _gap
    _admonition danger "Text"
    _gap
    _info "After"
}

# A caller that leaves a blank row of its own with _gap gets one blank row, not two
test_a_blank_row_of_the_caller_is_not_doubled() {
    fx_none
    local out; out="$(a_shown s_box_between_gaps)"
    t_eq "  Before"$'\n\n'"  ${G_TL}${G_HZ} ${G_DANGER}  DANGER"$'\n'"  ${G_VT}  Text"$'\n'"  ${G_BL}$(a_rule 70)"$'\n\n'"     After"$'\nEND' "$out"
}

s_box_then_confirm() {
    _admonition warning "Read this"
    _confirm "Go on?"
}

s_box_then_ask_yes() {
    _admonition notice "Read this"
    _ask_yes "Go on?"
}

test_a_question_after_a_box_has_one_blank_row_above_it() {
    fx_none
    _can_ask() { return 0; }
    local out; out="$(a_shown s_box_then_confirm <<< "n")"
    t_contains "$out" "  ${G_BL}$(a_rule 70)"$'\n\n'"  Go on? [y/N]: END"
    out="$(a_shown s_box_then_ask_yes <<< "y")"
    t_contains "$out" "  ${G_BL}$(a_rule 70)"$'\n\n'"  Go on? [Y/n] END"
}

s_question_then_box() {
    _confirm "Go on?" || true
    _admonition warning "Not done"
}

# What a helper printed is no blank row: the box that follows leaves one
test_a_box_after_a_question_has_one_blank_row_above_it() {
    fx_none
    _can_ask() { return 0; }
    local out; out="$(a_shown s_question_then_box <<< "n")"
    t_contains "$out" "  Go on? [y/N]: "$'\n'"  ${G_TL}${G_HZ} ${G_WARN}  WARNING"
}

test_a_box_goes_to_the_stream_of_its_caller() {
    fx_none
    _admonition warning "Some text" > "$HOME/out" 2> "$HOME/err"
    t_contains "$(cat "$HOME/out")" "  ${C_TEXT}Some text${C_RESET}"
    t_eq "" "$(cat "$HOME/err")"
    # A caller that writes its messages to standard error sends the box there
    { _admonition warning "Some text" >&2; } > "$HOME/out" 2> "$HOME/err"
    t_eq "" "$(cat "$HOME/out")"
    t_contains "$(cat "$HOME/err")" "  ${C_TEXT}Some text${C_RESET}"
}

# --- The short forms and the error ---------------------------------------------

test_the_short_forms_draw_the_box_of_their_kind() {
    fx_none
    t_eq "$(_admonition info "Kept in /x/y")" "$(_note "Kept in /x/y")"
    t_eq "$(_admonition tip "Kept in /x/y")" "$(_tip "Kept in /x/y")"
    t_eq "$(_admonition notice "Kept in /x/y")" "$(_notice "Kept in /x/y")"
    t_eq "$(_admonition warning "Kept in /x/y")" "$(_warn "Kept in /x/y")"
    t_eq "$(_admonition danger "Kept in /x/y")" "$(_danger "Kept in /x/y")"
    t_contains "$(_warn "Kept in /x/y")" "${C_AMBER}${G_WARN}  WARNING${C_RESET}"
    t_contains "$(_note "Kept in /x/y")" "${C_BLUE}${G_INFO}  INFO${C_RESET}"
    # Each further text is a row of the same box
    t_eq "$(_admonition warning "One" "${G_BULLET} two")" "$(_warn "One" "${G_BULLET} two")"
    # A text is never read as an option
    t_contains "$(_warn "-r")" "  ${C_TEXT}-r${C_RESET}"
    t_contains "$(_note "-t")" "  ${C_TEXT}-t${C_RESET}"
}

# An error is the box of a danger, titled ERROR, on standard error, and it ends the run as before
test_an_error_is_a_box_on_standard_error_that_ends_the_run() {
    fx_none
    ( _fail "It broke in /x/y"; echo "went on" ) > "$HOME/out" 2> "$HOME/err"; t_eq 1 "$?"
    t_eq "" "$(cat "$HOME/out")"
    local err; err="$(cat "$HOME/err")"
    t_contains "$err" "  ${C_RED}${G_TL}${G_HZ}${C_RESET} ${C_RED}${G_DANGER}  ERROR${C_RESET}"
    t_contains "$err" "  ${C_RED}${G_VT}${C_RESET}  ${C_TEXT}It broke in /x/y${C_RESET}"
    [[ "$err" != *DANGER* ]] || _t_die "the title of the kind is there as well"
    t_boxes_stand_alone "$err"
    t_eq $'\n'"  ${G_TL}${G_HZ} ${G_DANGER}  ERROR"$'\n'"  ${G_VT}  It broke in /x/y"$'\n'"  ${G_BL}$(a_rule 70)" "$(a_plain < "$HOME/err")"
}

# The last lines of the log follow the box as before, under its blank row
test_the_log_follows_the_box_of_an_error() {
    fx_none
    # shellcheck disable=SC2034 # read by seerr.sh
    LOG_STARTED=1
    # shellcheck disable=SC2154 # set by seerr.sh
    echo "a line of the log" > "$log"
    ( _fail "It broke" ) > "$HOME/out" 2> "$HOME/err"; t_eq 1 "$?"
    t_contains "$(a_plain < "$HOME/err")" "  ${G_BL}$(a_rule 70)"$'\n\n'"  --- Last 20 lines of $log ---"$'\n'"a line of the log"
}

# --- The cards -----------------------------------------------------------------

# What an uninstall removes is said in the box of a danger, under a title of its own
test_the_card_of_an_uninstall_is_the_box_of_a_danger() {
    fx_ours standalone
    _can_ask() { return 0; }
    local out; out="$(_confirm_uninstall <<< "n")"
    t_contains "$out" "  ${C_RED}${G_TL}${G_HZ}${C_RESET} ${C_RED}${G_DANGER}  UNINSTALL SEERR${C_RESET}"
    t_contains "$out" "  ${C_RED}${G_VT}${C_RESET}  ${C_TEXT}This removes Seerr together with its settings and database:${C_RESET}"
    t_contains "$out" "  ${C_RED}${G_VT}${C_RESET}  ${C_MUTED}${G_BULLET} ~/seerr + ~/.config/seerr + systemd units + lock/runtime logs${C_RESET}"
    t_boxes_stand_alone "$out"
    t_contains "$(a_plain <<< "$out")" "  ${G_BL}$(a_rule 70)"$'\n\n'"  Uninstall Seerr and delete its settings? [y/N]: "
    [[ "$(a_plain <<< "$out")" == $'\n'"  ${G_TL}"* ]] || _t_die "the card does not start with one blank row"
    # shellcheck disable=SC2034 # read by seerr.sh
    UNINSTALL_OMBI=1
    out="$(_confirm_uninstall <<< "n")"
    t_contains "$out" "${C_RED}${G_DANGER}  UNINSTALL SEERR AND OMBI${C_RESET}"
}

# At a terminal a row of the card that is too long is folded inside it, under the text of its bullet
test_the_card_of_an_uninstall_folds_a_long_row_inside_the_box() {
    fx_ours standalone; a_rich 60
    _can_ask() { return 0; }
    local out; out="$(_confirm_uninstall <<< "n" | a_plain)"
    t_contains "$out" "  ${G_VT}  ${G_BULLET} ~/seerr + ~/.config/seerr + systemd units +"$'\n'"  ${G_VT}    lock/runtime logs"$'\n'
    a_check_columns "${out%  Uninstall Seerr and delete*}" 59
}

test_the_options_of_an_uninstall_open_with_the_box_of_a_danger() {
    fx_ours proxy
    local out; out="$(_uninstall_options 1 < <(printf 'q'))"
    out="${out%%$'\033[J'*}"
    t_contains "$out" "  ${C_RED}${G_TL}${G_HZ}${C_RESET} ${C_RED}${G_DANGER}  UNINSTALL SEERR${C_RESET}"
    t_contains "$out" "  ${C_RED}${G_VT}${C_RESET}  ${C_TEXT}An uninstall always removes Seerr with its settings and database:${C_RESET}"
    t_contains "$out" "  ${C_BLUE}${G_TL}${G_HZ}${C_RESET} ${C_BLUE}${G_INFO}  INFO${C_RESET}"
    t_boxes_stand_alone "$out"
}

# That Ombi is turned off is said in the box of a warning, under a title of its own
test_the_confirmation_of_ombi_is_the_box_of_a_warning() {
    fx_none
    _can_ask() { return 0; }
    local out arg
    for arg in 0 1; do
        out="$( (_confirm_ombi_disable "$arg") <<< "y" 2>&1)"
        t_contains "$out" "  ${C_AMBER}${G_TL}${G_HZ}${C_RESET} ${C_AMBER}${G_WARN}  OMBI PROXY CONFIRMATION${C_RESET}"
        t_contains "$out" "  ${C_AMBER}${G_VT}${C_RESET}  ${C_TEXT}"
        t_boxes_stand_alone "$out"
        t_contains "$(a_plain <<< "$out")" "  ${G_BL}$(a_rule 70)"$'\n\n'"  Accept that Ombi will be "
    done
    # A no is a warning in a box of its own. The Enter that ends the answer is not in what was
    # printed: the row of the question ends, and one blank row follows it.
    out="$( (_confirm_ombi_disable 0) <<< "n" 2>&1)"
    t_contains "$(a_plain <<< "$out")" "proceed? [y/N]: "$'\n'"  ${G_TL}${G_HZ} ${G_WARN}  WARNING"$'\n'"  ${G_VT}  Aborted. Ombi was not modified."
}

# Nothing but _box draws the corners of a box, and no other function draws a card
test_one_place_draws_every_box() {
    fx_none
    ! declare -F _draw_card > /dev/null || _t_die "a second function that draws a box"
    # shellcheck disable=SC2016 # the two names as the script writes them
    t_eq "1 1" "$(grep -c '"\$G_TL"' "$T_ROOT/seerr.sh") $(grep -c '"\$G_BL"' "$T_ROOT/seerr.sh")"
}

# --- Warnings that belong together are one box ---------------------------------

# How many boxes there are in what was printed  $1 = what was printed
a_boxes() {
    grep -c "$G_TL" <<< "$1"
}

# Each path that could not be removed, and that the removal is not complete: one box, a row each
test_what_could_not_be_removed_is_one_box_with_what_that_means() {
    fx_ours standalone
    rm() { [[ "${!#}" == "$SEERR_DIR" || "${!#}" == "$CONFIG_DIR" ]] || command rm "$@"; }
    local out; out="$(_remove 2>&1)"; t_eq 1 "$?"
    t_eq 1 "$(a_boxes "$out")"
    t_contains "$(a_plain <<< "$out")" "  ${G_TL}${G_HZ} ${G_WARN}  WARNING"$'\n'"  ${G_VT}  Could not remove $HOME/seerr (check permissions)"$'\n'"  ${G_VT}  Could not remove $HOME/.config/seerr (check permissions)"$'\n'"  ${G_VT}  Seerr was not removed completely: see above for what is left"$'\n'"  ${G_BL}"
    t_boxes_stand_alone "$out"
}

test_the_logs_that_could_not_be_removed_are_one_box() {
    fx_none
    mkdir -p "$LOG_DIR"; : > "$LOG_DIR/seerr.log"; : > "$LOG_DIR/seerr.log.1"
    rm() { [[ "${!#}" == "$LOG_DIR"/seerr.log* ]] || command rm "$@"; }
    local out; out="$(_uninstall_leftovers 2>&1)"; t_eq 1 "$?"
    t_eq 1 "$(a_boxes "$out")"
    t_contains "$(a_plain <<< "$out")" "  ${G_VT}  Could not remove $LOG_DIR/seerr.log (check permissions)"$'\n'"  ${G_VT}  Could not remove $LOG_DIR/seerr.log.1 (check permissions)"$'\n'"  ${G_BL}"
    t_boxes_stand_alone "$out"
}

# The backups that cannot be restored are named in one box under the list, not between its rows
test_the_damaged_backups_are_one_box_under_the_list() {
    fx_ours standalone
    local d
    for d in 20260101-000000-update 20260201-000000-update 20260301-000000-update; do
        mkdir -p "$BACKUP_ROOT/$d"; printf 'KIND=full\n' > "$BACKUP_ROOT/$d/manifest"
    done
    _restore_usable() { [[ "$1" == *20260201* ]]; }
    local out; out="$(_restore_choose_backup "" 2>&1 < /dev/null)"
    t_eq 1 "$(a_boxes "$out")"
    out="$(a_plain <<< "$out")"
    t_contains "$out" "  Backups, newest first:"$'\n'"  1) "
    t_contains "$out" $'\n\n'"  ${G_TL}${G_HZ} ${G_WARN}  WARNING"$'\n'"  ${G_VT}  damaged, cannot be restored: $BACKUP_ROOT/20260301-000000-update"$'\n'"  ${G_VT}  damaged, cannot be restored: $BACKUP_ROOT/20260101-000000-update"$'\n'"  ${G_BL}"
    t_boxes_stand_alone "$out"
}

# No source for the subnet address: that its file is missing and that no address was found are one box
test_what_is_said_of_a_subnet_address_that_was_not_found_is_one_box() {
    fx_none
    _find_radarr_xml() { return 1; }
    _find_sonarr_xml() { return 1; }
    local out; out="$(_resolve_subnet_ip 2>&1)"
    t_contains "$out" "Could not determine your subnet IP"
    t_eq 1 "$(a_boxes "$out")"
    t_contains "$(a_plain <<< "$out")" "  ${G_VT}  $HOME/.install/subnet.lock not found — checking the other sources"$'\n'"  ${G_VT}  Could not determine your subnet IP"
    t_boxes_stand_alone "$out"
}

# --- What is not shown, and what an interrupt leaves ---------------------------

s_quiet_after_a_step() {
    _step "Before"
    _quietly _warn "Not shown"
    _admonition info "Shown"
}

s_quiet_after_a_gap() {
    _step "Before"
    _gap
    _quietly _ok "Not shown"
    _admonition info "Shown"
}

# What runs with its output thrown away prints no row, so it does not count as the row above: the
# box that follows has its one blank row, whether a box or a line was the last thing not shown
test_what_runs_without_output_does_not_count_as_the_row_above() {
    fx_none
    local want
    want="  ${G_DIAMOND}  Before"$'\n\n'"  ${G_TL}${G_HZ} ${G_INFO}  INFO"$'\n'"  ${G_VT}  Shown"$'\n'"  ${G_BL}$(a_rule 70)"$'\n\nEND'
    t_eq "$want" "$(a_shown s_quiet_after_a_step)"
    t_eq "$want" "$(a_shown s_quiet_after_a_gap)"
    _quietly true; t_eq 0 "$?"
    _quietly false; t_eq 1 "$?"
    t_eq "" "$(_quietly _warn "Not shown" 2>&1)"
}

# The search for the subnet address is run without output where only its result is wanted
test_the_search_for_the_subnet_address_is_run_without_output_through_the_one_function() {
    t_eq "0 5" "$(grep -c '_resolve_subnet_ip > /dev/null' "$T_ROOT/seerr.sh") $(grep -c '_quietly _resolve_subnet_ip$' "$T_ROOT/seerr.sh")"
}

s_log_between_boxes() {
    _admonition warning "Before"
    _log_lines 20 "$1"
    _admonition info "After"
}

# The last lines of a log under a box. A log that is empty or not there prints nothing, so the box
# that follows is one blank row below the first, not two
test_a_log_without_lines_leaves_one_blank_row_between_the_boxes() {
    fx_none
    local first second
    first="  ${G_TL}${G_HZ} ${G_WARN}  WARNING"$'\n'"  ${G_VT}  Before"$'\n'"  ${G_BL}$(a_rule 70)"
    second="  ${G_TL}${G_HZ} ${G_INFO}  INFO"$'\n'"  ${G_VT}  After"$'\n'"  ${G_BL}$(a_rule 70)"
    t_eq $'\n'"$first"$'\n\n'"$second"$'\n\nEND' "$(a_shown s_log_between_boxes "$HOME/no.log")"
    : > "$HOME/empty.log"
    t_eq $'\n'"$first"$'\n\n'"$second"$'\n\nEND' "$(a_shown s_log_between_boxes "$HOME/empty.log")"
    printf 'line %s\n' 1 2 3 > "$HOME/some.log"
    t_eq $'\n'"$first"$'\n\nline 2\nline 3\n\n'"$second"$'\n\nEND' "$(a_shown s_log_between_boxes_last_two "$HOME/some.log")"
}

s_log_between_boxes_last_two() {
    _admonition warning "Before"
    _log_lines 2 "$1"
    _admonition info "After"
}

# $1 = the status the run ends with
s_ends_after_a_box() (
    trap _cleanup EXIT
    _admonition warning "Before"
    # shellcheck disable=SC2034 # read by seerr.sh
    UNINSTALL_OMBI_GONE=1
    exit "$1"
)

# At a terminal an interrupt leaves "^C" in the row the cursor is in, which after a box is the blank
# row below it. What the run says next starts a row further down, so that the corner of its box does
# not share a row with "^C". Without a terminal, and for any other end, there is the one blank row.
test_what_is_said_after_an_interrupt_at_a_terminal_starts_below_the_row_of_the_interrupt() {
    fx_none
    local rule next
    rule="  ${G_BL}$(a_rule 70)" next="  ${G_TL}${G_HZ} ${G_WARN}  WARNING"$'\n'"  ${G_VT}  The uninstall was interrupted"
    a_rich 80
    t_contains "$(a_shown s_ends_after_a_box 130)" "$rule"$'\n\n\n'"$next"
    t_contains "$(a_shown s_ends_after_a_box 143)" "$rule"$'\n\n'"$next"
    # While the run keeps the terminal's echo off, an interrupt leaves no "^C" there
    # shellcheck disable=SC2034 # read by seerr.sh
    TTY_SILENT=1
    t_contains "$(a_shown s_ends_after_a_box 130)" "$rule"$'\n\n'"$next"
    # shellcheck disable=SC2034 # read by seerr.sh
    TTY_SILENT=0 STYLE_RICH=0
    t_contains "$(a_shown s_ends_after_a_box 130)" "$rule"$'\n\n'"$next"
}
