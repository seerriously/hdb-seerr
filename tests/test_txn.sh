#!/bin/bash
# The safe-change flow: the run lock, the in-progress marker and the wait for Seerr to start.

# A process table of one: every pid is alive, and pid 4321 started at the time in $1 (clock ticks
# since boot). A lock that holds "4321 500" is then held by a running copy when $1 is 500. When it is
# anything else, the run that wrote the lock is gone and its pid belongs to another program by now.
# shellcheck disable=SC2329 # the fakes are called by seerr.sh
_fake_process() {
    kill() { [[ "$1" == "-0" ]]; }
    fake_proc_stat 4321 "$1"
}

test_lock_refuses_a_second_copy() {
    _fake_process 500
    mkdir -p "$BACKUP_ROOT"; echo "4321 500" > "$LOCK_FILE"
    _lock_acquire > /dev/null; t_eq 1 "$?"; t_eq 0 "$LOCK_HELD"
}

test_lock_holding_our_own_pid_is_ours() {
    _fake_process 500
    mkdir -p "$BACKUP_ROOT"; _lock_own > "$LOCK_FILE"
    LOCK_HELD=0
    _lock_acquire; t_eq 0 "$?"; t_eq 1 "$LOCK_HELD"; t_eq "$$ 1000" "$(cat "$LOCK_FILE")"
}

# The lock appears with the pid and its start time already in it: it is linked into place, never
# created empty
test_lock_appears_with_its_pid_and_leaves_no_temporary_file() {
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    ln() { _t_record "ln"; t_eq "$$ 1000" "$(cat "${*: -2:1}")" "the file linked into place"; command ln "$@"; }
    _lock_acquire; t_eq 0 "$?"; t_eq "$$ 1000" "$(cat "$LOCK_FILE")"; t_called '^ln$'
    t_eq ".lock" "$(ls -A "$BACKUP_ROOT")"
}

test_stale_lock_is_not_taken_over_while_another_copy_takes_it() {
    _fake_process 900
    mkdir -p "$BACKUP_ROOT" "$LOCK_FILE.takeover"; echo "4321 500" > "$LOCK_FILE"
    _lock_acquire > /dev/null; t_eq 1 "$?"; t_eq 0 "$LOCK_HELD"; t_eq "4321 500" "$(cat "$LOCK_FILE")"
}

test_takeover_left_behind_long_ago_is_removed() {
    _fake_process 900
    mkdir -p "$BACKUP_ROOT" "$LOCK_FILE.takeover"; echo "4321 500" > "$LOCK_FILE"
    touch -d '2 minutes ago' "$LOCK_FILE.takeover"
    _lock_acquire; t_eq 0 "$?"; t_eq "$$ 1000" "$(cat "$LOCK_FILE")"
    t_nofile "$LOCK_FILE.takeover"
}

# Another copy takes the stale lock over between the first look at it and our turn
test_takeover_reads_the_lock_again() {
    mkdir -p "$BACKUP_ROOT"; echo 4321 > "$LOCK_FILE"
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _lock_holder_runs() { [[ "$1" == "5555" ]]; }
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    mkdir() {
        [[ "${*: -1}" != *.takeover ]] || echo 5555 > "$LOCK_FILE"
        command mkdir "$@"
    }
    _lock_acquire > /dev/null; t_eq 1 "$?"; t_eq 0 "$LOCK_HELD"; t_eq 5555 "$(cat "$LOCK_FILE")"
    unset -f mkdir
    t_nofile "$LOCK_FILE.takeover"
}

test_stale_lock_is_taken_over() {
    mkdir -p "$BACKUP_ROOT"; echo "1 1" > "$LOCK_FILE"     # pid 1 is alive but did not write this lock
    _lock_acquire; t_eq 0 "$?"; t_eq "$$ 1000" "$(cat "$LOCK_FILE")"
}

test_lock_of_a_pid_now_used_by_another_program_is_stale() {
    _fake_process 900
    mkdir -p "$BACKUP_ROOT"; echo "4321 500" > "$LOCK_FILE"
    _lock_acquire; t_eq 0 "$?"; t_eq "$$ 1000" "$(cat "$LOCK_FILE")"
}

test_lock_of_a_running_copy_is_kept() {
    _fake_process 500
    mkdir -p "$BACKUP_ROOT"; echo "4321 500" > "$LOCK_FILE"
    _lock_acquire; t_eq 1 "$?"; t_eq "4321 500" "$(cat "$LOCK_FILE")"
}

# A lock that does not name a pid and a start time proves nothing, and never blocks. "4321" alone is
# what an earlier version of this script wrote.
test_lock_without_a_pid_and_a_start_time_is_stale() {
    _fake_process 500
    mkdir -p "$BACKUP_ROOT"
    local content
    for content in "" "not-a-pid" "0" "-1" "4321" "4321 " "4321 x" "4321 500 6" "0 500" "4321 500"$'\n'"x"; do
        LOCK_HELD=0
        printf '%s\n' "$content" > "$LOCK_FILE"
        _lock_acquire; t_eq 0 "$?" "content [$content]"; t_eq "$$ 1000" "$(cat "$LOCK_FILE")"
    done
}

test_lock_taken_twice_by_one_run_is_still_ours() {
    _fake_process 500
    _lock_acquire; t_eq 0 "$?"
    _lock_acquire; t_eq 0 "$?"; t_eq 1 "$LOCK_HELD"
}

test_lock_holder_runs() {
    _fake_process 500
    _lock_holder_runs "4321 500"; t_eq 0 "$?"
    _lock_holder_runs "4321 501"; t_eq 1 "$?" "a pid that started at another time"
    _lock_holder_runs "4322 500"; t_eq 1 "$?" "a pid whose start time cannot be read"
    _lock_holder_runs "4321"; t_eq 1 "$?" "no start time"
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    kill() { return 1; }
    _lock_holder_runs "4321 500"; t_eq 1 "$?" "a dead pid"
}

# The start time is field 22, counted from the last ")": the name of a program can itself hold
# spaces and brackets
test_pid_start_time_is_read_after_the_name_of_the_program() {
    fake_proc_stat 4321 500
    t_eq 500 "$(_pid_start_time 4321)"
    fake_proc_stat 4321 777 'a) R 1 2 (b c) 3'
    t_eq 777 "$(_pid_start_time 4321)"
    _pid_start_time 4322 > /dev/null; t_eq 1 "$?" "no such process"
    echo '4321 (bash) S 1 2 3' > "$SEERR_PROC_ROOT/4321/stat"
    _pid_start_time 4321 > /dev/null; t_eq 1 "$?" "too few fields"
    echo 'nothing of the kind' > "$SEERR_PROC_ROOT/4321/stat"
    _pid_start_time 4321 > /dev/null; t_eq 1 "$?" "no name"
    _pid_start_time "" > /dev/null; t_eq 1 "$?" "no pid"
    _pid_start_time ../4321 > /dev/null; t_eq 1 "$?" "not a pid"
}

# Against the real process table. The holder is a program with another name altogether: what holds
# the lock is its pid together with the time it started, whatever this script is saved as.
test_lock_is_refused_whatever_the_holder_is_called() {
    # shellcheck disable=SC2034 # read by seerr.sh
    SEERR_PROC_ROOT=/proc
    command sleep 60 & local pid=$! start rc
    start="$(_pid_start_time "$pid")"
    mkdir -p "$BACKUP_ROOT"; printf '%s %s\n' "$pid" "$start" > "$LOCK_FILE"
    _lock_acquire > "$HOME/out"; rc=$?
    command kill "$pid"
    [[ "$start" =~ ^[0-9]+$ ]] || _t_die "no start time was read for process $pid: [$start]"
    t_eq 1 "$rc"; t_eq 0 "$LOCK_HELD"; t_eq "$pid $start" "$(cat "$LOCK_FILE")"
    t_contains "$(cat "$HOME/out")" "Another copy of this script is running (process $pid)"
}

# The pid a killed run left in the lock belongs to another process by now: it is alive, but did not
# start when the lock says
test_lock_of_a_pid_that_was_used_again_is_taken_over() {
    # shellcheck disable=SC2034 # read by seerr.sh
    SEERR_PROC_ROOT=/proc
    command sleep 60 & local pid=$! start rc own
    start="$(_pid_start_time "$pid")"
    mkdir -p "$BACKUP_ROOT"; printf '%s %s\n' "$pid" "$((start - 1))" > "$LOCK_FILE"
    _lock_acquire > "$HOME/out"; rc=$?
    command kill "$pid"
    own="$(_lock_own)"
    t_eq 0 "$rc"; t_eq 1 "$LOCK_HELD"; t_eq "$own" "$(cat "$LOCK_FILE")"
    [[ "$own" =~ ^"$$"\ [0-9]+$ ]] || _t_die "the lock does not hold this run's pid and start time: [$own]"
}

# Without its own start time a run could not be told from a later process with its pid
test_lock_is_not_taken_when_the_start_time_cannot_be_read() {
    rm -rf "${SEERR_PROC_ROOT:?}/$$"
    _lock_acquire > "$HOME/out"; t_eq 3 "$?"; t_eq 0 "$LOCK_HELD"; t_nofile "$LOCK_FILE"
}

# That is said as what it is, and not as a lock file that could not be created: the backup folder
# and its filesystem have nothing to do with it
test_a_start_time_that_cannot_be_read_is_not_said_as_a_lock_file_that_cannot_be_created() {
    local out
    rm -rf "${SEERR_PROC_ROOT:?}/$$"
    out="$( (_action_lock) 2>&1 )"; t_eq 1 "$?"
    t_contains "$out" "Could not read when this process started from $SEERR_PROC_ROOT/$$/stat, which the lock has to record: without it this run could not be told from another copy of this script. Nothing was changed."
    [[ "$out" != *"hard links"* && "$out" != *"could not be created"* ]] || _t_die "said as a lock file that cannot be created: $out"
    out="$( (_txn_prepare update 0) 2>&1 )"; t_eq 1 "$?"
    t_contains "$out" "Could not read when this process started from $SEERR_PROC_ROOT/$$/stat, which the lock has to record: without it this run could not be told from another copy of this script. Nothing was changed."
    [[ "$out" != *"hard links"* && "$out" != *"could not be created"* ]] || _t_die "said as a lock file that cannot be created: $out"
    t_nofile "$LOCK_FILE"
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

# A lock that another copy has taken over is not this run's any more, whatever it remembers: the
# working files beside settings.json are then that copy's, and it is still using them
test_exit_removes_work_files_only_while_the_lock_names_this_run() {
    fx_ours standalone
    local work="$CONFIG_DIR/${WORK_PREFIX}settings.aB3dE6"
    _lock_acquire; t_eq 0 "$?"; t_eq 1 "$LOCK_HELD"
    echo KEYS > "$work"; echo 999999 > "$LOCK_FILE"
    ( _cleanup ) > /dev/null 2>&1
    t_eq "KEYS" "$(cat "$work")"; t_eq 999999 "$(cat "$LOCK_FILE")"
    # The lock is gone altogether
    rm "$LOCK_FILE"
    ( _cleanup ) > /dev/null 2>&1
    t_eq "KEYS" "$(cat "$work")"
    # It names this run: the file is one this run was interrupted over
    _lock_own > "$LOCK_FILE"
    ( _cleanup ) > /dev/null 2>&1
    t_nofile "$work"; t_nofile "$LOCK_FILE"
    LOCK_HELD=0
}
test_lock_names_this_run() {
    _lock_names_this_run; t_eq 1 "$?" "no lock"
    _lock_acquire; _lock_names_this_run; t_eq 0 "$?"
    echo 999999 > "$LOCK_FILE"; _lock_names_this_run; t_eq 1 "$?" "taken over"
    _lock_release; t_eq 999999 "$(cat "$LOCK_FILE")"; t_eq 0 "$LOCK_HELD"
}

test_marker_round_trip() {
    mkdir -p "$BACKUP_ROOT"; BACKUP_DIR="$BACKUP_ROOT/20261228-121500-update"; TXN_ACTION=update; TXN_BUILD=1
    _marker_write changing; t_eq "20261228-121500-update" "$(_marker_get BACKUP)"; t_eq "changing" "$(_marker_get PHASE)"
    _marker_write started;  t_eq "started" "$(_marker_get PHASE)"; t_eq "1" "$(_marker_get BUILD)"
    t_eq "update" "$(_marker_get ACTION)"; t_nofile "$MARKER_FILE.tmp"
    _marker_clear; t_nofile "$MARKER_FILE"
}

# The marker says which commands turn Ombi on again, from the moment the change is about to turn it
# off: a run that is killed cannot say it afterwards
test_marker_records_what_turns_ombi_on_again() {
    mkdir -p "$BACKUP_ROOT"; BACKUP_DIR="$BACKUP_ROOT/20261228-121500-update"; TXN_ACTION=update
    TXN_OMBI_WAS_ENABLED=1 TXN_OMBI_WAS_RUNNING=1
    _marker_write changing; t_eq "" "$(_marker_get OMBI_OFF)"            # this change does not touch Ombi
    TXN_OMBI_TURNING_OFF=1
    _marker_write changing; t_eq "enable start" "$(_marker_get OMBI_OFF)"
    TXN_OMBI_WAS_RUNNING=0
    _marker_write started; t_eq "enable" "$(_marker_get OMBI_OFF)"; t_eq "started" "$(_marker_get PHASE)"
    TXN_OMBI_WAS_ENABLED=unknown
    _marker_write changing; t_eq "" "$(_marker_get OMBI_OFF)"            # it was not on before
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

test_marker_needs_a_backup() {
    # shellcheck disable=SC2034 # read by _marker_write
    BACKUP_DIR="" TXN_ACTION=update TXN_BUILD=0
    _marker_write changing > /dev/null; t_eq 1 "$?"; t_nofile "$MARKER_FILE"; t_nofile "$MARKER_FILE.tmp"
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

# A Seerr that fails at every start is given up on by systemd after five starts (the unit's start
# limit) and is "failed": the wait ends at once, and is not one for a Seerr that is still coming up
test_wait_ends_at_once_for_a_seerr_that_systemd_gave_up_on() {
    fx_ours standalone; fake_unit seerr.service activating enabled 0 4
    local n=0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    sleep() { n=$((n + 1)); ((n < 2)) || fake_unit seerr.service failed enabled 0 5; }
    _wait_for_seerr 180 600; t_eq 1 "$?"; t_eq 2 "$n"
}

test_wait_does_not_go_on_unless_the_service_is_active() {
    fx_ours standalone; fake_unit seerr.service activating enabled 4242 0
    local n=0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    sleep() { n=$((n + 1)); }
    _wait_for_seerr 3 6; t_eq 1 "$?"; t_eq 3 "$n"
}

# Seerr's unit asks for five seconds between two starts. A Seerr that dies two seconds into each
# start is then "activating" most of the time, and started every seven seconds: still seen as one
# that keeps crashing, and long before the time is up. This and the next test pin how the wait reads
# the states that the pause brings, not the unit itself: its lines are pinned where the units are
# written (test_both_units_wait_before_they_start_a_service_that_failed_again and the test after it).
test_wait_sees_a_crash_loop_through_the_pause_between_two_starts() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0
    local n=0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    sleep() {
        n=$((n + 1))
        if ((n % 7 < 2)); then
            fake_unit seerr.service active enabled "$((4242 + n / 7))" "$((n / 7))"
        else
            fake_unit seerr.service activating enabled 0 "$((n / 7))"
        fi
    }
    _wait_for_seerr 180 600; t_eq 1 "$?"
    ((n >= 14 && n < 30)) || _t_die "gave up after $n seconds"
}
# The same for the shorter wait after a change was undone
test_wait_sees_a_slow_crash_loop_when_its_time_is_up() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0
    local n=0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    sleep() {
        n=$((n + 1))
        # 40 seconds up, then the pause of five
        if ((n % 45 < 40)); then
            fake_unit seerr.service active enabled "$((4242 + n / 45))" "$((n / 45))"
        else
            fake_unit seerr.service activating enabled 0 "$((n / 45))"
        fi
    }
    _wait_for_seerr 60 180; t_eq 1 "$?"; t_eq 60 "$n"
}

# A port that accepts connections without answering costs curl's own three seconds each time
test_wait_counts_the_time_a_silent_port_takes() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0
    local n=0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    sleep() { n=$((n + 1)); }
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    curl() { _t_record "curl $*"; return 28; }
    _wait_for_seerr 3 12; t_eq 1 "$?"; t_eq 3 "$n"
    t_called '^curl .*--max-time 3'
}

