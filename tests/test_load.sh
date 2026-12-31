#!/bin/bash
# seerr.sh can be sourced without running anything, and still refuses to run without a terminal.

test_sourcing_defines_functions_and_runs_nothing() {
    t_eq "function" "$(type -t _menu)"
    t_eq "function" "$(type -t _main)"
    t_nofile "$HOME/.fake/calls"          # sourcing called no system command
}
# What the exit trap of the old script acted on is gone: a change is undone from its backup only
test_no_state_of_the_old_exit_trap_is_left() {
    local name
    for name in RESTART_SEERR_ON_EXIT SEERR_BACKUP_DIR SEERR_WAS_ACTIVE PROXY_WAS_ACTIVE LAST_SEERR_PORT LAST_SEERR_HOST; do
        t_eq "" "$(declare -p "$name" 2>/dev/null)" "$name"
        t_eq "0" "$(grep -cE "(^|[^A-Z_])$name([^A-Z_]|\$)" "$T_ROOT/seerr.sh")" "$name in seerr.sh"
    done
    t_eq "" "$(declare -F _reinstall _port_owner)"
}
test_running_without_a_terminal_is_refused() {
    local out rc
    out="$(bash "$T_ROOT/seerr.sh" < /dev/null 2>&1)"; rc=$?
    t_eq 1 "$rc"
    t_contains "$out" "needs a terminal"
}
test_preflight_names_a_command_that_is_missing() {
    ( _preflight ) > /dev/null 2>&1; t_eq 0 "$?"
    local missing out
    for missing in curl jq cmp find ln mktemp timeout; do
        T_MISSING="$missing"
        # shellcheck disable=SC2329 # called by seerr.sh
        command() { [[ "${1:-}" != "-v" || "${2:-}" != "$T_MISSING" ]] || return 1; builtin command "$@"; }
        out="$( (_preflight) 2>&1 )"; t_eq 1 "$?" "$missing"
        t_contains "$out" "Missing required system commands: $missing"
    done
}
test_fixture_ours_proxy_layout() {
    fx_ours proxy
    t_file "$HOME/.config/seerr/settings.json"
    t_file "$HOME/seerr/config/db/.gitkeep"
    t_nofile "$HOME/seerr/config/settings.json"
    t_eq "12345" "$(grep -E '^PORT=' "$HOME/seerr/env.conf" | cut -d= -f2)"
}
test_misspelled_assertion_fails_the_test() {
    local mini="$HOME/mini" out rc
    mkdir -p "$mini/tests"
    cp "$T_ROOT/seerr.sh" "$mini/seerr.sh"
    cp "$T_ROOT/tests/run.sh" "$T_ROOT/tests/lib.sh" "$mini/tests/"
    cat > "$mini/tests/test_x.sh" << 'INNER'
test_plain() { t_eqq a a; true; }
test_hidden() { local v; v="$(no_such_function 2>/dev/null)"; true; }
INNER
    out="$(bash "$mini/tests/run.sh" 2>&1)"; rc=$?
    t_eq 1 "$rc"
    t_contains "$out" "FAIL test_x.sh::test_plain"
    t_contains "$out" "FAIL test_x.sh::test_hidden"
    t_contains "$out" "command not found: t_eqq"
    t_contains "$out" "command not found: no_such_function"
}
test_not_called_fails_when_grep_fails() {
    t_not_called 'daemon-reload'          # no call recorded at all
    systemctl --user daemon-reload
    t_not_called 'restart'
    local out rc
    out="$( (t_not_called '(') 2>&1 )"; rc=$?
    t_eq 1 "$rc"
    t_contains "$out" "grep failed"
}
test_jq_output_has_no_carriage_returns() {
    local out
    out="$(printf '%s' '{"a":["x","y"]}' | jq -r '.a[]')"
    t_eq $'x\ny' "$out"
}
# A test that skips itself passes, so the runner has to say so
test_runner_shows_skipped_tests() {
    local mini="$HOME/mini" out rc
    mkdir -p "$mini/tests"
    cp "$T_ROOT/seerr.sh" "$mini/seerr.sh"
    cp "$T_ROOT/tests/run.sh" "$T_ROOT/tests/lib.sh" "$mini/tests/"
    cat > "$mini/tests/test_x.sh" << 'INNER'
test_runs() { echo "noise"; }
test_skips() { echo "noise"; echo "skip: no links here"; }
INNER
    out="$(bash "$mini/tests/run.sh" 2>&1)"; rc=$?
    t_eq 0 "$rc"
    t_contains "$out" "test_x.sh::test_skips: skip: no links here"
    t_contains "$out" "2 passed, 0 failed, 1 skipped"
    [[ "$out" != *noise* ]] || _t_die "output of a passing test was printed: $out"
    out="$(bash "$mini/tests/run.sh" test_runs 2>&1)"
    t_eq $'ok test_x.sh::test_runs\n1 passed, 0 failed' "$out"
}
