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
# A user types the host's command as "box": sudo is for the script's own calls alone, so no text
# that is printed names it. The three calls are the only places that do.
test_no_printed_text_names_sudo_with_the_box_command() {
    # shellcheck disable=SC2016 # the line of seerr.sh as it is written, not expanded
    t_eq 'sudo box "$@" 1>&"$out" 2>&"$err" || rc=$?' "$(grep -E 'sudo( -n)? box' "$T_ROOT/seerr.sh" | grep -v 'status="\$(sudo -n box status' | sed 's/^[[:space:]]*//')"
    # shellcheck disable=SC2016 # the same
    t_eq 3 "$(grep -c 'status="\$(sudo -n box status' "$T_ROOT/seerr.sh")"
}
# As root the services, the folders and what is built would be root's, and not the user's
test_running_as_root_is_refused_before_anything_is_made() {
    local out rc bin="$HOME/root-bin"
    mkdir -p "$bin" "$HOME/root-home"
    printf '#!/bin/sh\necho 0\n' > "$bin/id"; chmod +x "$bin/id"
    out="$(PATH="$bin:$PATH" HOME="$HOME/root-home" bash "$T_ROOT/seerr.sh" < /dev/null 2>&1)"; rc=$?
    t_eq 1 "$rc"
    t_contains "$out" "must not be run as root"
    t_eq "" "$(find "$HOME/root-home" -mindepth 1)" "made in root's home"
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
# Every temporary file of a test lies in its sandbox and goes with it
test_temporary_files_of_a_test_lie_in_its_sandbox() {
    t_eq "$HOME/.fake/tmp" "$TMPDIR"; [[ -d "$TMPDIR" ]] || _t_die "there is no folder $TMPDIR"
    local made; made="$(mktemp)"; t_eq "$TMPDIR" "${made%/*}"
}
# The copy of a backup's database is made where the user's own data lies, not in the /tmp of the whole
# host, and one that a killed run left is removed by the next run as its other work files are
test_the_copy_of_a_database_lies_in_the_users_folder_and_is_cleared_after_a_killed_run() {
    mkdir -p "$HOME/b"; echo DB > "$HOME/b/db.sqlite3"; echo WAL > "$HOME/b/db.sqlite3-wal"
    _sqlite_copy "$HOME/b/db.sqlite3"; t_eq 0 "$?"
    t_eq "$HOME/.config/seerr" "${DB_COPY_DIR%/*}" "where the copy of a database was made"
    t_eq "700" "$(stat -c %a "$DB_COPY_DIR")"
    t_file "$DB_COPY_DIR/db.sqlite3-wal"
    # A folder of the user's own, whatever it is called, stays
    mkdir -p "$HOME/.config/seerr/.seerr-work.mine"
    _txn_drop_work_files
    t_nofile "$DB_COPY_DIR"
    [[ -d "$HOME/.config/seerr/.seerr-work.mine" ]] || _t_die "removed a folder this script does not make"
}
# A run of the tests leaves nothing where temporary files go: its sandboxes lie in one folder of its
# own, which goes with the run, and what a test makes and does not remove goes with its sandbox
test_a_run_of_the_tests_leaves_nothing_behind() {
    local mini="$HOME/mini" out rc
    mkdir -p "$mini/tests" "$HOME/outer"
    cp "$T_ROOT/seerr.sh" "$mini/seerr.sh"
    cp "$T_ROOT/tests/run.sh" "$T_ROOT/tests/lib.sh" "$mini/tests/"
    cat > "$mini/tests/test_x.sh" << 'INNER'
test_makes_and_leaves() { printf '%s\n' "$TMPDIR" > "$T_REPORT"; mktemp > /dev/null; mktemp -d > /dev/null; }
test_fails_and_leaves() { mktemp > /dev/null; return 1; }
INNER
    out="$(TMPDIR="$HOME/outer" T_REPORT="$HOME/where" bash "$mini/tests/run.sh" 2>&1)"; rc=$?
    t_eq 1 "$rc" "$out"; t_contains "$out" "1 passed, 1 failed"
    [[ "$(cat "$HOME/where")" == "$HOME/outer/"*"/.fake/tmp" ]] || _t_die "the test's TMPDIR was $(cat "$HOME/where")"
    t_eq "" "$(find "$HOME/outer" -mindepth 1)" "left behind by the run"
}
# The fakes for Seerr's and the proxy's answers: a rule that stands for one of them answers only
# where that one listens
test_a_rule_for_seerr_answers_only_where_seerr_listens() {
    fx_ours standalone; fake_seerr_answers /api/v1/status 200 '{"version":"1"}'
    _t_asked() { curl -s -o /dev/null -w '%{http_code}' "$1"; }
    t_eq 000 "$(_t_asked http://10.0.0.5:12345/api/v1/status)" "its unit does not run"
    fake_unit seerr.service active enabled 4242 0
    t_eq 200 "$(_t_asked http://10.0.0.5:12345/api/v1/status)" "where env.conf has it listen"
    t_eq 000 "$(_t_asked http://10.0.0.5:12346/api/v1/status)" "another port"
    t_eq 000 "$(_t_asked http://127.0.0.1:12345/api/v1/status)" "another address"
    t_eq 000 "$(_t_asked https://host.test/api/v1/status)" "an address without a port"
    # The process keeps the port it was started with, whatever env.conf says since
    systemctl --user restart seerr
    sed -i 's/^PORT=.*/PORT=20000/' "$HOME/seerr/env.conf"
    t_eq 200 "$(_t_asked http://10.0.0.5:12345/api/v1/status)" "the port it was started with"
    t_eq 000 "$(_t_asked http://10.0.0.5:20000/api/v1/status)" "the port of an env.conf it has not read"
    systemctl --user restart seerr
    t_eq 200 "$(_t_asked http://10.0.0.5:20000/api/v1/status)" "after a restart"
    # Without HOST it listens on every address, and without PORT on Seerr's own
    printf 'PORT=20000\n' > "$HOME/seerr/env.conf"; systemctl --user restart seerr
    t_eq "200 200" "$(_t_asked http://127.0.0.1:20000/api/v1/status) $(_t_asked 'http://[::1]:20000/api/v1/status')"
    : > "$HOME/seerr/env.conf"; systemctl --user restart seerr
    t_eq "200 000" "$(_t_asked http://127.0.0.1:5055/api/v1/status) $(_t_asked http://127.0.0.1:20000/api/v1/status)"
    systemctl --user stop seerr
    t_eq 000 "$(_t_asked http://127.0.0.1:5055/api/v1/status)" "stopped"
    # A rule of fake_http still answers wherever it is asked
    fake_http /api/v1/status 200 '{}'; t_eq 200 "$(_t_asked http://192.0.2.1:1/api/v1/status)"
}
test_a_rule_for_the_proxy_answers_only_where_the_proxy_listens_and_has_a_seerr() {
    fx_ours proxy; fake_proxy_answers "$OMBI_BASE_PATH/api/v1/status" 200 '{"version":"1"}'
    _t_asked() { curl -s -o /dev/null -w '%{http_code}' "$1$OMBI_BASE_PATH/api/v1/status"; }
    fake_unit seerr.service active enabled 4242 0
    t_eq 000 "$(_t_asked http://127.0.0.1:5054)" "its unit does not run"
    fake_unit seerr-proxy.service active enabled 4300 0
    t_eq 200 "$(_t_asked http://127.0.0.1:5054)"
    t_eq 000 "$(_t_asked http://127.0.0.1:5055)" "another port"
    t_eq 000 "$(_t_asked http://10.0.0.5:5054)" "an address its unit does not name"
    # No Seerr where its unit sends to
    sed -i 's/^Environment=TARGET_PORT=.*/Environment=TARGET_PORT=12346/' "$HOME/.config/systemd/user/seerr-proxy.service"
    t_eq 000 "$(_t_asked http://127.0.0.1:5054)" "the unit sends to a port where Seerr does not listen"
    sed -i 's/^Environment=TARGET_PORT=.*/Environment=TARGET_PORT=12345/' "$HOME/.config/systemd/user/seerr-proxy.service"
    systemctl --user stop seerr
    t_eq 000 "$(_t_asked http://127.0.0.1:5054)" "Seerr is stopped"
    # On the subnet address: Seerr listens there, and the unit names it twice
    systemctl --user start seerr
    sed -i 's/^HOST=.*/HOST=10.0.0.5/' "$HOME/seerr/env.conf"; systemctl --user restart seerr
    t_eq 000 "$(_t_asked http://127.0.0.1:5054)" "Seerr left the address the unit sends to"
    printf 'Environment=TARGET_HOST=10.0.0.5\nEnvironment=LISTEN_HOST=10.0.0.5\n' >> "$HOME/.config/systemd/user/seerr-proxy.service"
    t_eq "200 200" "$(_t_asked http://127.0.0.1:5054) $(_t_asked http://10.0.0.5:5054)"
}
# A test file that ends the run as it is loaded has none of its tests run: that is a failure, not a
# run with fewer tests
test_a_test_file_that_exits_as_it_is_loaded_fails_the_run() {
    local mini="$HOME/mini" out rc
    mkdir -p "$mini/tests"
    cp "$T_ROOT/seerr.sh" "$mini/seerr.sh"
    cp "$T_ROOT/tests/run.sh" "$T_ROOT/tests/lib.sh" "$mini/tests/"
    printf '%s\n' 'test_runs() { true; }' > "$mini/tests/test_a.sh"
    printf '%s\n' 'test_never_runs() { true; }' 'exit 0' 'test_nor_this() { true; }' > "$mini/tests/test_b.sh"
    out="$(bash "$mini/tests/run.sh" 2>&1)"; rc=$?
    t_eq 1 "$rc" "$out"
    t_contains "$out" "ok test_a.sh::test_runs"; t_contains "$out" "FAIL test_b.sh"
    t_contains "$out" "ends the run as it is loaded"; t_contains "$out" "1 passed, 1 failed"
    # With a filter that names another file too: the file that cannot be listed is a failure
    out="$(bash "$mini/tests/run.sh" test_a.sh 2>&1)"; t_eq 1 "$?" "$out"
    # A file whose tests can be listed is not touched by this
    printf '%s\n' 'test_listed() { true; }' > "$mini/tests/test_b.sh"
    out="$(bash "$mini/tests/run.sh" 2>&1)"; t_eq 0 "$?" "$out"; t_contains "$out" "2 passed, 0 failed"
}
# What seerr.sh asks of jq, of kill and of the Node its unit names is recorded: a test that says one
# of them was not called, or was called without a secret, can fail
test_the_fakes_record_jq_kill_and_the_node_of_the_unit() {
    fx_ours standalone
    jq -n '"by the test"' > /dev/null
    t_not_called '^jq '                                # a test's own call is not the script's
    _settings_valid "$HOME/.config/seerr/settings.json"; t_eq 0 "$?"
    t_called '^jq '; t_not_called 'by the test'
    # It is still the real jq that answers
    printf '%s\n' '{"a":2}' > "$HOME/other.json"
    _json_same "$HOME/.config/seerr/settings.json" "$HOME/.config/seerr/settings.json"; t_eq 0 "$?" "a file and itself"
    _json_same "$HOME/.config/seerr/settings.json" "$HOME/other.json"; t_eq 1 "$?" "two files that differ"
    t_not_called '^kill '
    _lock_holder_runs "$$ 1000" > /dev/null; t_called "^kill -0 $$\$"
    t_not_called '^node '
    "$(_installed_node_bin)" -v > /dev/null; t_called '^node -v$'
}
