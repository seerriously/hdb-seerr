#!/bin/bash
# The safe-change flow: the run lock, the in-progress marker and the wait for Seerr to start.

# A process table of one: every pid is alive and runs the command line in $1
# shellcheck disable=SC2329 # the fakes are called by seerr.sh
_fake_process() {
    T_ARGS="$1"
    kill() { [[ "$1" == "-0" ]]; }
    ps() { printf '%s\n' "$T_ARGS"; }
}

test_lock_refuses_a_second_copy() {
    _lock_acquire; t_eq 0 "$?"; t_eq "$$" "$(cat "$LOCK_FILE")"
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _pid_is_this_script() { return 0; }
    LOCK_HELD=0
    _lock_acquire; t_eq 1 "$?"; t_eq 0 "$LOCK_HELD"
}

test_stale_lock_is_taken_over() {                         # Review Focus 4
    mkdir -p "$BACKUP_ROOT"; echo 1 > "$LOCK_FILE"         # pid 1 is alive but is not this script
    _lock_acquire; t_eq 0 "$?"; t_eq "$$" "$(cat "$LOCK_FILE")"
}

test_lock_of_a_pid_now_used_by_another_program_is_stale() { # Review Focus 4
    _fake_process "/usr/bin/sleep 100"
    mkdir -p "$BACKUP_ROOT"; echo 4321 > "$LOCK_FILE"
    _lock_acquire; t_eq 0 "$?"; t_eq "$$" "$(cat "$LOCK_FILE")"
}

test_lock_of_a_running_copy_is_kept() {
    _fake_process "bash ./seerr.sh"
    mkdir -p "$BACKUP_ROOT"; echo 4321 > "$LOCK_FILE"
    _lock_acquire; t_eq 1 "$?"; t_eq 4321 "$(cat "$LOCK_FILE")"
}

test_lock_without_a_pid_is_stale() {
    _fake_process "bash ./seerr.sh"
    mkdir -p "$BACKUP_ROOT"
    local content
    for content in "" "not-a-pid" "0" "-1"; do
        LOCK_HELD=0
        printf '%s\n' "$content" > "$LOCK_FILE"
        _lock_acquire; t_eq 0 "$?" "content [$content]"; t_eq "$$" "$(cat "$LOCK_FILE")"
    done
}

test_lock_taken_twice_by_one_run_is_still_ours() {
    _fake_process "bash ./seerr.sh"
    _lock_acquire; t_eq 0 "$?"
    _lock_acquire; t_eq 0 "$?"; t_eq 1 "$LOCK_HELD"
}

test_pid_is_this_script() {
    _fake_process "/bin/bash /home/u/seerr.sh"
    _pid_is_this_script 4321; t_eq 0 "$?"
    _fake_process "vim notes.txt"
    _pid_is_this_script 4321; t_eq 1 "$?"
    _fake_process "bash ./seerr.sh"
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    kill() { return 1; }
    _pid_is_this_script 4321; t_eq 1 "$?" "a dead pid"
}

test_release_only_removes_our_lock() {
    mkdir -p "$BACKUP_ROOT"; echo 999999 > "$LOCK_FILE"; LOCK_HELD=0; _lock_release; t_file "$LOCK_FILE"
}

test_release_removes_the_lock_we_hold() {
    _lock_acquire; t_eq 0 "$?"
    _lock_release; t_eq 0 "$?"; t_nofile "$LOCK_FILE"; t_eq 0 "$LOCK_HELD"
}

test_release_keeps_a_lock_that_names_another_pid() {
    _lock_acquire; t_eq 0 "$?"
    echo 999999 > "$LOCK_FILE"
    _lock_release; t_eq 999999 "$(cat "$LOCK_FILE")"
}

test_marker_round_trip() {
    mkdir -p "$BACKUP_ROOT"; BACKUP_DIR="$BACKUP_ROOT/20261228-121500-update"; TXN_ACTION=update; TXN_BUILD=1
    _marker_write changing; t_eq "20261228-121500-update" "$(_marker_get BACKUP)"; t_eq "changing" "$(_marker_get PHASE)"
    _marker_write started;  t_eq "started" "$(_marker_get PHASE)"; t_eq "1" "$(_marker_get BUILD)"
    t_eq "update" "$(_marker_get ACTION)"; t_nofile "$MARKER_FILE.tmp"
    _marker_clear; t_nofile "$MARKER_FILE"
}

test_marker_without_a_file_or_key() {
    _marker_get PHASE; t_eq 1 "$?" "no file"
    _marker_clear; t_eq 0 "$?" "nothing to clear"
    mkdir -p "$BACKUP_ROOT"; printf 'PHASE=changing\n' > "$MARKER_FILE"
    _marker_get BUILD; t_eq 1 "$?" "no key"
}

test_marker_is_never_left_half_written() {
    # shellcheck disable=SC2034 # read by _marker_write
    BACKUP_DIR="$BACKUP_ROOT/20261228-121500-update" TXN_ACTION=update TXN_BUILD=0
    _marker_write changing; t_eq 0 "$?"
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    mv() { return 1; }
    _marker_write started > /dev/null; t_eq 1 "$?"
    t_eq "changing" "$(_marker_get PHASE)"; t_nofile "$MARKER_FILE.tmp"
}

test_wait_reads_env_conf_as_systemd_does() {
    fx_ours standalone
    printf 'PORT="23456"\r\nHOST= 10.0.0.9 \r\n' >> "$HOME/seerr/env.conf"
    fake_http 10.0.0.9:23456/api/v1/status 200 '{}'
    _wait_for_seerr 2 4; t_eq 0 "$?"
}

test_wait_goes_on_while_the_service_is_healthy() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0
    local n=0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    sleep() { n=$((n + 1)); if ((n == 200)); then fake_http /api/v1/status 200 '{}'; fi; }
    _wait_for_seerr 180 600; t_eq 0 "$?"
}

test_wait_stops_when_the_service_restarts() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0
    local n=0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    sleep() { n=$((n + 1)); if ((n == 190)); then fake_unit seerr.service active enabled 4243 1; fi; }
    _wait_for_seerr 180 600; t_eq 1 "$?"; t_eq 1 "$((n < 200))"
}

test_wait_gives_up_at_the_maximum() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0
    local n=0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    sleep() { n=$((n + 1)); }
    _wait_for_seerr 3 6; t_eq 1 "$?"; t_eq 6 "$n"
}

test_wait_does_not_go_on_unless_the_service_is_active() {
    fx_ours standalone; fake_unit seerr.service activating enabled 4242 0
    local n=0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    sleep() { n=$((n + 1)); }
    _wait_for_seerr 3 6; t_eq 1 "$?"; t_eq 3 "$n"
}