# --- The transaction ---------------------------------------------------------

t_begin() {
    TXN_ACTION="$1"; TXN_MODE="$2"; _detect; _run_checks "$DET_MODE" quick
    TXN_BASELINE="$(_checks_snapshot)"; TXN_BASELINE_OK=1; _txn_begin "$3" "$4"
}
_answering() {
    fake_http /api/v1/status 200 '{"version":"3.5.2"}'
}
_states() {
    printf '%s %s' "$(systemctl --user is-active seerr)" "$(systemctl --user is-active seerr-proxy)"
}
_newest_backup() {
    printf '%s\n' "$BACKUP_ROOT"/2*
}

# Most tests run a commit or a rollback in a subshell, as both end the run. The test's own shell
# still holds the transaction then, and to _cleanup that is a run that went on after a failure inside
# $( ): it would undo the change again. So such a test drops the transaction at its end.
_drop_transaction() {
    # shellcheck disable=SC2034 # read by seerr.sh
    TXN_ACTIVE=0
}

test_prepare_takes_the_lock_and_records_the_state() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; fake_ombi_unit active enabled
    _txn_prepare update 0 > /dev/null
    t_eq "1 update 0" "$LOCK_HELD $TXN_ACTION $TXN_MODE"
    t_eq "1 1" "$TXN_OMBI_WAS_ENABLED $TXN_OMBI_WAS_RUNNING"
    t_contains "$TXN_BASELINE" "answers=pass"; t_eq 1 "$TXN_BASELINE_OK"
    t_not_called ' (stop|start|restart|enable|disable)( |$)'; t_nofile "$MARKER_FILE"
}
# The backup of a Seerr that crashed three times long ago and has run since is one of a healthy
# install. One made while it is still crashing is not.
test_backup_of_a_seerr_that_recovered_is_marked_healthy() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 3; _answering; fake_unit_active_for seerr 600
    _txn_prepare update 0 > /dev/null; t_eq 1 "$TXN_BASELINE_OK"; t_contains "$TXN_BASELINE" "service=pass"
    _txn_begin full 0 > /dev/null; t_eq 1 "$(_manifest_get "$BACKUP_DIR" CHECKS_OK)"; _drop_transaction
}
test_backup_of_a_seerr_that_keeps_restarting_is_not_marked_healthy() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 3; _answering; fake_unit_active_for seerr 60
    _txn_prepare update 0 > /dev/null; t_eq 0 "$TXN_BASELINE_OK"; t_contains "$TXN_BASELINE" "service=problem"
    _txn_begin full 0 > /dev/null; t_eq 0 "$(_manifest_get "$BACKUP_DIR" CHECKS_OK)"; _drop_transaction
}
test_prepare_refuses_data_kept_elsewhere() {
    fx_ours standalone; printf 'CONFIG_DIRECTORY=%s\n' "$HOME/elsewhere" >> "$HOME/seerr/env.conf"
    ( _txn_prepare update 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "does not manage"; t_nofile "$LOCK_FILE"
    t_not_called ' (stop|start|restart|enable|disable)( |$)'
}
test_prepare_stops_while_another_copy_runs() {
    fx_ours standalone; _fake_process 500; mkdir -p "$BACKUP_ROOT"; echo "4321 500" > "$LOCK_FILE"
    ( _txn_prepare update 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Another copy of seerr.sh is changing this install"
    t_eq "4321 500" "$(cat "$LOCK_FILE")"
}
test_begin_that_cannot_back_up_restarts_what_it_stopped() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    cmp() { return 1; }
    ( t_begin update 1 full 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Could not make a backup. Nothing was changed."
    t_eq "active active" "$(_states)"; t_nofile "$MARKER_FILE"
}
test_begin_needs_seerr_to_stop() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    systemctl() { [[ "$*" != "--user stop seerr" ]] || return 1; t_systemctl "$@"; }
    ( t_begin update 0 full 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Nothing was changed"; t_nofile "$MARKER_FILE"
    t_eq "" "$(ls -A "$BACKUP_ROOT" 2>/dev/null)"
}
test_begin_that_cannot_write_the_marker_restarts_seerr() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _marker_write() { return 1; }
    ( t_begin update 0 full 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Nothing was changed"; t_eq "active" "$(systemctl --user is-active seerr)"
}
test_interrupt_during_the_backup_restarts_seerr() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _backup_create() { exit 130; }
    ( trap _cleanup EXIT; t_begin update 0 full 0 ) > "$HOME/out" 2>&1; t_eq 130 "$?"
    t_eq "active" "$(systemctl --user is-active seerr)"
}
test_begin_moves_an_old_previous_build_out_of_the_way() {
    fx_ours standalone; mkdir -p "$HOME/seerr.previous/config"; echo OLD > "$HOME/seerr.previous/config/settings.json"
    t_begin update 0 full 1 > "$HOME/out"
    t_nofile "$HOME/seerr.previous"; t_eq "OLD" "$(cat "$HOME"/seerr.previous.kept-*/config/settings.json)"
    mkdir -p "$HOME/seerr.previous/dist"
    t_begin update 0 full 1 > "$HOME/out"
    t_nofile "$HOME/seerr.previous"; _drop_transaction
}
test_rollback_returns_files_and_service_states() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    _answering
    t_begin update 1 full 1; local b="$BACKUP_DIR"
    mv "$HOME/seerr" "$HOME/seerr.previous"; mkdir -p "$HOME/seerr"; echo NEWBUILD > "$HOME/seerr/marker"
    echo NEWDB > "$HOME/.config/seerr/db/db.sqlite3"; echo WAL > "$HOME/.config/seerr/db/db.sqlite3-wal"
    ( _rollback "test" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_nofile "$HOME/seerr/marker"; t_file "$HOME/seerr/dist/index.js"; t_nofile "$HOME/seerr.previous"
    t_same "$b/config-home/db/db.sqlite3" "$HOME/.config/seerr/db/db.sqlite3"; t_nofile "$HOME/.config/seerr/db/db.sqlite3-wal"
    t_eq "active active" "$(_states)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    _drop_transaction
}
# A database is its file together with its -wal and -shm: rows that were committed can be in the
# -wal alone, as after a Seerr that was killed. Undoing a change gives back all three as they were.
test_rollback_puts_back_a_stored_wal_and_shm() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    local db="$HOME/.config/seerr/db/db.sqlite3"
    echo OLDWAL > "$db-wal"; echo OLDSHM > "$db-shm"
    t_begin update 0 full 0; local b="$BACKUP_DIR"
    t_eq "OLDWAL OLDSHM" "$(cat "$b/config-home/db/db.sqlite3-wal") $(cat "$b/config-home/db/db.sqlite3-shm")"
    echo NEWDB > "$db"; echo NEWWAL > "$db-wal"; echo NEWSHM > "$db-shm"
    ( _rollback "test" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "fx_ours OLDWAL OLDSHM" "$(cat "$db") $(cat "$db-wal") $(cat "$db-shm")"
    t_eq "" "$(find "$HOME/.config/seerr/db" -name '*.restore-*')"
    _drop_transaction
}
# Where there was neither before the change, neither is left: beside the database that is put back,
# the -wal of the newer one would corrupt it
test_rollback_to_a_database_without_wal_and_shm_leaves_none() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    local db="$HOME/.config/seerr/db/db.sqlite3"
    t_begin update 0 full 0
    echo NEWDB > "$db"; echo NEWWAL > "$db-wal"; echo NEWSHM > "$db-shm"
    ( _rollback "test" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq fx_ours "$(cat "$db")"; t_nofile "$db-wal"; t_nofile "$db-shm"
    t_eq "" "$(find "$HOME/.config/seerr/db" -name '*.restore-*')"
    _drop_transaction
}
test_rollback_never_deletes_data_in_the_new_build() {
    fx_ours standalone; _answering; t_begin update 0 full 1
    mv "$HOME/seerr" "$HOME/seerr.previous"; mkdir -p "$HOME/seerr/config"; echo ONLY > "$HOME/seerr/config/settings.json"
    ( _rollback "test" ) > "$HOME/out" 2>&1
    t_file "$HOME/seerr/dist/index.js"; t_eq "ONLY" "$(cat "$HOME"/seerr.failed-*/config/settings.json)"
    _drop_transaction
}
test_rollback_removes_what_the_action_created() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin proxy 1 settings 0
    echo unit > "$HOME/.config/systemd/user/seerr-proxy.service"; echo js > "$HOME/seerr/proxy.mjs"
    ( _rollback "test" ) >/dev/null 2>&1
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_nofile "$HOME/seerr/proxy.mjs"
    t_called '^systemctl --user disable seerr-proxy'
    _drop_transaction
}
# A restore that cannot copy settings.json back, as on a full disk
_restore_fails() {
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    cp() { [[ "${*: -1}" != */.config/seerr/settings.json.restore-tmp ]] || return 1; command cp "$@"; }
}
# What a failed restore has to say: the backup, the cause and the marker
_expect_restore_failure() {
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "$BACKUP_ROOT/2"; t_contains "$out" "Could not restore $HOME/.config/seerr/settings.json"
    t_contains "$out" "$MARKER_FILE"; t_contains "$out" "Restore Backup"
}
test_rollback_starts_nothing_when_the_restore_fails() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; t_begin update 0 full 0
    echo BROKEN > "$HOME/.config/seerr/settings.json"; _restore_fails
    ( _rollback "test" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "inactive" "$(systemctl --user is-active seerr)"; t_file "$MARKER_FILE"
    _expect_restore_failure
    _drop_transaction
}
test_fail_inside_a_transaction_rolls_back() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 0
    echo BROKEN > "$HOME/.config/seerr/settings.json"
    ( _fail "boom" ) >/dev/null 2>&1; t_eq 1 "$?"
    t_same "$(_newest_backup)/config-home/settings.json" "$HOME/.config/seerr/settings.json"
    _drop_transaction
}
test_interrupt_rolls_back_without_asking_about_ombi() {
    fx_ours standalone; fake_ombi 1; fake_unit seerr.service active enabled 4242 0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _can_ask() { return 0; }
    (
        trap _cleanup EXIT
        # shellcheck disable=SC2034 # read by _backup_create
        TXN_OMBI_WAS_ENABLED=1 TXN_OMBI_WAS_RUNNING=1
        t_begin proxy 1 settings 0
        TXN_OMBI_STOPPED=1; fake_ombi 0; echo BROKEN > "$HOME/.config/seerr/settings.json"; exit 130
    ) <<< "y" > "$HOME/out" 2>&1
    t_contains "$(cat "$HOME/out")" "sudo box enable ombi"; t_not_called '^sudo box (enable|start) ombi'
    t_contains "$(cat "$HOME/.config/seerr/settings.json")" "SEERRKEY"
}
# Ombi was on before, and the change stopped it
_ombi_stopped_by_change() {
    fx_ours standalone; _answering; _detect; _backup_root_dir="$1"
    # shellcheck disable=SC2034 # read by _backup_create
    TXN_OMBI_WAS_ENABLED="$1" TXN_OMBI_WAS_RUNNING="$1"
    _backup_create proxy settings
    # shellcheck disable=SC2034 # read by _txn_offer_ombi
    TXN_OMBI_STOPPED=1
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _can_ask() { return 0; }
}
test_rollback_turns_ombi_on_again_on_yes_only() {
    _ombi_stopped_by_change 1
    _txn_offer_ombi <<< "n" > "$HOME/out"
    t_contains "$(cat "$HOME/out")" "sudo box start ombi"; t_not_called '^sudo box (enable|start) ombi'
    _txn_offer_ombi <<< "y" > "$HOME/out"
    t_called '^sudo box enable ombi'; t_called '^sudo box start ombi'
}
test_rollback_leaves_ombi_alone_when_its_state_was_unknown() {
    _ombi_stopped_by_change unknown
    _txn_offer_ombi <<< "y" > "$HOME/out"
    t_eq "" "$(cat "$HOME/out")"; t_not_called '^sudo box (enable|start) ombi'
}
test_stopping_ombi_is_remembered() {
    fake_ombi 1; _stop_and_disable_ombi 5054 > /dev/null; t_eq 1 "$TXN_OMBI_STOPPED"
}
test_commit_rolls_back_on_a_new_critical_failure() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    t_begin auto-config 0 settings 0; fake_unit seerr.service failed enabled
    ( _txn_commit ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "service"; t_contains "$(cat "$HOME/out")" "The change was undone"
    _drop_transaction
}
# Seerr answers, but not about its setup: that is no sign that the change lost the settings
test_commit_keeps_a_change_after_which_the_setup_cannot_be_read() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    t_begin auto-config 0 settings 0; TXN_BASELINE+=$'\nanswers=pass\ninitialized=pass'
    fake_http /api/v1/settings/public 500 '{}'
    ( _txn_commit ) > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "" "$(grep 'Undoing the change' "$HOME/out" || true)"; t_nofile "$MARKER_FILE"
}
# Seerr says itself that it is no longer set up: the change lost the settings
test_commit_rolls_back_an_install_that_is_no_longer_set_up() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; fake_seerr_listens
    t_begin auto-config 0 settings 0; TXN_BASELINE+=$'\nanswers=pass\ninitialized=pass'
    fake_http /api/v1/settings/public 200 '{"initialized":false}'
    ( _txn_commit ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Undoing the change: these checks failed after the change: initialized"
    _drop_transaction
}
# Only Seerr's own word counts for that. A program on its port that seerr.service did not start is
# not asked, so its "not set up" undoes nothing: the setup could not be told, and that proves nothing.
test_commit_keeps_a_change_after_which_the_program_on_the_port_is_not_known_to_be_seerr() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    t_begin auto-config 0 settings 0; TXN_BASELINE+=$'\nanswers=pass\ninitialized=pass'
    fake_listen 12345 node 999 10.0.0.5
    fake_http /api/v1/settings/public 200 '{"initialized":false}'
    ( _txn_commit ) > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "" "$(grep 'Undoing the change' "$HOME/out" || true)"; t_nofile "$MARKER_FILE"
    t_not_called '^curl .*/api/v1/settings/public'
}
# Nor does its "set up" stand in for Seerr's: a Seerr that was not set up before is not said to be
# The port was that program's before the change as well, so the change took nothing from Seerr.
test_commit_does_not_take_the_word_of_another_program_that_seerr_is_set_up() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    t_begin auto-config 0 settings 0; TXN_BASELINE+=$'\nanswers=problem\ninitialized=na'
    fake_listen 12345 - 1 10.0.0.5
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
    _txn_commit > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "unknown" "$(_chk_state initialized)"; t_not_called '^curl .*/api/v1/settings/public'
    t_nofile "$MARKER_FILE"
}
# A program of another account that holds Seerr's port after the change is no Seerr that answers,
# whatever it answers: Seerr answered before, so the change is undone
test_commit_rolls_back_a_change_after_which_another_account_holds_the_port_of_seerr() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    t_begin auto-config 0 settings 0; TXN_BASELINE+=$'\nanswers=pass\ninitialized=na'
    fake_listen 12345 - 1 10.0.0.5
    ( _txn_commit ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Undoing the change: these checks failed after the change: answers"
    t_contains "$(cat "$HOME/out")" "port 12345 is held by a program of another account"
    _drop_transaction
}
# Only a listener that the kernel's lists name another account for is another account's. A Seerr
# that answers after the change is kept where ss names no process for its listener, and where
# nothing says whose the listener is: "could not tell" undoes nothing.
# The proxy's unit as an earlier version of this script wrote it has "Wants=seerr.service": systemd
# then starts Seerr whenever it starts the proxy, also a proxy that failed and is started again. The
# proxy now runs on while Seerr is stopped for a change, so that line goes first, systemd reads the
# unit again, and the proxy is not started again for it.
_t_an_old_unit_of_the_proxy() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    sed -i 's|^Description=Seerr Subpath Proxy$|&\nAfter=seerr.service\nWants=seerr.service|' "$T_PROXY_UNIT"
    grep -qx 'Wants=seerr.service' "$T_PROXY_UNIT" || _t_die "the old unit was not written: $(cat "$T_PROXY_UNIT")"
    : > "$HOME/.fake/calls"
}
T_PROXY_UNIT=""
_t_systemd_read_the_units_before_seerr_was_stopped() {
    local read stop
    read="$(grep -n '^systemctl --user daemon-reload' "$HOME/.fake/calls" | head -n 1)"
    stop="$(grep -n '^systemctl --user stop seerr$' "$HOME/.fake/calls" | head -n 1)"
    [[ -n "$read" && -n "$stop" && "${read%%:*}" -lt "${stop%%:*}" ]] || _t_die "not in that order: $(cat "$HOME/.fake/calls")"
}
# A restore stops Seerr as well, under a proxy that runs on. Its unit can have the line again by
# then: a backup of an earlier version, restored, puts it back.
test_a_restore_takes_that_line_out_before_it_stops_seerr_under_a_proxy_that_runs_on() {
    T_PROXY_UNIT="$HOME/.config/systemd/user/seerr-proxy.service"; _t_an_old_unit_of_the_proxy
    t_begin restore 1 full 0 > /dev/null 2>&1
    sed -i 's|^After=seerr.service$|&\nWants=seerr.service|' "$T_PROXY_UNIT"
    systemctl --user start seerr; : > "$HOME/.fake/calls"
    _txn_restore_backup > "$HOME/out" 2>&1; t_eq 0 "$?" "$(cat "$HOME/out")"
    _t_systemd_read_the_units_before_seerr_was_stopped
    t_eq "" "$(grep '^Wants=' "$T_PROXY_UNIT" || true)"; t_eq "active active" "$(_states)"
    _drop_transaction
}
# A restore goes on where the line cannot be dealt with, and says which of the two it was: the line
# is still in the unit, or it is out and systemd could not be made to read the unit again
test_a_restore_says_that_the_line_is_out_where_systemd_cannot_read_the_unit_again() {
    T_PROXY_UNIT="$HOME/.config/systemd/user/seerr-proxy.service"; _t_an_old_unit_of_the_proxy
    t_begin restore 1 full 0 > /dev/null 2>&1
    sed -i 's|^After=seerr.service$|&\nWants=seerr.service|' "$T_PROXY_UNIT"
    systemctl --user start seerr; : > "$HOME/.fake/calls"
    # The first time systemd is told to read the units again, it fails
    : > "$HOME/reload-fails"
    # shellcheck disable=SC2329 # called by seerr.sh
    systemctl() {
        if [[ "$*" == "--user daemon-reload" && -e "$HOME/reload-fails" ]]; then
            rm -f "$HOME/reload-fails"; _t_record "systemctl $*"; return 1
        fi
        t_systemctl "$@"
    }
    _txn_restore_backup > "$HOME/out" 2>&1; t_eq 0 "$?" "$(cat "$HOME/out")"
    t_nofile "$HOME/reload-fails"
    local out; out="$(t_shown < "$HOME/out" | sed 's/│//g' | tr -s ' \n' ' ')"
    t_contains "$out" "systemd could not be made to read seerr-proxy.service again (systemctl --user daemon-reload failed), so it can still start Seerr together with the proxy while Seerr is stopped for the restore."
    t_contains "$out" "The line Wants=seerr.service was taken out of $T_PROXY_UNIT."
    [[ "$out" != *"could not be taken out"* ]] || _t_die "the line was said to be still there: $out"
    _drop_transaction
}
test_a_restore_says_that_the_line_is_still_there_where_the_unit_cannot_be_written() {
    [[ "$(command id -u)" -ne 0 ]] || { echo "skip: root writes every file"; return 0; }
    T_PROXY_UNIT="$HOME/.config/systemd/user/seerr-proxy.service"; _t_an_old_unit_of_the_proxy
    t_begin restore 1 full 0 > /dev/null 2>&1
    sed -i 's|^After=seerr.service$|&\nWants=seerr.service|' "$T_PROXY_UNIT"
    systemctl --user start seerr; : > "$HOME/.fake/calls"
    # No file can be made beside the unit, so the unit cannot be written anew
    # shellcheck disable=SC2329 # called by seerr.sh
    mktemp() { [[ "$*" != "$T_PROXY_UNIT."* ]] || return 1; command mktemp "$@"; }
    _txn_restore_backup > "$HOME/out" 2>&1
    local out; out="$(t_shown < "$HOME/out" | sed 's/│//g' | tr -s ' \n' ' ')"
    t_contains "$out" "The line Wants=seerr.service could not be taken out of $T_PROXY_UNIT: with it, systemd can start Seerr together with the proxy while Seerr is stopped for the restore."
    [[ "$out" != *"was taken out"* ]] || _t_die "the line was said to be out: $out"
    _drop_transaction
}
test_a_change_takes_the_line_that_starts_seerr_out_of_an_old_unit_of_the_proxy() {
    T_PROXY_UNIT="$HOME/.config/systemd/user/seerr-proxy.service"; _t_an_old_unit_of_the_proxy
    t_begin restore 1 full 0 > "$HOME/out" 2>&1
    t_eq "" "$(grep '^Wants=' "$T_PROXY_UNIT" || true)" "$(cat "$T_PROXY_UNIT")"
    t_contains "$(cat "$T_PROXY_UNIT")" "After=seerr.service"; t_contains "$(cat "$T_PROXY_UNIT")" "Environment=PROXY_PORT=5054"
    _t_systemd_read_the_units_before_seerr_was_stopped
    t_not_called '^systemctl --user (restart|stop|start)( [^ ]+)* seerr-proxy'
    t_eq "inactive active" "$(_states)"; t_eq 4300 "$(systemctl --user show --property=MainPID --value seerr-proxy)"
    t_contains "$(t_shown < "$HOME/out")" "seerr-proxy.service no longer has systemd start Seerr together with the proxy"
    # The backup holds the unit without the line, so an undo does not put it back
    t_eq "" "$(grep -r '^Wants=' "$BACKUP_DIR" || true)"
    _drop_transaction
}
test_a_change_leaves_a_unit_of_the_proxy_without_that_line_as_it_is() {
    T_PROXY_UNIT="$HOME/.config/systemd/user/seerr-proxy.service"; _t_an_old_unit_of_the_proxy
    sed -i '/^Wants=/d' "$T_PROXY_UNIT"
    local before; before="$(cat "$T_PROXY_UNIT")"
    t_begin restore 1 full 0 > "$HOME/out" 2>&1
    t_eq "$before" "$(cat "$T_PROXY_UNIT")"; t_not_called '^systemctl --user daemon-reload'
    t_eq "" "$(grep 'no longer has systemd start' "$HOME/out" || true)"
    _drop_transaction
}
# Where systemd cannot read the unit again, it would still start Seerr with the proxy: the change
# ends before Seerr is stopped
test_a_change_ends_before_seerr_is_stopped_where_systemd_cannot_read_the_unit_again() {
    T_PROXY_UNIT="$HOME/.config/systemd/user/seerr-proxy.service"; _t_an_old_unit_of_the_proxy
    # shellcheck disable=SC2329 # called by seerr.sh
    systemctl() { [[ "$*" != "--user daemon-reload" ]] || return 1; t_systemctl "$@"; }
    ( t_begin restore 1 full 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(t_shown < "$HOME/out")" "systemd could not be made to read seerr-proxy.service again"
    t_eq "active active" "$(_states)"; t_not_called '^systemctl --user stop seerr$'
    t_eq "" "$(_backup_list)"; t_nofile "$STOPPED_FILE"; t_nofile "$MARKER_FILE"
}
# A unit that cannot be written is left as it is, and nothing was changed
test_a_change_ends_where_the_line_cannot_be_taken_out_of_the_unit_of_the_proxy() {
    [[ "$(command id -u)" -ne 0 ]] || { echo "skip: root writes every file"; return 0; }
    T_PROXY_UNIT="$HOME/.config/systemd/user/seerr-proxy.service"; _t_an_old_unit_of_the_proxy
    chmod 500 "$HOME/.config/systemd/user"
    ( t_begin restore 1 full 0 ) > "$HOME/out" 2>&1; local rc=$?
    chmod 700 "$HOME/.config/systemd/user"
    t_eq 1 "$rc"; t_contains "$(t_shown < "$HOME/out")" "Nothing was changed."
    t_contains "$(cat "$T_PROXY_UNIT")" "Wants=seerr.service"
    t_eq "active active" "$(_states)"; t_not_called '^systemctl --user stop seerr$'
}

# $1 = what is known of the listener: own (the lists name this account), unlisted (they do not hold
# it) or unreadable (they cannot be read)
_t_commit_keeps_a_change_with_a_listener_that_ss_names_no_process_for() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    t_begin auto-config 0 settings 0; TXN_BASELINE+=$'\nanswers=pass\ninitialized=na'
    # After a build, a Seerr that does not answer undoes the change whatever was so before
    TXN_BUILD=1
    case "$1" in
        own) fake_listen 12345 - 1 10.0.0.5 "$(id -u)" ;;
        unlisted) fake_listen 12345 - 1 10.0.0.5 unlisted ;;
        unreadable) fake_listen 12345 - 1 10.0.0.5; fake_socket_lists_unreadable ;;
    esac
    ( _txn_commit ) > "$HOME/out" 2>&1; t_eq 0 "$?" "$(cat "$HOME/out")"
    t_eq "" "$(grep 'Undoing the change' "$HOME/out" || true)"; t_nofile "$MARKER_FILE"
    _drop_transaction
}
test_commit_keeps_a_change_where_ss_names_no_process_for_the_listener_of_seerr() {
    _t_commit_keeps_a_change_with_a_listener_that_ss_names_no_process_for own
}
test_commit_keeps_a_change_where_the_kernels_lists_do_not_hold_the_listener_of_seerr() {
    _t_commit_keeps_a_change_with_a_listener_that_ss_names_no_process_for unlisted
}
test_commit_keeps_a_change_where_nothing_says_whose_the_listener_of_seerr_is() {
    _t_commit_keeps_a_change_with_a_listener_that_ss_names_no_process_for unreadable
}
test_commit_that_cannot_record_the_start_rolls_back() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin auto-config 0 settings 0
    echo BROKEN > "$HOME/.config/seerr/settings.json"
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _marker_write() { return 1; }
    ( _txn_commit ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/.config/seerr/settings.json")" "SEERRKEY"
    _drop_transaction
}
test_commit_keeps_going_when_the_check_was_already_failing() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service failed enabled
    _answering
    t_begin auto-config 1 settings 0; ( _txn_commit ) > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" 'run "Configure Subpath Proxy"'; t_nofile "$MARKER_FILE"
    t_contains "$(cat "$HOME/out")" "settings.json was not changed"
}
test_commit_after_a_build_requires_an_answer() {
    fx_ours standalone; fake_unit seerr.service inactive enabled      # was already down before
    t_begin update 0 full 1; fake_unit seerr.service active enabled 4242 0       # running but never answers
    TXN_BASELINE+=$'\nanswers=problem'
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _wait_for_seerr() { return 1; }
    ( _txn_commit ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "answers"
    _drop_transaction
}
test_commit_finishes_adoption_and_prunes() {
    fx_base; fake_unit seerr.service active enabled 4242 0; fake_proc_env 4242 PORT=2725
    _answering; fake_http /api/v1/settings/public 200 '{"initialized":true}'
    t_begin proxy 0 settings 0; t_eq "full" "$(_manifest_get "$BACKUP_DIR" KIND)"     # adoption forces a full backup
    _adopt_legacy 0 /usr/bin/node; systemctl --user start seerr
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _backup_prune() { _t_record "prune"; }
    ( _txn_commit ) > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_nofile "$HOME/seerr/config/settings.json"; t_file "$HOME/.config/seerr/db/db.sqlite3"
    t_called '^prune'; t_eq "" "$(grep 'data waits' "$HOME/out" || true)"
    _detect; t_eq "home" "$DET_DATA_KIND"; t_eq "process" "$DET_DATA_SOURCE"
}
# The settings and database checks look where the data is now, not where it was before the change
test_commit_detects_again_before_its_checks() {
    fx_base; fake_unit seerr.service active enabled 4242 0; fake_proc_env 4242 PORT=2725; _answering
    t_begin update 0 full 0; t_eq "legacy" "$DET_DATA_KIND"
    _adopt_legacy 0 /usr/bin/node; systemctl --user start seerr
    eval "_checks_as_before() $(declare -f _run_checks | tail -n +2)"
    # shellcheck disable=SC2329 # called by seerr.sh
    _run_checks() { _t_record "checks with data in $DET_DATA_KIND"; _checks_as_before "$@"; }
    ( _txn_commit ) > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "checks with data in home" "$(grep -m1 '^checks with' "$HOME/.fake/calls")"
}
test_commit_keeps_a_previous_build_whose_data_has_no_copy() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 1
    systemctl --user start seerr
    mkdir -p "$HOME/seerr.previous/config"; echo ONLY > "$HOME/seerr.previous/config/settings.json"
    ( _txn_commit ) > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_file "$HOME/seerr.previous/config/settings.json"; t_contains "$(cat "$HOME/out")" "has no other copy"
    cp "$HOME/seerr.previous/config/settings.json" "$BACKUP_DIR/config-home/x"
    mkdir -p "$BACKUP_DIR/app-config"; cp "$HOME/seerr.previous/config/settings.json" "$BACKUP_DIR/app-config/"
    _txn_remove_previous; t_eq 0 "$?"; t_nofile "$HOME/seerr.previous"
}
test_changed_names_never_print_values() {
    fx_ours standalone; _detect; _backup_create x settings
    local out; t_contains "$(_settings_changed_names "$BACKUP_DIR")" "settings.json was not changed"
    jq '.network.trustProxy=true | .radarr=[{"apiKey":"SECRET"}]' "$HOME/.config/seerr/settings.json" > "$HOME/t" && mv "$HOME/t" "$HOME/.config/seerr/settings.json"
    out="$(_settings_changed_names "$BACKUP_DIR")"
    t_contains "$out" "Changed in settings.json: network.trustProxy, radarr[0]"
    t_eq "" "$(grep SECRET <<< "$out" || true)"
}

