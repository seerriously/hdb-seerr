#!/bin/bash
# The interactive menu: the two checkboxes and the keys that toggle them.
# shellcheck source=tests/lib.sh
# shellcheck disable=SC2317,SC2329 # tests and their stubs are called by tests/run.sh, not from here

test_o_toggles_the_proxy_option() {
    fx_none
    _menu < <(printf 'o\n') > "$HOME/out"
    t_eq "1" "$USE_OMBI_PROXY"
    t_eq "install" "$MENU_ACTION"
}

test_space_does_not_toggle_the_proxy_option() {
    fx_none
    _menu < <(printf ' \n') > "$HOME/out"
    t_eq "0" "$USE_OMBI_PROXY"
}

test_menu_names_o_as_the_proxy_key() {
    fx_none
    _menu < <(printf 'q') > "$HOME/out"
    local out
    out="$(cat "$HOME/out")"
    t_contains "$out" "Press [o] below"
    [[ "$out" != *Space* ]] || _t_die "the menu still mentions Space"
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