# --- A run that was killed ---------------------------------------------------

# The run is gone: nothing of it is left in this shell
_killed() {
    # shellcheck disable=SC2034 # read by seerr.sh
    TXN_ACTIVE=0 TXN_STOPPED=0 LOCK_HELD=0 TXN_BUILD=0 BACKUP_DIR="" TXN_OMBI_TURNING_OFF=0
}
# A change that reached the start of the services, and left Seerr not answering
_killed_after_start() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; t_begin update 0 full 0
    _marker_write started; systemctl --user start seerr; echo '{"new":true}' > "$HOME/.config/seerr/settings.json"
    _killed
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _wait_for_seerr() { return 1; }
}

test_recovery_restores_for_phase_changing() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 0
    echo HALF > "$HOME/.config/seerr/settings.json"; _killed
    _recover_killed_run > "$HOME/out"
    t_contains "$(cat "$HOME/.config/seerr/settings.json")" "SEERRKEY"; t_nofile "$MARKER_FILE"
    t_eq "active" "$(systemctl --user is-active seerr)"
    t_contains "$(cat "$HOME/out")" "restoring the backup from 20"
    t_contains "$(trap -p TERM)" "exit 143"      # interrupts work again afterwards
}
test_recovery_puts_the_previous_build_back() {
    fx_ours standalone; t_begin update 0 full 1
    mv "$HOME/seerr" "$HOME/seerr.previous"; mkdir -p "$HOME/seerr"; echo NEW > "$HOME/seerr/marker"; _killed
    _recover_killed_run > /dev/null
    t_nofile "$HOME/seerr/marker"; t_file "$HOME/seerr/dist/index.js"; t_nofile "$HOME/seerr.previous"
}
test_recovery_of_a_base_install_killed_while_carrying_over() {
    fx_base; fake_unit seerr.service active enabled 4242 0; _answering
    local before; before="$(cd "$HOME/seerr/config" && find . -type f | sort | xargs cksum)"
    t_begin update 0 full 0
    cp "$HOME/seerr/config/settings.json" "$HOME/.config/seerr/settings.json"; _killed
    _recover_killed_run > /dev/null
    t_nofile "$HOME/.config/seerr/settings.json"; t_nofile "$HOME/.config/seerr/db/db.sqlite3"
    t_eq "$before" "$(cd "$HOME/seerr/config" && find . -type f | sort | xargs cksum)"
    t_eq "legacy" "$DET_DATA_KIND"; t_nofile "$MARKER_FILE"
}
test_recovery_that_cannot_restore_keeps_the_marker() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; t_begin update 0 full 0
    echo BROKEN > "$HOME/.config/seerr/settings.json"; _killed; _restore_fails
    ( _recover_killed_run ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_file "$MARKER_FILE"; t_eq "inactive" "$(systemctl --user is-active seerr)"
    _expect_restore_failure
}
test_recovery_clears_a_marker_without_a_backup() {
    fx_ours standalone; mkdir -p "$BACKUP_ROOT/no-manifest"; echo HALF > "$HOME/.config/seerr/settings.json"
    local name
    for name in "" gone no-manifest ..; do
        printf 'BACKUP=%s\nPHASE=changing\nACTION=update\nBUILD=0\n' "$name" > "$MARKER_FILE"
        _recover_killed_run > "$HOME/out"
        t_nofile "$MARKER_FILE"; t_contains "$(cat "$HOME/out")" "nothing was restored"
    done
    t_eq "HALF" "$(cat "$HOME/.config/seerr/settings.json")"; t_not_called ' (stop|start)( |$)'
}
test_recovery_keeps_a_healthy_started_state() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
    t_begin update 0 full 0; _marker_write started; systemctl --user start seerr
    jq '.main.applicationUrl="https://new"' "$HOME/.config/seerr/settings.json" > "$HOME/t" && mv "$HOME/t" "$HOME/.config/seerr/settings.json"
    _killed; _recover_killed_run > /dev/null
    t_contains "$(cat "$HOME/.config/seerr/settings.json")" "https://new"; t_nofile "$MARKER_FILE"
}
test_recovery_of_a_broken_started_state_asks_and_restores() {
    _killed_after_start
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _can_ask() { return 0; }
    _recover_killed_run <<< "y" > "$HOME/out"
    t_contains "$(cat "$HOME/.config/seerr/settings.json")" "SEERRKEY"; t_nofile "$MARKER_FILE"
}
test_recovery_of_a_broken_started_state_keeps_it_on_no() {
    _killed_after_start
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _can_ask() { return 0; }
    _recover_killed_run <<< "n" > "$HOME/out"
    t_eq '{"new":true}' "$(cat "$HOME/.config/seerr/settings.json")"; t_nofile "$MARKER_FILE"
}
# The marker of the run that was killed says that it turned Ombi off, which was on before
_t_marker_says_ombi_was_turned_off() {
    sed -i '/^OMBI_OFF=/d' "$MARKER_FILE"; echo 'OMBI_OFF=enable start' >> "$MARKER_FILE"
    t_eq "enable start" "$(_marker_get OMBI_OFF)"
}
# The run that was killed had turned Ombi off, as its record says. A no to the restore keeps the
# install as that run left it, and Ombi off with it: where that install is not behind the proxy,
# nothing needs Ombi off, so that is said, with the commands. Behind the proxy Ombi is meant to be
# off, and nothing is said.
test_recovery_of_a_broken_started_state_names_the_ombi_that_run_turned_off_on_no() {
    _killed_after_start
    _t_marker_says_ombi_was_turned_off; fake_ombi_unit inactive disabled; fake_ombi 0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _can_ask() { return 0; }
    _recover_killed_run <<< "n" > "$HOME/out"
    local out; out="$(t_shown < "$HOME/out")"
    t_contains "$out" "Nothing was restored. The backup from before that change is in"
    t_contains "$out" "An earlier run turned Ombi off, and it is still off"
    t_contains "$out" "sudo box enable ombi"; t_contains "$out" "sudo box start ombi"
    t_eq 1 "$(grep -c 'turned Ombi off' <<< "$out")" "times it was said"
    t_nofile "$MARKER_FILE"; t_nofile "$OMBI_OFF_FILE"; t_not_called '^sudo box (enable|start)'
    t_boxes_stand_alone "$(cat "$HOME/out")"
}
test_recovery_of_a_broken_started_state_says_nothing_of_ombi_on_no_where_that_run_did_not_touch_it() {
    _killed_after_start
    fake_ombi_unit inactive disabled; fake_ombi 0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _can_ask() { return 0; }
    _recover_killed_run <<< "n" > "$HOME/out"
    t_contains "$(cat "$HOME/out")" "Nothing was restored."
    t_eq "" "$(grep -E 'Ombi|sudo box' "$HOME/out" || true)"
}
test_recovery_of_a_broken_started_state_behind_the_proxy_says_nothing_of_ombi_on_no() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; t_begin update 1 full 0
    _marker_write started; systemctl --user start seerr; _killed
    _t_marker_says_ombi_was_turned_off; fake_ombi_unit inactive disabled; fake_ombi 0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _wait_for_seerr() { return 1; }
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _can_ask() { return 0; }
    _recover_killed_run <<< "n" > "$HOME/out"
    t_contains "$(cat "$HOME/out")" "Nothing was restored."
    t_eq "" "$(grep -E 'turned Ombi off|sudo box' "$HOME/out" || true)"; t_nofile "$MARKER_FILE"
}
test_recovery_does_not_decide_without_a_terminal() {
    _killed_after_start
    ( _recover_killed_run <<< "y" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Run this script in a terminal"
    t_eq '{"new":true}' "$(cat "$HOME/.config/seerr/settings.json")"; t_file "$MARKER_FILE"
}
test_prepare_recovers_before_it_reads_the_install() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 0
    echo HALF > "$HOME/.config/seerr/settings.json"; _killed
    _txn_prepare update 0 > /dev/null
    t_contains "$TXN_BASELINE" "settings=pass"; t_eq 0 "$TXN_BUILD"; t_nofile "$MARKER_FILE"
}
# A build that was killed: the app folder from before is moved aside, and the new one still holds the
# file in which the build says that it has not finished
_unfinished_build() {
    mv "$HOME/seerr" "$HOME/seerr.previous"; mkdir -p "$HOME/seerr"
    printf 'TAG=v9.9.9\nTIME=20261228-120000\n' > "$HOME/seerr/.seerr-build-unfinished"
}
# Every file of both app folders and the units, with its checksum
_app_folders() {
    (cd "$HOME" && find seerr seerr.previous .config/systemd -type f 2>/dev/null | sort | xargs cksum)
}
test_interrupted_install_recovery_spares_an_app_folder_with_data() {
    fx_base; mkdir -p "$HOME/seerr.previous/dist"; : > "$HOME/seerr/.seerr-build-unfinished"
    local before; before="$(_app_folders)"
    _recover_interrupted_install > "$HOME/out"; t_eq "$before" "$(_app_folders)"
    t_contains "$(cat "$HOME/out")" "left as they are"; t_not_called '^systemctl --user (stop|start)'
}
test_interrupted_install_recovery_spares_a_previous_folder_with_data() {
    fx_ours standalone; _unfinished_build; echo NEW > "$HOME/seerr/marker"
    echo ONLY > "$HOME/seerr.previous/config/settings.json"
    local before; before="$(_app_folders)"
    _recover_interrupted_install > "$HOME/out"; t_eq "$before" "$(_app_folders)"
    t_contains "$(cat "$HOME/out")" "left as they are"; t_not_called '^systemctl --user (stop|start)'
}
test_without_a_marker_an_interrupted_install_is_put_back() {
    fx_ours standalone; _unfinished_build; echo NEW > "$HOME/seerr/marker"
    _recover_killed_run > /dev/null
    t_file "$HOME/seerr/dist/index.js"; t_nofile "$HOME/seerr.previous"
    t_nofile "$HOME/seerr/marker"; t_nofile "$HOME/seerr/.seerr-build-unfinished"
}

# --- An unfinished build is recorded, never guessed --------------------------

# What the base script and the published seerr.sh leave behind: no committag.json, and an app folder
# from an update long ago.  $1 = the fixture
_no_committag_and_a_stale_previous() {
    "$@"; fake_unit seerr.service active enabled 4242 0; _answering
    rm "$HOME/seerr/committag.json"
    mkdir -p "$HOME/seerr/config.adopted-20260101-000000" "$HOME/seerr.previous/dist"
    echo KEPT > "$HOME/seerr/config.adopted-20260101-000000/settings.json"
    echo OLDER > "$HOME/seerr.previous/dist/index.js"
}
test_recovery_leaves_a_running_install_without_committag_alone() {
    _no_committag_and_a_stale_previous fx_ours standalone
    local before; before="$(_app_folders)"
    _txn_prepare update 0 > "$HOME/out" 2>&1
    t_eq "$before" "$(_app_folders)"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_not_called '^systemctl --user (stop|start|restart|reset-failed)'
    t_eq "" "$(grep -E 'interrupted|unfinished|not finished' "$HOME/out" || true)"
    # The same with settings in the stale folder
    mkdir -p "$HOME/seerr.previous/config"; echo OLD > "$HOME/seerr.previous/config/settings.json"
    before="$(_app_folders)"
    _txn_prepare update 0 > "$HOME/out" 2>&1
    t_eq "$before" "$(_app_folders)"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_not_called '^systemctl --user (stop|start|restart|reset-failed)'
}
test_recovery_leaves_a_stopped_install_without_committag_alone() {
    _no_committag_and_a_stale_previous fx_ours standalone; systemctl --user stop seerr; rm "$HOME/.fake/calls"
    local before; before="$(_app_folders)"
    _recover_interrupted_install > "$HOME/out"
    t_eq "$before" "$(_app_folders)"; t_eq "" "$(cat "$HOME/out")"; t_not_called '^systemctl --user start'
}
test_a_change_without_a_build_is_not_refused_for_a_missing_committag() {
    _no_committag_and_a_stale_previous fx_base; fake_proc_env 4242 PORT=2725
    local before; before="$(_app_folders)"
    _txn_prepare proxy 0 > /dev/null 2>&1
    t_eq "$before" "$(_app_folders)"; t_eq "active" "$(systemctl --user is-active seerr)"
    ( _txn_begin settings 0 ) > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "" "$(grep 'Reinstall / Update' "$HOME/out" || true)"; t_file "$MARKER_FILE"
    _marker_clear
}
test_a_change_without_a_build_is_refused_in_an_unfinished_build() {
    fx_ours standalone; : > "$HOME/seerr/.seerr-build-unfinished"      # nothing from before it is left
    _txn_prepare proxy 0 > "$HOME/out" 2>&1
    t_contains "$(cat "$HOME/out")" "was not finished"; t_file "$HOME/seerr/dist/index.js"
    ( _txn_begin settings 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" 'Run "Reinstall / Update"'; t_contains "$(cat "$HOME/out")" "Nothing was changed"
    t_nofile "$MARKER_FILE"; t_eq "" "$(_backup_list)"
}
test_interrupted_install_recovery_does_nothing_while_seerr_runs() {
    fx_ours standalone; _unfinished_build; echo NEW > "$HOME/seerr/marker"
    fake_unit seerr.service active enabled 4242 0
    local before; before="$(_app_folders)"
    _recover_interrupted_install > "$HOME/out"
    t_eq "$before" "$(_app_folders)"; t_eq "active" "$(systemctl --user is-active seerr)"
    t_contains "$(cat "$HOME/out")" "Seerr is running"; t_not_called '^systemctl --user (stop|start)'
}
test_interrupted_install_recovery_does_not_put_back_an_unfinished_build() {
    fx_ours standalone; _unfinished_build
    : > "$HOME/seerr.previous/.seerr-build-unfinished"; echo NEW > "$HOME/seerr/marker"
    local before; before="$(_app_folders)"
    _recover_interrupted_install > "$HOME/out"
    t_eq "$before" "$(_app_folders)"; t_contains "$(cat "$HOME/out")" "was not finished either"
}

# --- A killed run that had turned Ombi off -----------------------------------

# A change that turned Ombi off, which was enabled and running, and was then killed
_killed_with_ombi_off() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    fake_ombi_unit active enabled; fake_ombi 1
    # shellcheck disable=SC2034 # read by seerr.sh
    TXN_OMBI_WAS_ENABLED=1 TXN_OMBI_WAS_RUNNING=1
    t_begin update 0 full 0
    TXN_OMBI_TURNING_OFF=1; _marker_write changing
    sudo box stop ombi; sudo box disable ombi
    _killed
}
# What the output says about Ombi, without its colours and marks
_ombi_lines() {
    grep -E 'Ombi|Swizzin panel|sudo box' "$HOME/out" | sed 's/\x1b\[[0-9;]*[mK]//g; s/^ *[^ A-Za-z]* *//' | tr '\n' '|'
}
test_recovery_says_that_a_killed_run_left_ombi_off() {
    _killed_with_ombi_off
    _recover_killed_run > "$HOME/out"
    t_eq "An earlier run turned Ombi off, and it is still off|To turn it on again, use the Swizzin panel, or run:|sudo box enable ombi|sudo box start ombi|" "$(_ombi_lines)"
    t_nofile "$MARKER_FILE"; t_eq "active" "$(systemctl --user is-active seerr)"
}
test_recovery_names_only_what_is_still_off_of_ombi() {
    _killed_with_ombi_off; sudo box enable ombi
    _recover_killed_run > "$HOME/out"
    t_contains "$(_ombi_lines)" "sudo box start ombi"; t_eq "" "$(grep 'sudo box enable' "$HOME/out" || true)"
}
test_recovery_says_nothing_about_an_ombi_that_is_on_again() {
    _killed_with_ombi_off; sudo box enable ombi; sudo box start ombi
    _recover_killed_run > "$HOME/out"; t_eq "" "$(_ombi_lines)"
}
test_recovery_says_nothing_about_ombi_when_the_run_did_not_touch_it() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 0; _killed
    _recover_killed_run > "$HOME/out"; t_eq "" "$(_ombi_lines)"
}
test_recovery_of_a_missing_backup_still_says_that_ombi_was_left_off() {
    _killed_with_ombi_off; rm -rf "$BACKUP_ROOT"/2*
    _recover_killed_run > "$HOME/out"
    t_contains "$(_ombi_lines)" "sudo box enable ombi|sudo box start ombi|"; t_nofile "$MARKER_FILE"
}
# A change that is kept runs behind the proxy, where Ombi is meant to be off
test_recovery_that_keeps_the_change_says_nothing_about_ombi() {
    _killed_with_ombi_off; fake_http /api/v1/settings/public 200 '{"initialized":true}'
    # shellcheck disable=SC2034 # read by seerr.sh
    TXN_OMBI_TURNING_OFF=1
    BACKUP_DIR="$(_newest_backup)"; _marker_write started; systemctl --user start seerr
    t_eq "enable start" "$(_marker_get OMBI_OFF)"; _killed
    _recover_killed_run > "$HOME/out"
    t_contains "$(cat "$HOME/out")" "kept as it is"; t_eq "" "$(_ombi_lines)"
}

# --- Clean-up takes only the script's own work files -------------------------

T_USER_COPIES=(settings.json.backup settings.json.bak123 settings.work.mine)
# The script's own leftover, and copies a user made since the backup of the change was taken
_work_file_and_user_copies() {
    local name
    command sleep 0.05
    echo WORK > "$HOME/.config/seerr/.seerr-work.settings.aB3dE6"
    for name in "${T_USER_COPIES[@]}"; do echo MINE > "$HOME/.config/seerr/$name"; done
}
_only_the_work_file_is_gone() {
    local name
    for name in "${T_USER_COPIES[@]}"; do t_eq "MINE" "$(cat "$HOME/.config/seerr/$name" 2>&1)" "$name"; done
    t_nofile "$HOME/.config/seerr/.seerr-work.settings.aB3dE6"
}
test_recovery_removes_only_the_scripts_own_work_files() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 0
    echo HALF > "$HOME/.config/seerr/settings.json"; _work_file_and_user_copies; _killed
    _recover_killed_run > /dev/null
    t_contains "$(cat "$HOME/.config/seerr/settings.json")" "SEERRKEY"; _only_the_work_file_is_gone
}
test_recovery_without_a_marker_removes_only_the_scripts_own_work_files() {
    fx_ours standalone; _work_file_and_user_copies
    _recover_killed_run > /dev/null; _only_the_work_file_is_gone
}
test_rollback_removes_only_the_scripts_own_work_files() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 0
    _work_file_and_user_copies
    ( _rollback "test" ) > /dev/null 2>&1; _only_the_work_file_is_gone
    _drop_transaction
}
test_commit_removes_only_the_scripts_own_work_files() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 0
    systemctl --user start seerr; _work_file_and_user_copies
    ( _txn_commit ) > /dev/null 2>&1; t_eq 0 "$?"; _only_the_work_file_is_gone
}

# --- A restore never runs over a running Seerr -------------------------------

# "systemctl stop" of one unit fails and the unit keeps running  $1 = unit
_stop_fails() {
    T_STUCK="$1"
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    systemctl() { [[ "$*" != "--user stop $T_STUCK" ]] || return 1; t_systemctl "$@"; }
}
_expect_not_stopped() {
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "could not be stopped"; t_contains "$out" "$BACKUP_ROOT/2"; t_file "$MARKER_FILE"
    t_eq "" "$(grep 'The change was undone' "$HOME/out" || true)"
}
test_rollback_does_not_restore_over_a_running_seerr() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin auto-config 0 settings 0
    echo BROKEN > "$HOME/.config/seerr/settings.json"; _stop_fails seerr
    ( _rollback "test" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "BROKEN" "$(cat "$HOME/.config/seerr/settings.json")"; _expect_not_stopped
    _drop_transaction
}
# A proxy that the change started is stopped before anything is put back, as Seerr is: one that
# cannot be stopped ends the restore
test_rollback_does_not_restore_while_a_proxy_that_the_change_started_runs() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin proxy 1 settings 0
    echo unit > "$HOME/.config/systemd/user/seerr-proxy.service"; fake_unit seerr-proxy.service active enabled 4300 0
    echo BROKEN > "$HOME/.config/seerr/settings.json"; _stop_fails seerr-proxy
    ( _rollback "test" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "BROKEN" "$(cat "$HOME/.config/seerr/settings.json")"; _expect_not_stopped
    _drop_transaction
}
# One that ran before the change is not stopped for the restore: it writes nothing that is put back,
# and holds its port meanwhile
test_rollback_restores_while_a_proxy_that_ran_before_the_change_runs_on() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    _answering; t_begin auto-config 1 settings 0
    local good; good="$(cat "$HOME/.config/seerr/settings.json")"
    echo BROKEN > "$HOME/.config/seerr/settings.json"; _stop_fails seerr-proxy
    ( _rollback "test" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "$good" "$(cat "$HOME/.config/seerr/settings.json")"; t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq "active active" "$(_states)"; t_not_called '^systemctl --user stop seerr-proxy'
    _drop_transaction
}
test_rollback_does_not_swap_the_app_under_a_running_seerr() {
    fx_ours standalone; _answering; t_begin update 0 full 1
    mv "$HOME/seerr" "$HOME/seerr.previous"; mkdir -p "$HOME/seerr"; echo NEW > "$HOME/seerr/marker"
    fake_unit seerr.service active enabled 4242 0; _stop_fails seerr
    ( _rollback "test" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_file "$HOME/seerr/marker"; t_file "$HOME/seerr.previous/dist/index.js"; _expect_not_stopped
    _drop_transaction
}
test_recovery_does_not_restore_over_a_running_seerr() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; t_begin update 0 full 0
    systemctl --user start seerr; echo HALF > "$HOME/.config/seerr/settings.json"; _killed; _stop_fails seerr
    ( _recover_killed_run ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "HALF" "$(cat "$HOME/.config/seerr/settings.json")"; _expect_not_stopped
}

# --- Recovery waits for the Seerr it starts ----------------------------------

# A Seerr that answers only a few seconds after its start
_boots_slowly() {
    T_SLEEPS=0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    sleep() {
        T_SLEEPS=$((T_SLEEPS + 1))
        ((T_SLEEPS != 3)) || { _answering; fake_http /api/v1/settings/public 200 '{"initialized":true}'; }
    }
}
test_a_change_after_a_recovery_that_breaks_seerr_is_rolled_back() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; t_begin update 0 full 0
    echo HALF > "$HOME/.config/seerr/settings.json"; _killed; _boots_slowly
    _txn_prepare update 0 > /dev/null
    t_contains "$TXN_BASELINE" "answers=pass"
    _txn_begin settings 0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    curl() { _t_record "curl $*"; return 7; }
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _wait_for_seerr() { return 1; }
    ( _txn_commit ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "answers"; t_contains "$(cat "$HOME/out")" "The change was undone"
    _drop_transaction
}
test_recovery_gives_a_started_seerr_time_to_answer() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; t_begin update 0 full 0
    _marker_write started; systemctl --user start seerr
    jq '.main.applicationUrl="https://new"' "$HOME/.config/seerr/settings.json" > "$HOME/t" && mv "$HOME/t" "$HOME/.config/seerr/settings.json"
    _killed; _boots_slowly
    _recover_killed_run > "$HOME/out"; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "kept as it is"
    t_contains "$(cat "$HOME/.config/seerr/settings.json")" "https://new"; t_nofile "$MARKER_FILE"
}
test_recovery_says_when_the_restored_seerr_does_not_answer() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; t_begin update 0 full 0; _killed
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _wait_for_seerr() { _t_record "wait"; return 1; }
    _recover_killed_run > "$HOME/out"
    t_called '^wait'; t_contains "$(cat "$HOME/out")" "Seerr does not answer"
}
test_interrupted_install_recovery_waits_for_seerr() {
    fx_ours standalone; fake_unit seerr.service inactive enabled
    _unfinished_build
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _wait_for_seerr() { _t_record "wait"; }
    _recover_interrupted_install > /dev/null
    t_called '^wait'
}

# --- A rollback that is killed -----------------------------------------------

test_a_rollback_killed_half_way_is_completed_by_recovery() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
    t_begin update 0 full 0; _marker_write started
    jq '.main.applicationUrl="https://new"' "$HOME/.config/seerr/settings.json" > "$HOME/t" && mv "$HOME/t" "$HOME/.config/seerr/settings.json"
    (
        # shellcheck disable=SC2329 # a fake, called by seerr.sh
        _backup_restore_all() { _marker_get PHASE > "$HOME/phase"; exit 137; }
        _rollback "test"
    ) > /dev/null 2>&1
    t_eq "changing" "$(cat "$HOME/phase")"
    _killed; systemctl --user start seerr        # as a reboot would
    _recover_killed_run > /dev/null
    t_eq "" "$(grep 'https://new' "$HOME/.config/seerr/settings.json" || true)"; t_nofile "$MARKER_FILE"
}

# --- A backup that cannot be restored ----------------------------------------

_no_service_calls() {
    t_not_called ' (stop|start|restart|enable|disable)( |$)'
}
# A killed change whose backup then lost a file, with Seerr running again
_killed_with_a_damaged_backup() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; t_begin update 0 full 0
    rm "$BACKUP_DIR/config-home/settings.json"; T_BACKUP="$BACKUP_DIR"
    systemctl --user start seerr; echo HALF > "$HOME/.config/seerr/settings.json"; _killed
    rm "$HOME/.fake/calls"
}
_expect_given_up() {
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "$T_BACKUP"; t_contains "$out" "$T_BACKUP/config-home/settings.json"
    t_contains "$out" "$MARKER_FILE"; t_nofile "$MARKER_FILE"; _no_service_calls
    t_eq "HALF" "$(cat "$HOME/.config/seerr/settings.json")"; t_eq "active" "$(systemctl --user is-active seerr)"
}
test_recovery_leaves_the_services_alone_when_the_backup_is_incomplete() {
    _killed_with_a_damaged_backup
    _recover_killed_run > "$HOME/out"; t_eq 0 "$?"
    _expect_given_up
}
test_recovery_leaves_the_services_alone_when_the_manifest_names_no_parts() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; t_begin update 0 full 0
    sed -i '/^PART=/d' "$BACKUP_DIR/manifest"; systemctl --user start seerr; _killed
    rm "$HOME/.fake/calls"
    _recover_killed_run > "$HOME/out"; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "cannot be restored"; t_nofile "$MARKER_FILE"; _no_service_calls
}
test_recovery_does_not_offer_a_backup_it_cannot_restore() {
    _killed_with_a_damaged_backup
    printf 'BACKUP=%s\nPHASE=started\nACTION=update\nBUILD=0\n' "${T_BACKUP##*/}" > "$MARKER_FILE"
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _can_ask() { return 0; }
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _ask_yes() { _t_record "asked"; return 0; }
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _wait_for_seerr() { return 1; }
    _recover_killed_run > "$HOME/out"; t_eq 0 "$?"
    t_not_called '^asked'; _expect_given_up
}
test_rollback_leaves_the_services_alone_when_the_backup_is_incomplete() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; t_begin update 0 full 0
    rm "$BACKUP_DIR/config-home/settings.json"; T_BACKUP="$BACKUP_DIR"
    systemctl --user start seerr; echo HALF > "$HOME/.config/seerr/settings.json"; rm "$HOME/.fake/calls"
    ( _rollback "test" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    _expect_given_up
    _drop_transaction
}

# --- Recovery never loses a newer database -----------------------------------

_kept_folders() {
    find "$BACKUP_ROOT" -maxdepth 1 -name 'replaced-*' 2>/dev/null
}
# Killed in phase "changing"; then Seerr was started, as a reboot does, and changed its database
_killed_and_used_again() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 0
    T_BACKUP="$BACKUP_DIR"
    systemctl --user start seerr; _killed
    printf 'NEWER\0\001db' > "$HOME/.config/seerr/db/db.sqlite3"; echo NEWWAL > "$HOME/.config/seerr/db/db.sqlite3-wal"
    cp "$HOME/.config/seerr/db/db.sqlite3" "$HOME/newer"
}
test_recovery_keeps_a_database_seerr_changed_since() {
    _killed_and_used_again
    _recover_killed_run > "$HOME/out"
    t_same "$T_BACKUP/config-home/db/db.sqlite3" "$HOME/.config/seerr/db/db.sqlite3"
    local kept; kept="$(_kept_folders)"
    t_same "$HOME/newer" "$kept/config-home/db/db.sqlite3"
    t_eq "NEWWAL" "$(cat "$kept/config-home/db/db.sqlite3-wal")"
    t_nofile "$kept/config-home/settings.json"                 # it did not differ
    t_contains "$(cat "$HOME/out")" "$kept"; t_contains "$(cat "$HOME/out")" "before the restore"
    # It is not a backup
    _is_backup "$kept"; t_eq 1 "$?"
    t_eq "$T_BACKUP" "$(_backup_list)"
    BACKUP_DIR=""; _backup_prune; t_file "$kept/config-home/db/db.sqlite3"
}
test_recovery_copies_nothing_aside_when_nothing_differs() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 0; _killed
    _recover_killed_run > "$HOME/out"
    t_nofile "$MARKER_FILE"; t_eq "" "$(_kept_folders)"
}
# --- An old unfinished change over a Seerr that works -------------------------

# The same, found two hours later at a terminal: Seerr has run and answered all that time
_killed_long_ago_and_used_again() {
    _killed_and_used_again
    touch -d '2 hours ago' "$MARKER_FILE"
    : > "$HOME/.fake/calls"
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _can_ask() { return 0; }
}
_expect_restored_and_copied_aside() {
    t_same "$T_BACKUP/config-home/db/db.sqlite3" "$HOME/.config/seerr/db/db.sqlite3"
    local kept; kept="$(_kept_folders)"
    t_same "$HOME/newer" "$kept/config-home/db/db.sqlite3"
    t_contains "$(cat "$HOME/out")" "$kept"; t_contains "$(cat "$HOME/out")" "before the restore"
    t_nofile "$MARKER_FILE"
}
_expect_not_asked() {
    t_eq "" "$(grep -F 'Restore the backup from before it?' "$HOME/out" || true)"
    t_contains "$(cat "$HOME/out")" "restoring the backup from 20"
}
test_recovery_of_an_old_change_asks_while_seerr_works_and_restores_nothing_on_no() {
    _killed_long_ago_and_used_again
    _recover_killed_run <<< "n" > "$HOME/out"; t_eq 0 "$?"
    t_same "$HOME/newer" "$HOME/.config/seerr/db/db.sqlite3"
    t_eq "NEWWAL" "$(cat "$HOME/.config/seerr/db/db.sqlite3-wal")"
    t_nofile "$MARKER_FILE"; t_eq "" "$(_kept_folders)"
    t_eq "active" "$(systemctl --user is-active seerr)"; t_not_called ' (stop|start|restart)( |$)'
    t_contains "$(cat "$HOME/out")" "(update, 20"
    t_contains "$(cat "$HOME/out")" "Restore the backup from before it?"
    t_contains "$(cat "$HOME/out")" "Nothing was restored. The backup from before that change is in $T_BACKUP"
    t_file "$T_BACKUP/manifest"
}
test_recovery_of_an_old_change_restores_on_yes_and_names_the_newer_files() {
    _killed_long_ago_and_used_again
    _recover_killed_run <<< "y" > "$HOME/out"; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Restore the backup from before it?"
    _expect_restored_and_copied_aside
    t_eq "active" "$(systemctl --user is-active seerr)"
}
test_recovery_of_an_old_change_restores_on_enter_alone() {
    _killed_long_ago_and_used_again
    _recover_killed_run <<< "" > "$HOME/out"; t_eq 0 "$?"
    _expect_restored_and_copied_aside
}
test_recovery_of_an_old_change_decides_nothing_at_the_end_of_input() {
    _killed_long_ago_and_used_again
    ( _recover_killed_run < /dev/null ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_file "$MARKER_FILE"; t_same "$HOME/newer" "$HOME/.config/seerr/db/db.sqlite3"
    t_contains "$(cat "$HOME/out")" "Nothing was changed"; t_eq "" "$(_kept_folders)"
}
# Whatever is answered: nothing reads the answer
test_recovery_of_a_fresh_change_restores_without_asking() {
    _killed_and_used_again
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _can_ask() { return 0; }
    _recover_killed_run <<< "n" > "$HOME/out"; t_eq 0 "$?"
    _expect_not_asked; _expect_restored_and_copied_aside
}
test_recovery_of_a_change_just_under_an_hour_old_restores_without_asking() {
    _killed_long_ago_and_used_again; touch -d '50 minutes ago' "$MARKER_FILE"
    _recover_killed_run <<< "n" > "$HOME/out"; t_eq 0 "$?"
    _expect_not_asked; _expect_restored_and_copied_aside
}
test_recovery_of_an_old_change_restores_without_asking_while_seerr_is_down() {
    _killed_long_ago_and_used_again; fake_unit seerr.service inactive enabled
    _recover_killed_run <<< "n" > "$HOME/out"; t_eq 0 "$?"
    _expect_not_asked; _expect_restored_and_copied_aside
}
# One that is being started over and over is not one that works
test_recovery_of_an_old_change_restores_without_asking_while_seerr_is_starting() {
    _killed_long_ago_and_used_again; fake_unit seerr.service activating enabled
    _recover_killed_run <<< "n" > "$HOME/out"; t_eq 0 "$?"
    _expect_not_asked; _expect_restored_and_copied_aside
}
# $1 = the status of Seerr's reply  $2 = its body
_old_change_is_restored_unasked_when_seerr_says() {
    _killed_long_ago_and_used_again; fake_http /api/v1/status "$1" "$2"
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _wait_for_seerr() { return 1; }
    _recover_killed_run <<< "n" > "$HOME/out"; t_eq 0 "$?"
    _expect_not_asked; _expect_restored_and_copied_aside
}
test_recovery_of_an_old_change_restores_without_asking_while_seerr_does_not_answer() {
    _old_change_is_restored_unasked_when_seerr_says 000 ''
}
# Another program on the port, or a Seerr that only has an error page to give
test_recovery_of_an_old_change_restores_without_asking_while_a_page_answers_that_is_not_seerrs() {
    _old_change_is_restored_unasked_when_seerr_says 200 '<html>hello</html>'
}
test_recovery_of_an_old_change_restores_without_asking_while_seerr_answers_with_an_error() {
    _old_change_is_restored_unasked_when_seerr_says 500 '{"version":"3.5.2"}'
}
test_recovery_of_an_old_change_restores_without_asking_where_nothing_can_be_asked() {
    _killed_and_used_again; touch -d '2 hours ago' "$MARKER_FILE"
    _recover_killed_run <<< "n" > "$HOME/out"; t_eq 0 "$?"
    _expect_not_asked; _expect_restored_and_copied_aside
}
test_recovery_of_an_old_change_restores_without_asking_where_no_port_is_known() {
    _killed_long_ago_and_used_again; sed -i '/^PORT=/d' "$HOME/seerr/env.conf"
    _recover_killed_run <<< "n" > "$HOME/out"
    _expect_not_asked; _expect_restored_and_copied_aside
}
# The marker and the record of what was turned off of Ombi are both gone once nothing is restored,
# so the record is written anew: the run goes on and says it, unless Seerr works behind the proxy
test_recovery_that_restores_nothing_keeps_the_record_of_an_ombi_that_was_turned_off() {
    _killed_with_ombi_off; systemctl --user start seerr
    touch -d '2 hours ago' "$MARKER_FILE"
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _can_ask() { return 0; }
    _recover_killed_run <<< "n" > "$HOME/out"; t_eq 0 "$?"
    t_nofile "$MARKER_FILE"; t_eq "enable start" "$(cat "$OMBI_OFF_FILE")"
    _ombi_off_report > "$HOME/out"
    t_contains "$(_ombi_lines)" "sudo box enable ombi|sudo box start ombi|"; t_nofile "$OMBI_OFF_FILE"
}
test_recovery_restores_nothing_when_a_newer_file_cannot_be_copied_aside() {
    _killed_and_used_again
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    cp() { [[ "${*: -1}" != */replaced-*/config-home/db/db.sqlite3 ]] || return 1; command cp "$@"; }
    ( _recover_killed_run ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_same "$HOME/newer" "$HOME/.config/seerr/db/db.sqlite3"; t_file "$MARKER_FILE"
    t_eq "" "$(_kept_folders)"; t_contains "$(cat "$HOME/out")" "nothing was restored"
}
test_recovery_keeps_data_changed_in_the_folder_a_build_moved_aside() {
    fx_base; t_begin update 0 full 1
    mv "$HOME/seerr" "$HOME/seerr.previous"; mkdir -p "$HOME/seerr"
    echo NEWER > "$HOME/seerr.previous/config/db/db.sqlite3"; _killed
    _recover_killed_run > /dev/null
    t_eq "fx_base" "$(cat "$HOME/seerr/config/db/db.sqlite3")"
    t_eq "NEWER" "$(cat "$(_kept_folders)/app-config/db/db.sqlite3")"
}
test_recovery_keeps_a_wal_that_a_killed_restore_had_set_aside() {
    _killed_and_used_again
    mv "$HOME/.config/seerr/db/db.sqlite3-wal" "$HOME/.config/seerr/db/db.sqlite3-wal.restore-old"
    _recover_killed_run > /dev/null
    t_eq "NEWWAL" "$(cat "$(_kept_folders)/config-home/db/db.sqlite3-wal")"
}

# --- Starting what was restored ----------------------------------------------

# The first call matching $1 comes before the first one matching $2
_called_before() {
    local first second
    first="$(grep -nEm1 -- "$1" "$HOME/.fake/calls" | cut -d: -f1)"
    second="$(grep -nEm1 -- "$2" "$HOME/.fake/calls" | cut -d: -f1)"
    if [[ -z "$first" || -z "$second" ]] || ((first >= second)); then
        _t_die "expected $1 before $2"
    fi
}
test_rollback_resets_failed_units_before_it_starts_them() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    _answering; t_begin update 1 full 1; rm "$HOME/.fake/calls"
    ( _rollback "test" ) > /dev/null 2>&1
    _called_before '^systemctl --user reset-failed seerr.service seerr-proxy.service' '^systemctl --user start '
    _drop_transaction
}
test_interrupted_install_recovery_resets_failed_units_before_it_starts_them() {
    fx_ours standalone; fake_unit seerr.service failed enabled
    _unfinished_build; _answering
    _recover_interrupted_install > /dev/null
    _called_before '^systemctl --user reset-failed seerr.service seerr-proxy.service' '^systemctl --user start '
}
test_recovery_and_rollback_remove_staged_copies() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 0
    local staged="$HOME/.config/seerr/settings.json.adopt-tmp"
    echo KEY > "$staged"
    ( _rollback "test" ) > /dev/null 2>&1; t_nofile "$staged"
    echo KEY > "$staged"; _killed
    _recover_killed_run > /dev/null; t_nofile "$staged"
}

# --- Recovery questions and rollback messages --------------------------------

test_recovery_does_not_decide_at_the_end_of_input() {
    _killed_after_start
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _can_ask() { return 0; }
    ( _recover_killed_run < /dev/null ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_file "$MARKER_FILE"; t_eq '{"new":true}' "$(cat "$HOME/.config/seerr/settings.json")"
    t_contains "$(cat "$HOME/out")" "Nothing was changed"
}
test_rollback_clears_the_marker_before_it_asks_about_ombi() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    # shellcheck disable=SC2034 # read by _backup_create
    TXN_OMBI_WAS_ENABLED=1 TXN_OMBI_WAS_RUNNING=1
    t_begin proxy 1 settings 0
    # shellcheck disable=SC2034 # read by _txn_offer_ombi
    TXN_OMBI_STOPPED=1
    (
        # shellcheck disable=SC2329 # a fake, called by seerr.sh
        _can_ask() { return 0; }
        # shellcheck disable=SC2329 # a fake, called by seerr.sh
        _ask_yes() { [[ ! -f "$MARKER_FILE" ]] || _t_record "asked with a marker"; _t_record "asked"; return 1; }
        _rollback "test"
    ) > /dev/null 2>&1
    t_called '^asked$'; t_not_called '^asked with a marker'
    _drop_transaction
}
# A test file started with "&" has INT ignored from the start, which no trap can change. So the traps
# during the wait are compared with those in force before the rollback.
test_rollback_lets_an_interrupt_through_once_the_restore_is_done() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 0
    (
        trap 'exit 130' INT
        trap 'exit 143' TERM
        { trap -p INT; trap -p TERM; } > "$HOME/traps.before"
        # shellcheck disable=SC2329 # a fake, called by seerr.sh
        _wait_for_seerr() { { trap -p INT; trap -p TERM; } > "$HOME/traps"; [[ ! -e "$LOCK_FILE" ]] || _t_record "locked"; }
        _rollback "test"
    ) > /dev/null 2>&1
    t_contains "$(cat "$HOME/traps")" "exit 143"; t_same "$HOME/traps.before" "$HOME/traps"
    t_not_called '^locked'
    _drop_transaction
}
_expect_ombi_still_off() {
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "turned Ombi off, and it is still off"; t_contains "$out" "Swizzin panel"
    t_contains "$out" "sudo box enable ombi"; t_contains "$out" "sudo box start ombi"
    t_not_called '^sudo box'
}
test_a_failed_rollback_says_that_ombi_is_still_off() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; t_begin proxy 1 settings 0
    # shellcheck disable=SC2034 # read by seerr.sh
    TXN_OMBI_STOPPED=1
    echo BROKEN > "$HOME/.config/seerr/settings.json"; _restore_fails
    ( _rollback "test" ) > "$HOME/out" 2>&1
    _expect_ombi_still_off
    _drop_transaction
}
test_a_rollback_without_a_usable_backup_says_that_ombi_is_still_off() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; t_begin proxy 1 settings 0
    # shellcheck disable=SC2034 # read by seerr.sh
    TXN_OMBI_STOPPED=1
    rm "$BACKUP_DIR/config-home/settings.json"
    ( _rollback "test" ) > "$HOME/out" 2>&1
    _expect_ombi_still_off
    _drop_transaction
}

# --- Killed between the stop and the marker ----------------------------------

# The run is killed while it makes the backup: $1 = mode
_killed_during_the_backup() {
    (
        # shellcheck disable=SC2329 # a fake, called by seerr.sh
        _backup_create() { exit 137; }
        t_begin update "$1" full 0
    ) > /dev/null 2>&1
    _killed
    rm "$HOME/.fake/calls"
}
# Seerr alone is stopped for a backup, so it alone is written down and started again: the proxy ran on
test_a_run_killed_during_the_backup_gets_its_services_started_again() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    _answering; _killed_during_the_backup 1
    t_eq "inactive active" "$(_states)"; t_eq "seerr" "$(cat "$STOPPED_FILE")"
    _recover_killed_run > "$HOME/out"
    t_eq "active active" "$(_states)"; t_nofile "$STOPPED_FILE"
    t_contains "$(cat "$HOME/out")" "killed while it had seerr stopped"
    t_not_called '^systemctl --user (start|restart) seerr-proxy'
    _called_before '^systemctl --user reset-failed' '^systemctl --user start '
    t_called '^curl .*api/v1/status'
}
test_only_the_units_that_ran_are_started_again() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service inactive enabled
    _answering; _killed_during_the_backup 1
    _recover_killed_run > /dev/null
    t_eq "active inactive" "$(_states)"; t_not_called '^systemctl --user start seerr-proxy'
}
test_the_units_are_written_down_before_they_are_stopped() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    systemctl() {
        [[ "$*" != "--user stop seerr" || -f "$STOPPED_FILE" ]] || _t_record "stopped unrecorded"
        t_systemctl "$@"
    }
    t_begin update 0 full 0 > /dev/null
    t_not_called '^stopped unrecorded'
    t_nofile "$STOPPED_FILE"; t_file "$MARKER_FILE"              # the marker has taken over
    _drop_transaction
}
# An uninstall stops the proxy as well for its backup, and writes both down: a run killed there has
# both started again by the next one
test_a_run_killed_with_seerr_and_the_proxy_stopped_gets_both_started_again() {
    fx_ours proxy; fake_unit seerr.service inactive enabled; fake_unit seerr-proxy.service inactive enabled
    _answering; mkdir -p "$BACKUP_ROOT"; printf 'seerr\nseerr-proxy\n' > "$STOPPED_FILE"; _killed
    _recover_killed_run > "$HOME/out"
    t_eq "active active" "$(_states)"; t_nofile "$STOPPED_FILE"
    t_contains "$(cat "$HOME/out")" "killed while it had seerr seerr-proxy stopped"
    t_called '^systemctl --user start seerr-proxy$'
}
test_an_interrupt_during_the_backup_leaves_no_record_of_stopped_units() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _backup_create() { exit 130; }
    ( trap _cleanup EXIT; t_begin update 0 full 0 ) > /dev/null 2>&1
    t_eq "active" "$(systemctl --user is-active seerr)"; t_nofile "$STOPPED_FILE"
}
test_releasing_the_lock_leaves_the_record_of_stopped_units() {
    mkdir -p "$BACKUP_ROOT"; echo seerr > "$STOPPED_FILE"
    _lock_acquire; _lock_release; t_file "$STOPPED_FILE"
}
test_a_run_that_ends_by_itself_leaves_no_record_of_stopped_units() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    _backup_create() { return 1; }
    ( trap _cleanup EXIT; _txn_prepare update 0; _txn_begin full 0 ) > /dev/null 2>&1; t_eq 1 "$?"
    t_eq "active" "$(systemctl --user is-active seerr)"; t_nofile "$STOPPED_FILE"
    # systemd counts that start too: the count is put back first
    _called_before '^systemctl --user reset-failed' '^systemctl --user start seerr'
}
test_a_marker_takes_over_from_the_record_of_stopped_units() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 0
    echo seerr > "$STOPPED_FILE"; _killed
    _recover_killed_run > "$HOME/out"
    t_nofile "$STOPPED_FILE"; t_nofile "$MARKER_FILE"
}

# --- A lock file that cannot be made -----------------------------------------

_expect_no_lock_file() {
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "could not be created"; t_contains "$out" "$BACKUP_ROOT"
    t_eq "" "$(grep 'Another copy' "$HOME/out" || true)"
}
test_prepare_names_a_lock_file_it_cannot_create() {
    fx_ours standalone
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    ln() { return 1; }                  # a filesystem without hard links
    ( _txn_prepare update 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    _expect_no_lock_file
}
test_prepare_names_a_backup_folder_it_cannot_create() {
    fx_ours standalone; echo x > "$BACKUP_ROOT"
    ( _txn_prepare update 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    _expect_no_lock_file
}
test_a_stale_lock_in_a_folder_that_cannot_be_written_is_no_other_copy() {
    fx_ours standalone; _fake_process 900; mkdir -p "$BACKUP_ROOT"; echo "4321 500" > "$LOCK_FILE"
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    ln() { return 1; }
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    mkdir() { [[ "${*: -1}" != *.takeover ]] || return 1; command mkdir "$@"; }
    ( _txn_prepare update 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    _expect_no_lock_file
}

# --- A failure inside $( ) ---------------------------------------------------

_expect_not_kept() {
    t_eq 1 "$1"; t_nofile "$MARKER_FILE"
    t_eq "" "$(grep 'settings.json was not changed' "$HOME/out" || true)"
}
test_a_rollback_inside_a_substitution_is_not_followed_by_a_kept_change() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 0
    local said; said="$(_rollback "test" 2>&1)"; t_eq 1 "$?"
    t_contains "$said" "Undoing the change"
    # What the run goes on to change is undone too
    echo '{"after":true}' > "$HOME/.config/seerr/settings.json"
    systemctl --user start seerr
    ( _txn_commit ) > "$HOME/out" 2>&1; _expect_not_kept "$?"
    t_contains "$(cat "$HOME/.config/seerr/settings.json")" "SEERRKEY"
    _drop_transaction
}
test_a_fail_inside_a_substitution_is_not_followed_by_a_kept_change() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    _txn_prepare update 0 > /dev/null
    local said; said="$(_fail "boom" 2>&1)"; t_eq 1 "$?"
    t_contains "$said" "boom"
    _txn_begin settings 0
    ( _txn_commit ) > "$HOME/out" 2>&1; _expect_not_kept "$?"
    # The next run starts clean
    _txn_prepare update 0 > /dev/null; _txn_begin settings 0
    ( _txn_commit ) > "$HOME/out" 2>&1; t_eq 0 "$?"
}

# --- A database and its journal are one set ----------------------------------

# Killed in phase "changing". $1 = what the database's -wal held when the backup was made, if any
_killed_with_a_journal() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    [[ -z "${1:-}" ]] || printf '%s\n' "$1" > "$HOME/.config/seerr/db/db.sqlite3-wal"
    t_begin update 0 full 0; _killed
}
test_recovery_copies_the_database_with_a_journal_that_differs() {
    _killed_with_a_journal
    echo NEWWAL > "$HOME/.config/seerr/db/db.sqlite3-wal"; echo SHM > "$HOME/.config/seerr/db/db.sqlite3-shm"
    cp "$HOME/.config/seerr/db/db.sqlite3" "$HOME/db.now"
    _recover_killed_run > /dev/null
    local kept; kept="$(_kept_folders)"
    t_same "$HOME/db.now" "$kept/config-home/db/db.sqlite3"
    t_eq "NEWWAL" "$(cat "$kept/config-home/db/db.sqlite3-wal")"
    t_eq "SHM" "$(cat "$kept/config-home/db/db.sqlite3-shm")"
    t_nofile "$kept/config-home/settings.json"                 # it stays per file
}
test_recovery_copies_the_journal_with_a_database_that_differs() {
    _killed_with_a_journal OLDWAL
    echo NEWDB > "$HOME/.config/seerr/db/db.sqlite3"
    _recover_killed_run > /dev/null
    local kept; kept="$(_kept_folders)"
    t_eq "NEWDB" "$(cat "$kept/config-home/db/db.sqlite3")"
    t_eq "OLDWAL" "$(cat "$kept/config-home/db/db.sqlite3-wal")"
}
test_recovery_copies_the_database_when_its_journal_is_gone() {
    _killed_with_a_journal OLDWAL
    rm "$HOME/.config/seerr/db/db.sqlite3-wal"
    _recover_killed_run > /dev/null
    t_eq "fx_ours" "$(cat "$(_kept_folders)/config-home/db/db.sqlite3")"
}
test_recovery_copies_nothing_aside_when_the_database_set_is_unchanged() {
    _killed_with_a_journal OLDWAL
    _recover_killed_run > /dev/null
    t_nofile "$MARKER_FILE"; t_eq "" "$(_kept_folders)"
}
test_recovery_copies_changed_settings_without_the_database() {
    _killed_with_a_journal OLDWAL
    echo '{"new":true}' > "$HOME/.config/seerr/settings.json"
    _recover_killed_run > /dev/null
    local kept; kept="$(_kept_folders)"
    t_file "$kept/config-home/settings.json"; t_nofile "$kept/config-home/db"
}
test_recovery_leaves_a_database_the_backup_does_not_hold() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 settings 0; _killed
    echo NEWDB > "$HOME/.config/seerr/db/db.sqlite3"
    _recover_killed_run > /dev/null
    t_eq "NEWDB" "$(cat "$HOME/.config/seerr/db/db.sqlite3")"; t_eq "" "$(_kept_folders)"
}

# --- A restore that keeps failing --------------------------------------------

_database_restore_fails() {
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    cp() { [[ "${*: -1}" != */db/db.sqlite3.restore-tmp ]] || return 1; command cp "$@"; }
}
test_a_recovery_that_keeps_failing_copies_aside_only_once() {
    _killed_and_used_again; _database_restore_fails
    local n
    for n in 1 2 3; do
        ( _recover_killed_run ) > "$HOME/out" 2>&1; t_eq 1 "$?" "run $n"
    done
    local kept; kept="$(_kept_folders)"
    t_eq 1 "$(grep -c . <<< "$kept")"
    t_same "$HOME/newer" "$kept/config-home/db/db.sqlite3"
    t_contains "$(cat "$HOME/out")" "$kept"
}
test_a_database_changed_again_is_copied_aside_again() {
    _killed_and_used_again; _database_restore_fails
    ( _recover_killed_run ) > "$HOME/out" 2>&1
    echo NEWEST > "$HOME/.config/seerr/db/db.sqlite3"
    ( _recover_killed_run ) > "$HOME/out" 2>&1
    t_eq 2 "$(_kept_folders | grep -c .)"
    t_eq 1 "$(cat "$BACKUP_ROOT"/replaced-*/config-home/db/db.sqlite3 | grep -ac NEWEST)"
}

# --- What a carry-over put there is not newer data ---------------------------

_killed_after_the_carry_over() {
    fx_base; fake_unit seerr.service active enabled 4242 0; _answering
    echo WAL > "$HOME/seerr/config/db/db.sqlite3-wal"
    t_begin update 0 full 0; _adopt_legacy 0 /usr/bin/node > /dev/null
    t_file "$HOME/.config/seerr/db/db.sqlite3"; _killed
}
test_recovery_copies_nothing_aside_after_a_carry_over() {
    _killed_after_the_carry_over
    _recover_killed_run > /dev/null
    t_eq "" "$(_kept_folders)"; t_nofile "$HOME/.config/seerr/db/db.sqlite3"
}
test_recovery_keeps_a_carried_database_that_changed_since() {
    _killed_after_the_carry_over
    echo NEWWAL > "$HOME/.config/seerr/db/db.sqlite3-wal"
    _recover_killed_run > /dev/null
    local kept; kept="$(_kept_folders)"
    t_eq "fx_base" "$(cat "$kept/config-home/db/db.sqlite3")"
    t_eq "NEWWAL" "$(cat "$kept/config-home/db/db.sqlite3-wal")"
    t_nofile "$kept/config-home/settings.json"
}

# --- Saying what is down -----------------------------------------------------

# The units the output says to start
_units_to_start() {
    grep -o 'To start it: systemctl --user start [a-z-]*' "$HOME/out" | awk '{ printf "%s ", $NF }'
}
test_a_copy_aside_that_fails_says_what_is_stopped() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    _answering; t_begin update 1 full 0; systemctl --user start seerr; systemctl --user start seerr-proxy; _killed
    echo NEWER > "$HOME/.config/seerr/db/db.sqlite3"
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    cp() { [[ "${*: -1}" != */replaced-*/config-home/db/db.sqlite3 ]] || return 1; command cp "$@"; }
    ( _recover_killed_run ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    # The proxy ran before the change and was not stopped for the restore
    t_eq "seerr " "$(_units_to_start)"; t_eq "active" "$(systemctl --user is-active seerr-proxy)"
}
# The proxy ran before the change, so it was not stopped, and Seerr could not be: nothing is down
test_a_service_that_cannot_be_stopped_names_only_what_was_stopped() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    _answering; t_begin auto-config 1 settings 0; _stop_fails seerr
    ( _rollback "test" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "" "$(_units_to_start)"; t_eq "active active" "$(_states)"
    _drop_transaction
}
test_a_proxy_the_change_started_is_named_when_the_rollback_stopped_it() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin proxy 1 settings 0
    echo unit > "$HOME/.config/systemd/user/seerr-proxy.service"; fake_unit seerr-proxy.service active enabled 4300 0
    _stop_fails seerr
    ( _rollback "test" ) > "$HOME/out" 2>&1
    t_eq "seerr-proxy " "$(_units_to_start)"
    _drop_transaction
}
test_a_partial_restore_says_what_is_stopped() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; t_begin update 0 full 0
    systemctl --user start seerr; echo BROKEN > "$HOME/.config/seerr/settings.json"; _restore_fails
    ( _rollback "test" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "seerr " "$(_units_to_start)"
    _drop_transaction
}

# --- Giving up on a backup ---------------------------------------------------

test_giving_up_in_a_rollback_says_what_is_stopped_and_where_the_app_is() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    _answering; t_begin update 1 full 1
    cp -R "$HOME/seerr" "$HOME/seerr.previous"; rm "$BACKUP_DIR/config-home/settings.json"
    ( _rollback "test" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    # Seerr was stopped for the backup. The proxy never was.
    t_eq "seerr " "$(_units_to_start)"; t_eq "active" "$(systemctl --user is-active seerr-proxy)"
    t_contains "$(cat "$HOME/out")" "$HOME/seerr.previous"; t_file "$HOME/seerr.previous/dist/index.js"
    _drop_transaction
}
# A build that was killed, with a backup that then lost a file
_killed_build_with_a_damaged_backup() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 1
    cp -R "$HOME/seerr" "$HOME/seerr.previous"; rm "$BACKUP_DIR/config-home/settings.json"; _killed
}
test_giving_up_in_a_recovery_says_what_is_stopped_and_where_the_app_is() {
    _killed_build_with_a_damaged_backup
    _recover_killed_run > "$HOME/out"; t_eq 0 "$?"
    t_eq "seerr " "$(_units_to_start)"; t_contains "$(cat "$HOME/out")" "$HOME/seerr.previous"
}
test_a_change_after_giving_up_keeps_the_previous_app_folder() {
    _killed_build_with_a_damaged_backup
    _txn_prepare update 0 > /dev/null; _txn_begin settings 0
    ( _txn_commit ) > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_file "$HOME/seerr.previous/dist/index.js"
}
test_a_build_after_giving_up_moves_the_previous_app_folder_aside() {
    _killed_build_with_a_damaged_backup
    _txn_prepare update 0 > /dev/null; _txn_begin full 1 > "$HOME/out"
    t_nofile "$HOME/seerr.previous"; t_file "$HOME"/seerr.previous.kept-*/dist/index.js
    # The folder this build leaves there is an old copy like any other
    mkdir -p "$HOME/seerr.previous"; _txn_remove_previous; t_nofile "$HOME/seerr.previous"
    _drop_transaction
}

# --- Interrupted after a failure inside $( ) ---------------------------------

test_an_interrupt_after_a_rollback_inside_a_substitution_undoes_the_rest() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 0
    (
        trap _cleanup EXIT
        said="$(_rollback "test" 2>&1)"
        echo '{"after":true}' > "$HOME/.config/seerr/settings.json"
        exit 143
    ) > "$HOME/out" 2>&1
    t_contains "$(cat "$HOME/.config/seerr/settings.json")" "SEERRKEY"; t_nofile "$MARKER_FILE"
    _drop_transaction
}

# --- Interrupted while stopped units are started -----------------------------

# The run gets TERM right after it has started Seerr
_term_after_seerr_starts() {
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    systemctl() {
        local rc=0
        t_systemctl "$@" || rc=$?
        [[ "$*" != "--user start seerr" ]] || exit 143
        return "$rc"
    }
}
test_an_interrupt_while_recovery_starts_the_units_keeps_the_record() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    _answering; _killed_during_the_backup 1
    ( trap _cleanup EXIT; _term_after_seerr_starts; _txn_prepare update 1 ) > "$HOME/out" 2>&1; t_eq 143 "$?"
    t_eq "active active" "$(_states)"; t_file "$STOPPED_FILE"
    _recover_killed_run > /dev/null
    t_eq "active active" "$(_states)"; t_nofile "$STOPPED_FILE"
}
test_an_interrupt_while_a_failed_backup_restarts_the_units_keeps_the_record() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    _answering
    (
        trap _cleanup EXIT
        # shellcheck disable=SC2329 # a fake, called by seerr.sh
        _backup_create() { return 1; }
        _txn_prepare update 1
        _term_after_seerr_starts
        _txn_begin full 0
    ) > "$HOME/out" 2>&1; t_eq 143 "$?"
    t_eq "active active" "$(_states)"; t_file "$STOPPED_FILE"
    _recover_killed_run > /dev/null
    t_eq "active active" "$(_states)"; t_nofile "$STOPPED_FILE"
}
test_an_interrupt_while_recovery_waits_for_seerr_leaves_no_record() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    _answering; _killed_during_the_backup 1
    (
        trap _cleanup EXIT
        # shellcheck disable=SC2329 # a fake, called by seerr.sh
        _wait_for_seerr() { exit 143; }
        _txn_prepare update 1
    ) > "$HOME/out" 2>&1; t_eq 143 "$?"
    # Both were started, so a record left here would later start a Seerr the user had stopped
    t_eq "active active" "$(_states)"; t_nofile "$STOPPED_FILE"
}

# --- The record of stopped units and its flag go together --------------------

test_an_interrupt_right_after_the_record_is_written_leaves_no_record() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    (
        trap _cleanup EXIT
        eval "_t_record_stop() $(declare -f _txn_record_stop | tail -n +2)"
        # shellcheck disable=SC2329 # a fake, called by seerr.sh
        _txn_record_stop() { _t_record_stop; exit 143; }
        t_begin update 0 full 0
    ) > "$HOME/out" 2>&1; t_eq 143 "$?"
    t_eq "active" "$(systemctl --user is-active seerr)"; t_nofile "$STOPPED_FILE"
    t_not_called '^systemctl --user stop'
}
test_a_record_that_cannot_be_written_starts_nothing() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    (
        trap _cleanup EXIT
        # shellcheck disable=SC2329 # a fake, called by seerr.sh
        _txn_record_stop() { return 1; }
        t_begin update 0 full 0
    ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "Nothing was changed"
    t_not_called '^systemctl --user (stop|start)'; t_nofile "$MARKER_FILE"
}

# --- A marker whose backup is gone -------------------------------------------

# A build that was killed after it began, and its backup removed since
_killed_build_without_a_backup() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 1
}
test_a_marker_without_its_backup_is_given_up_on_and_says_what_is_stopped() {
    _killed_build_without_a_backup
    cp -R "$HOME/seerr" "$HOME/seerr.previous"; rm -rf "$BACKUP_DIR"; _killed; rm "$HOME/.fake/calls"
    _recover_killed_run > "$HOME/out" 2>&1; t_eq 0 "$?"
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "nothing was restored"; t_contains "$out" "$HOME/seerr.previous"
    t_eq "seerr " "$(_units_to_start)"; t_nofile "$MARKER_FILE"; t_eq "" "$BACKUP_DIR"
    t_not_called ' (stop|start)( |$)'
}
test_a_build_after_a_marker_without_its_backup_keeps_the_previous_app_folder() {
    _killed_build_without_a_backup
    cp -R "$HOME/seerr" "$HOME/seerr.previous"; rm -rf "$BACKUP_DIR"; _killed
    _txn_prepare update 0 > /dev/null; _txn_begin full 1 > "$HOME/out"
    t_nofile "$HOME/seerr.previous"; t_file "$HOME"/seerr.previous.kept-*/dist/index.js
    _drop_transaction
}
test_a_killed_build_without_its_backup_gets_the_previous_app_back() {
    _killed_build_without_a_backup
    _unfinished_build; echo NEW > "$HOME/seerr/marker"
    rm -rf "$BACKUP_DIR"; _killed
    _txn_prepare update 0 > "$HOME/out" 2>&1
    t_file "$HOME/seerr/dist/index.js"; t_nofile "$HOME/seerr/marker"; t_nofile "$HOME/seerr.previous"
    t_nofile "$MARKER_FILE"; t_eq "active" "$(systemctl --user is-active seerr)"
    # The next build finds the working app where it belongs
    _txn_begin full 1 > /dev/null; t_file "$HOME/seerr/dist/index.js"
    _drop_transaction
}

# --- Nothing is committed into an unfinished build ---------------------------

# A build that was killed, with a backup that can no longer be restored: ~/seerr is unfinished
_killed_unfinished_build_with_a_damaged_backup() {
    fake_unit seerr.service active enabled 4242 0; _answering; t_begin update 0 full 1
    _unfinished_build; mkdir -p "$HOME/seerr/config"; echo NEW > "$HOME/seerr/marker"
    sed -i '/^PART=/d' "$BACKUP_DIR/manifest"; _killed
}
test_a_change_after_giving_up_on_a_killed_build_is_not_lost_by_the_next_run() {
    fx_ours standalone; _killed_unfinished_build_with_a_damaged_backup
    _txn_prepare proxy 0 > "$HOME/out" 2>&1
    # The app from before is back before anything is changed
    t_contains "$(cat "$HOME/out")" "cannot be restored"
    t_file "$HOME/seerr/dist/index.js"; t_nofile "$HOME/seerr/marker"; t_nofile "$HOME/seerr.previous"
    _txn_begin settings 0 > /dev/null
    echo '# written by the change' >> "$HOME/seerr/env.conf"
    ( _txn_commit ) > "$HOME/out" 2>&1; t_eq 0 "$?"
    _killed
    _txn_prepare update 0 > /dev/null
    t_contains "$(cat "$HOME/seerr/env.conf")" "# written by the change"; t_file "$HOME/seerr/dist/index.js"
}
test_no_change_is_made_to_an_unfinished_build_that_could_not_be_put_back() {
    fx_base; _killed_unfinished_build_with_a_damaged_backup
    _txn_prepare proxy 0 > /dev/null 2>&1
    # The app folder from before holds the only copy of the data, so both folders were left
    t_file "$HOME/seerr.previous/config/db/db.sqlite3"; t_file "$HOME/seerr/marker"
    local n; n="$(_backup_list | wc -l)"; rm -f "$HOME/.fake/calls"
    ( _txn_begin settings 0 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" 'Run "Reinstall / Update"'; t_contains "$(cat "$HOME/out")" "Nothing was changed"
    t_not_called ' (stop|start|restart)( |$)'; t_nofile "$MARKER_FILE"; t_eq "$n" "$(_backup_list | wc -l)"
    # A build is the way out, and it keeps the folder that holds the data
    _txn_begin full 1 > /dev/null
    t_file "$HOME"/seerr.previous.kept-*/config/db/db.sqlite3
    _drop_transaction
}

# --- The proxy stays up through a change ---------------------------------------
# The proxy holds the port to which the host's web server sends Seerr's address. While nothing of
# this account listens there, another account of the host can. So a change stops Seerr alone for
# its backup, undoing a change leaves a proxy that ran before it running, and the proxy is started
# again only where the script or the unit it runs from is no longer what it was started from.

_t_proxy_pid() {
    systemctl --user show --property=MainPID --value seerr-proxy
}
# An install behind the proxy, whose proxy runs from the files as they are
_t_behind_a_proxy_that_runs() {
    fx_ours proxy; echo '// the proxy as it was' > "$HOME/seerr/proxy.mjs"
    fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0
    _answering
}
_t_the_proxy_was_never_stopped() {
    t_not_called '^systemctl --user (stop|disable)( [^ ]+)* seerr-proxy'
}

test_a_backup_stops_seerr_and_leaves_the_proxy_running() {
    _t_behind_a_proxy_that_runs; t_begin update 1 full 0 > /dev/null
    t_eq "inactive active" "$(_states)"; t_eq 4300 "$(_t_proxy_pid)"; _t_the_proxy_was_never_stopped
    t_not_called '^systemctl --user restart seerr-proxy'
    t_eq "1 1" "$(_manifest_get "$BACKUP_DIR" SEERR_ACTIVE) $(_manifest_get "$BACKUP_DIR" PROXY_ACTIVE)"
    _drop_transaction
}

test_undoing_a_change_leaves_a_proxy_running_whose_files_it_did_not_change() {
    _t_behind_a_proxy_that_runs; t_begin update 1 full 0 > /dev/null
    ( _rollback "a step failed" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "active active" "$(_states)"; t_eq 4300 "$(_t_proxy_pid)"; _t_the_proxy_was_never_stopped
    t_not_called '^systemctl --user restart seerr-proxy'
    _drop_transaction
}

# The change had started the proxy again from files of its own. They go, and the proxy is started
# again from the ones that are put back, without a stop in between.
test_undoing_a_change_starts_the_proxy_again_from_the_files_that_are_put_back() {
    _t_behind_a_proxy_that_runs; t_begin update 1 full 0 > /dev/null
    local unit="$HOME/.config/systemd/user/seerr-proxy.service" before changed
    before="$(cat "$unit")"
    echo '// the proxy of the change' > "$HOME/seerr/proxy.mjs"; echo "Environment=TARGET_PORT=1" >> "$unit"
    _proxy_up; t_eq 0 "$?"
    changed="$(_t_proxy_pid)"; [[ "$changed" != 4300 ]] || _t_die "the change did not start the proxy again"
    rm "$HOME/.fake/calls"
    ( _rollback "a step failed" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_eq "$before" "$(cat "$unit")"; t_eq '// the proxy as it was' "$(cat "$HOME/seerr/proxy.mjs")"
    t_eq "active active" "$(_states)"; _t_the_proxy_was_never_stopped
    [[ "$(_t_proxy_pid)" != "$changed" ]] || _t_die "the proxy still runs from the files of the change"
    _called_before '^systemctl --user daemon-reload' '^systemctl --user restart seerr-proxy'
    _drop_transaction
}

# A proxy that did not run before the change is stopped when the change is undone, before Seerr is
# started, and its files go
test_undoing_a_change_stops_a_proxy_that_did_not_run_before_it() {
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; _answering
    t_begin update 1 full 0 > /dev/null
    _proxy_write 5054 12345 /usr/bin/node > /dev/null 2>&1; t_eq 0 "$?"
    systemctl --user enable seerr-proxy; _proxy_up; t_eq 0 "$?"
    t_eq "inactive active" "$(_states)"
    ( _rollback "a step failed" ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_nofile "$HOME/.config/systemd/user/seerr-proxy.service"; t_nofile "$HOME/seerr/proxy.mjs"
    t_eq "active inactive" "$(_states)"
    _called_before '^systemctl --user stop seerr-proxy' '^systemctl --user start seerr'
    _drop_transaction
}

# A run that was killed cannot say what its proxy runs from, so the next one starts the proxy again
# from the files it puts back. It is not stopped for the restore.
test_a_killed_change_is_undone_with_the_proxy_started_again_and_never_stopped() {
    _t_behind_a_proxy_that_runs; t_begin update 1 full 0 > /dev/null; _killed
    rm "$HOME/.fake/calls"
    _recover_killed_run > "$HOME/out" 2>&1
    t_eq "active active" "$(_states)"; _t_the_proxy_was_never_stopped; t_nofile "$MARKER_FILE"
    t_called '^systemctl --user restart seerr-proxy'
}

test_the_proxy_is_started_again_only_where_it_does_not_run_from_the_files_as_they_are() {
    _t_behind_a_proxy_that_runs
    local pid unit="$HOME/.config/systemd/user/seerr-proxy.service"
    # Nothing is known of what it runs from
    PROXY_RUNS_FROM=""; _proxy_up; t_eq 0 "$?"
    pid="$(_t_proxy_pid)"; [[ "$pid" != 4300 ]] || _t_die "a proxy of which nothing is known was left running"
    # Now it is known, and the files are the same
    rm "$HOME/.fake/calls"; _proxy_up; t_eq 0 "$?"
    t_eq "$pid" "$(_t_proxy_pid)"; t_not_called '^systemctl --user (restart|start|stop) '
    # Its script changed
    echo '// another' > "$HOME/seerr/proxy.mjs"; _proxy_up; t_eq 0 "$?"
    [[ "$(_t_proxy_pid)" != "$pid" ]] || _t_die "a new script did not start the proxy again"; pid="$(_t_proxy_pid)"
    # Its unit changed
    echo '# changed' >> "$unit"; _proxy_up; t_eq 0 "$?"
    [[ "$(_t_proxy_pid)" != "$pid" ]] || _t_die "a new unit did not start the proxy again"; pid="$(_t_proxy_pid)"
    _proxy_up; t_eq "$pid" "$(_t_proxy_pid)"
    # It does not run
    systemctl --user stop seerr-proxy; _proxy_up; t_eq 0 "$?"; t_eq "active" "$(systemctl --user is-active seerr-proxy)"
    # One that crashed over and over is refused a start until systemd forgets that
    fake_unit seerr-proxy.service failed enabled; rm "$HOME/.fake/calls"; _proxy_up; t_eq 0 "$?"
    _called_before '^systemctl --user reset-failed seerr-proxy' '^systemctl --user restart seerr-proxy'
}
test_a_proxy_that_systemd_does_not_start_again_is_said_to_the_caller() {
    # shellcheck disable=SC2329 # a fake, called by seerr.sh
    systemctl() { [[ "$*" != "--user restart seerr-proxy" ]] || return 1; t_systemctl "$@"; }
    _t_behind_a_proxy_that_runs; _proxy_note_running
    echo '// another' > "$HOME/seerr/proxy.mjs"; _proxy_up; t_eq 1 "$?"
    # Nothing is noted of it, so the next call tries again
    _proxy_up; t_eq 1 "$?"
}

test_what_the_proxy_runs_from_is_noted_only_of_a_proxy_that_runs() {
    _t_behind_a_proxy_that_runs
    _proxy_note_running; [[ -n "$PROXY_RUNS_FROM" ]] || _t_die "nothing was noted of a proxy that runs"
    fake_unit seerr-proxy.service activating enabled 0
    _proxy_note_running; t_eq "" "$PROXY_RUNS_FROM" "a proxy that is starting over and over"
    fake_unit seerr-proxy.service active enabled 4300 0; rm "$HOME/seerr/proxy.mjs"
    _proxy_note_running; t_eq "" "$PROXY_RUNS_FROM" "a proxy whose script is gone"
}