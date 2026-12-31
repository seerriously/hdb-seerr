#!/bin/bash
# Finding the host's media servers (Plex, Jellyfin, Emby) and what is needed to reach one.

# Run _media_detect and check: plex, jellyfin, emby, the servers that are listed, the choice
_expect_media() {
    _media_detect
    t_eq 0 "$?" "status of _media_detect"
    t_eq "$1" "$MEDIA_PLEX" "MEDIA_PLEX"
    t_eq "$2" "$MEDIA_JELLYFIN" "MEDIA_JELLYFIN"
    t_eq "$3" "$MEDIA_EMBY" "MEDIA_EMBY"
    t_eq "$4" "${MEDIA_APPS[*]-}" "MEDIA_APPS"
    t_eq "$5" "$MEDIA_CHOICE" "MEDIA_CHOICE"
}

# Plex's settings file with $1 as what stands between two other attributes
_plex_preferences() {
    mkdir -p "$HOME/.plex/config"
    printf '<?xml version="1.0" encoding="utf-8"?>\n<Preferences OldestPreviousVersion="1.41.0" MachineIdentifier="abc-123" %s AcceptedEULA="1"/>\n' \
        "$1" > "$HOME/.plex/config/Preferences.xml"
}

# A sqlite3 that prints the lines given as the users of Jellyfin's database, which is made as well
# $@ = the user names
_jellyfin_users() {
    mkdir -p "$HOME/.jellyfin/config/data"
    : > "$HOME/.jellyfin/config/data/jellyfin.db"
    : > "$HOME/.fake/sqlite_out"
    (($# == 0)) || printf '%s\n' "$@" > "$HOME/.fake/sqlite_out"
    # shellcheck disable=SC2329 # called by seerr.sh
    sqlite3() {
        _t_record "sqlite3 $*"
        cat "$HOME/.fake/sqlite_out"
    }
}

# --- The two signs -----------------------------------------------------------

test_media_lock_and_box_is_ready() {
    fake_media plex 9030 active enabled
    _expect_media ready "" "" "plex" plex
    t_called '^sudo -n box status plex$'
    t_not_called '^systemctl '
}
test_media_lock_but_box_says_off_is_stopped() {
    fake_media plex 9030 inactive disabled
    _expect_media stopped "" "" "plex" none
    t_called '^sudo -n box status plex$'
    t_not_called '^systemctl '
}
test_media_no_lock_is_not_listed() {
    fake_media plex "" active enabled
    _expect_media "" "" "" "" none
    t_not_called '^sudo '
    t_not_called '^systemctl '
}
test_media_enabled_but_not_running_is_ready() {
    fake_media jellyfin 11104 inactive enabled
    _expect_media "" ready "" "jellyfin" jellyfin
}
test_media_running_but_disabled_is_ready() {
    fake_media jellyfin 11104 active disabled
    _expect_media "" ready "" "jellyfin" jellyfin
}
test_media_box_noise_is_read_through() {
    fake_box_noise
    fake_media plex 9030 active enabled
    fake_media jellyfin 11104 inactive disabled
    fake_media emby 8096 inactive enabled
    t_contains "$(sudo -n box status plex)" "tput:"
    t_contains "$(sudo -n box status plex)" "fold:"
    _expect_media ready stopped ready "plex jellyfin emby" plex
    t_not_called '^systemctl '
}
test_media_confirmed_reads_box() {
    fake_media plex 9030 active enabled
    fake_media emby 8096 inactive disabled
    _media_confirmed plex || _t_die "plex is enabled and running"
    ! _media_confirmed emby || _t_die "emby is disabled and not running"
    t_not_called '^systemctl '
}
test_media_box_knows_no_such_app() {
    # Box prints nothing for a name it does not know and exits 0: systemctl has the last word
    fake_media emby 8096
    _expect_media "" "" stopped "emby" none
    t_called "^systemctl is-enabled emby@$(whoami)$"
    t_called "^systemctl is-active emby@$(whoami)$"
}

# --- Where box gives no answer -----------------------------------------------

test_media_box_silent_enabled_confirms() {
    fake_box_silent
    fake_media plex 9030 inactive enabled
    _expect_media ready "" "" "plex" plex
    t_called '^sudo -n box status plex$'
    t_called "^systemctl is-enabled plex@$(whoami)$"
    t_not_called '^systemctl --user'
}
test_media_box_silent_active_confirms() {
    fake_box_silent
    fake_media plex 9030 active disabled
    _expect_media ready "" "" "plex" plex
    t_called "^systemctl is-active plex@$(whoami)$"
}
test_media_box_silent_neither_is_stopped() {
    fake_box_silent
    fake_media plex 9030 inactive disabled
    _expect_media stopped "" "" "plex" none
    t_called "^systemctl is-enabled plex@$(whoami)$"
    t_called "^systemctl is-active plex@$(whoami)$"
}

# --- The default -------------------------------------------------------------

test_media_default_plex_among_three() {
    fake_media plex 9030 active enabled
    fake_media jellyfin 11104 active enabled
    fake_media emby 8096 active enabled
    _expect_media ready ready ready "plex jellyfin emby" plex
    t_eq 0 "$MEDIA_CHOICE_BY_USER"
}
test_media_default_jellyfin_without_plex() {
    fake_media jellyfin 11104 active enabled
    fake_media emby 8096 active enabled
    _expect_media "" ready ready "jellyfin emby" jellyfin
}
test_media_default_emby_alone() {
    fake_media emby 8096 active enabled
    _expect_media "" "" ready "emby" emby
}
test_media_default_single_jellyfin() {
    fake_media jellyfin 11104 active enabled
    _expect_media "" ready "" "jellyfin" jellyfin
}
test_media_default_skips_a_stopped_plex() {
    fake_media plex 9030 inactive disabled
    fake_media jellyfin 11104 active enabled
    _expect_media stopped ready "" "plex jellyfin" jellyfin
}
test_media_default_none_when_nothing_is_ready() {
    fake_media plex 9030 inactive disabled
    fake_media emby 8096 inactive disabled
    _expect_media stopped "" stopped "plex emby" none
    t_eq 0 "$MEDIA_CHOICE_BY_USER"
}
test_media_default_follows_the_servers() {
    # Without a choice of the user's the default is worked out again each time
    fake_media jellyfin 11104 active enabled
    _expect_media "" ready "" "jellyfin" jellyfin
    fake_media plex 9030 active enabled
    _expect_media ready ready "" "plex jellyfin" plex
}

# --- A choice the user kept --------------------------------------------------

test_media_kept_choice_survives() {
    fake_media plex 9030 active enabled
    fake_media jellyfin 11104 active enabled
    _expect_media ready ready "" "plex jellyfin" plex
    MEDIA_CHOICE=jellyfin MEDIA_CHOICE_BY_USER=1
    _expect_media ready ready "" "plex jellyfin" jellyfin
    t_eq 1 "$MEDIA_CHOICE_BY_USER"
}
test_media_kept_choice_whose_server_stopped() {
    fake_media plex 9030 active enabled
    fake_media jellyfin 11104 active enabled
    _media_detect
    MEDIA_CHOICE=jellyfin MEDIA_CHOICE_BY_USER=1
    fake_media jellyfin 11104 inactive disabled
    _expect_media ready stopped "" "plex jellyfin" plex
    t_eq 0 "$MEDIA_CHOICE_BY_USER"
}
test_media_kept_choice_whose_server_is_gone() {
    fake_media jellyfin 11104 active enabled
    _media_detect
    MEDIA_CHOICE=jellyfin MEDIA_CHOICE_BY_USER=1
    rm "$HOME/.install/.jellyfin.lock"
    _expect_media "" "" "" "" none
    t_eq 0 "$MEDIA_CHOICE_BY_USER"
}
test_media_kept_none_stays() {
    fake_media plex 9030 active enabled
    _media_detect
    MEDIA_CHOICE=none MEDIA_CHOICE_BY_USER=1
    _expect_media ready "" "" "plex" none
    t_eq 1 "$MEDIA_CHOICE_BY_USER"
}
test_media_state_prints_each() {
    fake_media plex 9030 active enabled
    fake_media jellyfin 11104 inactive disabled
    _media_detect
    t_eq "ready" "$(_media_state plex)"
    t_eq "stopped" "$(_media_state jellyfin)"
    t_eq "" "$(_media_state emby)"
    t_eq "" "$(_media_state kodi)"
}

# --- The port ----------------------------------------------------------------

test_media_lock_port() {
    fake_media plex 9030
    t_eq "9030" "$(_media_lock_port plex)"
}
test_media_lock_port_with_blanks() {
    mkdir -p "$HOME/.install"
    printf '\n  11104  \n\n' > "$HOME/.install/.jellyfin.lock"
    t_eq "11104" "$(_media_lock_port jellyfin)"
}
test_media_lock_port_empty_file() {
    mkdir -p "$HOME/.install"
    : > "$HOME/.install/.plex.lock"
    local out
    out="$(_media_lock_port plex 2>&1)"
    t_eq "0|" "$?|$out"
}
test_media_lock_port_no_file() {
    local out
    out="$(_media_lock_port emby 2>&1)"
    t_eq "0|" "$?|$out"
}
test_media_lock_port_is_read_each_time() {
    fake_media plex 9030
    t_eq "9030" "$(_media_lock_port plex)"
    fake_media plex 15277
    t_eq "15277" "$(_media_lock_port plex)"
}

# --- Plex's token ------------------------------------------------------------

test_media_plex_token_found() {
    _plex_preferences 'PlexOnlineToken="abcdefghij0123456789"'
    local out
    out="$(_media_plex_token 2>&1)"
    t_eq "0|abcdefghij0123456789" "$?|$out"
    _media_plex_has_token || _t_die "there is a token"
}
test_media_plex_token_file_missing() {
    local out
    out="$(_media_plex_token 2>&1)"
    t_eq "1|" "$?|$out"
    ! _media_plex_has_token || _t_die "there is no token"
}
test_media_plex_token_file_unreadable() {
    _plex_preferences 'PlexOnlineToken="abcdefghij0123456789"'
    chmod 000 "$HOME/.plex/config/Preferences.xml"
    if [[ "$EUID" -eq 0 ]]; then
        echo "skip: the tests run as root, from whom chmod takes no access away"
        return 0
    fi
    local out
    out="$(_media_plex_token 2>&1)"
    t_eq "1|" "$?|$out"
    out="$(_media_plex_has_token 2>&1)"
    t_eq "1|" "$?|$out"
}
test_media_plex_token_attribute_missing() {
    _plex_preferences 'PlexOnlineUsername="someone"'
    local out
    out="$(_media_plex_token 2>&1)"
    t_eq "1|" "$?|$out"
}
test_media_plex_token_attribute_empty() {
    _plex_preferences 'PlexOnlineToken=""'
    local out
    out="$(_media_plex_token 2>&1)"
    t_eq "1|" "$?|$out"
    ! _media_plex_has_token || _t_die "an empty token is no token"
}
test_media_plex_token_is_not_another_attribute() {
    _plex_preferences 'OldPlexOnlineToken="zzzzzzzzzzzzzzzzzzzz"'
    local out
    out="$(_media_plex_token 2>&1)"
    t_eq "1|" "$?|$out"
}
test_media_plex_has_token_prints_nothing() {
    _plex_preferences 'PlexOnlineToken="abcdefghij0123456789"'
    local out
    out="$(_media_plex_has_token 2>&1)"
    t_eq "0|" "$?|$out"
}

# --- The address and the base path -------------------------------------------

test_media_host() {
    t_eq "127.0.0.1" "$(_media_host)"
    # shellcheck disable=SC2034 # read by seerr.sh
    SUBNET_IP=10.109.3.254
    t_eq "10.109.3.254" "$(_media_host)"
}
test_media_base_path_none() {
    fake_http ":11104/System/Info/Public" 200 '{"Version":"10.10.0"}'
    local out
    out="$(_media_base_path jellyfin 11104)"
    t_eq "0|" "$?|$out"
    t_eq 1 "$(grep -c '^curl ' "$HOME/.fake/calls")" "requests"
    t_called '^curl .*--noproxy \* .*http://127\.0\.0\.1:11104/System/Info/Public$'
}
test_media_base_path_from_redirect() {
    fake_http ":11104/System/Info/Public" 302 "http://127.0.0.1:11104/$(whoami)/jellyfin/System/Info/Public"
    local out
    out="$(_media_base_path jellyfin 11104)"
    t_eq "0|/$(whoami)/jellyfin" "$?|$out"
    t_eq 1 "$(grep -c '^curl ' "$HOME/.fake/calls")" "requests"
}
test_media_base_path_is_the_one_the_server_names() {
    # shellcheck disable=SC2034 # read by seerr.sh
    SUBNET_IP=10.109.3.254
    fake_http "10.109.3.254:8096/System/Info/Public" 301 "https://media.test/tv/emby/System/Info/Public"
    local out
    out="$(_media_base_path emby 8096)"
    t_eq "0|/tv/emby" "$?|$out"
}
test_media_base_path_second_address() {
    fake_http "/$(whoami)/jellyfin/System/Info/Public" 200 '{}'
    local out
    out="$(_media_base_path jellyfin 11104)"
    t_eq "0|/$(whoami)/jellyfin" "$?|$out"
    t_called "^curl .*http://127\.0\.0\.1:11104/$(whoami)/jellyfin/System/Info/Public$"
}
test_media_base_path_redirect_elsewhere_then_second_address() {
    fake_http ":11104/System/Info/Public" 302 "http://127.0.0.1:11104/web/index.html"
    fake_http "/$(whoami)/jellyfin/System/Info/Public" 200 '{}'
    local out
    out="$(_media_base_path jellyfin 11104)"
    t_eq "0|/$(whoami)/jellyfin" "$?|$out"
}
test_media_base_path_no_answer() {
    local out
    out="$(_media_base_path jellyfin 11104 2>&1)"
    t_eq "1|" "$?|$out"
}
test_media_base_path_wrong_answers() {
    fake_http ":11104/" 404 'Not Found'
    local out
    out="$(_media_base_path jellyfin 11104 2>&1)"
    t_eq "1|" "$?|$out"
}
test_media_base_path_without_a_port() {
    local out
    out="$(_media_base_path jellyfin "" 2>&1)"
    t_eq "1|" "$?|$out"
    t_not_called '^curl '
}

# --- The user name -----------------------------------------------------------

test_media_default_user_one() {
    _jellyfin_users media-admin
    t_eq "media-admin" "$(_media_default_user jellyfin)"
    t_called "^sqlite3 -batch -init /dev/null -noheader -list -readonly $HOME/.jellyfin/config/data/jellyfin.db select Username from Users$"
}
# The user's own start file for sqlite3 (~/.sqliterc) can turn headers on or choose another layout:
# the name would then be read with a header or a frame around it. So sqlite3 is told to read no
# start file, to ask nothing, and how to print the names.
test_media_default_user_is_read_without_the_start_file_of_the_users_own_sqlite3() {
    _jellyfin_users media-admin
    _media_default_user jellyfin > /dev/null
    t_eq "1" "$(grep -c '^sqlite3 ' "$HOME/.fake/calls")" "calls of sqlite3"
    local call; call=" $(grep '^sqlite3 ' "$HOME/.fake/calls") "
    t_contains "$call" " -init /dev/null "; t_contains "$call" " -batch "; t_contains "$call" " -readonly "
    t_contains "$call" " -noheader "; t_contains "$call" " -list "
}
test_media_default_user_two() {
    _jellyfin_users media-admin guest
    t_eq "$(whoami)" "$(_media_default_user jellyfin)"
}
test_media_default_user_none() {
    _jellyfin_users
    t_eq "$(whoami)" "$(_media_default_user jellyfin)"
}
test_media_default_user_no_database() {
    _jellyfin_users media-admin
    rm "$HOME/.jellyfin/config/data/jellyfin.db"
    t_eq "$(whoami)" "$(_media_default_user jellyfin)"
    t_not_called '^sqlite3 '
}
test_media_default_user_no_sqlite3() {
    mkdir -p "$HOME/.jellyfin/config/data"
    : > "$HOME/.jellyfin/config/data/jellyfin.db"
    # As on a host without it, also where the machine of the tests has one
    # shellcheck disable=SC2329 # called by seerr.sh
    command() {
        [[ "${1:-} ${2:-}" != "-v sqlite3" ]] || return 1
        builtin command "$@"
    }
    local out
    out="$(_media_default_user jellyfin 2>&1)"
    t_eq "0|$(whoami)" "$?|$out"
}
test_media_default_user_emby() {
    _jellyfin_users media-admin
    t_eq "$(whoami)" "$(_media_default_user emby)"
    t_not_called '^sqlite3 '
}

# --- What Seerr reports ------------------------------------------------------

# Run _media_seerr_state and check: its status and output, whether Seerr is set up, its server
# $1 = set up  $2 = server  $3 = how many times to ask (optional)
_expect_seerr_state() {
    local out="$HOME/.fake/state_out"
    _media_seerr_state ${3:+"$3"} > "$out" 2>&1
    t_eq "0|" "$?|$(< "$out")" "status and output of _media_seerr_state"
    t_eq "$1" "$MEDIA_SEERR_SET_UP" "MEDIA_SEERR_SET_UP"
    t_eq "$2" "$MEDIA_SEERR_SERVER" "MEDIA_SEERR_SERVER"
}

# Write the settings of a data folder  $1 = folder  $2 = the settings
_media_settings() {
    mkdir -p "$1"
    printf '%s\n' "$2" > "$1/settings.json"
}

# An install of this script whose Seerr runs and is the program that listens on its port: only
# such a Seerr is asked whether it is set up
_seerr_runs() {
    fx_ours standalone
    fake_unit seerr active enabled "$SEERR_PID"
    fake_listen 12345 node "$SEERR_PID" 10.0.0.5
    _detect
}

# How many requests were made
_media_requests() {
    grep -c '^curl ' "$HOME/.fake/calls" 2> /dev/null || true
}

test_media_seerr_state_answers_set_up_with_plex() {
    _seerr_runs
    fake_http /api/v1/settings/public 200 '{"initialized":true,"mediaServerType":1}'
    _expect_seerr_state 1 plex
    t_eq 1 "$(_media_requests)" "requests"
    t_called '^curl .*--noproxy \* --max-time 3 http://10\.0\.0\.5:12345/api/v1/settings/public$'
    t_not_called '^sleep '
}
test_media_seerr_state_answers_set_up_with_jellyfin() {
    _seerr_runs
    fake_http /api/v1/settings/public 200 '{"initialized":true,"mediaServerType":2}'
    _expect_seerr_state 1 jellyfin
}
test_media_seerr_state_answers_set_up_with_emby() {
    _seerr_runs
    fake_http /api/v1/settings/public 200 '{"initialized":true,"mediaServerType":3}'
    _expect_seerr_state 1 emby
}
test_media_seerr_state_answers_set_up_without_a_server() {
    _seerr_runs
    fake_http /api/v1/settings/public 200 '{"initialized":true,"mediaServerType":4}'
    _expect_seerr_state 1 ""
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
    _expect_seerr_state 1 ""
}
test_media_seerr_state_answers_not_set_up() {
    # Seerr's own word counts, whatever the settings file says
    _seerr_runs
    fake_http /api/v1/settings/public 200 '{"initialized":false,"mediaServerType":4}'
    _expect_seerr_state 0 ""
}
test_media_seerr_state_error_reply_then_settings() {
    _seerr_runs
    _media_settings "$HOME/.config/seerr" '{"main":{"mediaServerType":2},"public":{"initialized":true}}'
    fake_http /api/v1/settings/public 500 '{"message":"boom"}'
    _expect_seerr_state 1 jellyfin
    t_eq 1 "$(_media_requests)" "requests"
}
test_media_seerr_state_answer_that_says_neither_then_settings() {
    _seerr_runs
    _media_settings "$HOME/.config/seerr" '{"main":{"mediaServerType":1},"public":{"initialized":false}}'
    fake_http /api/v1/settings/public 200 '{"other":1}'
    _expect_seerr_state 0 plex
}
test_media_seerr_state_no_answer_settings_true() {
    fx_ours standalone; _detect
    _media_settings "$HOME/.config/seerr" '{"main":{"mediaServerType":3},"public":{"initialized":true}}'
    _expect_seerr_state 1 emby
}
test_media_seerr_state_no_answer_settings_false() {
    fx_ours standalone; _detect
    _media_settings "$HOME/.config/seerr" '{"main":{"mediaServerType":4},"public":{"initialized":false}}'
    _expect_seerr_state 0 ""
}
test_media_seerr_state_no_answer_settings_say_nothing() {
    fx_ours standalone; _detect
    _media_settings "$HOME/.config/seerr" '{"main":{}}'
    _expect_seerr_state 0 ""
}
test_media_seerr_state_no_answer_no_settings() {
    fx_ours standalone; _detect
    rm "$HOME/.config/seerr/settings.json"
    _expect_seerr_state 0 ""
}
test_media_seerr_state_no_answer_broken_settings() {
    fx_ours standalone; _detect
    _media_settings "$HOME/.config/seerr" '{"public":{"initialized":tr'
    _expect_seerr_state unknown ""
    _media_settings "$HOME/.config/seerr" '[true]'
    _expect_seerr_state unknown ""
}
test_media_seerr_state_data_in_the_app_folder() {
    fx_base; fake_unit seerr active enabled "$SEERR_PID"; fake_listen 2725 node "$SEERR_PID"; _detect
    _media_settings "$HOME/seerr/config" '{"main":{"mediaServerType":1},"public":{"initialized":true}}'
    _media_settings "$HOME/.config/seerr" '{"main":{"mediaServerType":2},"public":{"initialized":false}}'
    _expect_seerr_state 1 plex
    t_called '^curl .*http://127\.0\.0\.1:2725/api/v1/settings/public$'
}
test_media_seerr_state_nothing_installed() {
    fx_none; _detect
    _expect_seerr_state 0 ""
    t_not_called '^curl '
}
test_media_seerr_state_data_this_script_does_not_manage() {
    fx_ours standalone
    printf '%s\n' PORT=12345 "CONFIG_DIRECTORY=$HOME/elsewhere" HOST=10.0.0.5 > "$HOME/seerr/env.conf"
    _media_settings "$HOME/elsewhere" '{"main":{"mediaServerType":1},"public":{"initialized":true}}'
    _detect
    t_eq "other" "$DET_DATA_KIND"
    _expect_seerr_state unknown ""
    # Seerr itself is still believed, once it runs and is the program on its port
    fake_http /api/v1/settings/public 200 '{"initialized":true,"mediaServerType":1}'
    _expect_seerr_state unknown ""
    fake_unit seerr active enabled "$SEERR_PID"; fake_listen 12345 node "$SEERR_PID" 10.0.0.5
    _expect_seerr_state 1 plex
}
test_media_seerr_state_forgets_what_it_said_before() {
    _seerr_runs
    fake_http /api/v1/settings/public 200 '{"initialized":true,"mediaServerType":1}'
    _expect_seerr_state 1 plex
    fake_http /api/v1/settings/public 502 'Bad gateway'
    _media_settings "$HOME/.config/seerr" '{"public":{"initialized":tr'
    _expect_seerr_state unknown ""
}
# Only this user's Seerr is asked, so only its word counts. A program on Seerr's port that is not the
# main process of seerr.service, or that ss names no process of, is sent no request at all, and what
# the settings say stands.
test_media_seerr_state_asks_nobody_but_the_seerr_of_this_user() {
    fx_ours standalone; _detect
    _media_settings "$HOME/.config/seerr" '{"main":{"mediaServerType":4},"public":{"initialized":false}}'
    fake_http /api/v1/settings/public 200 '{"initialized":true,"mediaServerType":1}'
    # Nothing is known to listen, and Seerr's service does not run
    _expect_seerr_state 0 ""
    # A listener of another account, while the service does not run and while it does
    fake_listen 12345 - 1 10.0.0.5
    _expect_seerr_state 0 ""
    fake_unit seerr active enabled "$SEERR_PID"
    _expect_seerr_state 0 ""
    # Another program of this account, however often it is asked for
    fake_listen_none
    fake_listen 12345 node 999 10.0.0.5
    _expect_seerr_state 0 "" 3
    t_eq 2 "$(grep -c '^sleep 2$' "$HOME/.fake/calls")" "waits"
    # A stranger beside Seerr
    fake_listen 12345 node "$SEERR_PID" 10.0.0.5
    _expect_seerr_state 0 ""
    t_not_called '^curl '
    # Seerr alone: it is asked, and believed
    fake_listen_none
    fake_listen 12345 node "$SEERR_PID" 10.0.0.5
    _expect_seerr_state 1 plex
    t_eq 1 "$(_media_requests)" "requests"
}
test_media_seerr_state_looks_at_the_listener_before_each_request() {
    fx_ours standalone; _detect
    fake_unit seerr active enabled "$SEERR_PID"
    fake_listen 12345 node "$SEERR_PID" 10.0.0.5
    : > "$HOME/.fake/calls"
    _expect_seerr_state 1 "" 3
    t_eq "ss,curl,ss,curl,ss,curl" "$(grep -oE '^(ss|curl)' "$HOME/.fake/calls" | paste -sd,)" "the listener and the requests"
}
test_media_seerr_state_asks_once_unless_told() {
    _seerr_runs
    _expect_seerr_state 1 ""
    t_eq 1 "$(_media_requests)" "requests when not told"
    t_not_called '^sleep '
    _expect_seerr_state 1 "" 3
    t_eq 4 "$(_media_requests)" "requests when told to ask three times"
    t_eq 2 "$(grep -c '^sleep 2$' "$HOME/.fake/calls")" "waits"
}
test_media_seerr_state_does_not_wait_for_a_seerr_that_does_not_run() {
    # No Seerr of this user listens, and its service neither runs nor is starting: none will answer
    # in two seconds either, so the settings decide at once
    local state
    fx_ours standalone; _detect
    _media_settings "$HOME/.config/seerr" '{"main":{"mediaServerType":4},"public":{"initialized":false}}'
    fake_http /api/v1/settings/public 200 '{"initialized":true,"mediaServerType":1}'
    for state in inactive failed deactivating; do
        fake_unit seerr "$state" enabled
        _expect_seerr_state 0 "" 3
    done
    # A stranger on the port changes nothing about that
    fake_listen 12345 - 1 10.0.0.5
    _expect_seerr_state 0 "" 3
    t_not_called '^sleep '
    t_not_called '^curl '
}
test_media_seerr_state_waits_for_a_seerr_that_is_starting() {
    fx_ours standalone; _detect
    _media_settings "$HOME/.config/seerr" '{"main":{"mediaServerType":4},"public":{"initialized":false}}'
    # The service is being started, or started again after a crash: it has no process yet
    fake_unit seerr activating enabled
    _expect_seerr_state 0 "" 3
    t_eq 2 "$(grep -c '^sleep 2$' "$HOME/.fake/calls")" "waits while it is starting"
    # It runs, and does not listen yet
    : > "$HOME/.fake/calls"
    fake_unit seerr active enabled "$SEERR_PID"
    _expect_seerr_state 0 "" 3
    t_eq 2 "$(grep -c '^sleep 2$' "$HOME/.fake/calls")" "waits while it does not listen yet"
    t_not_called '^curl '
}
test_media_seerr_state_stops_asking_at_an_answer() {
    _seerr_runs
    # shellcheck disable=SC2329 # called by seerr.sh
    curl() {
        _t_record "curl $*"
        if [[ -e "$HOME/.fake/asked" ]]; then
            printf '{"initialized":false,"mediaServerType":4}\n200'
        else
            : > "$HOME/.fake/asked"
            printf '\n000'
            return 7
        fi
    }
    _expect_seerr_state 0 "" 5
    t_eq 2 "$(_media_requests)" "requests"
    t_eq 1 "$(grep -c '^sleep 2$' "$HOME/.fake/calls")" "waits"
}

# --- Data of an install in the app folder ------------------------------------

test_media_existing_set_up() {
    fx_base; _detect
    _media_existing_detect
    t_eq "0|1|1|1" "$?|$MEDIA_HAS_EXISTING|$MEDIA_EXISTING_SET_UP|$MEDIA_USE_EXISTING"
}
test_media_existing_never_finished() {
    fx_base
    _media_settings "$HOME/seerr/config" '{"main":{},"public":{"initialized":false}}'
    _detect
    _media_existing_detect
    t_eq "1|0" "$MEDIA_HAS_EXISTING|$MEDIA_EXISTING_SET_UP"
}
test_media_existing_broken_settings_are_not_set_up() {
    fx_base
    _media_settings "$HOME/seerr/config" '{"public":{"initialized":tr'
    _detect
    _media_existing_detect
    t_eq "1|0" "$MEDIA_HAS_EXISTING|$MEDIA_EXISTING_SET_UP"
}
test_media_existing_not_with_our_install() {
    fx_ours proxy; _detect
    _media_existing_detect
    t_eq "0|0" "$MEDIA_HAS_EXISTING|$MEDIA_EXISTING_SET_UP"
}
test_media_existing_not_without_an_install() {
    fx_none; _detect
    _media_existing_detect
    t_eq "0|0|0" "$?|$MEDIA_HAS_EXISTING|$MEDIA_EXISTING_SET_UP"
}
test_media_existing_not_for_unused_data() {
    # Data in the app folder that Seerr does not use is set aside, never carried over
    fx_base_after_proxy; _detect
    t_eq "1|home" "$DET_LEGACY_HAS_DATA|$DET_DATA_KIND"
    _media_existing_detect
    t_eq 0 "$MEDIA_HAS_EXISTING"
}
test_media_existing_not_when_unreadable() {
    fx_base; _detect
    # shellcheck disable=SC2034 # read by seerr.sh
    DET_UNREADABLE="$HOME/seerr/config"
    _media_existing_detect
    t_eq 0 "$MEDIA_HAS_EXISTING"
}
test_media_existing_choice_stays_while_there_is_data() {
    fx_base; _detect
    MEDIA_USE_EXISTING=0
    _media_existing_detect
    t_eq "1|0" "$MEDIA_HAS_EXISTING|$MEDIA_USE_EXISTING"
}
test_media_existing_choice_goes_back() {
    fx_ours standalone; _detect
    MEDIA_USE_EXISTING=0
    _media_existing_detect
    t_eq "0|1" "$MEDIA_HAS_EXISTING|$MEDIA_USE_EXISTING"
}

# --- The gate on the app links and the menu's row ----------------------------

# Check the row of the menu, and that the app links are allowed exactly where the row is a good one
# $1 = name  $2 = text  $3 = 1 good, 0 the apps wait
_expect_label() {
    local out row
    out="$(_media_menu_label 2>&1)"
    t_eq "" "$out" "output of _media_menu_label"
    _media_menu_label
    t_eq "$1" "$MEDIA_LABEL_NAME" "MEDIA_LABEL_NAME"
    t_eq "$2" "$MEDIA_LABEL_TEXT" "MEDIA_LABEL_TEXT"
    t_eq "$3" "$MEDIA_LABEL_OK" "MEDIA_LABEL_OK"
    row="${MEDIA_LABEL_NAME:+$MEDIA_LABEL_NAME  }$MEDIA_LABEL_TEXT"
    ((${#row} <= 48)) || _t_die "the row [$row] is ${#row} columns wide"
    if _media_links_allowed; then
        t_eq "$3" 1 "the app links are allowed"
    else
        t_eq "$3" 0 "the app links are not allowed"
    fi
}

# A server that is ready and chosen  $1 = plex | jellyfin | emby
_media_chosen() {
    case "$1" in
        plex) MEDIA_PLEX=ready ;;
        jellyfin) MEDIA_JELLYFIN=ready ;;
        emby) MEDIA_EMBY=ready ;;
    esac
    MEDIA_APPS=("$1")
    MEDIA_CHOICE="$1"
}

# The data of a base install that is in use, set up or never finished  $1 = true | false
_media_existing() {
    fx_base
    _media_settings "$HOME/seerr/config" "{\"main\":{\"mediaServerType\":1},\"public\":{\"initialized\":$1}}"
    _detect
    _media_existing_detect
    _media_seerr_state
}

test_media_name() {
    t_eq "Plex" "$(_media_name plex)"
    t_eq "Jellyfin" "$(_media_name jellyfin)"
    t_eq "Emby" "$(_media_name emby)"
    t_eq "" "$(_media_name none)"
    t_eq "" "$(_media_name "")"
}
test_media_label_existing_set_up() {
    _media_existing true
    _expect_label "Existing setup" "kept: Seerr is set up there" 1
    # The server under it changes nothing
    _media_chosen jellyfin
    _expect_label "Existing setup" "kept: Seerr is set up there" 1
}
test_media_label_existing_not_finished_with_a_sign_in() {
    _media_existing false
    _media_chosen plex
    _plex_preferences 'PlexOnlineToken="abcdefghij0123456789"'
    _expect_label "Existing setup" "not finished: Plex signs in" 1
    _media_chosen jellyfin
    MEDIA_USER=someone MEDIA_PASSWORD=secret
    _expect_label "Existing setup" "not finished: Jellyfin signs in" 1
    _media_chosen emby
    _expect_label "Existing setup" "not finished: Emby signs in" 1
}
test_media_label_existing_not_finished_without_a_sign_in() {
    _media_existing false
    _expect_label "Existing setup" "not finished: apps wait for you" 0
    _media_chosen plex
    _expect_label "Existing setup" "not finished: apps wait for you" 0
    _media_chosen jellyfin
    MEDIA_USER=someone
    _expect_label "Existing setup" "not finished: apps wait for you" 0
}
test_media_label_seerr_is_set_up() {
    local app
    for app in plex jellyfin emby; do
        MEDIA_SEERR_SET_UP=1 MEDIA_SEERR_SERVER="$app"
        _expect_label "$(_media_name "$app")" "Seerr is set up" 1
    done
    MEDIA_SEERR_SERVER=""
    _expect_label "" "Seerr is set up" 1
    # Whatever is chosen, and without a sign-in
    _media_chosen jellyfin
    _expect_label "" "Seerr is set up" 1
}
test_media_label_plex_signs_in() {
    MEDIA_SEERR_SET_UP=0
    _media_chosen plex
    _plex_preferences 'PlexOnlineToken="abcdefghij0123456789"'
    _expect_label "Plex" "signs in by itself" 1
    MEDIA_SEERR_SET_UP=unknown
    _expect_label "Plex" "signs in by itself" 1
}
test_media_label_plex_without_a_token() {
    MEDIA_SEERR_SET_UP=0
    _media_chosen plex
    _expect_label "Plex" "no token found: apps wait for your setup" 0
    _plex_preferences 'PlexOnlineToken=""'
    _expect_label "Plex" "no token found: apps wait for your setup" 0
}
test_media_label_password_signs_in() {
    MEDIA_SEERR_SET_UP=0 MEDIA_USER=someone MEDIA_PASSWORD=secret
    _media_chosen jellyfin
    _expect_label "Jellyfin" "signs in with your password" 1
    _media_chosen emby
    _expect_label "Emby" "signs in with your password" 1
}
test_media_label_without_a_password() {
    MEDIA_SEERR_SET_UP=0
    _media_chosen jellyfin
    _expect_label "Jellyfin" "no password: apps wait for your setup" 0
    MEDIA_USER=someone MEDIA_PASSWORD=""
    _expect_label "Jellyfin" "no password: apps wait for your setup" 0
    MEDIA_USER="" MEDIA_PASSWORD=secret
    _expect_label "Jellyfin" "no password: apps wait for your setup" 0
    _media_chosen emby
    _expect_label "Emby" "no password: apps wait for your setup" 0
}
test_media_label_none_found() {
    MEDIA_SEERR_SET_UP=0
    _expect_label "" "none found: apps wait for your setup" 0
}
test_media_label_none_running() {
    MEDIA_SEERR_SET_UP=0
    MEDIA_APPS=(plex emby) MEDIA_PLEX=stopped MEDIA_EMBY=stopped
    _expect_label "" "none running: apps wait for your setup" 0
}
test_media_label_none_chosen() {
    MEDIA_SEERR_SET_UP=0 MEDIA_USER=someone MEDIA_PASSWORD=secret
    MEDIA_APPS=(plex jellyfin) MEDIA_PLEX=stopped MEDIA_JELLYFIN=ready
    MEDIA_CHOICE=none MEDIA_CHOICE_BY_USER=1
    _plex_preferences 'PlexOnlineToken="abcdefghij0123456789"'
    _expect_label "" "none chosen: apps wait for your setup" 0
}
test_media_label_existing_not_used() {
    # The Seerr in use is set aside, so what it reports does not count: the server chosen decides
    _media_existing true
    MEDIA_USE_EXISTING=0
    t_eq 1 "$MEDIA_SEERR_SET_UP"
    _media_replaces_existing || _t_die "the existing setup is set aside"
    _expect_label "" "none found: apps wait for your setup" 0
    _media_chosen plex
    _expect_label "Plex" "no token found: apps wait for your setup" 0
    _plex_preferences 'PlexOnlineToken="abcdefghij0123456789"'
    _expect_label "Plex" "signs in by itself" 1
}
test_media_label_fits_the_row() {
    # Every state there can be: the longest row, and how many different rows there are
    local existing use finished set_up server choice state signs_in row longest=0
    : > "$HOME/.fake/rows"
    for existing in 0 1; do for use in 0 1; do for finished in 0 1; do for set_up in 0 1; do
        for server in "" plex jellyfin emby; do for choice in none plex jellyfin emby; do
            for state in "" stopped ready; do for signs_in in 0 1; do
                MEDIA_HAS_EXISTING=$existing MEDIA_USE_EXISTING=$use MEDIA_EXISTING_SET_UP=$finished
                MEDIA_SEERR_SET_UP=$set_up MEDIA_SEERR_SERVER=$server MEDIA_CHOICE=$choice
                MEDIA_PLEX=$state MEDIA_JELLYFIN=$state MEDIA_EMBY=$state
                MEDIA_APPS=()
                [[ -z "$state" ]] || MEDIA_APPS=(plex jellyfin emby)
                MEDIA_USER="" MEDIA_PASSWORD=""
                rm -rf "$HOME/.plex"
                if [[ "$signs_in" -eq 1 ]]; then
                    MEDIA_USER=someone MEDIA_PASSWORD=secret
                    _plex_preferences 'PlexOnlineToken="abcdefghij0123456789"'
                fi
                _media_menu_label
                row="${MEDIA_LABEL_NAME:+$MEDIA_LABEL_NAME  }$MEDIA_LABEL_TEXT"
                printf '%s\n' "$row" >> "$HOME/.fake/rows"
                ((${#row} <= longest)) || longest=${#row}
            done; done
        done; done
    done; done; done; done
    ((longest <= 48)) || _t_die "the longest row is $longest columns wide"
    # 1 kept, 3 + 1 not finished, 4 set up, 2 Plex, 2 + 2 Jellyfin and Emby, 3 none
    t_eq 18 "$(sort -u "$HOME/.fake/rows" | wc -l | tr -d ' ')" "different rows"
    t_eq 47 "$longest" "the longest row"
}
# A password that the media server refused was emptied. The row says so in place of "no password",
# for the server that refused it and until it is typed again.
test_media_label_says_that_a_password_was_refused() {
    MEDIA_SEERR_SET_UP=0 MEDIA_USER=someone MEDIA_PASSWORD="" MEDIA_PASSWORD_REFUSED=jellyfin
    _media_chosen jellyfin
    _expect_label "Jellyfin" "password refused: type it again" 0
    # Typed again, the row is the one of a sign-in that is ready
    MEDIA_PASSWORD=secret
    _expect_label "Jellyfin" "signs in with your password" 1
    # Another server is not the one that refused it, and neither is none
    MEDIA_PASSWORD=""
    _media_chosen emby
    _expect_label "Emby" "no password: apps wait for your setup" 0
    MEDIA_PASSWORD_REFUSED=emby
    _expect_label "Emby" "password refused: type it again" 0
    MEDIA_CHOICE=none
    _expect_label "" "none chosen: apps wait for your setup" 0
    # Nothing was refused
    MEDIA_CHOICE=emby MEDIA_PASSWORD_REFUSED=""
    _expect_label "Emby" "no password: apps wait for your setup" 0
}
test_media_label_says_that_a_password_was_refused_under_an_existing_setup() {
    _media_existing false
    _media_chosen emby
    MEDIA_USER=someone MEDIA_PASSWORD="" MEDIA_PASSWORD_REFUSED=emby
    _expect_label "Existing setup" "password refused: type it again" 0
    MEDIA_PASSWORD_REFUSED=jellyfin
    _expect_label "Existing setup" "not finished: apps wait for you" 0
    MEDIA_PASSWORD_REFUSED=emby MEDIA_PASSWORD=secret
    _expect_label "Existing setup" "not finished: Emby signs in" 1
    # A setup that is kept needs no password
    MEDIA_PASSWORD="" MEDIA_EXISTING_SET_UP=1 MEDIA_SEERR_SET_UP=1
    _expect_label "Existing setup" "kept: Seerr is set up there" 1
}
test_media_label_fits_the_row_with_a_password_that_was_refused() {
    # Every state there can be, once more for each server that can refuse a password
    local refused existing use finished set_up server choice state signs_in row longest=0
    : > "$HOME/.fake/rows"
    for refused in jellyfin emby; do
        for existing in 0 1; do for use in 0 1; do for finished in 0 1; do for set_up in 0 1; do
            for server in "" plex jellyfin emby; do for choice in none plex jellyfin emby; do
                for state in "" stopped ready; do for signs_in in 0 1; do
                    MEDIA_HAS_EXISTING=$existing MEDIA_USE_EXISTING=$use MEDIA_EXISTING_SET_UP=$finished
                    MEDIA_SEERR_SET_UP=$set_up MEDIA_SEERR_SERVER=$server MEDIA_CHOICE=$choice
                    MEDIA_PLEX=$state MEDIA_JELLYFIN=$state MEDIA_EMBY=$state
                    MEDIA_APPS=()
                    [[ -z "$state" ]] || MEDIA_APPS=(plex jellyfin emby)
                    # shellcheck disable=SC2034 # read by seerr.sh
                    MEDIA_USER="" MEDIA_PASSWORD="" MEDIA_PASSWORD_REFUSED=$refused
                    rm -rf "$HOME/.plex"
                    if [[ "$signs_in" -eq 1 ]]; then
                        # A name is kept when its password is refused
                        MEDIA_USER=someone
                        _plex_preferences 'PlexOnlineToken="abcdefghij0123456789"'
                    fi
                    _media_menu_label
                    row="${MEDIA_LABEL_NAME:+$MEDIA_LABEL_NAME  }$MEDIA_LABEL_TEXT"
                    printf '%s\n' "$row" >> "$HOME/.fake/rows"
                    ((${#row} <= longest)) || longest=${#row}
                    [[ "$MEDIA_LABEL_TEXT" != "password refused: type it again" || "$MEDIA_LABEL_OK" == "0" ]] ||
                        _t_die "a refused password is shown as a sign-in that is ready"
                done; done
            done; done
        done; done; done; done
    done
    ((longest <= 48)) || _t_die "the longest row is $longest columns wide"
    t_eq 47 "$longest" "the longest row"
    t_eq "Emby  password refused: type it again,Existing setup  password refused: type it again,Jellyfin  password refused: type it again" \
        "$(grep -F 'refused' "$HOME/.fake/rows" | sort -u | paste -sd,)" "the rows that say it"
}
test_media_signin_ready() {
    ! _media_signin_ready || _t_die "nothing is chosen"
    _media_chosen plex
    ! _media_signin_ready || _t_die "Plex has no token"
    _plex_preferences 'PlexOnlineToken="abcdefghij0123456789"'
    _media_signin_ready || _t_die "Plex is ready and has a token"
    MEDIA_PLEX=stopped
    ! _media_signin_ready || _t_die "Plex is stopped"
    _media_chosen emby
    ! _media_signin_ready || _t_die "Emby has no name and no password"
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_USER=someone MEDIA_PASSWORD=secret
    _media_signin_ready || _t_die "Emby is ready and has a name and a password"
    MEDIA_EMBY=stopped
    ! _media_signin_ready || _t_die "Emby is stopped"
    MEDIA_CHOICE=none
    ! _media_signin_ready || _t_die "none is chosen"
    local out
    MEDIA_CHOICE=plex MEDIA_PLEX=ready
    out="$(_media_signin_ready 2>&1)"
    t_eq "0|" "$?|$out"
}
test_media_replaces_existing() {
    ! _media_replaces_existing || _t_die "there is no existing data"
    MEDIA_USE_EXISTING=0
    ! _media_replaces_existing || _t_die "there is no existing data to set aside"
    MEDIA_HAS_EXISTING=1
    _media_replaces_existing || _t_die "the existing data is not used"
    MEDIA_USE_EXISTING=1
    ! _media_replaces_existing || _t_die "the existing data is used"
}
test_media_links_closed_for_a_setup_that_is_set_aside() {
    MEDIA_SEERR_SET_UP=1 MEDIA_SEERR_SERVER=plex MEDIA_HAS_EXISTING=1 MEDIA_USE_EXISTING=0
    ! _media_links_allowed || _t_die "the Seerr that is set up will be set aside"
    _media_chosen plex
    _plex_preferences 'PlexOnlineToken="abcdefghij0123456789"'
    _media_links_allowed || _t_die "a sign-in is ready"
}
test_media_links_closed_while_unknown() {
    t_eq "unknown" "$MEDIA_SEERR_SET_UP" "before Seerr was asked"
    ! _media_links_allowed || _t_die "nothing is known about Seerr and no sign-in is ready"
    _media_chosen jellyfin
    ! _media_links_allowed || _t_die "nothing is known about Seerr and there is no password"
    MEDIA_SEERR_SET_UP=0
    ! _media_links_allowed || _t_die "Seerr is not set up and there is no password"
    MEDIA_SEERR_SET_UP=1
    _media_links_allowed || _t_die "Seerr is set up"
}

# --- A text field ------------------------------------------------------------

# The text of the field the tests type into
FIELD=""

# Give each argument as one key to the field
_field_keys() {
    for KEY in "$@"; do
        _field_edit FIELD || true
    done
}

# Give a text to the field one byte per key, as the C locale reads it
# $1 = the text
_field_bytes() {
    local LC_ALL=C text="$1" i
    for ((i = 0; i < ${#text}; i++)); do
        KEY="${text:i:1}"
        _field_edit FIELD || true
    done
}

# Give one key and check the status and the text that is left
# $1 = the key, $2 = the status, $3 = the text
_expect_key() {
    KEY="$1"
    _field_edit FIELD
    t_eq "$2" "$?" "status of the key $(printf '%q' "$1")"
    t_eq "$3" "$FIELD" "the text after the key $(printf '%q' "$1")"
}

# The examples of two, three and four bytes
readonly FIELD_E=$'\xc3\xa9' FIELD_EURO=$'\xe2\x82\xac' FIELD_EMOJI=$'\xf0\x9f\x94\x91'

# Stop unless the locale counts characters (1) or bytes (2) of a two-byte character
_expect_locale() {
    t_eq "$1" "${#FIELD_E}" "the length of a two-byte character in the locale ${LC_ALL-}"
}

test_field_takes_every_printable_ascii_character() {
    local want="" code char
    for ((code = 0x20; code <= 0x7e; code++)); do
        printf -v char '%b' "\\x$(printf '%x' "$code")"
        want+="$char"
        # shellcheck disable=SC2034 # read by seerr.sh
        KEY="$char"
        _field_edit FIELD
        t_eq 0 "$?" "status of the character $code"
    done
    t_eq 95 "${#FIELD}" "how many characters were taken"
    t_eq "$want" "$FIELD"
}
test_field_keeps_what_was_typed_as_text() {
    local text
    cd "$HOME" || _t_die "no home folder"
    : > "$HOME/a-file"
    for text in "'" '"' "\\" "\\\\n" "\$HOME" "\$(id)" "\`id\`" '%s%n' '%' '*' '?' '[a-z]' '~' '!' '!!' \
        'a  b' ' lead' 'trail ' '  ' '-n' '-v x' "\$FIELD" "\${KEY}" 'a;b|c&d>e<f' '#x'; do
        FIELD=""
        _field_bytes "$text"
        t_eq "$text" "$FIELD" "typed one key at a time"
        t_eq "${#text}" "$(_field_length "$FIELD")" "the length of $text"
        t_eq "$text" "$(_field_shown "$FIELD" 40 0)" "shown"
    done
}
test_field_takes_utf8_whole() {
    local LC_ALL=C.UTF-8 char
    _expect_locale 1
    for char in "$FIELD_E" "$FIELD_EURO" "$FIELD_EMOJI"; do
        FIELD="a"
        _expect_key "$char" 0 "a$char"
        _expect_key "b" 0 "a${char}b"
    done
    _expect_locale 1
}
test_field_takes_utf8_whole_in_the_c_locale() {
    local LC_ALL=C char
    _expect_locale 2
    for char in "$FIELD_E" "$FIELD_EURO" "$FIELD_EMOJI"; do
        FIELD="a"
        _expect_key "$char" 0 "a$char"
    done
}
test_field_takes_utf8_one_byte_per_key() {
    local LC_ALL=C char
    _expect_locale 2
    for char in "$FIELD_E" "$FIELD_EURO" "$FIELD_EMOJI"; do
        FIELD="a"
        _field_bytes "$char"
        t_eq "a$char" "$FIELD"
    done
    FIELD=""
    _field_bytes "x${FIELD_E}y${FIELD_EURO}z${FIELD_EMOJI}"
    t_eq "x${FIELD_E}y${FIELD_EURO}z${FIELD_EMOJI}" "$FIELD"
    t_eq 12 "${#FIELD}" "bytes"
}
# Backspace, in both of its forms, after each example
_backspace_removes_one_character() {
    local char back
    for back in $'\x7f' $'\b'; do
        for char in "x" " " "$FIELD_E" "$FIELD_EURO" "$FIELD_EMOJI"; do
            FIELD="a${FIELD_EURO}${char}"
            _expect_key "$back" 0 "a${FIELD_EURO}"
            FIELD="$char"
            _expect_key "$back" 0 ""
        done
        FIELD="${FIELD_E}${FIELD_EURO}${FIELD_EMOJI}"
        _expect_key "$back" 0 "${FIELD_E}${FIELD_EURO}"
        _expect_key "$back" 0 "${FIELD_E}"
        _expect_key "$back" 0 ""
        _expect_key "$back" 1 ""
    done
}
test_field_backspace_removes_one_character() {
    local LC_ALL=C.UTF-8
    _expect_locale 1
    _backspace_removes_one_character
}
test_field_backspace_removes_one_character_in_the_c_locale() {
    local LC_ALL=C
    _expect_locale 2
    _backspace_removes_one_character
}
test_field_backspace_on_an_empty_text() {
    _expect_key $'\x7f' 1 ""
    _expect_key $'\b' 1 ""
}
test_field_ctrl_u_empties() {
    FIELD="some text ${FIELD_EURO}"
    _expect_key $'\x15' 0 ""
    _expect_key $'\x15' 1 ""
}
test_field_other_keys_do_nothing() {
    local key
    for key in up down home end pgup pgdn enter esc "" $'\t' $'\x12' $'\x01' $'\x1b' $'\n' $'\r' \
        $'\x1f' $'\x1b[A' $'a\tb' $'\xc3\x01'; do
        FIELD=""
        _expect_key "$key" 1 ""
        FIELD="a b"
        _expect_key "$key" 1 "a b"
    done
}
test_field_other_keys_do_nothing_in_the_c_locale() {
    local LC_ALL=C
    test_field_other_keys_do_nothing
}
test_field_a_letter_is_typed_and_a_name_is_not() {
    _expect_key "u" 0 "u"
    _expect_key "p" 0 "up"
    _expect_key "up" 1 "up"
    _expect_key "E" 0 "upE"
}
test_field_keeps_a_long_value_whole() {
    local want="" i
    for ((i = 0; i < 300; i++)); do
        want+="$((i % 10))"
    done
    _field_bytes "$want"
    t_eq 300 "${#FIELD}" "characters"
    t_eq "$want" "$FIELD"
    t_eq 300 "$(_field_length "$FIELD")" "_field_length"
}
test_field_takes_no_more_than_1024_bytes() {
    local LC_ALL=C.UTF-8 full
    _expect_locale 1
    printf -v full '%1023s' ""
    full="${full// /x}"
    FIELD="$full"
    _expect_key "$FIELD_E" 1 "$full"
    _expect_key "y" 0 "${full}y"
    _expect_key "z" 1 "${full}y"
    _expect_key " " 1 "${full}y"
    _expect_key "$FIELD_E" 1 "${full}y"
    _expect_key $'\x7f' 0 "$full"
    # In characters it would be fewer than 1024: the bytes are what is counted
    printf -v full '%512s' ""
    FIELD="${full// /$FIELD_E}"
    full="$FIELD"
    _expect_key "y" 1 "$full"
}
# _field_length of each example
_lengths() {
    t_eq 0 "$(_field_length "")" "an empty text"
    t_eq 1 "$(_field_length " ")" "a space"
    t_eq 11 "$(_field_length "some \$text*")" "ASCII"
    t_eq 1 "$(_field_length "$FIELD_E")" "two bytes"
    t_eq 1 "$(_field_length "$FIELD_EURO")" "three bytes"
    t_eq 1 "$(_field_length "$FIELD_EMOJI")" "four bytes"
    t_eq 6 "$(_field_length "a${FIELD_E}b${FIELD_EURO}c${FIELD_EMOJI}")" "mixed"
    t_eq 4 "$(_field_length '%s%n')" "a format"
}
test_field_length() {
    local LC_ALL=C.UTF-8
    _expect_locale 1
    _lengths
}
test_field_length_in_the_c_locale() {
    local LC_ALL=C
    _expect_locale 2
    _lengths
}
# _field_shown of each example
_shown() {
    local text="a${FIELD_E}b${FIELD_EURO}c${FIELD_EMOJI}" out
    # Hidden: one dot for each character and none of the text
    t_eq "${G_DOT}${G_DOT}${G_DOT}${G_DOT}${G_DOT}${G_DOT}" "$(_field_shown "$text" 20 1)" "hidden"
    t_eq "${G_DOT}${G_DOT}${G_DOT}${G_DOT}${G_DOT}${G_DOT}" "$(_field_shown "$text" 6 1)" "hidden, as wide as the room"
    t_eq "${G_DOT}${G_DOT}${G_DOT}" "$(_field_shown "$text" 3 1)" "hidden, longer than the room"
    t_eq "${G_DOT}${G_DOT}" "$(_field_shown 's3' 20 1)" "hidden ASCII"
    out="$(_field_shown "secret %s \$HOME" 40 1)"
    [[ "$out" != *[a-zA-Z%\$\ ]* ]] || _t_die "the hidden text is shown: $out"
    t_eq 15 "$(_field_length "$out")" "dots of a hidden text"
    t_eq "" "$(_field_shown "" 20 1)" "hidden and empty"
    # Shown: the text, or its tail
    t_eq "$text" "$(_field_shown "$text" 20 0)" "shown"
    t_eq "$text" "$(_field_shown "$text" 6 0)" "shown, as wide as the room"
    t_eq "${FIELD_E}b${FIELD_EURO}c${FIELD_EMOJI}" "$(_field_shown "$text" 5 0)" "the last five"
    t_eq "${FIELD_EURO}c${FIELD_EMOJI}" "$(_field_shown "$text" 3 0)" "the last three"
    t_eq "c${FIELD_EMOJI}" "$(_field_shown "$text" 2 0)" "the last two"
    t_eq "${FIELD_EMOJI}" "$(_field_shown "$text" 1 0)" "the last one"
    t_eq "${FIELD_EMOJI}${FIELD_E}" "$(_field_shown "${text}${FIELD_E}" 2 0)" "the last two, both of several bytes"
    t_eq "fghij" "$(_field_shown "abcdefghij" 5 0)" "the tail of ASCII"
    t_eq "" "$(_field_shown "" 20 0)" "shown and empty"
    t_eq "%s%n \\" "$(_field_shown "%s%n \\" 20 0)" "a format is text"
    t_eq '  x' "$(_field_shown 'a  ' 2 0)x" "spaces at the end"
    # No room
    t_eq "|" "$(_field_shown "$text" 0 0)|$(_field_shown "$text" 0 1)" "room 0"
    # No newline
    t_eq 3 "$(_field_shown "abc" 20 0 | wc -c | tr -d ' ')" "bytes printed"
    t_eq 0 "$(_field_shown "abc" 20 0 | wc -l | tr -d ' ')" "lines printed"
}
test_field_shown() {
    local LC_ALL=C.UTF-8
    _expect_locale 1
    _shown
}
test_field_shown_in_the_c_locale() {
    local LC_ALL=C
    _expect_locale 2
    _shown
}

# --- The screen that asks for the media server -------------------------------

# The keys the screen is given
readonly K_UP=$'\033[A' K_DOWN=$'\033[B' K_TAB=$'\t' K_ESC=$'\033' K_SHOW=$'\x12' K_CLEAR=$'\x15' K_BACK=$'\x7f'

# The token the tests give Plex
readonly PLEX_TOKEN="abcdefghij0123456789"

# The texts of the boxes, each as it is written when it is not folded
readonly BOX_SETTLED="Seerr is set up already, so no sign-in is made and nothing chosen here is used."
readonly BOX_NO_SERVER="No media server was found on this account (Plex, Jellyfin or Emby), so this script cannot set Seerr up. Install still works: set Seerr up in your browser, and the apps are linked after that."
readonly BOX_PLEX="Plex will be used to sign in to Seerr, with the account your Plex server is claimed by. Nothing is asked."
readonly BOX_NO_TOKEN="Plex's account token was not found in ~/.plex/config/Preferences.xml, so this script cannot sign in. The apps are linked only once you have completed Seerr's setup yourself."
readonly BOX_PASSWORD="will be used to sign in to Seerr. Type the name and password of one of its administrators: used once, kept in memory for this run only, never written anywhere."
readonly BOX_NO_PASSWORD="Seerr cannot be set up by this script without the password. The apps are linked only once you have completed Seerr's setup yourself."
readonly BOX_NONE_CHOSEN="No media server is chosen, so this script does not sign in. Set Seerr up in your browser: the apps are linked only after that."
readonly BOX_NONE_RUNNING="No media server is running, so this script cannot sign in. Start one in the panel and open this screen again, or set Seerr up yourself."
readonly BOX_REFUSED="did not accept the name or the password, and the password was forgotten. Type it again, or this script cannot set Seerr up."
readonly BOX_SET_ASIDE='"Install Seerr" or "Reinstall / Update" replaces the existing setup. Until one of them has run, "Configure Subpath Proxy" and "Auto-Configure Apps Now" are off the menu.'

# Show the screen and press these keys. What was printed is left in $HOME/out.
# $1 = the keys, byte for byte
_screen() {
    _media_options < <(printf '%s' "$1") > "$HOME/out"
}

# Everything the screen works on as it is before anything was found or chosen
_screen_forget() {
    MEDIA_CHOICE=none MEDIA_CHOICE_BY_USER=0 MEDIA_USE_EXISTING=1 MEDIA_USER="" MEDIA_PASSWORD=""
}

# Print what the screen would keep: the choice, whether it is the user's, the tick, the name, the password
_screen_kept() {
    printf '%s|%s|%s|%s|%s\n' "$MEDIA_CHOICE" "$MEDIA_CHOICE_BY_USER" "$MEDIA_USE_EXISTING" "$MEDIA_USER" "$MEDIA_PASSWORD"
}

# Print how many times the screen was drawn
_drawings() {
    grep -ao $'\033\\[J' "$HOME/out" | wc -l | tr -d ' '
}

# Print one drawing of the screen as it was printed  $1 = which: 1 for the first, last for the last
_drawing_raw() {
    local all i
    all="$(< "$HOME/out")"
    [[ "$all" == *$'\033[J'* ]] || _t_die "the screen did not end its drawing"
    all="${all%$'\033[J'*}"
    if [[ "${1:-last}" == "last" ]]; then
        all="${all##*$'\033[J'}"
    else
        for ((i = 1; i < $1; i++)); do
            [[ "$all" == *$'\033[J'* ]] || _t_die "there is no drawing $1"
            all="${all#*$'\033[J'}"
        done
        all="${all%%$'\033[J'*}"
    fi
    printf '%s' "$all"
}

# Print one drawing of the screen as a terminal shows it  $1 = which, as for _drawing_raw
_drawing() {
    _drawing_raw "${1:-last}" | t_shown
}

# Print the row of a drawing that holds a text  $1 = the text  $2 = which drawing (optional)
_row() {
    _drawing "${2:-last}" | grep -a -- "$1"
}

# Print the highlighted row of a drawing  $1 = which drawing (optional)
_highlighted() {
    _row "$G_PTR" "${1:-last}"
}

# Print how many boxes a drawing has  $1 = which drawing (optional)
_boxes() {
    _drawing "${1:-last}" | grep -ac "$G_TL"
}

# Print the texts of the boxes of a drawing on one line, each row behind the one before it, so that
# a text that was folded for the terminal reads as it was written  $1 = which drawing (optional)
_unfolded() {
    _drawing "${1:-last}" | sed -n "s/^  $G_VT  //p" | paste -sd' '
}

# Stop unless a server's row has its mark  $1 = the server's name  $2 = chosen or not  $3 = which drawing
_expect_mark() {
    local row
    row="$(_row "$1   " "${3:-last}")"
    if [[ "$2" == "chosen" ]]; then
        [[ "$row" == *"$G_DOT"* && "$row" != *"$G_RING"* ]] || _t_die "$1 is not marked as chosen: [$row]"
    else
        [[ "$row" == *"$G_RING"* && "$row" != *"$G_DOT"* ]] || _t_die "$1 is marked as chosen: [$row]"
    fi
}

# A terminal of 24 rows and 80 columns, where what is printed is folded and coloured for one
_at_a_terminal() {
    # shellcheck disable=SC2034 # read by seerr.sh
    STYLE_RICH=1
    # shellcheck disable=SC2329 # called by seerr.sh
    tput() {
        _t_record "tput $*"
        case "${1:-}" in
            lines) printf '24\n' ;;
            cols) printf '80\n' ;;
        esac
    }
}

# Print the columns of the widest row of a drawing on stdin, as a terminal shows it: each glyph
# counted as the one column it takes
_widest() {
    LC_ALL=C sed -e 's/[\xc0-\xff][\x80-\xbf]*/?/g' |
        LC_ALL=C awk '{ if (length($0) > widest) widest = length($0) } END { print widest + 0 }'
}

# Check the drawing the screen made last: its rows, which are never more than 24, that no row is as
# wide as the terminal, that every box stands alone, and the rows of text of each box
# $1 = the rows  $2 = the rows of text of the boxes, as "3 2"
_expect_size() {
    local shown rows widest text
    shown="$(_drawing)"
    rows=$(($(wc -l <<< "$shown")))
    widest="$(_drawing | _widest)"
    text="$(awk -v top="  $G_TL" -v side="  $G_VT" -v bottom="  $G_BL" '
        index($0, top) == 1 { n = 0 }
        index($0, side) == 1 { n++ }
        index($0, bottom) == 1 { out = out (out == "" ? "" : " ") n }
        END { print out }' <<< "$shown")"
    ((rows <= 24)) || _t_die "the drawing has $rows rows: [$shown]"
    t_eq "$1" "$rows" "rows of the drawing [$shown]"
    ((widest < 80)) || _t_die "a row is $widest columns wide and runs on: [$shown]"
    t_eq "$2" "$text" "rows of text in the boxes of [$shown]"
    t_boxes_stand_alone "$shown"
}

# Plex, Jellyfin and Emby, all three running
_three_servers() {
    fake_media plex 9030 active enabled
    fake_media jellyfin 11229 active enabled
    fake_media emby 8096 active enabled
}

test_screen_a_single_plex_is_chosen_as_it_opens() {
    fake_media plex 9030 active enabled
    _plex_preferences "PlexOnlineToken=\"$PLEX_TOKEN\""
    _screen ""
    t_eq 1 "$?" "the input ended"
    local out
    out="$(_drawing)"
    _expect_mark Plex chosen
    t_contains "$(_row 'Plex   ')" "port 9030"
    t_contains "$(_highlighted)" "Plex"
    t_contains "$out" "Seerr's first sign-in becomes its administrator. This script makes it, once."
    t_contains "$out" "SIGN IN WITH"
    t_contains "$out" "INFO"
    t_contains "$out" "$BOX_PLEX"
    t_eq 1 "$(_boxes)" "boxes"
    [[ "$out" != *"User name"* && "$out" != *"Password"* ]] || _t_die "Plex needs no name and no password: [$out]"
    [[ "$out" != *"existing setup"* && "$out" != *"Jellyfin"* && "$out" != *"Emby"* ]] || _t_die "a row too many: [$out]"
    [[ "$(< "$HOME/out")" != *"$PLEX_TOKEN"* ]] || _t_die "the token was printed"
    t_boxes_stand_alone "$out"
    t_eq "plex|0|1||" "$(_screen_kept)" "found, and not kept"
    # Kept as it is
    _screen $'\n'
    t_eq 0 "$?" "Enter"
    t_eq "plex|1|1||" "$(_screen_kept)"
}

test_screen_plex_among_three_is_chosen_as_it_opens() {
    _three_servers
    _plex_preferences "PlexOnlineToken=\"$PLEX_TOKEN\""
    _screen $'\n'
    t_eq 0 "$?"
    t_eq "plex" "$MEDIA_CHOICE"
    local out
    out="$(_drawing)"
    _expect_mark Plex chosen
    _expect_mark Jellyfin "not chosen"
    _expect_mark Emby "not chosen"
    t_contains "$(_row 'Jellyfin   ')" "port 11229"
    t_contains "$(_row 'Emby   ')" "port 8096"
    t_contains "$(_highlighted)" "Plex"
    t_contains "$out" "$BOX_PLEX"
    t_eq 1 "$(_boxes)" "boxes"
    # In the order Plex, Jellyfin, Emby
    t_eq "Plex,Jellyfin,Emby" "$(grep -aoE '(Plex|Jellyfin|Emby)   ' <<< "$out" | tr -d ' ' | paste -sd,)"
    [[ "$out" != *"User name"* && "$out" != *"Password"* ]] || _t_die "Plex needs no name and no password"
}

test_screen_a_single_jellyfin_asks_for_its_password() {
    fake_media jellyfin 11104 active enabled
    _jellyfin_users media-admin
    _screen ""
    t_eq 1 "$?" "the input ended"
    local out
    out="$(_drawing)"
    _expect_mark Jellyfin chosen
    t_contains "$(_row 'Jellyfin   ')" "port 11104"
    t_contains "$(_row 'User name')" "media-admin"
    t_contains "$(_highlighted)" "Password"
    # The place of the typing is marked in the highlighted field only
    t_contains "$(_drawing_raw | grep -a "$G_PTR")" $'\033[7m \033[27m'
    t_eq 1 "$(_drawing_raw | grep -ac $'\033\\[7m')" "marks of the typing"
    t_contains "$out" "Jellyfin $BOX_PASSWORD"
    t_contains "$out" "$BOX_NO_PASSWORD"
    t_eq 2 "$(_boxes)" "boxes"
    t_eq "NOTICE,DANGER" "$(grep -aoE 'NOTICE|DANGER|INFO' <<< "$out" | paste -sd,)" "the boxes, from the top"
    t_boxes_stand_alone "$out"
    # A blank row above the fields
    t_contains "$out" "port 11104"$'\n\n'
    # The name that was offered is kept with the rest only
    t_eq "" "$MEDIA_USER"
    _screen $'\n'
    t_eq "jellyfin|1|1|media-admin|" "$(_screen_kept)"
}

test_screen_a_single_emby_asks_for_its_password() {
    fake_media emby 8096 active enabled
    _screen "$K_TAB"
    _expect_mark Emby chosen
    t_contains "$(_row 'User name' 1)" "$(whoami)"
    t_contains "$(_highlighted 1)" "Password"
    t_contains "$(_drawing)" "Emby $BOX_PASSWORD"
    t_contains "$(_drawing)" "$BOX_NO_PASSWORD"
    # With a name and a password the second box is gone
    MEDIA_PASSWORD=secret
    _screen ""
    t_contains "$(_highlighted)" "Emby"
    t_eq 1 "$(_boxes)" "boxes"
    t_contains "$(_drawing)" "Emby $BOX_PASSWORD"
}

test_screen_space_switches_the_chosen_server_off() {
    fake_media plex 9030 active enabled
    fake_media jellyfin 11104 active enabled
    _plex_preferences "PlexOnlineToken=\"$PLEX_TOKEN\""
    _screen $' \n'
    t_eq 0 "$?"
    t_eq "none|1" "$MEDIA_CHOICE|$MEDIA_CHOICE_BY_USER"
    local out
    out="$(_drawing)"
    _expect_mark Plex "not chosen"
    _expect_mark Jellyfin "not chosen"
    t_contains "$out" "DANGER"
    t_contains "$out" "$BOX_NONE_CHOSEN"
    t_eq 1 "$(_boxes)" "boxes"
    [[ "$out" != *"None"* ]] || _t_die "there is no row None"
    t_contains "$(_highlighted)" "Plex"
    # What the user switched off stays off when the screen opens again, and Space chooses it again
    _screen ""
    _expect_mark Plex "not chosen"
    t_contains "$(_drawing)" "$BOX_NONE_CHOSEN"
    _screen $' \n'
    t_eq "plex|1" "$MEDIA_CHOICE|$MEDIA_CHOICE_BY_USER"
    t_contains "$(_drawing)" "$BOX_PLEX"
}

test_screen_space_on_another_server_chooses_it() {
    _three_servers
    _screen "$K_DOWN "$'\n'
    t_eq 0 "$?"
    t_eq "jellyfin" "$MEDIA_CHOICE"
    _expect_mark Plex "not chosen"
    _expect_mark Jellyfin chosen
    _expect_mark Emby "not chosen"
    t_contains "$(_highlighted)" "Jellyfin"
    t_contains "$(_drawing)" "User name"
    t_contains "$(_drawing)" "Password"
    _screen_forget
    _screen "$K_DOWN$K_DOWN "$'\n'
    t_eq "emby" "$MEDIA_CHOICE"
    _expect_mark Emby chosen
    # From one to the other, and back to Plex, which needs no fields
    _screen_forget
    _screen "$K_DOWN $K_DOWN $K_UP$K_UP "$'\n'
    t_eq "plex" "$MEDIA_CHOICE"
    _expect_mark Plex chosen
    _expect_mark Emby "not chosen"
    [[ "$(_drawing)" != *"Password"* ]] || _t_die "Plex needs no password"
}

test_screen_a_stopped_server_cannot_be_reached_or_chosen() {
    fake_media plex 9030 inactive disabled
    fake_media jellyfin 11104 active enabled
    fake_media emby 8096 active enabled
    MEDIA_PASSWORD=secret
    _screen ""
    local row
    row="$(_row 'Plex   ')"
    t_contains "$row" "installed, not running: start it in the panel"
    _expect_mark Plex "not chosen"
    _expect_mark Jellyfin chosen
    t_contains "$(_highlighted)" "Jellyfin"
    # Drawn muted: in no other colour
    t_eq "$C_MUTED" "$(_drawing_raw | grep -a 'Plex   ' | grep -ao $'\033\\[[0-9;]*m' | grep -avxF "$C_RESET" | sort -u)"
    # The highlight is on the first row that can be chosen, and goes no further up
    _screen "$K_UP$K_UP"
    t_eq 1 "$(_drawings)" "drawings"
    _screen "$K_UP$K_UP "$'\n'
    t_eq "none" "$MEDIA_CHOICE" "Space switched Jellyfin off: the highlight never left it"
    # Tab goes round over the rows that can be chosen
    _screen_forget
    MEDIA_PASSWORD=secret
    _screen "$K_TAB$K_TAB$K_TAB$K_TAB"
    t_contains "$(_highlighted 2)" "Emby"
    t_contains "$(_highlighted 3)" "User name"
    t_contains "$(_highlighted 4)" "Password"
    t_contains "$(_highlighted 5)" "Jellyfin"
}

# The password with all that a shell, a format or a terminal could take for something else
_screen_takes_a_password_as_typed() {
    local secret="p@ss \"w\" \\ \$HOME $FIELD_E" part n dots=""
    fake_media jellyfin 11104 active enabled
    _screen "$secret$K_TAB$K_SHOW$K_SHOW"$'\n'
    t_eq 0 "$?"
    t_eq "$secret" "$MEDIA_PASSWORD"
    t_eq 4 "$(_drawings)" "drawings"
    # Hidden: as it opens, after the typing, and after the second Ctrl-R
    for part in 'p@ss' '"w"' "\$HOME" "$FIELD_E"; do
        for n in 1 2 4; do
            [[ "$(_drawing_raw "$n")" != *"$part"* ]] || _t_die "drawing $n shows [$part] of the password"
        done
    done
    for ((n = 0; n < 18; n++)); do
        dots+="$G_DOT"
    done
    t_contains "$(_row 'Password   ' 2)" "Password   $dots"
    t_contains "$(_row 'Password   ' 4)" "Password   $dots"
    t_contains "$(_drawing 2)" " ^R  Show"
    # Shown by Ctrl-R
    t_contains "$(_row 'Password   ' 3)" "Password   $secret"
    t_contains "$(_drawing 3)" " ^R  Hide"
    # With a password there is no second box
    t_eq "2 1" "$(_boxes 1) $(_boxes 2)" "boxes before and after the typing"
}
test_screen_takes_a_password_as_typed() {
    local LC_ALL=C.UTF-8
    _expect_locale 1
    _screen_takes_a_password_as_typed
}
test_screen_takes_a_password_as_typed_in_the_c_locale() {
    local LC_ALL=C
    _expect_locale 2
    _screen_takes_a_password_as_typed
}

test_screen_shows_the_password_from_anywhere_and_hides_it_again() {
    fake_media jellyfin 11104 active enabled
    MEDIA_PASSWORD="s3cret"
    # The highlight is on the server's row
    _screen "$K_SHOW"
    t_contains "$(_highlighted)" "Jellyfin"
    [[ "$(_drawing_raw 1)" != *"s3cret"* ]] || _t_die "the password is shown as the screen opens"
    t_contains "$(_row 'Password   ')" "s3cret"
    # A screen that is opened again hides it again
    _screen ""
    [[ "$(< "$HOME/out")" != *"s3cret"* ]] || _t_die "the password is shown as the screen opens again"
    # So does choosing the server again
    _screen "$K_SHOW  "
    t_eq 4 "$(_drawings)" "drawings"
    t_contains "$(_drawing 2)" "s3cret"
    [[ "$(_drawing_raw 3)$(_drawing_raw 4)" != *"s3cret"* ]] || _t_die "the password is still shown"
    # Where no field is drawn the key does nothing
    rm "$HOME/.install/.jellyfin.lock"
    fake_media plex 9030 active enabled
    _screen "$K_SHOW$K_SHOW"
    t_eq 1 "$(_drawings)" "drawings without a field"
}

test_screen_pasted_text_ending_in_a_newline_is_kept_up_to_it() {
    fake_media jellyfin 11104 active enabled
    _jellyfin_users media-admin
    _screen $'s3cret word\nmore'
    t_eq 0 "$?"
    t_eq "jellyfin|1|1|media-admin|s3cret word" "$(_screen_kept)"
    t_eq 1 "$(_drawings)" "text that came at once is not drawn key by key"
}

test_screen_draws_pasted_text_once() {
    fake_media jellyfin 11104 active enabled
    # All of it waits: drawn when the key that moves the highlight comes
    _screen "pasted text$K_TAB"
    t_eq 2 "$(_drawings)" "drawings"
    t_contains "$(_row 'Password   ')" "Password   $(_field_shown "pasted text" 40 1)"
    # A key that moves the highlight in the middle of it still does so
    _screen_forget
    _jellyfin_users media-admin
    _screen "pw1$K_TAB${K_TAB}X${K_TAB}2"$'\n'
    t_eq "media-adminX|pw12" "$MEDIA_USER|$MEDIA_PASSWORD"
}

test_screen_draws_each_key_that_was_typed() {
    fake_media jellyfin 11104 active enabled
    # Nothing ever waits, as when keys are typed one after the other
    # shellcheck disable=SC2329 # called by seerr.sh
    read() {
        [[ " $* " != *" -t 0 "* ]] || return 1
        # shellcheck disable=SC2162 # as the caller asked for it
        builtin read "$@"
    }
    _screen $'abc\n'
    t_eq 0 "$?"
    t_eq "abc" "$MEDIA_PASSWORD"
    t_eq 4 "$(_drawings)" "drawings"
    t_contains "$(_row 'Password   ' 3)" "Password   $G_DOT$G_DOT "
    t_contains "$(_row 'Password   ' 4)" "Password   $G_DOT$G_DOT$G_DOT "
}

test_screen_tab_goes_through_the_fields_and_round() {
    fake_media jellyfin 11104 active enabled
    _jellyfin_users media-admin
    _screen "$K_TAB$K_TAB$K_TAB$K_TAB"
    t_contains "$(_highlighted 1)" "Password"
    t_contains "$(_highlighted 2)" "Jellyfin"
    t_contains "$(_highlighted 3)" "User name"
    t_contains "$(_highlighted 4)" "Password"
    t_contains "$(_highlighted 5)" "Jellyfin"
    t_eq "1 1 1" "$(_drawing 1 | grep -ac "$G_PTR") $(_drawing 3 | grep -ac "$G_PTR") $(_drawing 5 | grep -ac "$G_PTR")" "one highlight"
}

test_screen_the_highlight_stops_at_both_ends() {
    fake_media jellyfin 11104 active enabled
    local keys="" n
    _screen "$K_DOWN$K_DOWN$K_DOWN"
    t_eq 1 "$(_drawings)" "the password is the last stop"
    t_contains "$(_highlighted)" "Password"
    _screen "$K_UP"
    t_contains "$(_highlighted)" "User name"
    # The arrow keys a mouse wheel sends by the hundred run it to one end, where it stays
    for ((n = 0; n < 200; n++)); do
        keys+="$K_UP"
    done
    _screen "$keys"
    t_eq 3 "$(_drawings)" "drawings"
    t_contains "$(_highlighted)" "Jellyfin"
    _screen "$keys$K_DOWN$K_DOWN$K_DOWN$K_DOWN"
    t_eq 5 "$(_drawings)" "drawings"
    t_contains "$(_highlighted)" "Password"
}

test_screen_backspace_and_ctrl_u_in_each_field() {
    fake_media jellyfin 11104 active enabled
    _jellyfin_users media-admin
    _screen "abc$K_BACK"$'\n'
    t_eq "media-admin|ab" "$MEDIA_USER|$MEDIA_PASSWORD" "Backspace in the password"
    _screen_forget
    _screen "abc${K_CLEAR}x"$'\n'
    t_eq "media-admin|x" "$MEDIA_USER|$MEDIA_PASSWORD" "Ctrl-U in the password"
    _screen_forget
    _screen "$K_UP$K_BACK${K_BACK}X"$'\n'
    t_eq "media-admX|" "$MEDIA_USER|$MEDIA_PASSWORD" "Backspace in the name"
    _screen_forget
    _screen "$K_UP${K_CLEAR}me${K_TAB}pw"$'\n'
    t_eq "me|pw" "$MEDIA_USER|$MEDIA_PASSWORD" "Ctrl-U in the name"
    # A name that was emptied stays empty, and the box says what is missing
    _screen_forget
    MEDIA_PASSWORD=secret
    _screen "$K_DOWN$K_CLEAR$K_TAB"
    t_contains "$(_highlighted)" "Password"
    t_eq "Username" "$(_row 'User name' | tr -d ' ')" "the row of the name"
    t_contains "$(_drawing)" "$BOX_NO_PASSWORD"
    t_eq "1 2" "$(_boxes 1) $(_boxes)" "boxes before and after"
    _screen "$K_DOWN$K_CLEAR"$'\n'
    t_eq "|secret" "$MEDIA_USER|$MEDIA_PASSWORD"
    # The keys of the bar
    t_contains "$(_drawing)" " ^U  Clear"
}

test_screen_offers_the_name_when_a_server_becomes_the_chosen_one() {
    fake_media jellyfin 11104 active enabled
    fake_media emby 8096 active enabled
    _jellyfin_users media-admin
    # A name that is there is not replaced
    _screen "$K_UP$K_UP "$'\n'
    t_eq "emby|media-admin" "$MEDIA_CHOICE|$MEDIA_USER"
    # An empty one is filled again: Jellyfin's name is emptied, then Emby is chosen
    _screen_forget
    MEDIA_PASSWORD=secret
    _screen "$K_DOWN$K_DOWN$K_CLEAR$K_UP "$'\n'
    t_eq "emby|$(whoami)" "$MEDIA_CHOICE|$MEDIA_USER"
    # A name the user kept is not replaced when the screen opens again
    MEDIA_USER="someone"
    _screen $'\n'
    t_eq "emby|someone" "$MEDIA_CHOICE|$MEDIA_USER"
}

test_screen_esc_and_closed_input_leave_everything_as_it_was() {
    fake_media plex 9030 active enabled
    fake_media jellyfin 11104 active enabled
    MEDIA_HAS_EXISTING=1 MEDIA_USER="before" MEDIA_PASSWORD="old"
    # The tick taken away, Jellyfin chosen, a letter added to the name and one to the password
    local keys="$K_UP $K_DOWN$K_DOWN ${K_DOWN}X${K_DOWN}Y"
    _screen "$keys$K_ESC"
    t_eq 1 "$?" "Esc"
    t_eq "plex|0|1|before|old" "$(_screen_kept)" "after Esc"
    t_contains "$(_row 'Use the existing setup')" "[ ]"
    _expect_mark Jellyfin chosen
    _screen "$keys"
    t_eq 1 "$?" "the input ended"
    t_eq "plex|0|1|before|old" "$(_screen_kept)" "after the input ended"
    # Enter keeps all four, and the choice is the user's from then on
    _screen "$keys"$'\n'
    t_eq 0 "$?" "Enter"
    t_eq "jellyfin|1|0|beforeX|oldY" "$(_screen_kept)" "after Enter"
    # What was kept is what the screen opens with
    _screen "$K_ESC"
    t_contains "$(_row 'Use the existing setup')" "[ ]"
    _expect_mark Jellyfin chosen
    t_contains "$(_row 'User name')" "beforeX"
    t_contains "$(_highlighted)" "Jellyfin"
    t_eq "jellyfin|1|0|beforeX|oldY" "$(_screen_kept)"
}

test_screen_enter_where_nothing_can_be_chosen_makes_no_choice_the_users() {
    # No server at all: "none" is not what the user chose, so a server found later is still chosen
    _screen $'\n'
    t_eq 0 "$?"
    t_eq "none|0" "$MEDIA_CHOICE|$MEDIA_CHOICE_BY_USER"
    fake_media plex 9030 active enabled
    _media_detect
    t_eq "plex" "$MEDIA_CHOICE"
    # A choice of the user's stays one
    MEDIA_CHOICE=none MEDIA_CHOICE_BY_USER=1
    fake_media plex 9030 inactive disabled
    _screen $'\n'
    t_eq "none|1" "$MEDIA_CHOICE|$MEDIA_CHOICE_BY_USER"
}

test_screen_the_existing_setup_has_a_row_only_where_there_is_one() {
    fake_media plex 9030 active enabled
    _screen ""
    [[ "$(_drawing)" != *"existing setup"* ]] || _t_die "a row without existing data"
    MEDIA_HAS_EXISTING=1 MEDIA_EXISTING_SET_UP=1
    _screen ""
    local row out
    row="$(_row 'Use the existing setup')"
    t_contains "$row" "[x] Use the existing setup  ~/seerr/config: Seerr is set up there"
    # Listed first, with the highlight on the server that is chosen
    out="$(_drawing)"
    [[ "${out%%Use the existing setup*}" != *"Plex   "* ]] || _t_die "Plex is listed above the existing setup"
    t_contains "$(_highlighted)" "Plex"
    MEDIA_EXISTING_SET_UP=0
    _screen "$K_UP"
    t_contains "$(_row 'Use the existing setup')" "[x] Use the existing setup  ~/seerr/config: its setup was never finished"
    t_contains "$(_highlighted)" "Use the existing setup"
    # Space takes the tick away and gives it back
    _screen "$K_UP "
    t_contains "$(_row 'Use the existing setup')" "[ ] Use the existing setup  ~/seerr/config: its setup was never finished"
    _screen "$K_UP "$'\n'
    t_eq "plex|1|0" "$MEDIA_CHOICE|$MEDIA_CHOICE_BY_USER|$MEDIA_USE_EXISTING"
    _screen "$K_ESC"
    t_contains "$(_row 'Use the existing setup')" "[ ]"
    _screen "$K_UP "$'\n'
    t_eq "plex|1|1" "$MEDIA_CHOICE|$MEDIA_CHOICE_BY_USER|$MEDIA_USE_EXISTING"
}

test_screen_an_existing_setup_that_is_kept_settles_it() {
    fake_media plex 9030 active enabled
    fake_media jellyfin 11104 active enabled
    _plex_preferences "PlexOnlineToken=\"$PLEX_TOKEN\""
    MEDIA_HAS_EXISTING=1 MEDIA_EXISTING_SET_UP=1 MEDIA_SEERR_SET_UP=1
    MEDIA_CHOICE=jellyfin MEDIA_CHOICE_BY_USER=1
    _screen ""
    local out
    out="$(_drawing)"
    t_contains "$out" "INFO"
    t_contains "$out" "$BOX_SETTLED"
    t_eq 1 "$(_boxes)" "boxes"
    [[ "$out" != *"User name"* && "$out" != *"Password"* ]] || _t_die "fields while nothing is asked: [$out]"
    t_contains "$(_highlighted)" "Use the existing setup"
    # The servers are muted, and no key reaches or chooses one
    t_eq "$C_MUTED" "$(_drawing_raw | grep -a 'Plex   ' | grep -ao $'\033\\[[0-9;]*m' | grep -avxF "$C_RESET" | sort -u)"
    t_eq "$C_MUTED" "$(_drawing_raw | grep -a 'Jellyfin   ' | grep -ao $'\033\\[[0-9;]*m' | grep -avxF "$C_RESET" | sort -u)"
    _screen "$K_DOWN$K_TAB$K_UP$K_SHOW"$'\n'
    t_eq 0 "$?"
    t_eq 1 "$(_drawings)" "drawings"
    t_eq "jellyfin|1|1||" "$(_screen_kept)"
    # Without the tick the servers can be chosen again, at once
    _screen " $K_DOWN "$'\n'
    t_eq "plex|1|0" "$MEDIA_CHOICE|$MEDIA_CHOICE_BY_USER|$MEDIA_USE_EXISTING"
    [[ "$(_drawing 2)" != *"$BOX_SETTLED"* ]] || _t_die "still settled without the tick"
    t_contains "$(_drawing 2)" "Jellyfin $BOX_PASSWORD"
    t_contains "$(_drawing 2)" "Password"
    t_contains "$(_drawing)" "$BOX_PLEX"
    # And with the tick back it is settled again
    _screen "$K_UP "
    t_contains "$(_drawing 1)" "$BOX_PLEX"
    t_contains "$(_drawing)" "$BOX_SETTLED"
    t_eq 1 "$(_boxes)" "boxes"
}

test_screen_an_existing_setup_that_was_never_finished_settles_nothing() {
    fake_media jellyfin 11104 active enabled
    MEDIA_HAS_EXISTING=1 MEDIA_EXISTING_SET_UP=0 MEDIA_SEERR_SET_UP=0
    _screen "pw"$'\n'
    t_eq "jellyfin|1|1|pw" "$MEDIA_CHOICE|$MEDIA_CHOICE_BY_USER|$MEDIA_USE_EXISTING|$MEDIA_PASSWORD"
    t_contains "$(_drawing)" "Jellyfin $BOX_PASSWORD"
    t_contains "$(_row 'Use the existing setup')" "[x]"
}

test_screen_a_seerr_that_is_set_up_settles_it() {
    fake_media plex 9030 active enabled
    fake_media jellyfin 11104 active enabled
    MEDIA_SEERR_SET_UP=1
    _screen " $K_DOWN $K_TAB $K_SHOW"$'\n'
    t_eq 0 "$?"
    t_eq 1 "$(_drawings)" "drawings"
    t_eq "plex|0|1||" "$(_screen_kept)" "Space changed nothing, and nothing was there to choose"
    local out
    out="$(_drawing)"
    t_contains "$out" "INFO"
    t_contains "$out" "$BOX_SETTLED"
    t_eq 1 "$(_boxes)" "boxes"
    [[ "$out" != *"$G_PTR"* ]] || _t_die "a highlight where nothing can be chosen: [$out]"
    [[ "$out" != *"existing setup"* ]] || _t_die "a row without existing data"
    t_contains "$(_row 'Plex   ')" "port 9030"
    _expect_mark Plex chosen
    # Nor fields for a Jellyfin that would need them
    rm "$HOME/.install/.plex.lock"
    _screen ""
    _expect_mark Jellyfin chosen
    [[ "$(_drawing)" != *"User name"* && "$(_drawing)" != *"Password"* ]] || _t_die "fields while nothing is asked"
    t_eq 1 "$(_boxes)" "boxes"
    # Not for a Seerr that is not set up, nor for one that could not be asked
    MEDIA_SEERR_SET_UP=0
    _screen ""
    [[ "$(_drawing)" != *"$BOX_SETTLED"* ]] || _t_die "settled for a Seerr that is not set up"
    MEDIA_SEERR_SET_UP=unknown
    _screen ""
    [[ "$(_drawing)" != *"$BOX_SETTLED"* ]] || _t_die "settled for a Seerr that could not be asked"
    t_contains "$(_drawing)" "Password"
}

test_screen_without_any_media_server() {
    _screen "x $K_DOWN$K_TAB$K_SHOW"$'\n'
    t_eq 0 "$?"
    t_eq 1 "$(_drawings)" "drawings"
    local out
    out="$(_drawing)"
    t_contains "$out" "DANGER"
    t_contains "$out" "$BOX_NO_SERVER"
    t_eq 1 "$(_boxes)" "boxes"
    [[ "$out" != *"$G_PTR"* && "$out" != *"SIGN IN WITH"* ]] || _t_die "rows where there is nothing to choose: [$out]"
    t_contains "$out" " Enter  Keep"
    t_contains "$out" " Esc  Cancel"
    [[ "$out" != *"Space"* && "$out" != *"Move"* && "$out" != *"^R"* ]] || _t_die "keys that do nothing are named: [$out]"
    t_boxes_stand_alone "$out"
    _screen "$K_ESC"
    t_eq 1 "$?" "Esc"
    # With existing data there is its row, and the same box
    MEDIA_HAS_EXISTING=1
    _screen ""
    t_contains "$(_highlighted)" "Use the existing setup"
    t_contains "$(_drawing)" "$BOX_NO_SERVER"
    t_contains "$(_drawing)" "SIGN IN WITH"
}

test_screen_with_servers_that_do_not_run() {
    fake_media plex 9030 inactive disabled
    fake_media emby 8096 inactive disabled
    _screen " $K_DOWN $K_TAB "$'\n'
    t_eq 0 "$?"
    t_eq 1 "$(_drawings)" "drawings"
    t_eq "none|0" "$MEDIA_CHOICE|$MEDIA_CHOICE_BY_USER"
    local out
    out="$(_drawing)"
    t_contains "$(_row 'Plex   ')" "installed, not running: start it in the panel"
    t_contains "$(_row 'Emby   ')" "installed, not running: start it in the panel"
    t_contains "$out" "DANGER"
    t_contains "$out" "$BOX_NONE_RUNNING"
    t_eq 1 "$(_boxes)" "boxes"
    [[ "$out" != *"$G_PTR"* && "$out" != *"$G_DOT"* ]] || _t_die "a row is highlighted or chosen: [$out]"
}

test_screen_plex_without_its_token() {
    fake_media plex 9030 active enabled
    _screen ""
    local out
    out="$(_drawing)"
    _expect_mark Plex chosen
    t_contains "$out" "DANGER"
    t_contains "$out" "$BOX_NO_TOKEN"
    t_eq 1 "$(_boxes)" "boxes"
    [[ "$out" != *"INFO"* ]] || _t_die "the box of a Plex that signs in: [$out]"
    _plex_preferences 'PlexOnlineToken=""'
    _screen ""
    t_contains "$(_drawing)" "$BOX_NO_TOKEN"
}

test_screen_asks_the_host_each_time_it_opens() {
    fake_media plex 9030 active enabled
    _screen ""
    t_eq 1 "$(grep -c '^sudo -n box status plex$' "$HOME/.fake/calls")" "times box was asked"
    t_contains "$(_row 'Plex   ')" "port 9030"
    fake_media plex 15277 active enabled
    fake_media jellyfin 11104 active enabled
    _screen ""
    t_eq 2 "$(grep -c '^sudo -n box status plex$' "$HOME/.fake/calls")" "times box was asked"
    t_contains "$(_row 'Plex   ')" "port 15277"
    t_contains "$(_row 'Jellyfin   ')" "port 11104"
    # A lock file without a port in it
    : > "$HOME/.install/.plex.lock"
    _screen ""
    t_contains "$(_row 'Plex   ')" "port not known"
}

test_screen_is_drawn_over_its_last_drawing() {
    fake_media plex 9030 active enabled
    fake_media jellyfin 11104 active enabled
    _screen "$K_DOWN "$'\n'
    t_eq 3 "$(_drawings)" "drawings"
    local out n raw
    out="$(< "$HOME/out")"
    # On the alternate screen, which it leaves again
    [[ "$out" == $'\033[?1049h\033[2J\033[H'* ]] || _t_die "the screen is not entered first"
    [[ "$out" == *$'\033[K\033[J\033[?7h\033[2J\033[H\033[?1049l' ]] || _t_die "the screen is not left last"
    t_eq 0 "$ALT_SCREEN"
    for n in 1 2 3; do
        raw="$(_drawing_raw "$n")"
        raw="${raw#$'\033[?1049h\033[2J\033[H'}"
        # From the top, every row erased behind what it shows, the key bar without a newline
        [[ "$raw" == $'\033[H'* ]] || _t_die "drawing $n does not start at the top"
        [[ "$raw" != *$'\033[2J'* ]] || _t_die "drawing $n erases the screen"
        t_eq "" "$(sed '$d' <<< "$raw" | grep -av $'\033\\[K$')" "rows of drawing $n that are not erased to their end"
        [[ "${raw##*$'\n'}" == *"Cancel"*$'\033[K' ]] || _t_die "the key bar is not the last row of drawing $n"
    done
    # The keys of the bar, with those of the fields only while there are fields
    t_contains "$(_drawing 1)" " $G_UD  Move"
    t_contains "$(_drawing 1)" " Space  Choose"
    t_contains "$(_drawing 1)" " Enter  Keep"
    t_contains "$(_drawing 1)" " Esc  Cancel"
    [[ "$(_drawing 1)" != *"^R"* && "$(_drawing 1)" != *"^U"* ]] || _t_die "the keys of the fields without fields"
    t_contains "$(_drawing 3)" " ^R  Show"
    t_contains "$(_drawing 3)" " ^U  Clear"
}

test_screen_fits_24_rows_of_80_columns_in_every_state() {
    _at_a_terminal
    _three_servers
    # Plex without its token, and with it
    _screen ""
    _expect_size 15 "3"
    _plex_preferences "PlexOnlineToken=\"$PLEX_TOKEN\""
    _screen ""
    _expect_size 14 "2"
    t_contains "$(_drawing_raw)" "$C_ROW_BG"
    # None chosen
    _screen " "
    _expect_size 14 "2"
    # Jellyfin and Emby, without a password and with one
    _screen "$K_DOWN "
    t_contains "$(_drawing)" "Jellyfin will be used"
    _expect_size 23 "3 2"
    _screen "$K_DOWN$K_DOWN "
    t_contains "$(_drawing)" "Emby will be used"
    _expect_size 23 "3 2"
    MEDIA_PASSWORD=secret
    _screen "$K_DOWN "
    _expect_size 18 "3"
    _screen "$K_DOWN$K_DOWN "
    _expect_size 18 "3"
    # A name and a password longer than their fields, hidden and shown
    MEDIA_USER="$(printf '%0100d' 7)" MEDIA_PASSWORD="$(printf '%0100d' 8)"
    _screen "$K_DOWN $K_DOWN$K_DOWN"
    _expect_size 18 "3"
    _screen "$K_DOWN $K_DOWN$K_DOWN$K_DOWN$K_SHOW"
    _expect_size 18 "3"
    t_contains "$(_row 'Password   ')" "Password   $(printf '%040d' 8) "
    _screen_forget
    # Seerr is set up
    MEDIA_SEERR_SET_UP=1
    _screen ""
    _expect_size 14 "2"
    MEDIA_SEERR_SET_UP=0
    # No server runs
    fake_media plex 9030 inactive disabled
    fake_media jellyfin 11229 inactive disabled
    fake_media emby 8096 inactive disabled
    _screen ""
    t_contains "$(_drawing)" "No media server is running"
    _expect_size 14 "2"
    # No server at all
    rm "$HOME/.install/.plex.lock" "$HOME/.install/.jellyfin.lock" "$HOME/.install/.emby.lock"
    _screen ""
    t_contains "$(_drawing)" "No media server was found"
    _expect_size 10 "3"
}

test_screen_fits_24_rows_of_80_columns_at_its_largest() {
    _at_a_terminal
    # An existing setup, three servers of which one does not run, both fields and two boxes
    fake_media plex 9030 inactive disabled
    fake_media jellyfin 11229 active enabled
    fake_media emby 8096 active enabled
    MEDIA_HAS_EXISTING=1 MEDIA_EXISTING_SET_UP=0 MEDIA_SEERR_SET_UP=0
    _screen ""
    t_contains "$(_highlighted)" "Password"
    _expect_size 24 "3 2"
    local out
    out="$(_drawing)"
    t_contains "$out" "its setup was never finished"
    t_contains "$out" "installed, not running: start it in the panel"
    t_contains "$out" "NOTICE"
    t_contains "$out" "DANGER"
    # With the highlight on its widest row, and with the password shown
    _screen "$K_UP$K_UP$K_UP$K_UP"
    t_contains "$(_highlighted)" "Use the existing setup"
    _expect_size 24 "3 2"
    _screen "$K_UP${K_CLEAR}$K_SHOW"
    _expect_size 24 "3 2"
    # The same with a password that was refused, which the box of the missing password says
    MEDIA_USER=someone MEDIA_PASSWORD_REFUSED=jellyfin
    _screen ""
    t_contains "$(_unfolded)" "Jellyfin $BOX_REFUSED"
    _expect_size 24 "3 2"
    MEDIA_PASSWORD_REFUSED=""
    # The same with all three running and Emby chosen, and with a setup that was finished, set aside:
    # what is said of that has no rows left for a box of its own, so one box says all three things
    fake_media plex 9030 active enabled
    MEDIA_EXISTING_SET_UP=1 MEDIA_SEERR_SET_UP=1 MEDIA_USE_EXISTING=0
    _screen "$K_DOWN$K_DOWN "
    t_contains "$(_drawing)" "Emby will be used"
    t_contains "$(_unfolded)" "Emby $BOX_PASSWORD $BOX_NO_PASSWORD $BOX_SET_ASIDE"
    _expect_size 24 "8"
    MEDIA_PASSWORD_REFUSED=emby
    _screen "$K_DOWN$K_DOWN "
    t_contains "$(_unfolded)" "Emby $BOX_PASSWORD Emby $BOX_REFUSED $BOX_SET_ASIDE"
    _expect_size 24 "8"
}

# While "Use the existing setup" is not ticked the screen says what that means: which actions set the
# setup aside, and that the two actions about the Seerr in use are off the menu until then. It is a
# text of the box that the screen shows anyway, and takes the tick's word at once.
test_screen_says_which_actions_set_the_existing_setup_aside() {
    fake_media plex 9030 active enabled
    fake_media jellyfin 11104 active enabled
    _plex_preferences "PlexOnlineToken=\"$PLEX_TOKEN\""
    MEDIA_HAS_EXISTING=1 MEDIA_EXISTING_SET_UP=0 MEDIA_SEERR_SET_UP=0
    _screen ""
    [[ "$(_drawing)" != *"off the menu"* && "$(_drawing)" != *"replaces the existing setup"* ]] ||
        _t_die "said while the existing setup is used: [$(_drawing)]"
    # Up to the row of the existing setup, and Space takes the tick away
    _screen "$K_UP "
    t_contains "$(_drawing)" "$BOX_PLEX"
    t_contains "$(_drawing)" "$BOX_SET_ASIDE"
    t_contains "$(_drawing)" '"Install Seerr" or "Reinstall / Update" replaces the existing setup.'
    t_contains "$(_drawing)" 'Until one of them has run, "Configure Subpath Proxy" and "Auto-Configure Apps Now" are off the menu.'
    t_eq 1 "$(_boxes)" "boxes"
    t_eq 1 "$(_drawing | grep -ac 'INFO')" "the box of a Plex that signs in"
    # And gives it back
    _screen "$K_UP  "
    [[ "$(_drawing)" != *"off the menu"* ]] || _t_die "still said with the tick back: [$(_drawing)]"
    # A setup that was finished, and every other thing the screen can say under it
    MEDIA_EXISTING_SET_UP=1 MEDIA_SEERR_SET_UP=1 MEDIA_USE_EXISTING=0
    _screen ""
    t_contains "$(_drawing)" "$BOX_PLEX"
    t_contains "$(_drawing)" "$BOX_SET_ASIDE"
    rm -rf "$HOME/.plex"
    _screen ""
    t_contains "$(_drawing)" "$BOX_NO_TOKEN"
    t_contains "$(_drawing)" "$BOX_SET_ASIDE"
    t_eq 1 "$(_boxes)" "boxes"
    _screen " "
    t_contains "$(_drawing)" "$BOX_NONE_CHOSEN"
    t_contains "$(_drawing)" "$BOX_SET_ASIDE"
    t_eq 1 "$(_boxes)" "boxes"
    MEDIA_PASSWORD=secret
    _screen "$K_DOWN "
    t_contains "$(_drawing)" "Jellyfin $BOX_PASSWORD"
    t_contains "$(_drawing)" "$BOX_SET_ASIDE"
    t_eq 1 "$(_boxes)" "boxes"
    [[ "$(_drawing)" != *"$BOX_NO_PASSWORD"* ]] || _t_die "a password is said to be missing: [$(_drawing)]"
    fake_media plex 9030 inactive disabled
    fake_media jellyfin 11104 inactive disabled
    _screen ""
    t_contains "$(_drawing)" "$BOX_NONE_RUNNING"
    t_contains "$(_drawing)" "$BOX_SET_ASIDE"
    t_eq 1 "$(_boxes)" "boxes"
    rm "$HOME/.install/.plex.lock" "$HOME/.install/.jellyfin.lock"
    _screen ""
    t_contains "$(_drawing)" "$BOX_NO_SERVER"
    t_contains "$(_drawing)" "$BOX_SET_ASIDE"
    t_eq 1 "$(_boxes)" "boxes"
    # Without an existing setup there is nothing to set aside, whatever the tick was left as
    MEDIA_HAS_EXISTING=0
    _screen ""
    [[ "$(_drawing)" != *"off the menu"* ]] || _t_die "said without an existing setup: [$(_drawing)]"
}

test_screen_fits_24_rows_of_80_columns_while_the_existing_setup_is_set_aside() {
    _at_a_terminal
    _three_servers
    MEDIA_HAS_EXISTING=1 MEDIA_EXISTING_SET_UP=1 MEDIA_SEERR_SET_UP=1 MEDIA_USE_EXISTING=0
    # Plex without its token, and with it
    _screen ""
    t_contains "$(_unfolded)" "$BOX_NO_TOKEN $BOX_SET_ASIDE"
    _expect_size 19 "6"
    _plex_preferences "PlexOnlineToken=\"$PLEX_TOKEN\""
    _screen ""
    t_contains "$(_unfolded)" "$BOX_PLEX $BOX_SET_ASIDE"
    _expect_size 18 "5"
    # None chosen
    _screen " "
    t_contains "$(_unfolded)" "$BOX_NONE_CHOSEN $BOX_SET_ASIDE"
    _expect_size 18 "5"
    # Jellyfin without a password, which is the largest the screen gets, and with one
    _screen "$K_DOWN "
    t_contains "$(_unfolded)" "Jellyfin $BOX_PASSWORD $BOX_NO_PASSWORD $BOX_SET_ASIDE"
    _expect_size 24 "8"
    MEDIA_PASSWORD=secret
    _screen "$K_DOWN "
    t_contains "$(_unfolded)" "Jellyfin $BOX_PASSWORD $BOX_SET_ASIDE"
    _expect_size 22 "6"
    MEDIA_PASSWORD=""
    # No server runs, and no server at all
    fake_media plex 9030 inactive disabled
    fake_media jellyfin 11229 inactive disabled
    fake_media emby 8096 inactive disabled
    _screen ""
    t_contains "$(_unfolded)" "$BOX_NONE_RUNNING $BOX_SET_ASIDE"
    _expect_size 18 "5"
    rm "$HOME/.install/.plex.lock" "$HOME/.install/.jellyfin.lock" "$HOME/.install/.emby.lock"
    _screen ""
    t_contains "$(_unfolded)" "$BOX_NO_SERVER $BOX_SET_ASIDE"
    _expect_size 16 "6"
}

# A password that was refused stays refused until one is typed again and kept, or another server or
# none is chosen. Where it is missing the screen says that it was refused.
test_screen_a_password_that_is_typed_again_is_no_longer_refused() {
    fake_media jellyfin 11104 active enabled
    fake_media emby 8096 active enabled
    _t_refused() {
        MEDIA_CHOICE=jellyfin MEDIA_CHOICE_BY_USER=1 MEDIA_USER=someone MEDIA_PASSWORD="" MEDIA_PASSWORD_REFUSED=jellyfin
    }
    _t_refused
    _screen ""
    t_contains "$(_drawing)" "Jellyfin $BOX_REFUSED"
    [[ "$(_drawing)" != *"$BOX_NO_PASSWORD"* ]] || _t_die "the box of a password that was never typed: [$(_drawing)]"
    t_eq 2 "$(_boxes)" "boxes"
    t_contains "$(_highlighted)" "Password"
    t_eq "jellyfin" "$MEDIA_PASSWORD_REFUSED" "after input that ended"
    # Cancelled, and kept without a password: it has not been typed again
    _screen "new$K_ESC"
    t_eq "|jellyfin" "$MEDIA_PASSWORD|$MEDIA_PASSWORD_REFUSED" "after Esc"
    _screen $'\n'
    t_eq "|jellyfin" "$MEDIA_PASSWORD|$MEDIA_PASSWORD_REFUSED" "after Enter without a password"
    # While one is typed the box goes (Tab draws the screen again), and Enter keeps it
    _screen "new$K_TAB"
    [[ "$(_drawing)" != *"$BOX_REFUSED"* ]] || _t_die "still said to be refused while one is typed: [$(_drawing)]"
    t_eq 1 "$(_boxes)" "boxes"
    t_eq "|jellyfin" "$MEDIA_PASSWORD|$MEDIA_PASSWORD_REFUSED" "typed and not kept"
    _screen $'new\n'
    t_eq "new|" "$MEDIA_PASSWORD|$MEDIA_PASSWORD_REFUSED" "after a password was typed and kept"
    # Another server: up from the password over the name to Emby, Space, Enter
    _t_refused
    _screen "$K_UP$K_UP "$'\n'
    t_eq "emby||" "$MEDIA_CHOICE|$MEDIA_PASSWORD|$MEDIA_PASSWORD_REFUSED" "after another server was chosen"
    t_contains "$(_drawing)" "$BOX_NO_PASSWORD"
    # None: up to Jellyfin, Space, Enter
    _t_refused
    _screen "$K_UP$K_UP$K_UP "$'\n'
    t_eq "none|" "$MEDIA_CHOICE|$MEDIA_PASSWORD_REFUSED" "after the server was switched off"
    # A password that another server refused is not this one's
    _t_refused
    MEDIA_PASSWORD_REFUSED=emby
    _screen ""
    t_contains "$(_drawing)" "$BOX_NO_PASSWORD"
}

test_screen_writes_nothing_to_the_log_or_the_record() {
    fake_media jellyfin 11104 active enabled
    # shellcheck disable=SC2154 # set by seerr.sh
    printf 'before\n' > "$log"
    SCREEN_RECORD="$HOME/record"
    printf 'the record\n' > "$SCREEN_RECORD"
    # shellcheck disable=SC2034 # read by seerr.sh
    SCREEN_RECORDED=1
    _screen "s3cret-word$K_TAB$K_TAB"$'\n'
    t_eq 0 "$?"
    t_eq "s3cret-word" "$MEDIA_PASSWORD"
    t_eq "before" "$(< "$log")" "the log"
    t_eq "the record" "$(< "$SCREEN_RECORD")" "the record"
    # Nor is the password in any file, the drawing among them
    t_eq "" "$(grep -rl 's3cret' "$HOME" 2> /dev/null)" "files that hold the password"
    SCREEN_RECORD=""
}

test_screen_no_letter_is_a_command() {
    fake_media plex 9030 active enabled
    fake_media jellyfin 11104 active enabled
    _screen $'qjkQJKoam19\n'
    t_eq 0 "$?" "q does not leave the screen"
    t_eq 1 "$(_drawings)" "drawings"
    t_eq "plex" "$MEDIA_CHOICE"
    # In a field they are typed, and so is a space
    _screen_forget
    rm "$HOME/.install/.plex.lock"
    _screen $'q j k\n'
    t_eq 0 "$?"
    t_eq "jellyfin|q j k" "$MEDIA_CHOICE|$MEDIA_PASSWORD"
    # Keys that are no characters do nothing anywhere
    _screen_forget
    _screen $'\033[C\033[D\033[3~\033[5~\033OP\001\002a\n'
    t_eq "a" "$MEDIA_PASSWORD"
}

# Between two keys bash has the terminal echo what is typed, a password too: the screen keeps the
# echo off for as long as it is shown, and puts the terminal back as it was
test_screen_keeps_the_echo_off_while_it_is_shown() {
    fake_media jellyfin 11104 active enabled
    local keys
    # shellcheck disable=SC2329 # called by seerr.sh
    stty() {
        _t_record "stty $*"
        [[ "${1:-}" != "-g" ]] || echo "saved:modes"
    }
    # Not where the keys do not come from a terminal
    _screen $'pw\n'
    t_not_called '^stty'
    # shellcheck disable=SC2329 # called by seerr.sh
    _keys_from_terminal() { return 0; }
    # shellcheck disable=SC2329 # called by seerr.sh: what waits is what the test types
    _discard_typed() { :; }
    for keys in $'pw\n' "pw$K_ESC" "pw"; do
        : > "$HOME/.fake/calls"
        _screen "$keys"
        t_eq "stty -g,stty -echo -icanon min 1 time 0,stty saved:modes" \
            "$(grep '^stty' "$HOME/.fake/calls" | paste -sd,)" "after $(printf '%q' "$keys")"
    done
    # A terminal whose modes cannot be read is left alone
    # shellcheck disable=SC2329 # called by seerr.sh
    stty() {
        _t_record "stty $*"
        return 1
    }
    : > "$HOME/.fake/calls"
    _screen $'pw\n'
    t_eq "stty -g" "$(grep '^stty' "$HOME/.fake/calls" | paste -sd,)"
}

# --- The sign-in -------------------------------------------------------------

# Where the Seerr that fx_ours makes takes its requests
SEERR_API="http://10.0.0.5:12345/api/v1"

# The process of the Seerr that runs here
SEERR_PID=4242

# What every reply of Seerr's holds in these tests. A reply can hold a token or an API key, so
# nothing of one may be kept or shown but its "message".
T_REPLY_MARK="reply-SECRET"

# An installed Seerr that runs and is the program that listens on its port, and no subnet address:
# none is known, and the search for one finds none
_signin_seerr() {
    fx_ours standalone
    fake_unit seerr active enabled "$SEERR_PID"
    fake_listen 12345 node "$SEERR_PID" 10.0.0.5
    _detect
    # shellcheck disable=SC2329 # called by seerr.sh
    _resolve_subnet_ip() {
        _t_record "_resolve_subnet_ip"
        SUBNET_IP=""
    }
    SUBNET_IP=""
}

# Plex is ready and chosen, and its settings hold a token  $1 = the token
_signin_plex() {
    _signin_seerr
    fake_media plex 9030 active enabled
    _plex_preferences "PlexOnlineToken=\"${1:-plextoken0123456789a}\""
    _media_detect
    t_eq plex "$MEDIA_CHOICE" "the server chosen"
}

# Jellyfin or Emby is ready and chosen, with a name and a password, and is served under
# /<user>/<app>  $1 = jellyfin | emby  $2 = its port
_signin_jellyfin() {
    _signin_seerr
    fake_media "$1" "$2" active enabled
    _media_detect
    t_eq "$1" "$MEDIA_CHOICE" "the server chosen"
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_USER="someone" MEDIA_PASSWORD="pass-WORD-123"
    fake_http ":$2/System/Info/Public" 302 "http://127.0.0.1:$2/$(whoami)/$1/System/Info/Public"
}

# What a Seerr that is not set up answers to every request of a sign-in: two libraries, and "set
# up" once it was asked a second time
# $1 = plex | jellyfin, which Emby uses too  $2 = Seerr's number for the server
_seerr_answers() {
    local kind="$1" type="$2"
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
    fake_http_then 200 "{\"initialized\":true,\"mediaServerType\":$type}"
    fake_http "POST /api/v1/auth/$kind\$" 200 '{"id":1,"permissions":2,"userType":1,"displayName":"someone"}'
    fake_http 'POST /api/v1/settings/plex$' 200 '{"name":"Home","machineId":"abc123","ip":"127.0.0.1","port":9030,"useSsl":false,"libraries":[]}'
    fake_http "POST /api/v1/settings/$kind/library/sync\$" 200 \
        '[{"id":"1","name":"Movies","enabled":false,"type":"movie"},{"id":"2","name":"TV Shows","enabled":false,"type":"show"}]'
    fake_http "PUT /api/v1/settings/$kind/library/" 200 '{"id":"1","name":"Movies","enabled":true,"type":"movie"}'
    fake_http "POST /api/v1/settings/$kind/sync\$" 200 '{"running":true,"progress":0,"total":2,"libraries":[]}'
    fake_http 'POST /api/v1/settings/initialize$' 200 '{"initialized":true}'
    fake_http 'POST /api/v1/auth/logout$' 200 '{"status":"ok"}'
}

# Put the mark into every reply that Seerr is made to give: into a reply that is an object, and into
# each object of one that is a list. A reply that is neither has to hold the mark already, but for
# an empty one and an empty list.
_mark_replies() {
    local rule body marked
    for rule in "$HOME"/.fake/http/*; do
        [[ -f "$rule/match" && "$(< "$rule/match")" == *"/api/v1/"* ]] || continue
        while IFS= read -r body; do
            if marked="$(jq -c --arg mark "$T_REPLY_MARK" '
                if type == "object" then .marker = $mark
                elif type == "array" then map(if type == "object" then .marker = $mark else . end)
                else . end' "$body" 2> /dev/null)"; then
                printf '%s' "$marked" > "$body"
            fi
            [[ ! -s "$body" || "$(< "$body")" == "[]" || "$(< "$body")" == *"$T_REPLY_MARK"* ]] ||
                _t_die "a reply of Seerr's without the mark: [$(< "$body")]"
        done < <(find "$rule" -name body)
    done
}

# Run the sign-in and set RC. What it prints is kept in a file, where no secret may be either, and
# so is every command line that jq is given while it runs, with the names of the variables in its
# environment that can hold a secret: "jq:<names>:<its arguments>" in $HOME/.fake/env.
_signin() {
    RC=0
    _mark_replies
    # shellcheck disable=SC2154 # set by seerr.sh
    printf 'before\n' > "$log"
    # shellcheck disable=SC2329 # called by seerr.sh
    jq() {
        _t_record "jq $*"
        printf 'jq:%s:%s\n' "$(_t_secret_env)" "${*//$'\n'/ }" >> "$HOME/.fake/env"
        command jq "$@"
    }
    # The file begins empty, so no blank row is above what is printed first
    # shellcheck disable=SC2034 # read by seerr.sh
    GAP_OPEN=0
    _media_bootstrap > "$HOME/.fake/said" 2>&1 || RC=$?
    unset -f jq
}

# Print what the sign-in printed, as a terminal shows it
_said() {
    t_shown < "$HOME/.fake/said"
}

# Check the requests that Seerr was sent, in their order  $@ = "<method> <path below /api/v1>" each
_expect_sent() {
    local want=""
    (($# == 0)) || want="$(printf '%s\n' "$@")"
    t_eq "$want" "$(t_sent | sed "s|^\([A-Z]*\) $SEERR_API|\1 |")" "the requests"
}

# Check the body of one request: nothing at all, or JSON that says the same
# $1 = which request, from 1  $2 = the JSON, "" for an empty body
_expect_body() {
    if [[ -z "$2" ]]; then
        t_eq "" "$(t_sent_body "$1")" "the body of request $1"
        return 0
    fi
    t_eq "$(jq -cS . <<< "$2")" "$(t_sent_body "$1" | jq -cS .)" "the body of request $1"
}

# Check how the sign-in ended, and that it left nothing behind: no cookie jar, no reply of Seerr's
# $1 = its status  $2 = MEDIA_BOOTSTRAPPED  $3 = how many warning boxes
_expect_end() {
    t_eq "$1" "$RC" "status of _media_bootstrap, which printed [$(_said)]"
    t_eq "$2" "$MEDIA_BOOTSTRAPPED" "MEDIA_BOOTSTRAPPED"
    t_eq "$3" "$(_said | grep -c 'WARNING')" "warning boxes in [$(_said)]"
    t_boxes_stand_alone "$(< "$HOME/.fake/said")"
    t_eq "" "$(find "$HOME/.config/seerr" -name '.seerr-work.*' 2> /dev/null)" "work files left behind"
    t_eq "|" "$MEDIA_JAR|${HTTP_BODY-}" "the cookie jar and Seerr's last reply"
    _expect_nothing_leaked
}

# Check that a sign-in, however it ended, left no secret where another could read it and kept
# nothing of what Seerr answered. The log is as it was. curl was never given a secret in its
# environment, and jq only where it makes the body of a sign-in. No variable that holds a secret is
# exported afterwards. No reply of Seerr's is in a file, in a command line or in what was printed.
# The session, Plex's token and the password are in no file but the two that may hold one.
_expect_nothing_leaked() {
    local line
    # shellcheck disable=SC2154 # set by seerr.sh
    t_eq "before" "$(< "$log")" "the log"
    t_eq "" "$(grep '^curl:' "$HOME/.fake/env" 2> /dev/null)" "secrets in the environment of curl"
    while IFS= read -r line; do
        [[ "$line" =~ ^jq:JQ_TOKEN:-cn\ .*env\.JQ_TOKEN ]] ||
            [[ "$line" =~ ^jq:JQ_PASSWORD\ JQ_USER:-cn\ .*env\.JQ_PASSWORD ]] ||
            _t_die "jq was given a secret in its environment where it makes no body of a sign-in: [$line]"
    done < <(grep '^jq:[^:]' "$HOME/.fake/env" 2> /dev/null)
    t_eq "" "$(compgen -e | grep -E '^(JQ_|MEDIA_)' | paste -sd' ')" "exported variables that can hold a secret"
    t_eq "" "$(grep -rlF -- "$T_REPLY_MARK" "$HOME" 2> /dev/null | grep -v "^$HOME/.fake/http/")" \
        "files that hold something of a reply of Seerr's"
    _expect_no_secret "${T_TOKEN:-plextoken0123456789a}" ${MEDIA_PASSWORD:+"$MEDIA_PASSWORD"}
}

# Check that the sign-in failed: one warning box, which says what that leaves
_expect_failed() {
    _expect_end 1 0 1
    t_contains "$(_said)" "Seerr was not set up by this script, and the apps were not linked. The install is kept."
}

# Check that no secret is left: not in a recorded command line, not in the log, not in what was
# printed, and in no other file of the home folder. The fake's own copy of what curl read and Plex's
# settings are the two places that may hold one.  $@ = the secrets
_expect_no_secret() {
    local secret
    for secret in "$T_SESSION" "$@"; do
        t_eq "" "$(grep -rlF -- "$secret" "$HOME" 2> /dev/null | grep -v -e "^$HOME/.fake/sent/" -e '/Preferences\.xml$')" \
            "files that hold a secret"
    done
}

# --- Each server in full ---

test_signin_plex_in_full() {
    _signin_plex
    _seerr_answers plex 1
    _signin
    _expect_end 0 1 0
    _expect_sent "GET /settings/public" "POST /auth/plex" "POST /settings/plex" \
        "POST /settings/plex/library/sync" "PUT /settings/plex/library/1" "PUT /settings/plex/library/2" \
        "POST /settings/plex/sync" "POST /settings/initialize" "GET /settings/public" "POST /auth/logout"
    _expect_body 1 ""
    _expect_body 2 '{"authToken":"plextoken0123456789a"}'
    _expect_body 3 '{"ip":"127.0.0.1","port":9030,"useSsl":false}'
    _expect_body 4 ""
    _expect_body 5 '{"enabled":true}'
    _expect_body 6 '{"enabled":true}'
    _expect_body 7 '{"start":true}'
    _expect_body 8 ""
    _expect_body 9 ""
    _expect_body 10 ""
    t_contains "$(_said)" "Signing in to Seerr with Plex..."
    t_contains "$(_said)" "Seerr is set up with Plex: 2 libraries enabled"
    _expect_no_secret plextoken0123456789a
}

test_signin_jellyfin_in_full() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    # The host gave Jellyfin another port after it was found
    fake_media jellyfin 11229
    fake_http ":11229/System/Info/Public" 302 "http://127.0.0.1:11229/$(whoami)/jellyfin/System/Info/Public"
    _signin
    _expect_end 0 1 0
    _expect_sent "GET /settings/public" "POST /auth/jellyfin" \
        "POST /settings/jellyfin/library/sync" "PUT /settings/jellyfin/library/1" "PUT /settings/jellyfin/library/2" \
        "POST /settings/jellyfin/sync" "POST /settings/initialize" "GET /settings/public"
    _expect_body 2 "$(jq -n --arg base "/$(whoami)/jellyfin" '{username: "someone", password: "pass-WORD-123",
        hostname: "127.0.0.1", port: 11229, urlBase: $base, useSsl: false, serverType: 2, email: "someone"}')"
    _expect_body 3 ""
    _expect_body 4 '{"enabled":true}'
    _expect_body 6 '{"start":true}'
    _expect_body 7 ""
    _expect_body 8 ""
    t_not_called '^curl .*:11104/'
    t_contains "$(_said)" "Signing in to Seerr with Jellyfin..."
    t_contains "$(_said)" "Seerr is set up with Jellyfin: 2 libraries enabled"
    _expect_no_secret pass-WORD-123
}

test_signin_emby_in_full() {
    _signin_jellyfin emby 8096
    _seerr_answers jellyfin 3
    _signin
    _expect_end 0 1 0
    _expect_sent "GET /settings/public" "POST /auth/jellyfin" \
        "POST /settings/jellyfin/library/sync" "PUT /settings/jellyfin/library/1" "PUT /settings/jellyfin/library/2" \
        "POST /settings/jellyfin/sync" "POST /settings/initialize" "GET /settings/public"
    _expect_body 2 "$(jq -n --arg base "/$(whoami)/emby" '{username: "someone", password: "pass-WORD-123",
        hostname: "127.0.0.1", port: 8096, urlBase: $base, useSsl: false, serverType: 3, email: "someone"}')"
    t_contains "$(_said)" "Signing in to Seerr with Emby..."
    t_contains "$(_said)" "Seerr is set up with Emby: 2 libraries enabled"
    _expect_no_secret pass-WORD-123
}

# --- The address of Jellyfin or Emby for a browser ---

# Seerr has stored the server it was signed in to by the time it answers the sign-in, and the host's
# web server answers for a server at /<user>/<app>. Seerr takes the address it is then given.
# $1 = jellyfin | emby  $2 = the Id Seerr stored  $3 = the Id that is named at the public address
_signin_served_publicly() {
    local file="$HOME/.config/seerr/settings.json"
    # shellcheck disable=SC2016 # $id is a jq variable
    jq --arg id "$2" '.jellyfin = {ip: "127.0.0.1", externalHostname: "", serverId: $id}' "$file" > "$HOME/t" &&
        mv "$HOME/t" "$file"
    fake_http "https://host.test/$(whoami)/$1/System/Info/Public" 200 "{\"Id\":\"$3\"}"
    fake_http 'POST /api/v1/settings/jellyfin$' 200 '{"name":"home","ip":"127.0.0.1","apiKey":"MEDIAKEY"}'
}

test_signin_gives_seerr_the_address_of_jellyfin_for_a_browser() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    _signin_served_publicly jellyfin abc123 abc123
    _signin
    _expect_end 0 1 0
    _expect_sent "GET /settings/public" "POST /auth/jellyfin" "POST /settings/jellyfin" \
        "POST /settings/jellyfin/library/sync" "PUT /settings/jellyfin/library/1" "PUT /settings/jellyfin/library/2" \
        "POST /settings/jellyfin/sync" "POST /settings/initialize" "GET /settings/public"
    _expect_body 3 "{\"externalHostname\":\"https://host.test/$(whoami)/jellyfin\"}"
    t_called "^curl .*--noproxy \* .*https://host\.test/$(whoami)/jellyfin/System/Info/Public\$"
    t_contains "$(_said)" "Seerr is set up with Jellyfin: 2 libraries enabled"
    _expect_no_secret pass-WORD-123
}

test_signin_gives_seerr_the_address_of_emby_for_a_browser() {
    _signin_jellyfin emby 8096
    _seerr_answers jellyfin 3
    _signin_served_publicly emby abc123 abc123
    _signin
    _expect_end 0 1 0
    _expect_sent "GET /settings/public" "POST /auth/jellyfin" "POST /settings/jellyfin" \
        "POST /settings/jellyfin/library/sync" "PUT /settings/jellyfin/library/1" "PUT /settings/jellyfin/library/2" \
        "POST /settings/jellyfin/sync" "POST /settings/initialize" "GET /settings/public"
    _expect_body 3 "{\"externalHostname\":\"https://host.test/$(whoami)/emby\"}"
}

# Another server at that address, no server there, and an address the settings hold already
test_signin_gives_seerr_no_address_that_is_not_this_servers() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    _signin_served_publicly jellyfin abc123 another
    _signin
    _expect_end 0 1 0
    _expect_sent "GET /settings/public" "POST /auth/jellyfin" \
        "POST /settings/jellyfin/library/sync" "PUT /settings/jellyfin/library/1" "PUT /settings/jellyfin/library/2" \
        "POST /settings/jellyfin/sync" "POST /settings/initialize" "GET /settings/public"
}

test_signin_keeps_an_address_for_a_browser_that_seerr_holds() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    _signin_served_publicly jellyfin abc123 abc123
    jq '.jellyfin.externalHostname = "https://my.domain/jf"' "$HOME/.config/seerr/settings.json" > "$HOME/t" &&
        mv "$HOME/t" "$HOME/.config/seerr/settings.json"
    _signin
    _expect_end 0 1 0
    _expect_sent "GET /settings/public" "POST /auth/jellyfin" \
        "POST /settings/jellyfin/library/sync" "PUT /settings/jellyfin/library/1" "PUT /settings/jellyfin/library/2" \
        "POST /settings/jellyfin/sync" "POST /settings/initialize" "GET /settings/public"
    t_not_called 'host\.test/.*System/Info/Public'
}

# Seerr is set up all the same: the address can be typed into its settings
test_signin_goes_on_when_seerr_does_not_take_the_address_for_a_browser() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    _signin_served_publicly jellyfin abc123 abc123
    fake_http 'POST /api/v1/settings/jellyfin$' 500 '{"message":"UNKNOWN"}'
    _signin
    _expect_end 0 1 1
    _expect_sent "GET /settings/public" "POST /auth/jellyfin" "POST /settings/jellyfin" \
        "POST /settings/jellyfin/library/sync" "PUT /settings/jellyfin/library/1" "PUT /settings/jellyfin/library/2" \
        "POST /settings/jellyfin/sync" "POST /settings/initialize" "GET /settings/public"
    t_contains "$(_said)" "Seerr did not take the address of Jellyfin for a browser (HTTP 500: UNKNOWN)"
    t_contains "$(_said)" "https://host.test/$(whoami)/jellyfin"
    t_contains "$(_said)" "Seerr is set up with Jellyfin: 2 libraries enabled"
}

# Plex's links open at Plex's own site
test_signin_with_plex_asks_for_no_address_for_a_browser() {
    _signin_plex
    _seerr_answers plex 1
    _signin_served_publicly plex abc123 abc123
    _signin
    _expect_end 0 1 0
    _expect_sent "GET /settings/public" "POST /auth/plex" "POST /settings/plex" \
        "POST /settings/plex/library/sync" "PUT /settings/plex/library/1" "PUT /settings/plex/library/2" \
        "POST /settings/plex/sync" "POST /settings/initialize" "GET /settings/public" "POST /auth/logout"
    t_not_called 'System/Info/Public'
}

test_signin_plex_port_is_read_where_it_is_used() {
    _signin_plex
    _seerr_answers plex 1
    # The host gives Plex another port while Seerr signs in
    # shellcheck disable=SC2329 # called by seerr.sh
    curl() {
        [[ "$*" != *"/api/v1/auth/plex" ]] || printf '9099\n' > "$HOME/.install/.plex.lock"
        _t_curl "$@"
    }
    _signin
    _expect_end 0 1 0
    _expect_body 3 '{"ip":"127.0.0.1","port":9099,"useSsl":false}'
}

test_signin_jellyfin_without_a_base_path() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_http ":11104/System/Info/Public" 200 '{"Version":"12.4.0"}'
    # The port is a number in the body, however the host wrote it
    printf 'port=011104\n' > "$HOME/.install/.jellyfin.lock"
    _signin
    _expect_end 0 1 0
    t_eq '"",11104' "$(t_sent_body 2 | jq -c '.urlBase, .port' | paste -sd,)" "the base path and the port"
}

# --- What every request is made of ---

test_signin_requests_are_made_one_way() {
    _signin_plex
    _seerr_answers plex 1
    _signin
    _expect_end 0 1 0
    local one
    one='^curl -s --noproxy \* --max-time 60 --request (GET|POST|PUT) --cookie ([^ ]+/\.config/seerr/\.seerr-work\.cookies\.[A-Za-z0-9]+)'
    one+=' --cookie-jar \2 --header Content-Type: application/json --data-binary @- -w [^ ]+ http://10\.0\.0\.5:12345/api/v1/[^ ]+$'
    t_eq 10 "$(grep -c '/api/v1/' "$HOME/.fake/calls")" "requests to Seerr"
    t_eq 10 "$(grep -cE -- "$one" "$HOME/.fake/calls")" "requests made as they have to be"
    # One jar for all of them
    t_eq 1 "$(grep -oE -- '--cookie-jar [^ ]+' "$HOME/.fake/calls" | sort -u | wc -l | tr -d ' ')" "cookie jars"
    t_not_called '^curl .* (-[a-zA-Z]*[LvkK][a-zA-Z]*|--location|--verbose|--insecure|--trace[a-z-]*) '
}

test_signin_keeps_its_cookies_in_a_file_only_the_user_reads() {
    _signin_plex
    _seerr_answers plex 1
    # The folder is not there before Seerr was started for the first time
    rm -rf "$HOME/.config/seerr"
    # shellcheck disable=SC2329 # called by seerr.sh
    curl() {
        local arg jar=""
        for arg in "$@"; do
            [[ "$jar" != "next" ]] || jar="$arg"
            [[ "$arg" != "--cookie-jar" ]] || jar="next"
        done
        [[ -z "$jar" ]] || printf '%s %s\n' "$(stat -c '%a' "$jar")" "$(stat -c '%a' "${jar%/*}")" >> "$HOME/.fake/modes"
        _t_curl "$@"
    }
    _signin
    _expect_end 0 1 0
    t_eq "600 700" "$(sort -u "$HOME/.fake/modes")" "the modes of the cookie jar and of its folder"
    t_eq 10 "$(wc -l < "$HOME/.fake/modes" | tr -d ' ')" "requests with a cookie jar"
}

test_signin_without_a_file_for_its_cookies() {
    _signin_plex
    _seerr_answers plex 1
    # shellcheck disable=SC2329 # called by seerr.sh
    mktemp() { return 1; }
    _signin
    unset -f mktemp
    _expect_failed
    t_not_called '^curl '
}

test_media_api_sends_what_it_reads() {
    _signin_seerr
    local out
    MEDIA_JAR="$HOME/jar"
    : > "$MEDIA_JAR"
    printf '{"a": "one",\n  "b": "two"}\n\n' > "$HOME/body"
    fake_http 'PUT /api/v1/some/where$' 201 $'{"said":\n"yes"}'
    out="$(_media_api PUT /some/where < "$HOME/body" 2>&1)"
    t_eq "" "$out" "output of _media_api"
    _media_api PUT /some/where < "$HOME/body"
    t_eq "201" "$HTTP_CODE"
    t_eq $'{"said":\n"yes"}' "$HTTP_BODY"
    t_same "$HOME/body" "$HOME/.fake/sent/2/body"
    # Another method is another request, and one without an answer is 000
    _media_api POST /some/where < /dev/null
    t_eq "000|" "$HTTP_CODE|$HTTP_BODY"
    t_eq "" "$(t_sent_body 3)" "an empty body"
    _expect_sent "PUT /some/where" "PUT /some/where" "POST /some/where"
    MEDIA_JAR=""
}

test_signin_takes_half_an_answer_for_none() {
    _signin_seerr
    MEDIA_JAR="$HOME/jar"
    # shellcheck disable=SC2329 # called by seerr.sh: curl gave up while the answer came
    curl() {
        printf '{"initialized":tr\n200'
        return 28
    }
    _media_api GET /settings/public < /dev/null
    t_eq "000|" "$HTTP_CODE|$HTTP_BODY"
    MEDIA_JAR=""
}

# --- Secrets ---

test_signin_name_and_password_arrive_as_typed() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    local name="some one" password
    # shellcheck disable=SC2016 # the password is these characters, not what they stand for
    password='p@ss "w" \ $HOME é'"'"
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_USER="$name" MEDIA_PASSWORD="$password"
    _signin
    _expect_end 0 1 0
    t_eq "$password" "$(t_sent_body 2 | jq -r '.password')" "the password in the body"
    t_eq "$name|$name" "$(t_sent_body 2 | jq -r '.username + "|" + .email')" "the name in the body"
    _expect_no_secret "$password"
}

test_signin_token_is_never_interpreted() {
    _signin_plex
    _seerr_answers plex 1
    t_eq "jq-" "$(jq --version | cut -c1-3)" "the real jq"
    # shellcheck disable=SC2016 # the token is these characters, not what they stand for
    T_TOKEN='to"k\en$(id)`id` $HOME'"'"' {"x":1}'
    # shellcheck disable=SC2329 # called by seerr.sh
    _media_plex_token() { printf '%s\n' "$T_TOKEN"; }
    _signin
    _expect_end 0 1 0
    _expect_sent "GET /settings/public" "POST /auth/plex" "POST /settings/plex" \
        "POST /settings/plex/library/sync" "PUT /settings/plex/library/1" "PUT /settings/plex/library/2" \
        "POST /settings/plex/sync" "POST /settings/initialize" "GET /settings/public" "POST /auth/logout"
    t_eq "$T_TOKEN" "$(t_sent_body 2 | jq -r '.authToken')" "the token in the body"
    t_eq '["authToken"]' "$(t_sent_body 2 | jq -c 'keys')" "what the body holds"
    _expect_no_secret "$T_TOKEN"
}

test_signin_bodies_leave_no_secret_in_the_environment() {
    # Whoever calls them: once a body is made, no variable holds its secret for the programs that
    # are started next
    _signin_plex
    _media_plex_body > "$HOME/.fake/body"
    t_eq '{"authToken":"plextoken0123456789a"}' "$(< "$HOME/.fake/body")" "the body for Plex"
    t_eq "unset" "${JQ_TOKEN-unset}" "JQ_TOKEN after the body for Plex"
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_USER="someone" MEDIA_PASSWORD="pass-WORD-123"
    _media_jellyfin_body jellyfin 8096 /base > "$HOME/.fake/body"
    t_eq "pass-WORD-123|8096" "$(jq -r '.password + "|" + (.port | tostring)' "$HOME/.fake/body")" "the long body"
    _media_jellyfin_body emby "" "" > "$HOME/.fake/body"
    t_eq '{"username":"someone","password":"pass-WORD-123","email":"someone"}' "$(< "$HOME/.fake/body")" "the short body"
    t_eq "unset|unset" "${JQ_USER-unset}|${JQ_PASSWORD-unset}" "JQ_USER and JQ_PASSWORD after the bodies"
    t_eq "" "$(compgen -e | grep -E '^(JQ_|MEDIA_)' | paste -sd' ')" "exported variables that can hold a secret"
}

test_signin_tests_see_a_secret_in_the_environment_of_a_command() {
    # What the checks of every sign-in rest on: the fake curl notes what it must never be given
    _signin_seerr
    fake_http 'GET /api/v1/some/where$' 200 '{}'
    curl -s "$SEERR_API/some/where" > /dev/null
    t_nofile "$HOME/.fake/env"
    MEDIA_PASSWORD="x" curl -s "$SEERR_API/some/where" > /dev/null
    JQ_TOKEN="y" OTHER="z" curl -s "$SEERR_API/some/where" > /dev/null
    t_eq "curl:MEDIA_PASSWORD,curl:JQ_TOKEN" "$(paste -sd, "$HOME/.fake/env")" "what curl was given"
    t_eq "JQ_A MEDIA_B" "$(JQ_A=1 MEDIA_B=2 JQX=3 _t_secret_env)" "the names that count"
    t_eq "" "$(compgen -e | grep -E '^(JQ_|MEDIA_)')" "exported afterwards"
}

# Check that the end check of a sign-in fails  $1 = what it has to see
_expect_leak_seen() {
    ! (_expect_nothing_leaked) > /dev/null 2>&1 || _t_die "the end check of a sign-in did not see $1"
}

test_signin_tests_see_each_leak() {
    _signin_plex
    _seerr_answers plex 1
    _signin
    _expect_end 0 1 0
    cp "$HOME/.fake/env" "$HOME/.fake/env.good"

    printf 'curl:JQ_TOKEN\n' >> "$HOME/.fake/env"
    _expect_leak_seen "a token in the environment of curl"
    cp "$HOME/.fake/env.good" "$HOME/.fake/env"
    printf 'jq:JQ_TOKEN:-r .message\n' >> "$HOME/.fake/env"
    _expect_leak_seen "a token in the environment of a jq that makes no body"
    cp "$HOME/.fake/env.good" "$HOME/.fake/env"
    printf 'jq:JQ_PASSWORD JQ_USER MEDIA_PASSWORD MEDIA_USER:-cn {password: env.JQ_PASSWORD}\n' >> "$HOME/.fake/env"
    _expect_leak_seen "the password in the environment of jq under a second name"
    cp "$HOME/.fake/env.good" "$HOME/.fake/env"

    export MEDIA_USER
    _expect_leak_seen "an exported variable"
    export -n MEDIA_USER
    # shellcheck disable=SC2154 # set by seerr.sh
    printf 'more\n' >> "$log"
    _expect_leak_seen "a line in the log"
    printf 'before\n' > "$log"
    printf 'HTTP 500 {"marker":"%s"}\n' "$T_REPLY_MARK" >> "$log"
    _expect_leak_seen "a reply in the log"
    printf 'before\n' > "$log"
    printf '{"marker":"%s"}\n' "$T_REPLY_MARK" > "$HOME/.config/seerr/reply.json"
    _expect_leak_seen "a reply in a file"
    rm "$HOME/.config/seerr/reply.json"
    printf 'jq -r .x {"marker":"%s"}\n' "$T_REPLY_MARK" >> "$HOME/.fake/calls"
    _expect_leak_seen "a reply on a command line"
    sed -i '$d' "$HOME/.fake/calls"
    printf '%s\n' "$T_SESSION" > "$HOME/.config/seerr/cookies"
    _expect_leak_seen "the session in a file"
    rm "$HOME/.config/seerr/cookies"
    _expect_nothing_leaked
}

# --- The program that listens on Seerr's port ---

# Run the sign-in and check that the program on Seerr's port was asked nothing at all, not even
# whether Seerr is set up: it was not shown to be this user's Seerr, and its word is not Seerr's
_expect_not_sent_to_a_stranger() {
    : > "$HOME/.fake/calls"
    _signin
    _expect_failed
    _expect_sent
    t_not_called '^curl '
    t_contains "$(_said)" "Could not confirm that the program which answers on port 12345 is your Seerr, so nothing of the sign-in was sent to it"
    t_contains "$(_said)" "Check that Seerr is running (Status / Help), then run this again."
    [[ "$(_said)" != *"Seerr is not running"* ]] || _t_die "Seerr was called stopped: [$(_said)]"
}

test_signin_asks_who_listens_before_it_sends_a_secret() {
    _signin_plex
    _seerr_answers plex 1
    # Other ports are nobody's business here
    fake_listen 5054 other 999
    fake_listen 9030 -
    _signin
    _expect_end 0 1 0
    local asked sent
    asked="$(grep -n -m1 '^ss -Hltnp$' "$HOME/.fake/calls" | cut -d: -f1)"
    sent="$(grep -n -m1 '^curl .*/api/v1/auth/plex$' "$HOME/.fake/calls" | cut -d: -f1)"
    [[ -n "$asked" && -n "$sent" && "$asked" -lt "$sent" ]] ||
        _t_die "the listener was asked for at call [$asked], and the sign-in sent at call [$sent]"
    t_called '^systemctl --user show --property=MainPID --value seerr\.service$'
}

test_signin_knows_seerr_on_every_address_it_listens_on() {
    _signin_plex
    _seerr_answers plex 1
    # shellcheck disable=SC2329 # called by seerr.sh: what ss prints for a Seerr on every address
    ss() {
        _t_record "ss $*"
        printf 'LISTEN 0      511                *:12345            *:*    users:(("node",pid=%s,fd=21))\n' "$SEERR_PID"
        printf 'LISTEN 0      511             [::]:12345         [::]:*    users:(("MainThread",pid=%s,fd=22))\n' "$SEERR_PID"
        printf 'LISTEN 0      4096       127.0.0.1:112345     0.0.0.0:*\n'
        printf 'LISTEN 0      128          0.0.0.0:22         0.0.0.0:*\n'
    }
    _signin
    _expect_end 0 1 0
}

test_signin_not_to_a_listener_of_another_account() {
    # ss names no process for a listener that another account owns
    _signin_plex
    _seerr_answers plex 1
    fake_listen_none
    fake_listen 12345 - 1 10.0.0.5
    _expect_not_sent_to_a_stranger
}

test_signin_with_a_password_not_to_a_listener_of_another_account() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_listen_none
    fake_listen 12345 - 1 10.0.0.5
    _expect_not_sent_to_a_stranger
}

test_signin_not_to_another_program_of_this_account() {
    _signin_plex
    _seerr_answers plex 1
    fake_listen_none
    fake_listen 12345 node 999 10.0.0.5
    _expect_not_sent_to_a_stranger
}

test_signin_not_while_a_stranger_listens_beside_seerr() {
    _signin_plex
    _seerr_answers plex 1
    fake_listen 12345 - 1 10.0.0.5
    _expect_not_sent_to_a_stranger
}

test_signin_not_while_another_program_shares_the_port_with_seerr() {
    _signin_plex
    _seerr_answers plex 1
    # shellcheck disable=SC2329 # called by seerr.sh
    ss() {
        printf 'LISTEN 0 511 10.0.0.5:12345 0.0.0.0:* users:(("node",pid=%s,fd=21),("nc",pid=999,fd=3))\n' "$SEERR_PID"
    }
    _expect_not_sent_to_a_stranger
}

test_signin_not_when_no_listener_is_shown() {
    _signin_plex
    _seerr_answers plex 1
    fake_listen_none
    _expect_not_sent_to_a_stranger
}

test_signin_not_when_the_listeners_cannot_be_read() {
    _signin_plex
    _seerr_answers plex 1
    # shellcheck disable=SC2329 # called by seerr.sh: half a list, and an error
    ss() {
        printf 'LISTEN 0 511 10.0.0.5:12345 0.0.0.0:* users:(("node",pid=%s,fd=21))\n' "$SEERR_PID"
        return 1
    }
    _expect_not_sent_to_a_stranger
}

test_signin_not_when_the_service_has_no_process() {
    # Something of this account listens there, and Seerr's service does not run
    _signin_plex
    _seerr_answers plex 1
    fake_unit seerr inactive enabled
    _expect_not_sent_to_a_stranger
    # Nor when systemd does not answer
    rm -rf "$HOME/.fake/sent"
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
    fake_unit seerr active enabled "$SEERR_PID"
    # shellcheck disable=SC2329 # called by seerr.sh
    systemctl() { return 1; }
    _expect_not_sent_to_a_stranger
}

test_signin_not_to_a_process_whose_number_begins_with_that_of_seerr() {
    _signin_plex
    _seerr_answers plex 1
    fake_listen_none
    fake_listen 12345 node "${SEERR_PID}0" 10.0.0.5
    _expect_not_sent_to_a_stranger
    # Nor to one whose number is the end of Seerr's
    fake_listen_none; rm -rf "$HOME/.fake/sent"
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
    fake_listen 12345 node "${SEERR_PID#?}" 10.0.0.5
    _expect_not_sent_to_a_stranger
}

test_signin_not_when_the_port_of_seerr_is_written_with_a_zero_before_it() {
    # 012345 is not what ss prints for port 12345, so no listener is known as Seerr
    _signin_plex
    _seerr_answers plex 1
    # shellcheck disable=SC2034 # read by seerr.sh
    DET_PORT=012345
    _signin
    _expect_failed
    t_contains "$(_said)" "Could not confirm that the program which answers on port 012345 is your Seerr, so nothing of the sign-in was sent to it"
    t_eq "" "$(t_sent)" "the requests"
    t_not_called '^curl '
    _expect_no_secret plextoken0123456789a
}

test_signin_says_what_to_do_about_a_seerr_that_its_service_did_not_start() {
    # Seerr answers, and is not the main process of seerr.service
    _signin_plex
    _seerr_answers plex 1
    fake_listen_none
    fake_listen 12345 node 999 10.0.0.5
    _expect_not_sent_to_a_stranger
    t_contains "$(_said)" "seerr.service"
    t_contains "$(_said)" '"Reinstall / Update" writes that unit'
}

test_signin_does_not_take_the_word_of_another_program_that_seerr_is_set_up() {
    # What answers on Seerr's port says "set up". It is not asked, so that is not taken for Seerr's
    # word, and the sign-in does not end as one that found Seerr set up.
    _signin_plex
    _seerr_answers plex 1
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":true,"mediaServerType":1}'
    fake_listen_none
    fake_listen 12345 - 1 10.0.0.5
    _expect_not_sent_to_a_stranger
}

test_signin_asks_who_listens_again_before_the_sign_in() {
    # Seerr ends once it has said that it is not set up, and another account takes its port
    _signin_plex
    _seerr_answers plex 1
    # shellcheck disable=SC2329 # called by seerr.sh
    curl() {
        local rc=0
        _t_curl "$@" || rc=$?
        if [[ "${!#}" == */api/v1/settings/public ]]; then
            fake_listen_none
            fake_listen 12345 - 1 10.0.0.5
        fi
        return "$rc"
    }
    _signin
    _expect_failed
    _expect_sent "GET /settings/public"
    t_not_called '/api/v1/auth/'
    t_contains "$(_said)" "Could not confirm that the program which answers on port 12345 is your Seerr, so nothing of the sign-in was sent to it"
    _expect_no_secret plextoken0123456789a
}

# --- A Seerr that does not run ---
# Where Seerr's service does not run and nothing listens on its port, no program answers there: the
# box says that Seerr is not running, and not that some program could not be known as Seerr.

# Check the box of a sign-in that found Seerr stopped  $1 = failed where systemd gave up on it: such
# a unit is refused a start by hand until its count of starts is put back
_expect_seerr_not_running() {
    local start="systemctl --user start seerr"
    [[ "${1:-}" != "failed" ]] || start="systemctl --user reset-failed seerr && systemctl --user start seerr"
    _expect_failed
    t_contains "$(_said)" "Seerr is not running, so this script did not sign in to it"
    t_contains "$(_said)" "Start Seerr with \"Reinstall / Update\" on the menu or with $start, then run this again."
    [[ "$(_said)" != *"Could not confirm"* ]] || _t_die "a program on the port was spoken of: [$(_said)]"
}

test_signin_says_that_a_seerr_which_is_stopped_is_not_running() {
    local state
    _signin_plex
    _seerr_answers plex 1
    for state in inactive failed; do
        fake_unit seerr "$state" enabled
        fake_listen_none
        : > "$HOME/.fake/calls"
        _signin
        _expect_seerr_not_running "$state"
        _expect_sent
        t_not_called '^curl '
    done
    _expect_no_secret plextoken0123456789a
}

test_signin_with_a_password_says_that_a_seerr_which_is_stopped_is_not_running() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_unit seerr inactive enabled
    fake_listen_none
    : > "$HOME/.fake/calls"
    _signin
    _expect_seerr_not_running
    _expect_sent
    t_not_called '^curl '
    _expect_no_secret pass-WORD-123
}

test_signin_says_so_of_a_stopped_seerr_whatever_listens_at_another_address() {
    # The same port number at an address Seerr is not asked at is another door
    _signin_plex
    _seerr_answers plex 1
    fake_unit seerr inactive enabled
    fake_listen_none
    fake_listen 12345 - 1 127.0.0.1
    fake_listen 5054 other 999 10.0.0.5
    : > "$HOME/.fake/calls"
    _signin
    _expect_seerr_not_running
    _expect_sent
    t_not_called '^curl '
}

test_signin_not_to_a_stranger_on_the_port_of_a_seerr_that_is_stopped() {
    # Something answers there, and it is not Seerr: the box says so
    local address
    _signin_plex
    _seerr_answers plex 1
    fake_unit seerr inactive enabled
    for address in 10.0.0.5 '*' '[::]'; do
        fake_listen_none; rm -rf "$HOME/.fake/sent"
        fake_listen 12345 - 1 "$address"
        _expect_not_sent_to_a_stranger
    done
    # Nor is a program of this account taken for nothing
    fake_listen_none; rm -rf "$HOME/.fake/sent"
    fake_listen 12345 node 999 10.0.0.5
    _expect_not_sent_to_a_stranger
}

test_signin_does_not_call_seerr_stopped_where_the_listeners_cannot_be_read() {
    _signin_plex
    _seerr_answers plex 1
    fake_unit seerr inactive enabled
    fake_listen_none
    # shellcheck disable=SC2329 # called by seerr.sh
    ss() { return 1; }
    _expect_not_sent_to_a_stranger
}

test_signin_does_not_call_a_seerr_stopped_whose_service_runs() {
    # The service runs, and nothing listens yet
    _signin_plex
    _seerr_answers plex 1
    fake_listen_none
    fake_unit seerr active enabled "$SEERR_PID"
    _expect_not_sent_to_a_stranger
    t_eq 1 "$(grep -c '^ss ' "$HOME/.fake/calls")" "times the listeners were read"
}

test_signin_says_that_seerr_is_not_running_when_it_stops_before_the_sign_in() {
    # Seerr ends once it has said that it is not set up, and nothing takes its port
    _signin_plex
    _seerr_answers plex 1
    # shellcheck disable=SC2329 # called by seerr.sh
    curl() {
        local rc=0
        _t_curl "$@" || rc=$?
        if [[ "${!#}" == */api/v1/settings/public ]]; then
            fake_listen_none
            fake_unit seerr inactive enabled
        fi
        return "$rc"
    }
    _signin
    _expect_seerr_not_running
    _expect_sent "GET /settings/public"
    t_not_called '/api/v1/auth/'
    _expect_no_secret plextoken0123456789a
}

# --- A Seerr that keeps stopping as it starts ---
# systemd starts a Seerr that ended again, and calls it "activating" in between and while it starts.
# Nothing listens then, so no program answers there: the box says that Seerr is starting or keeps
# stopping, and where its log is. One that systemd gave up on is "failed": starting it again fails
# again, so its box names the log too.

# Check the box of a sign-in that found Seerr starting
_expect_seerr_starting() {
    _expect_failed
    t_contains "$(_said)" "Seerr is starting, or keeps stopping as it starts, so this script did not sign in to it"
    t_contains "$(_said)" "Wait a minute, then run this again. If Seerr does not come up, check $HOME/.logs/seerr-runtime.log"
    [[ "$(_said)" != *"Could not confirm"* && "$(_said)" != *"Seerr is not running"* ]] ||
        _t_die "a program on the port was spoken of, or Seerr was called stopped: [$(_said)]"
}

test_signin_says_that_a_seerr_which_keeps_stopping_is_starting() {
    # Between two starts the service has no process; while it starts it has one that does not listen yet
    local pid
    _signin_plex
    _seerr_answers plex 1
    fake_listen_none
    for pid in 0 "$SEERR_PID"; do
        fake_unit seerr activating enabled "$pid"
        : > "$HOME/.fake/calls"
        _signin
        _expect_seerr_starting
        _expect_sent
        t_not_called '^curl '
        t_eq 1 "$(grep -c '^ss ' "$HOME/.fake/calls")" "times the listeners were read, with process $pid"
    done
    _expect_no_secret plextoken0123456789a
}

test_signin_with_a_password_says_that_a_seerr_which_keeps_stopping_is_starting() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_unit seerr activating enabled
    fake_listen_none
    : > "$HOME/.fake/calls"
    _signin
    _expect_seerr_starting
    _expect_sent
    t_not_called '^curl '
    t_eq "pass-WORD-123" "$MEDIA_PASSWORD" "the password is kept"
    _expect_no_secret pass-WORD-123
}

test_signin_points_a_seerr_that_failed_to_its_log() {
    _signin_plex
    _seerr_answers plex 1
    fake_unit seerr failed enabled
    fake_listen_none
    : > "$HOME/.fake/calls"
    _signin
    _expect_seerr_not_running failed
    t_contains "$(_said)" "then run this again. If it stops again, check $HOME/.logs/seerr-runtime.log"
    t_eq 1 "$(grep -c '^ss ' "$HOME/.fake/calls")" "times the listeners were read"
    # One that was stopped has not failed, and is told nothing of a log
    fake_unit seerr inactive enabled
    : > "$HOME/.fake/calls"
    _signin
    _expect_seerr_not_running
    [[ "$(_said)" != *"seerr-runtime.log"* ]] || _t_die "a Seerr that was stopped is pointed to its log: [$(_said)]"
    t_eq 1 "$(grep -c '^ss ' "$HOME/.fake/calls")" "times the listeners were read"
}

test_signin_not_to_a_stranger_on_the_port_whatever_the_service_of_seerr_says() {
    # Something answers there, and it is not Seerr: the box says so, as it did
    local state pid
    _signin_plex
    _seerr_answers plex 1
    for state in activating failed inactive; do
        for pid in 0 "$SEERR_PID"; do
            fake_listen_none; rm -rf "$HOME/.fake/sent"
            fake_unit seerr "$state" enabled "$pid"
            fake_listen 12345 - 1 10.0.0.5
            _expect_not_sent_to_a_stranger
            [[ "$(_said)" != *"is starting"* && "$(_said)" != *"seerr-runtime.log"* ]] ||
                _t_die "$state, process $pid: [$(_said)]"
            t_eq 1 "$(grep -c '^ss ' "$HOME/.fake/calls")" "times the listeners were read: $state, process $pid"
        done
    done
    # Nor is a Seerr called starting where the listeners cannot be read
    fake_unit seerr activating enabled
    fake_listen_none; rm -rf "$HOME/.fake/sent"
    # shellcheck disable=SC2329 # called by seerr.sh
    ss() {
        _t_record "ss $*"
        return 1
    }
    _expect_not_sent_to_a_stranger
    t_eq 1 "$(grep -c '^ss ' "$HOME/.fake/calls")" "times the listeners were asked for"
}

# What the check read of the listeners is left for whoever says why it failed, so that the listeners
# are read once: what is said is said of what the check saw
test_media_seerr_listens_leaves_what_it_read() {
    _signin_seerr
    _media_seerr_listens || _t_die "Seerr is the listener"
    t_eq "1" "$MEDIA_SEERR_LISTENERS_READ"
    t_contains "$MEDIA_SEERR_LISTENERS" "pid=$SEERR_PID,"
    t_eq 1 "$(wc -l <<< "$MEDIA_SEERR_LISTENERS")" "listeners that count"
    ! _media_seerr_nothing_listens || _t_die "Seerr listens"
    # A stranger beside it, and one at another address, which does not count
    fake_listen 12345 - 1 10.0.0.5
    fake_listen 12345 - 1 127.0.0.1
    ! _media_seerr_listens || _t_die "a stranger listens beside Seerr"
    t_eq "1|2" "$MEDIA_SEERR_LISTENERS_READ|$(wc -l <<< "$MEDIA_SEERR_LISTENERS")"
    # Nothing listens
    fake_listen_none
    ! _media_seerr_listens || _t_die "nothing listens"
    t_eq "1|" "$MEDIA_SEERR_LISTENERS_READ|$MEDIA_SEERR_LISTENERS"
    : > "$HOME/.fake/calls"
    _media_seerr_nothing_listens || _t_die "nothing listens, and that was read"
    t_not_called '^ss '
    # A list that cannot be read says nothing
    # shellcheck disable=SC2329 # called by seerr.sh
    ss() {
        _t_record "ss $*"
        printf 'LISTEN 0 511 10.0.0.5:12345 0.0.0.0:* users:(("node",pid=%s,fd=21))\n' "$SEERR_PID"
        return 1
    }
    ! _media_seerr_listens || _t_die "the listeners cannot be read"
    t_eq "0|" "$MEDIA_SEERR_LISTENERS_READ|$MEDIA_SEERR_LISTENERS"
    : > "$HOME/.fake/calls"
    ! _media_seerr_nothing_listens || _t_die "a list that cannot be read does not say that nothing listens"
    t_not_called '^ss '
    # A service without a process ends the check before the listeners are read: they are read where
    # they are asked for, once
    # shellcheck disable=SC2329 # called by seerr.sh
    ss() { _t_ss "$@"; }
    fake_unit seerr inactive enabled
    : > "$HOME/.fake/calls"
    ! _media_seerr_listens || _t_die "the service has no process"
    t_eq "" "$MEDIA_SEERR_LISTENERS_READ" "not read"
    t_not_called '^ss '
    _media_seerr_nothing_listens || _t_die "nothing listens"
    _media_seerr_nothing_listens || _t_die "nothing listens, asked again"
    t_eq 1 "$(grep -c '^ss ' "$HOME/.fake/calls")" "times the listeners were read"
    local out
    out="$(_media_seerr_listens 2>&1; _media_seerr_nothing_listens 2>&1)"
    t_eq "" "$out" "what was printed"
}

# --- A listener on the same port at another address ---
# Seerr is asked at one address. What listens on the same port number at another address is never
# asked, so it says nothing about who answers. A listener on every address takes what comes in at
# Seerr's address as well.

# True when the program on Seerr's port counts as this user's Seerr, with what ss shows by now
_seerr_is_the_listener() {
    _media_seerr_listens > "$HOME/.fake/listens_out" 2>&1
    local rc=$?
    t_eq "" "$(< "$HOME/.fake/listens_out")" "what _media_seerr_listens printed"
    return "$rc"
}

test_media_seerr_listens_counts_only_the_address_seerr_is_asked_at() {
    local address
    _seerr_runs
    t_eq "http://10.0.0.5:12345" "$(_seerr_url)" "where Seerr is asked"
    _seerr_is_the_listener || _t_die "Seerr alone on its address is not known as Seerr"
    # Strangers on the same port number at other addresses
    fake_listen 12345 - 1 127.0.0.1
    fake_listen 12345 nc 999 '[::1]'
    fake_listen 12345 - 1 10.0.0.6
    fake_listen 12345 - 1 '10.0.0.50'
    fake_listen 12345 - 1 '127.0.0.1%lo'
    fake_listen 12345 nc 999 '[fe80::1]%eth0'
    _seerr_is_the_listener || _t_die "a listener at another address stopped Seerr from being known"
    # A stranger at Seerr's own address, or on every address, however ss writes that
    for address in 10.0.0.5 '10.0.0.5%eth0' '*' '0.0.0.0' '[::]' '::' '*%eth0' '0.0.0.0%eth0' '[::]%eth0' \
        '[::ffff:10.0.0.5]' '[::ffff:0.0.0.0]'; do
        fake_listen_none
        fake_listen 12345 node "$SEERR_PID" 10.0.0.5
        fake_listen 12345 - 1 "$address"
        ! _seerr_is_the_listener || _t_die "a stranger at [$address] was not counted"
        fake_listen_none
        fake_listen 12345 node "$SEERR_PID" 10.0.0.5
        fake_listen 12345 nc 999 "$address"
        ! _seerr_is_the_listener || _t_die "another program of this account at [$address] was not counted"
    done
    # Seerr itself, however ss writes its address
    for address in 10.0.0.5 '10.0.0.5%eth0' '*' '0.0.0.0' '[::]' '::' '[::ffff:10.0.0.5]'; do
        fake_listen_none
        fake_listen 12345 node "$SEERR_PID" "$address"
        fake_listen 12345 - 1 127.0.0.1
        _seerr_is_the_listener || _t_die "Seerr at [$address] is not known as Seerr"
    done
    # Seerr at another address than the one it is asked at is no listener there
    fake_listen_none
    fake_listen 12345 node "$SEERR_PID" 127.0.0.1
    ! _seerr_is_the_listener || _t_die "a Seerr that does not listen where it is asked was taken for the listener"
}

test_media_seerr_listens_without_an_address_of_seerr_counts_127_0_0_1() {
    # A Seerr that names no address is asked at 127.0.0.1
    fx_base; fake_unit seerr active enabled "$SEERR_PID"; _detect
    t_eq "http://127.0.0.1:2725" "$(_seerr_url)" "where Seerr is asked"
    fake_listen 2725 node "$SEERR_PID" '*'
    fake_listen 2725 - 1 10.0.0.5
    _seerr_is_the_listener || _t_die "a listener at another address stopped Seerr from being known"
    fake_listen 2725 - 1 127.0.0.1
    ! _seerr_is_the_listener || _t_die "a stranger at 127.0.0.1 was not counted"
}

test_media_seerr_listens_counts_every_address_where_the_one_asked_is_not_one_address() {
    # A name and an address that stands for every address do not say where a request arrives, and
    # an address that ss may write in another way cannot be compared with what ss writes
    local host
    _seerr_runs
    for host in localhost 0.0.0.0 '::' '[::]' '*' 'fe80::1' '[fe80:0:0:0:0:0:0:1]' 010.0.0.5 10.0.5; do
        # shellcheck disable=SC2034 # read by seerr.sh
        DET_HOST="$host"
        fake_listen_none
        fake_listen 12345 node "$SEERR_PID" '*'
        _seerr_is_the_listener || _t_die "Seerr alone is not known as Seerr when it is asked at [$host]"
        fake_listen 12345 - 1 10.9.9.9
        ! _seerr_is_the_listener || _t_die "a stranger was not counted when Seerr is asked at [$host]"
    done
}

test_signin_does_not_mind_a_listener_on_another_address() {
    _signin_plex
    _seerr_answers plex 1
    fake_listen 12345 - 1 127.0.0.1
    fake_listen 12345 nc 999 '[::1]'
    _signin
    _expect_end 0 1 0
    t_called '/api/v1/auth/plex$'
}

test_signin_not_while_a_stranger_listens_on_every_address() {
    local address
    _signin_plex
    _seerr_answers plex 1
    for address in '*' '0.0.0.0' '[::]'; do
        fake_listen_none; rm -rf "$HOME/.fake/sent"
        fake_listen 12345 node "$SEERR_PID" 10.0.0.5
        fake_listen 12345 - 1 "$address"
        _expect_not_sent_to_a_stranger
    done
}

# --- The media server has to run ---
# A server that is enabled and stopped can be chosen. The port in its lock file is the server's only
# while it runs: another account can listen there meanwhile. So Seerr is told nothing of that port,
# and is sent no token, no name and no password, unless the host says that the server runs now.

# systemctl knows nothing of the host's media servers: asked about one it prints nothing and fails
_systemctl_knows_no_media_server() {
    # shellcheck disable=SC2329 # called by seerr.sh
    systemctl() {
        if [[ " $* " != *" --user "* && "$*" == *"@$(whoami)"* ]]; then
            _t_record "systemctl $*"
            return 1
        fi
        t_systemctl "$@"
    }
}

# Run the sign-in and check that it ended before anything of it was sent: Seerr was asked whether it
# is set up, and nothing else was asked of anybody  $1 = what the box says first
_expect_no_sign_in_without_the_server() {
    : > "$HOME/.fake/calls"
    _signin
    _expect_failed
    _expect_sent "GET /settings/public"
    t_eq 1 "$(_media_requests)" "requests"
    t_contains "$(_said)" "$1"
    [[ "$(_said)" != *"Signing in to Seerr"* ]] || _t_die "the sign-in was announced: [$(_said)]"
}

test_signin_not_with_a_plex_that_is_enabled_and_not_running() {
    _signin_seerr
    fake_media plex 9030 inactive enabled
    _plex_preferences 'PlexOnlineToken="plextoken0123456789a"'
    _media_detect
    t_eq "plex|ready" "$MEDIA_CHOICE|$MEDIA_PLEX" "the server chosen, and what was found of it"
    _media_signin_ready || _t_die "the sign-in is not ready"
    # Another account listens on the port that Plex was given
    fake_listen 9030 -
    _seerr_answers plex 1
    _expect_no_sign_in_without_the_server "Plex is not running, so this script did not sign in to Seerr with it"
    t_contains "$(_said)" "Start Plex in the panel, then run this again."
    t_called "^systemctl is-active plex@$(whoami)$"
    t_not_called '^sudo '
    _expect_no_secret plextoken0123456789a
}

test_signin_not_with_a_jellyfin_that_stopped_after_it_was_chosen() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_media jellyfin 11104 inactive enabled
    fake_listen 11104 -
    _expect_no_sign_in_without_the_server "Jellyfin is not running, so this script did not sign in to Seerr with it"
    t_contains "$(_said)" "Start Jellyfin in the panel, then run this again."
    # Its port is not asked for its base path either
    t_not_called 'System/Info/Public'
    _expect_no_secret pass-WORD-123
}

test_signin_not_with_an_emby_that_seerr_has_already_and_that_does_not_run() {
    # Seerr has the server's address from a sign-in that failed, and would send the password there
    _signin_jellyfin emby 8096
    _seerr_answers jellyfin 3
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":3}'
    fake_media emby 8096 failed enabled
    _expect_no_sign_in_without_the_server "Emby is not running, so this script did not sign in to Seerr with it"
    _expect_no_secret pass-WORD-123
}

test_signin_not_with_a_server_that_is_only_starting() {
    _signin_plex
    _seerr_answers plex 1
    fake_media plex 9030 activating enabled
    _expect_no_sign_in_without_the_server "Plex is not running, so this script did not sign in to Seerr with it"
    t_not_called '^sudo '
    # Nor where only box says so
    rm -rf "$HOME/.fake/sent"
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
    _systemctl_knows_no_media_server
    t_contains "$(sudo -n box status plex)" "Active: activating"
    _expect_no_sign_in_without_the_server "Plex is not running, so this script did not sign in to Seerr with it"
    t_called '^sudo -n box status plex$'
}

test_signin_asks_whether_the_server_runs_before_the_sign_in() {
    local asked sent
    _signin_plex
    _seerr_answers plex 1
    : > "$HOME/.fake/calls"
    _signin
    _expect_end 0 1 0
    asked="$(grep -n -m1 "^systemctl is-active plex@$(whoami)$" "$HOME/.fake/calls" | cut -d: -f1)"
    sent="$(grep -n -m1 '^curl .*/api/v1/auth/plex$' "$HOME/.fake/calls" | cut -d: -f1)"
    [[ -n "$asked" && -n "$sent" && "$asked" -lt "$sent" ]] ||
        _t_die "the server was asked for at call [$asked], and the sign-in sent at call [$sent]"
    # systemctl answered, so box is not asked
    t_not_called '^sudo '
}

test_signin_takes_the_word_of_box_where_systemctl_knows_no_media_server() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    _systemctl_knows_no_media_server
    : > "$HOME/.fake/calls"
    _signin
    _expect_end 0 1 0
    t_called "^systemctl is-active jellyfin@$(whoami)$"
    t_called '^sudo -n box status jellyfin$'
    t_called '/api/v1/auth/jellyfin$'
    # Box is read through the lines it prints without a terminal
    rm -rf "$HOME/.fake/sent"
    _seerr_answers jellyfin 2
    fake_box_noise
    _signin
    _expect_end 0 1 0
    # And says that a server does not run
    rm -rf "$HOME/.fake/sent"
    _seerr_answers jellyfin 2
    fake_media jellyfin 11104 inactive enabled
    _expect_no_sign_in_without_the_server "Jellyfin is not running, so this script did not sign in to Seerr with it"
}

test_signin_not_where_nothing_says_whether_the_server_runs() {
    _signin_plex
    _seerr_answers plex 1
    _systemctl_knows_no_media_server
    fake_box_silent
    _expect_no_sign_in_without_the_server "Could not tell whether Plex is running, so this script did not sign in to Seerr with it"
    # sudo ended with an error and printed nothing: it did not run box, as when it wants a password.
    # Checking that Plex runs would not help, so that is not what is said.
    t_contains "$(_said)" "'sudo -n box status plex' did not run, as when sudo wants a password for it."
    t_contains "$(_said)" "Run 'sudo box status plex' once in this terminal, so that sudo has your password, then run this again."
    t_eq "" "$(_said | grep 'Check that Plex is running' || true)"
    t_called "^systemctl is-active plex@$(whoami)$"
    t_called '^sudo -n box status plex$'
    _expect_no_secret plextoken0123456789a
    # A word of systemctl's that names no state is no answer either
    rm -rf "$HOME/.fake/sent"
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
    # shellcheck disable=SC2329 # called by seerr.sh
    systemctl() {
        if [[ " $* " != *" --user "* && "$*" == *"@$(whoami)"* ]]; then
            printf 'unknown\n'
            return 3
        fi
        t_systemctl "$@"
    }
    _expect_no_sign_in_without_the_server "Could not tell whether Plex is running, so this script did not sign in to Seerr with it"
}

# box ran and said nothing of the server, as the host's box does of a name it does not know
test_signin_says_that_box_printed_nothing_about_the_server() {
    _signin_plex
    _seerr_answers plex 1
    _systemctl_knows_no_media_server
    # shellcheck disable=SC2329 # called by seerr.sh
    sudo() { _t_record "sudo $*"; [[ "$*" == "-n box status plex" ]] || _t_sudo "$@"; }
    _expect_no_sign_in_without_the_server "Could not tell whether Plex is running, so this script did not sign in to Seerr with it"
    t_contains "$(_said)" "'sudo box status plex' printed nothing about it. Check in the panel that Plex is installed and running, then run this again."
    t_eq "" "$(_said | grep 'password' || true)"
}
# box ran and printed lines, none of which names a state
test_signin_says_that_box_named_no_state_for_the_server() {
    _signin_plex
    _seerr_answers plex 1
    _systemctl_knows_no_media_server
    # shellcheck disable=SC2329 # called by seerr.sh
    sudo() {
        _t_record "sudo $*"
        [[ "$*" == "-n box status plex" ]] || { _t_sudo "$@"; return; }
        printf 'tput: No value for TERM and no -T specified\nplex: something else\n'
        return 3
    }
    _expect_no_sign_in_without_the_server "Could not tell whether Plex is running, so this script did not sign in to Seerr with it"
    t_contains "$(_said)" "'sudo box status plex' named no state for it. Check that Plex is running, then run this again."
    t_eq "" "$(_said | grep 'password' || true)"
}

# systemctl says "inactive" of the host's media servers, and what it is made to say of their load
# state  $1 = what it prints for the load state  $2 = its status for that question (default 0)
_systemctl_says_inactive_and_load_state() {
    T_LOAD_STATE="$1" T_LOAD_STATUS="${2:-0}"
    # shellcheck disable=SC2329 # called by seerr.sh
    systemctl() {
        if [[ " $* " != *" --user "* && "$*" == *"@$(whoami)"* ]]; then
            case " $* " in
                *" is-active "*)
                    _t_record "systemctl $*"
                    printf 'inactive\n'
                    return 3
                    ;;
                *" show "*"--property=LoadState"*)
                    _t_record "systemctl $*"
                    [[ -z "$T_LOAD_STATE" ]] || printf '%s\n' "$T_LOAD_STATE"
                    return "$T_LOAD_STATUS"
                    ;;
            esac
        fi
        t_systemctl "$@"
    }
}

test_signin_takes_the_word_of_box_where_systemd_does_not_know_the_unit() {
    # systemd says "inactive" of a unit it does not know
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_media_units_unknown
    t_eq "inactive" "$(systemctl is-active "jellyfin@$(whoami)")" "what systemctl says of the unit"
    t_eq "not-found" "$(systemctl show --property=LoadState --value "jellyfin@$(whoami)")" "its load state"
    t_contains "$(sudo -n box status jellyfin)" "Active: active (running)"
    : > "$HOME/.fake/calls"
    _signin
    _expect_end 0 1 0
    t_called "^systemctl is-active jellyfin@$(whoami)$"
    t_called "^systemctl show --property=LoadState --value jellyfin@$(whoami)$"
    t_called '^sudo -n box status jellyfin$'
    t_called '/api/v1/auth/jellyfin$'
    # And box says that a server does not run
    rm -rf "$HOME/.fake/sent"
    _seerr_answers jellyfin 2
    fake_media jellyfin 11104 inactive enabled
    _expect_no_sign_in_without_the_server "Jellyfin is not running, so this script did not sign in to Seerr with it"
    t_contains "$(_said)" "Start Jellyfin in the panel, then run this again."
    t_called '^sudo -n box status jellyfin$'
    _expect_no_secret pass-WORD-123
}

test_signin_not_with_a_server_whose_unit_systemd_knows_and_calls_inactive() {
    # box would say that it runs, and is not asked
    local state
    _signin_plex
    _seerr_answers plex 1
    t_contains "$(sudo -n box status plex)" "Active: active (running)"
    for state in loaded masked error bad-setting merged stub; do
        rm -rf "$HOME/.fake/sent"
        fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
        _systemctl_says_inactive_and_load_state "$state"
        _expect_no_sign_in_without_the_server "Plex is not running, so this script did not sign in to Seerr with it"
        t_called "^systemctl show --property=LoadState --value plex@$(whoami)$"
        t_not_called '^sudo '
    done
    _expect_no_secret plextoken0123456789a
}

test_signin_not_where_the_load_state_is_not_said_and_box_is_silent() {
    _signin_plex
    _seerr_answers plex 1
    fake_box_silent
    # Nothing printed, and the question failing with and without a word
    local said status
    for said in "|0" "|1" "loaded|1"; do
        status="${said#*|}"
        rm -rf "$HOME/.fake/sent"
        fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
        _systemctl_says_inactive_and_load_state "${said%|*}" "$status"
        _expect_no_sign_in_without_the_server "Could not tell whether Plex is running, so this script did not sign in to Seerr with it"
        t_called "^systemctl show --property=LoadState --value plex@$(whoami)$"
        t_called '^sudo -n box status plex$'
    done
    _expect_no_secret plextoken0123456789a
}

test_signin_asks_for_the_load_state_only_of_a_unit_that_is_inactive() {
    # Every other state that systemctl names is a no, without a second question and without box
    local state
    _signin_plex
    _seerr_answers plex 1
    for state in failed activating deactivating; do
        rm -rf "$HOME/.fake/sent"
        fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
        fake_media plex 9030 "$state" enabled
        _expect_no_sign_in_without_the_server "Plex is not running, so this script did not sign in to Seerr with it"
        t_not_called 'LoadState'
        t_not_called '^sudo '
    done
}

test_signin_leaves_a_seerr_that_is_set_up_alone_whether_or_not_the_server_runs() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":true,"mediaServerType":1}'
    fake_media plex 9030 inactive enabled
    _signin
    _expect_end 0 0 0
    t_eq "" "$(_said)" "what was printed"
}

# --- The session, once Seerr has signed the script in ---

# From the sign-in on, the program on Seerr's port is another: what ss shows is changed as the
# request of the sign-in is answered  $1 = plex | jellyfin  $2... = what listens from then on
_listener_changes_at_the_sign_in() {
    T_SIGNIN_PATH="/api/v1/auth/$1"
    shift
    T_LISTENS_THEN=("$@")
    # shellcheck disable=SC2329 # called by seerr.sh
    curl() {
        local rc=0
        _t_curl "$@" || rc=$?
        if [[ "${!#}" == *"$T_SIGNIN_PATH" ]]; then
            fake_listen_none
            fake_listen "${T_LISTENS_THEN[@]}"
        fi
        return "$rc"
    }
}

test_signin_sends_its_session_to_nobody_but_seerr() {
    # Seerr ends after the sign-in and another account listens on its port: every request from then
    # on would hand that account the session of Seerr's administrator
    _signin_plex
    _seerr_answers plex 1
    _listener_changes_at_the_sign_in plex 12345 - 1 10.0.0.5
    _signin
    _expect_failed
    _expect_sent "GET /settings/public" "POST /auth/plex"
    t_not_called '/api/v1/settings/plex'
    t_not_called '/api/v1/auth/logout'
    t_contains "$(_said)" "Seerr did not answer at http://10.0.0.5:12345"
    _expect_no_secret plextoken0123456789a
}

test_signin_with_a_password_sends_its_session_to_nobody_but_seerr() {
    # Another program of this account: it is not Seerr either
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    _listener_changes_at_the_sign_in jellyfin 12345 node 999 10.0.0.5
    _signin
    t_eq "1|0" "$RC|$MEDIA_BOOTSTRAPPED" "status and MEDIA_BOOTSTRAPPED"
    _expect_sent "GET /settings/public" "POST /auth/jellyfin"
    t_not_called '/api/v1/settings/jellyfin'
    t_not_called '/api/v1/settings/initialize'
    t_contains "$(_said)" "Seerr did not answer at http://10.0.0.5:12345"
    t_contains "$(_said)" "Seerr was not set up by this script, and the apps were not linked. The install is kept."
    _expect_nothing_leaked
}

test_media_api_asks_who_listens_only_while_a_session_is_held() {
    _signin_seerr
    _seerr_answers plex 1
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_JAR="$HOME/jar"
    fake_listen_none
    fake_listen 12345 - 1 10.0.0.5
    # Without a session a request holds no secret, and is sent
    MEDIA_SESSION=0
    _media_api GET /settings/public < /dev/null
    t_eq "200" "$HTTP_CODE" "the status without a session"
    t_not_called '^ss '
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_SESSION=1
    _media_api POST /settings/initialize < /dev/null
    t_eq "000||7" "$HTTP_CODE|$HTTP_BODY|$HTTP_EXIT" "the status, the reply and curl's status with a session"
    t_not_called '/api/v1/settings/initialize'
    t_called '^ss -Hltnp$'
    # Seerr is back: the same request is sent
    fake_listen_none
    fake_listen 12345 node "$SEERR_PID" 10.0.0.5
    _media_api POST /settings/initialize < /dev/null
    t_eq "200" "$HTTP_CODE" "the status once Seerr listens again"
    t_called '/api/v1/settings/initialize$'
}

# --- The address of the media server ---

test_signin_gives_the_subnet_address_that_is_known() {
    _signin_plex
    _seerr_answers plex 1
    # shellcheck disable=SC2034 # read by seerr.sh
    SUBNET_IP=10.109.3.254
    _signin
    _expect_end 0 1 0
    _expect_body 3 '{"ip":"10.109.3.254","port":9030,"useSsl":false}'
    t_not_called '^_resolve_subnet_ip$'
}

test_signin_looks_for_the_subnet_address_without_a_word() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    # shellcheck disable=SC2329 # called by seerr.sh
    _resolve_subnet_ip() {
        _t_record "_resolve_subnet_ip"
        _warn "what the search says"
        # shellcheck disable=SC2034 # read by seerr.sh
        SUBNET_IP=10.9.8.7
    }
    _signin
    _expect_end 0 1 0
    t_called '^_resolve_subnet_ip$'
    t_eq "10.9.8.7" "$(t_sent_body 2 | jq -r '.hostname')" "the address in the body"
    t_called '^curl .*http://10\.9\.8\.7:11104/System/Info/Public$'
    [[ "$(_said)" != *"what the search says"* ]] || _t_die "the search for the subnet address was shown"
}

# --- A Seerr that is set up, and one that was begun ---

test_signin_leaves_a_seerr_that_is_set_up_alone() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":true,"mediaServerType":1}'
    _signin
    _expect_end 0 0 0
    _expect_sent "GET /settings/public"
    t_eq 1 "$(_media_requests)" "requests"
    t_eq "" "$(_said)" "what was printed"
    _expect_no_secret
}

test_signin_jellyfin_that_seerr_has_already() {
    # A run that failed after its sign-in left the server in Seerr: Seerr then refuses an address
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":2}'
    fake_http_then 200 '{"initialized":true,"mediaServerType":2}'
    _signin
    _expect_end 0 1 0
    _expect_body 2 '{"username":"someone","password":"pass-WORD-123","email":"someone"}'
    t_not_called 'System/Info/Public'
    _expect_sent "GET /settings/public" "POST /auth/jellyfin" \
        "POST /settings/jellyfin/library/sync" "PUT /settings/jellyfin/library/1" "PUT /settings/jellyfin/library/2" \
        "POST /settings/jellyfin/sync" "POST /settings/initialize" "GET /settings/public"
}

test_signin_plex_that_seerr_has_already() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":1}'
    fake_http_then 200 '{"initialized":true,"mediaServerType":1}'
    _signin
    _expect_end 0 1 0
    _expect_body 2 '{"authToken":"plextoken0123456789a"}'
    _expect_body 3 '{"ip":"127.0.0.1","port":9030,"useSsl":false}'
}

test_signin_not_with_another_server_than_seerr_has() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":1}'
    _signin
    _expect_failed
    _expect_sent "GET /settings/public"
    t_contains "$(_said)" "Plex"
    t_not_called 'System/Info/Public'
    _expect_no_secret pass-WORD-123
}

test_signin_not_with_emby_where_seerr_has_jellyfin() {
    _signin_jellyfin emby 8096
    _seerr_answers jellyfin 3
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":2}'
    _signin
    _expect_failed
    _expect_sent "GET /settings/public"
    t_contains "$(_said)" "Jellyfin"
}

# --- No sign-in ---

test_signin_without_one_that_is_ready() {
    _signin_seerr
    _seerr_answers plex 1
    _signin
    t_eq "1|0" "$RC|$MEDIA_BOOTSTRAPPED" "status and MEDIA_BOOTSTRAPPED with nothing chosen"
    t_eq "1|0" "$(_said | grep -c 'NOTICE')|$(_said | grep -c 'WARNING')" "notice and warning boxes"
    t_contains "$(_said)" "browser"
    t_boxes_stand_alone "$(< "$HOME/.fake/said")"
    # Jellyfin without a password, and Plex without its token
    fake_media jellyfin 11104 active enabled
    _media_detect
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_USER="someone" MEDIA_PASSWORD=""
    _signin
    t_eq "1|0" "$RC|$MEDIA_BOOTSTRAPPED" "status and MEDIA_BOOTSTRAPPED without a password"
    fake_media plex 9030 active enabled
    _media_detect
    t_eq plex "$MEDIA_CHOICE"
    _signin
    t_eq "1|0" "$RC|$MEDIA_BOOTSTRAPPED" "status and MEDIA_BOOTSTRAPPED without a token"
    t_eq "1" "$(_said | grep -c 'NOTICE')" "notice boxes"
    t_not_called '^curl '
    t_nofile "$HOME/.fake/sent"
    t_eq "" "$(find "$HOME/.config/seerr" -name '.seerr-work.*')" "work files"
    _expect_nothing_leaked
}

test_signin_without_a_port_of_seerr() {
    # A request to an address without a port would go to the web server of the host
    local port
    _signin_plex
    _seerr_answers plex 1
    for port in "" "12a" "-1" " "; do
        # shellcheck disable=SC2034 # read by seerr.sh
        DET_PORT="$port"
        _signin
        _expect_failed
        t_contains "$(_said)" "Seerr did not answer: the port it listens on is not known"
        t_contains "$(_said)" "Check that Seerr is running (Status / Help), then run this again."
    done
    t_not_called '^curl '
    t_nofile "$HOME/.fake/sent"
}

# --- The end of the session ---

test_signin_leaves_a_session_with_jellyfin_to_its_cookie() {
    # Seerr would ask Jellyfin to delete the device of the sign-in, so it is not asked to end the
    # session: the cookie is removed, and with it the one way in
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    _signin
    _expect_end 0 1 0
    t_called '/api/v1/auth/jellyfin$'
    t_not_called '/auth/logout'
}

test_signin_leaves_a_session_with_emby_to_its_cookie_when_it_fails() {
    _signin_jellyfin emby 8096
    _seerr_answers jellyfin 3
    fake_http 'POST /api/v1/auth/jellyfin$' 200 '{"id":2,"permissions":32,"userType":3}'
    _signin
    _expect_failed
    _expect_sent "GET /settings/public" "POST /auth/jellyfin"
    t_contains "$(_said)" "somebody else signed in to this Seerr first"
    t_not_called '/auth/logout'
}

test_signin_that_was_interrupted_leaves_its_cookies_to_the_end_of_the_run() {
    local jar
    _signin_plex
    _seerr_answers plex 1
    _signin
    _expect_end 0 1 0
    # What an interrupt leaves behind: the file of the session, named as this sign-in named its own
    jar="$(grep -m1 -oE -- '--cookie-jar [^ ]+' "$HOME/.fake/calls")"
    jar="${jar#--cookie-jar }"
    t_eq "$CONFIG_DIR" "${jar%/*}" "the folder of the cookie jar"
    [[ "${jar##*/}" == "${WORK_PREFIX}cookies."?* ]] || _t_die "the cookie jar is not named as a work file: [$jar]"
    t_nofile "$jar"
    printf 'connect.sid\t%s\n' "$T_SESSION" > "$jar"
    # The run holds the lock, and ends
    _lock_acquire
    t_eq "0|1" "$?|$LOCK_HELD" "the lock"
    (_cleanup) > /dev/null 2>&1
    t_nofile "$jar"
    t_nofile "$LOCK_FILE"
    LOCK_HELD=0
}

# --- What fails ---

test_signin_seerr_does_not_answer() {
    _signin_plex
    _signin
    _expect_failed
    _expect_sent "GET /settings/public"
    t_contains "$(_said)" "Seerr did not answer at http://10.0.0.5:12345"
    t_contains "$(_said)" "Check that Seerr is running"
    _expect_no_secret
}

test_signin_seerr_answers_with_an_error() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'GET /api/v1/settings/public$' 500 '{"message":"boom"}'
    _signin
    _expect_failed
    _expect_sent "GET /settings/public"
    t_contains "$(_said)" "HTTP 500: boom"
}

test_signin_seerr_does_not_say_whether_it_is_set_up() {
    # Only Seerr's own "not set up" lets the sign-in go on
    _signin_plex
    _seerr_answers plex 1
    fake_http 'GET /api/v1/settings/public$' 200 '{"mediaServerType":4}'
    _signin
    _expect_failed
    _expect_sent "GET /settings/public"
}

# Seerr refuses the sign-in with Jellyfin or Emby, and nothing more is sent
# $1 = jellyfin | emby  $2 = the status  $3 = Seerr's reply
_jellyfin_refuses() {
    _signin_jellyfin "$1" 11104
    _seerr_answers jellyfin 2
    fake_http 'POST /api/v1/auth/jellyfin$' "$2" "$3"
    _signin
    _expect_failed
    _expect_sent "GET /settings/public" "POST /auth/jellyfin"
}

test_signin_jellyfin_answers_401() {
    # The one status that says the name or the password is wrong
    _jellyfin_refuses jellyfin 401 '{"message":"INVALID_CREDENTIALS"}'
    t_contains "$(_said)" "Jellyfin did not accept the name or the password (HTTP 401: INVALID_CREDENTIALS)"
    t_contains "$(_said)" "Open Media Server on the menu and type the password again."
}

# --- A password that the media server refused is forgotten ---
# At once, in the process that made the sign-in, so that nothing of the same action sends it again.
# The name is kept. Any other failure leaves the password as it was.

test_signin_forgets_a_password_that_the_server_refused() {
    _jellyfin_refuses jellyfin 401 '{"message":"INVALID_CREDENTIALS"}'
    t_eq "|someone|jellyfin" "$MEDIA_PASSWORD|$MEDIA_USER|$MEDIA_PASSWORD_REFUSED"
    ! _media_signin_ready || _t_die "a sign-in is still ready"
    ! _media_links_allowed || _t_die "the apps may still be linked"
    _expect_no_secret pass-WORD-123
    # What follows in the same action has no password to send
    rm -rf "$HOME/.fake/sent"
    : > "$HOME/.fake/calls"
    _signin
    t_eq 1 "$RC"
    t_contains "$(_said)" "This script has no sign-in with a media server ready"
    _expect_sent
    t_not_called '^curl '
}

test_signin_forgets_a_password_that_emby_refused() {
    _jellyfin_refuses emby 401 '{"message":"INVALID_CREDENTIALS"}'
    t_contains "$(_said)" "Emby did not accept the name or the password (HTTP 401: INVALID_CREDENTIALS)"
    t_eq "|someone|emby" "$MEDIA_PASSWORD|$MEDIA_USER|$MEDIA_PASSWORD_REFUSED"
    _expect_no_secret pass-WORD-123
}

test_signin_keeps_a_password_that_was_not_refused() {
    local reply status
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    # A name that is no administrator's, a Seerr that has another, an error, a server that does not
    # answer Seerr, and a Seerr that goes silent
    for reply in '403 {"message":"NOT_ADMIN"}' '403 {"message":"Access denied."}' '500 {"message":"boom"}' \
        '500 {"message":"CONNECTION_ERROR"}' '500 {"error":"No hostname provided."}' '400 {"message":"401"}' '000 '; do
        status="${reply%% *}"
        rm -rf "$HOME/.fake/sent"
        fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
        fake_http 'POST /api/v1/auth/jellyfin$' "$status" "${reply#* }"
        _signin
        _expect_failed
        _expect_sent "GET /settings/public" "POST /auth/jellyfin"
        t_eq "pass-WORD-123|" "$MEDIA_PASSWORD|$MEDIA_PASSWORD_REFUSED" "after [$reply]"
        _media_signin_ready || _t_die "the sign-in is no longer ready after [$reply]"
    done
    # A Seerr that could not be confirmed, and a server that does not run
    fake_listen_none; rm -rf "$HOME/.fake/sent"
    fake_listen 12345 - 1 10.0.0.5
    _signin
    _expect_failed
    t_eq "pass-WORD-123|" "$MEDIA_PASSWORD|$MEDIA_PASSWORD_REFUSED" "a Seerr that could not be confirmed"
    fake_listen_none
    fake_listen 12345 node "$SEERR_PID" 10.0.0.5
    fake_media jellyfin 11104 inactive enabled
    _signin
    _expect_failed
    t_contains "$(_said)" "Jellyfin is not running"
    t_eq "pass-WORD-123|" "$MEDIA_PASSWORD|$MEDIA_PASSWORD_REFUSED" "a server that does not run"
}

test_signin_with_plex_forgets_no_password() {
    # Plex signs in with its token: a 401 says nothing about a password that was typed for another server
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/auth/plex$' 401 '{"message":"INVALID_CREDENTIALS"}'
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_USER="someone" MEDIA_PASSWORD="pass-WORD-123"
    _signin
    _expect_failed
    t_eq "pass-WORD-123|" "$MEDIA_PASSWORD|$MEDIA_PASSWORD_REFUSED"
}

# The process of an action is not the process of the menu, which holds a copy of the password of
# its own. It is told through a file that holds one word and no secret, which it makes before the
# action and reads and removes after it.
test_signin_tells_the_process_of_the_menu_that_the_password_was_refused() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_http 'POST /api/v1/auth/jellyfin$' 401 '{"message":"INVALID_CREDENTIALS"}'
    _mark_replies
    _media_refused_open
    local file="$MEDIA_REFUSED_FILE"
    t_file "$file"
    t_eq "$HOME/.logs|600|700|" "${file%/*}|$(stat -c %a "$file")|$(stat -c %a "$HOME/.logs")|$(cat "$file")"
    # The process of an action, which ends as a run does: what it sets ends with it, and it leaves
    # the file to the process that made it
    ( trap _cleanup EXIT; _media_bootstrap ) > "$HOME/.fake/said" 2>&1
    t_eq "pass-WORD-123|" "$MEDIA_PASSWORD|$MEDIA_PASSWORD_REFUSED" "before the file is read"
    t_eq "refused" "$(cat "$file")" "the file"
    _media_refused_read
    t_eq "|someone|jellyfin" "$MEDIA_PASSWORD|$MEDIA_USER|$MEDIA_PASSWORD_REFUSED" "once the file is read"
    t_nofile "$file"
    t_eq "" "$MEDIA_REFUSED_FILE"
    _expect_no_secret pass-WORD-123
    # Read once more, there is nothing to read
    MEDIA_PASSWORD="another" MEDIA_PASSWORD_REFUSED=""
    _media_refused_read
    t_eq "another|" "$MEDIA_PASSWORD|$MEDIA_PASSWORD_REFUSED"
}

test_signin_that_fails_otherwise_tells_the_process_of_the_menu_nothing() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_http 'POST /api/v1/auth/jellyfin$' 403 '{"message":"NOT_ADMIN"}'
    _mark_replies
    _media_refused_open
    local file="$MEDIA_REFUSED_FILE"
    ( trap _cleanup EXIT; _media_bootstrap ) > "$HOME/.fake/said" 2>&1
    t_eq "" "$(cat "$file")" "the file"
    _media_refused_read
    t_eq "pass-WORD-123|" "$MEDIA_PASSWORD|$MEDIA_PASSWORD_REFUSED"
    t_nofile "$file"
    # Only the one word counts
    _media_refused_open
    printf 'refused or not\n' > "$MEDIA_REFUSED_FILE"
    _media_refused_read
    t_eq "pass-WORD-123|" "$MEDIA_PASSWORD|$MEDIA_PASSWORD_REFUSED"
    # A file that the action took away says nothing either
    _media_refused_open
    rm "$MEDIA_REFUSED_FILE"
    _media_refused_read
    t_eq "pass-WORD-123||" "$MEDIA_PASSWORD|$MEDIA_PASSWORD_REFUSED|$MEDIA_REFUSED_FILE"
}

test_signin_without_a_file_to_tell_the_menu_forgets_the_password_all_the_same() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_http 'POST /api/v1/auth/jellyfin$' 401 '{"message":"INVALID_CREDENTIALS"}'
    # shellcheck disable=SC2329 # called by seerr.sh
    mktemp() {
        [[ "$*" != *seerr-signin* ]] || return 1
        command mktemp "$@"
    }
    _media_refused_open
    t_eq "" "$MEDIA_REFUSED_FILE"
    _signin
    _expect_failed
    t_eq "|jellyfin" "$MEDIA_PASSWORD|$MEDIA_PASSWORD_REFUSED"
    _media_refused_read
    t_eq "" "$(find "$HOME/.logs" -name 'seerr-signin.*')"
}

# The file is removed by the process that made it, also when that ends before it read the file, and
# one that a killed run left a day ago is removed by the next
test_the_file_that_tells_the_menu_is_removed_however_the_run_ends() {
    fx_none
    ( trap _cleanup EXIT; _media_refused_open; printf '%s\n' "$MEDIA_REFUSED_FILE" > "$HOME/name"; exit 130 ) \
        > "$HOME/out" 2>&1
    t_eq 130 "$?"
    [[ "$(< "$HOME/name")" == "$HOME/.logs/seerr-signin."* ]] || _t_die "no file was made: [$(< "$HOME/name")]"
    t_nofile "$(< "$HOME/name")"
    # The process of an action does not remove it as it ends
    _media_refused_open
    local file="$MEDIA_REFUSED_FILE"
    ( trap _cleanup EXIT; exit 130 ) > "$HOME/out" 2>&1
    t_file "$file"
    # A second one takes the place of the first
    : > "$HOME/.logs/seerr-signin.old"
    touch -d '2 days ago' "$HOME/.logs/seerr-signin.old"
    : > "$HOME/.logs/seerr-signin.other"
    _media_refused_open
    t_nofile "$file"; t_nofile "$HOME/.logs/seerr-signin.old"
    t_file "$MEDIA_REFUSED_FILE"; t_file "$HOME/.logs/seerr-signin.other"
    t_eq 2 "$(find "$HOME/.logs" -name 'seerr-signin.*' | wc -l | tr -d ' ')" "files"
    _media_refused_drop
    t_eq "seerr-signin.other|" "$(find "$HOME/.logs" -name 'seerr-signin.*' -printf '%f\n')|$MEDIA_REFUSED_FILE"
}

test_signin_jellyfin_user_is_no_administrator_of_the_server() {
    _jellyfin_refuses emby 403 '{"message":"NOT_ADMIN"}'
    t_contains "$(_said)" "The name is not that of an administrator of Emby (HTTP 403: NOT_ADMIN)"
    t_contains "$(_said)" "Open Media Server on the menu and type the name and the password of an administrator of Emby."
    [[ "$(_said)" != *"did not accept"* ]] || _t_die "the password was said to be wrong"
}

test_signin_jellyfin_answers_403() {
    # Not a wrong password: Seerr has another administrator, or it refuses every request that changes it
    local reply
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    for reply in '{"message":"Access denied."}' '{"message":"invalid csrf token"}' '<html>reply-SECRET</html>' \
        '{"message":"not NOT_ADMIN"}' '{"error":"NOT_ADMIN"}'; do
        rm -rf "$HOME/.fake/sent"
        fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
        fake_http 'POST /api/v1/auth/jellyfin$' 403 "$reply"
        _signin
        _expect_failed
        _expect_sent "GET /settings/public" "POST /auth/jellyfin"
        t_contains "$(_said)" "Seerr refused the sign-in with Jellyfin (HTTP 403"
        t_contains "$(_said)" "complete the setup there"
        [[ "$(_said)" != *"did not accept"* && "$(_said)" != *"type the"* ]] ||
            _t_die "a 403 with [$reply] was taken for a wrong name or password"
    done
}

test_signin_jellyfin_after_a_sign_in_that_failed_says_to_restart_seerr() {
    # Seerr keeps the kind of server of a sign-in that failed, and from then on refuses every
    # sign-in that names an address, until it is started again
    _jellyfin_refuses jellyfin 500 '{"error":"No hostname provided.","detail":"reply-SECRET"}'
    t_contains "$(_said)" "only a restart"
    t_contains "$(_said)" "Restart Seerr (systemctl --user restart seerr), then run this again."
    [[ "$(_said)" != *"complete the setup there"* ]] || _t_die "the user was sent to a setup that cannot work"
    # Nothing of the reply is shown, not even the words that were known
    [[ "$(_said)" != *"No hostname provided"* && "$(_said)" != *"HTTP 500"* ]] || _t_die "the reply was shown"
    _expect_no_secret pass-WORD-123
}

test_signin_emby_after_a_sign_in_that_failed_says_to_restart_seerr() {
    _jellyfin_refuses emby 500 '{"error":"No hostname provided."}'
    t_contains "$(_said)" "Restart Seerr (systemctl --user restart seerr), then run this again."
}

test_signin_jellyfin_says_to_restart_seerr_for_those_words_alone() {
    local reply status
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    for reply in '500 {"error":"No hostname provided. And more."}' '500 {"error":"no hostname provided."}' \
        '500 {"message":"No hostname provided."}' '500 {"error":{"text":"No hostname provided."}}' \
        '500 ["No hostname provided.","reply-SECRET"]' '500 No hostname provided. reply-SECRET' \
        '400 {"error":"No hostname provided."}'; do
        status="${reply%% *}"
        rm -rf "$HOME/.fake/sent"
        fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
        fake_http 'POST /api/v1/auth/jellyfin$' "$status" "${reply#* }"
        _signin
        t_eq "1|0" "$RC|$MEDIA_BOOTSTRAPPED" "status and MEDIA_BOOTSTRAPPED after [$reply]"
        t_contains "$(_said)" "Seerr refused the sign-in with Jellyfin (HTTP $status"
        [[ "$(_said)" != *"Restart Seerr"* ]] || _t_die "[$reply] was taken for the state that a restart clears"
    done
}

test_signin_plex_is_not_told_to_restart_seerr_for_those_words() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/auth/plex$' 500 '{"error":"No hostname provided."}'
    _signin
    _expect_failed
    t_contains "$(_said)" "Seerr refused the sign-in with Plex (HTTP 500)"
    [[ "$(_said)" != *"Restart Seerr"* ]] || _t_die "a sign-in with Plex was taken for one with Jellyfin"
}

# After a restore that switched off the proxy of Seerr's network settings, a sign-in that fails where
# Seerr reaches outward names that proxy as the likely cause. Not after any other failure, and not
# without such a restore.
T_WITHOUT_PROXY="The restore switched off the proxy in Seerr's network settings, so Seerr made this sign-in without it"
test_signin_that_fails_after_the_proxy_was_switched_off_names_it_as_the_likely_cause() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/auth/plex$' 500 '{"message":"Unable to authenticate."}'
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_PROXY_SWITCHED_OFF=1
    _signin
    _expect_failed
    t_contains "$(_said)" "Seerr refused the sign-in with Plex (HTTP 500: Unable to authenticate.)"
    t_contains "$(_said)" "$T_WITHOUT_PROXY: where Seerr reaches Plex or plex.tv only through that proxy, that is the likely cause."
    t_eq 1 "$(grep -c 'likely cause' <<< "$(_said)")" "rows that name the proxy"
    t_boxes_stand_alone "$(cat "$HOME/.fake/said")"
}
# Seerr signed in, and then did not reach Plex
test_signin_that_does_not_reach_plex_after_the_proxy_was_switched_off_names_it_too() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/settings/plex$' 500 '{"message":"Unable to connect to Plex."}'
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_PROXY_SWITCHED_OFF=1
    _signin
    _expect_failed
    t_contains "$(_said)" "Seerr could not connect to Plex at 127.0.0.1:9030 (HTTP 500: Unable to connect to Plex.)"
    t_contains "$(_said)" "$T_WITHOUT_PROXY: where Seerr reaches Plex or plex.tv only through that proxy, that is the likely cause."
}
test_signin_with_jellyfin_that_fails_after_the_proxy_was_switched_off_names_jellyfin_alone() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_http 'POST /api/v1/auth/jellyfin$' 500 '{"message":"CONNECTION_ERROR"}'
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_PROXY_SWITCHED_OFF=1
    _signin
    _expect_failed
    t_contains "$(_said)" "$T_WITHOUT_PROXY: where Seerr reaches Jellyfin only through that proxy, that is the likely cause."
    [[ "$(_said)" != *"plex.tv"* ]] || _t_die "plex.tv was named for Jellyfin"
}
test_signin_names_no_proxy_for_what_a_proxy_cannot_cause() {
    # A password that Jellyfin refused is not the proxy's doing
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_http 'POST /api/v1/auth/jellyfin$' 401 '{"message":"Unauthorized"}'
    # shellcheck disable=SC2034 # read by seerr.sh
    MEDIA_PROXY_SWITCHED_OFF=1
    _signin
    _expect_failed
    [[ "$(_said)" != *"likely cause"* && "$(_said)" != *"$T_WITHOUT_PROXY"* ]] || _t_die "the proxy was named for a refused password"
}
test_signin_names_no_proxy_without_such_a_restore() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_http 'POST /api/v1/auth/jellyfin$' 500 '{"message":"CONNECTION_ERROR"}'
    _signin
    _expect_failed
    t_contains "$(_said)" "Jellyfin did not answer Seerr"
    [[ "$(_said)" != *"likely cause"* && "$(_said)" != *"$T_WITHOUT_PROXY"* ]] || _t_die "the proxy was named without a restore"
}

test_signin_seerr_refuses_with_a_message() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/auth/plex$' 500 '{"message":"Unable to authenticate."}'
    _signin
    _expect_failed
    _expect_sent "GET /settings/public" "POST /auth/plex"
    t_contains "$(_said)" "Seerr refused the sign-in with Plex (HTTP 500: Unable to authenticate.)"
    t_contains "$(_said)" "complete the setup there"
    _expect_no_secret plextoken0123456789a
}

test_signin_plex_account_has_no_access_to_a_seerr_with_an_administrator() {
    # Seerr answers so once it has an administrator and the account of the token is not let in.
    # The setup is then that administrator's to complete, and nobody else's.
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/auth/plex$' 403 '{"message":"Access denied."}'
    _signin
    _expect_failed
    _expect_sent "GET /settings/public" "POST /auth/plex"
    t_contains "$(_said)" "This Seerr has an administrator already, and the Plex account that Plex is signed in to here has no access to it (HTTP 403: Access denied.)"
    t_contains "$(_said)" "Only that administrator can go on"
    [[ "$(_said)" != *"complete the setup there"* ]] || _t_die "the user was told to complete a setup that is not theirs"
    [[ "$(_said)" != *"password"* ]] || _t_die "a password was asked for"
}

test_signin_plex_answers_403() {
    # Any other 403 says nothing about an administrator
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/auth/plex$' 403 '{"message":"invalid csrf token"}'
    _signin
    _expect_failed
    _expect_sent "GET /settings/public" "POST /auth/plex"
    t_contains "$(_said)" "Seerr refused the sign-in with Plex (HTTP 403: invalid csrf token)"
    t_contains "$(_said)" "complete the setup there"
    [[ "$(_said)" != *"administrator"* && "$(_said)" != *"password"* ]] || _t_die "an administrator or a password was named"
}

test_signin_shows_only_the_message_of_a_reply() {
    _signin_plex
    _seerr_answers plex 1
    local long shown
    long="$(printf 'x%.0s' {1..300})"
    fake_http 'POST /api/v1/auth/plex$' 500 \
        "{\"message\":\"line one\\nline\\ttwo \\u001b[31m$long\",\"errors\":[{\"path\":\"reply-SECRET-1\"}],\"plexToken\":\"reply-SECRET-2\"}"
    _signin
    _expect_failed
    shown="line one line two [31m$long"
    shown="${shown:0:200}"
    t_contains "$(_said)" "(HTTP 500: $shown)"
    [[ "$(< "$HOME/.fake/said")" != *reply-SECRET* ]] || _t_die "more of the reply was shown than its message"
    [[ "$(< "$HOME/.fake/said")" != *$'\033[31m'* ]] || _t_die "the message was printed with its control characters"
}

test_signin_shows_nothing_of_a_reply_without_a_message() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/auth/plex$' 502 '<html>reply-SECRET</html>'
    _signin
    _expect_failed
    t_contains "$(_said)" "Seerr refused the sign-in with Plex (HTTP 502)"
    [[ "$(< "$HOME/.fake/said")" != *reply-SECRET* ]] || _t_die "the reply was shown"
    # Nor of one whose message is no text
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
    fake_http 'POST /api/v1/auth/plex$' 500 '{"message":{"reply-SECRET":1},"error":"reply-SECRET"}'
    _signin
    _expect_failed
    t_contains "$(_said)" "Seerr refused the sign-in with Plex (HTTP 500)"
    [[ "$(< "$HOME/.fake/said")" != *reply-SECRET* ]] || _t_die "the reply was shown"
}

test_signin_shows_no_character_that_steers_a_terminal() {
    _signin_plex
    _seerr_answers plex 1
    t_eq "jq-" "$(jq --version | cut -c1-3)" "the real jq"
    # U+009B begins a command to a terminal as Esc [ does, U+202E turns the text that follows
    # around, and U+200B is not seen at all
    fake_http 'POST /api/v1/auth/plex$' 500 '{"message":"\u0007 one\u009b31mtwo\u202ethree\u200b\u0007 \r\nfour\u200f\n"}'
    _signin
    _expect_failed
    t_contains "$(_said)" "(HTTP 500: one 31mtwo three four)"
    ! LC_ALL=C grep -q -e $'\xc2\x9b' -e $'\xe2\x80\xae' -e $'\xe2\x80\x8b' -e $'\xe2\x80\x8f' -e $'\a' -e $'\r' "$HOME/.fake/said" ||
        _t_die "a character that steers a terminal was printed"
    # The 200 are characters, whatever each takes to write
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
    fake_http 'POST /api/v1/auth/plex$' 500 "{\"message\":\"$(printf 'é%.0s' {1..300})\"}"
    _signin
    _expect_failed
    t_contains "$(_said)" "(HTTP 500: $(printf 'é%.0s' {1..200}))"
}

test_signin_seerr_goes_silent_at_the_sign_in() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/auth/plex$' 000 ''
    _signin
    _expect_failed
    _expect_sent "GET /settings/public" "POST /auth/plex"
    t_contains "$(_said)" "Seerr did not answer at http://10.0.0.5:12345"
    t_contains "$(_said)" "Check that Seerr is running"
    _expect_no_secret plextoken0123456789a
}

test_signin_media_server_does_not_answer_seerr() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_http 'POST /api/v1/auth/jellyfin$' 404 '{"message":"INVALID_URL"}'
    _signin
    _expect_failed
    _expect_sent "GET /settings/public" "POST /auth/jellyfin"
    t_contains "$(_said)" "Jellyfin did not answer Seerr at http://127.0.0.1:11104/$(whoami)/jellyfin (HTTP 404: INVALID_URL)"
    t_contains "$(_said)" "Check that Jellyfin is running"
}

test_signin_media_server_does_not_answer_the_script() {
    # Nothing is sent to Seerr about a server whose base path cannot be found
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_http ":11104/" 000 ''
    _signin
    _expect_failed
    _expect_sent "GET /settings/public"
    t_contains "$(_said)" "Jellyfin did not answer at http://127.0.0.1:11104"
    t_contains "$(_said)" "Check that Jellyfin is running"
    _expect_no_secret pass-WORD-123
}

test_signin_media_server_without_a_port() {
    _signin_jellyfin emby 8096
    _seerr_answers jellyfin 3
    : > "$HOME/.install/.emby.lock"
    _signin
    _expect_failed
    _expect_sent "GET /settings/public"
    t_contains "$(_said)" "$HOME/.install/.emby.lock"
    t_contains "$(_said)" "Check that Emby is running"
    t_not_called 'System/Info/Public'
}

test_signin_plex_without_a_port() {
    # Found out before the sign-in, which would leave Seerr with an administrator and no server
    _signin_plex
    _seerr_answers plex 1
    rm "$HOME/.install/.plex.lock"
    _signin
    _expect_failed
    _expect_sent "GET /settings/public"
    t_contains "$(_said)" "$HOME/.install/.plex.lock"
    t_contains "$(_said)" "Check that Plex is running"
}

# The sign-in is answered with a user who is not Seerr's administrator  $1 = the reply
_somebody_else_signed_in_first() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/auth/plex$' 200 "$1"
    _signin
    _expect_failed
    # The session is ended, and nothing else is asked of Seerr
    _expect_sent "GET /settings/public" "POST /auth/plex" "POST /auth/logout"
    _expect_body 3 ""
    t_contains "$(_said)" "somebody else signed in to this Seerr first"
    _expect_no_secret plextoken0123456789a
}
test_signin_user_is_not_the_administrator() {
    _somebody_else_signed_in_first '{"id":2,"permissions":32,"userType":1}'
}
test_signin_user_with_other_rights_is_not_the_administrator() {
    # 2 is the administrator's bit: 4 + 8 + 32 + 1024 is without it
    _somebody_else_signed_in_first '{"id":2,"permissions":1068}'
}
test_signin_user_without_rights_is_not_the_administrator() {
    _somebody_else_signed_in_first '{}'
}
test_signin_administrator_with_other_rights() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/auth/plex$' 200 '{"id":1,"permissions":34}'
    _signin
    _expect_end 0 1 0
}

test_signin_plex_does_not_answer_seerr() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/settings/plex$' 500 '{"message":"Unable to connect to Plex."}'
    _signin
    _expect_failed
    _expect_sent "GET /settings/public" "POST /auth/plex" "POST /settings/plex" "POST /auth/logout"
    t_contains "$(_said)" "Seerr could not connect to Plex at 127.0.0.1:9030 (HTTP 500: Unable to connect to Plex.)"
    t_contains "$(_said)" "Check that Plex is running"
    _expect_no_secret plextoken0123456789a
}

test_signin_seerr_does_not_complete_its_setup() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/settings/initialize$' 403 '{"message":"You do not have permission to access this endpoint"}'
    _signin
    _expect_failed
    _expect_sent "GET /settings/public" "POST /auth/plex" "POST /settings/plex" \
        "POST /settings/plex/library/sync" "PUT /settings/plex/library/1" "PUT /settings/plex/library/2" \
        "POST /settings/plex/sync" "POST /settings/initialize" "POST /auth/logout"
    t_contains "$(_said)" "(HTTP 403: You do not have permission to access this endpoint)"
    t_contains "$(_said)" "complete the setup there"
    _expect_no_secret plextoken0123456789a
}

test_signin_seerr_is_still_not_set_up_afterwards() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
    _signin
    _expect_failed
    _expect_sent "GET /settings/public" "POST /auth/jellyfin" \
        "POST /settings/jellyfin/library/sync" "PUT /settings/jellyfin/library/1" "PUT /settings/jellyfin/library/2" \
        "POST /settings/jellyfin/sync" "POST /settings/initialize" "GET /settings/public"
    t_contains "$(_said)" "complete the setup there"
    _expect_no_secret pass-WORD-123
}

test_signin_does_not_mind_what_ending_the_session_answers() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/auth/logout$' 500 '{"message":"Error during logout process."}'
    _signin
    _expect_end 0 1 0
    fake_http 'POST /api/v1/auth/logout$' 000 ''
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":1}'
    fake_http_then 200 '{"initialized":true,"mediaServerType":1}'
    _signin
    _expect_end 0 1 0
}

# --- Libraries: a warning each, and Seerr is set up all the same ---

test_signin_library_that_will_not_enable() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'PUT /api/v1/settings/plex/library/2$' 404 '{"message":"Library does not exist."}'
    _signin
    _expect_end 0 1 1
    _expect_sent "GET /settings/public" "POST /auth/plex" "POST /settings/plex" \
        "POST /settings/plex/library/sync" "PUT /settings/plex/library/1" "PUT /settings/plex/library/2" \
        "POST /settings/plex/sync" "POST /settings/initialize" "GET /settings/public" "POST /auth/logout"
    t_contains "$(_said)" "Seerr did not enable 1 of the 2 libraries of Plex (HTTP 404: Library does not exist.)"
    t_contains "$(_said)" "Seerr is set up with Plex: 1 library enabled"
}

test_signin_no_library_that_will_enable() {
    _signin_jellyfin emby 8096
    _seerr_answers jellyfin 3
    fake_http 'PUT /api/v1/settings/jellyfin/library/' 500 '<html>reply-SECRET</html>'
    _signin
    _expect_end 0 1 1
    # With nothing enabled there is nothing to scan
    _expect_sent "GET /settings/public" "POST /auth/jellyfin" \
        "POST /settings/jellyfin/library/sync" "PUT /settings/jellyfin/library/1" "PUT /settings/jellyfin/library/2" \
        "POST /settings/initialize" "GET /settings/public"
    t_contains "$(_said)" "Seerr did not enable 2 of the 2 libraries of Emby (HTTP 500)"
    t_contains "$(_said)" "Seerr is set up with Emby: no library enabled"
    [[ "$(< "$HOME/.fake/said")" != *reply-SECRET* ]] || _t_die "the reply was shown"
}

test_signin_no_library() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/settings/plex/library/sync$' 200 '[]'
    _signin
    _expect_end 0 1 1
    # With nothing enabled there is nothing to scan
    _expect_sent "GET /settings/public" "POST /auth/plex" "POST /settings/plex" \
        "POST /settings/plex/library/sync" "POST /settings/initialize" "GET /settings/public" "POST /auth/logout"
    t_contains "$(_said)" "Seerr found no library in Plex"
    t_contains "$(_said)" "Seerr is set up with Plex: no library enabled"
}

test_signin_libraries_that_cannot_be_read() {
    _signin_jellyfin jellyfin 11104
    _seerr_answers jellyfin 2
    fake_http 'POST /api/v1/settings/jellyfin/library/sync$' 404 '{"message":"SYNC_ERROR_NO_LIBRARIES"}'
    _signin
    _expect_end 0 1 1
    _expect_sent "GET /settings/public" "POST /auth/jellyfin" \
        "POST /settings/jellyfin/library/sync" "POST /settings/initialize" "GET /settings/public"
    t_contains "$(_said)" "Seerr found no library in Jellyfin (HTTP 404: SYNC_ERROR_NO_LIBRARIES)"
    t_contains "$(_said)" "Seerr is set up with Jellyfin: no library enabled"
}

test_signin_scan_that_does_not_start() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/settings/plex/sync$' 500 '{"message":"no"}'
    _signin
    _expect_end 0 1 1
    t_contains "$(_said)" "The first scan of the libraries did not start (HTTP 500: no)"
    t_contains "$(_said)" "Seerr is set up with Plex: 2 libraries enabled"
    _expect_sent "GET /settings/public" "POST /auth/plex" "POST /settings/plex" \
        "POST /settings/plex/library/sync" "PUT /settings/plex/library/1" "PUT /settings/plex/library/2" \
        "POST /settings/plex/sync" "POST /settings/initialize" "GET /settings/public" "POST /auth/logout"
}

test_signin_scan_that_is_not_running() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/settings/plex/sync$' 200 '{"running":false,"progress":0,"total":0}'
    _signin
    _expect_end 0 1 1
    t_contains "$(_said)" "The first scan of the libraries did not start"
}

test_signin_library_id_is_encoded_in_the_address() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'POST /api/v1/settings/plex/library/sync$' 200 \
        '[{"id":"a b","name":"One"},{"id":"c/d?e&f","name":"Two"},{"id":7,"name":"Three"},{"name":"Without an id"},"no library"]'
    _signin
    _expect_end 0 1 0
    _expect_sent "GET /settings/public" "POST /auth/plex" "POST /settings/plex" \
        "POST /settings/plex/library/sync" "PUT /settings/plex/library/a%20b" \
        "PUT /settings/plex/library/c%2Fd%3Fe%26f" "PUT /settings/plex/library/7" \
        "POST /settings/plex/sync" "POST /settings/initialize" "GET /settings/public" "POST /auth/logout"
    t_contains "$(_said)" "Seerr is set up with Plex: 3 libraries enabled"
}

# --- After an install: the sign-in, then the apps -----------------------------

# Run what follows an install and set RC. The apps that were found are given here, and in place of
# the links stands a note of the call: what the run says of the login options by then, and whether
# the lock is still held.  $1 = the apps that were found, "" for none  $2 = the tick for the apps
# $3 = 1 for a Seerr that this run installed anew; left out, nothing is said of that
_finish() {
    T_APPS="$1"
    RC=0
    # shellcheck disable=SC2329 # called by seerr.sh
    _detect_installed_apps_label() {
        printf '%s' "$T_APPS"
    }
    # shellcheck disable=SC2329 # called by seerr.sh
    _action_auto_config() {
        _t_record "links: login defaults $SETTINGS_LOGIN_DEFAULTS, lock $LOCK_HELD"
    }
    # shellcheck disable=SC2034 # read by seerr.sh
    GAP_OPEN=0
    _media_finish "$2" ${3:+"$3"} > "$HOME/.fake/said" 2>&1 || RC=$?
}

# Check how it ended: its status, the boxes it drew, and that it let go of the lock
# $1 = how many notice boxes  $2 = how many warning boxes
_expect_finished() {
    t_eq 0 "$RC" "status of _media_finish, which printed [$(_said)]"
    t_eq "$1|$2" "$(_said | grep -c 'NOTICE')|$(_said | grep -c 'WARNING')" "notice and warning boxes in [$(_said)]"
    t_boxes_stand_alone "$(< "$HOME/.fake/said")"
    # shellcheck disable=SC2154 # set by seerr.sh
    t_eq "0" "$LOCK_HELD" "LOCK_HELD"
    t_nofile "$LOCK_FILE"
    t_eq "0" "$SETTINGS_LOGIN_DEFAULTS" "SETTINGS_LOGIN_DEFAULTS"
    t_eq "" "$(find "$HOME/.config/seerr" -name '.seerr-work.*' 2> /dev/null)" "work files left behind"
}

# Seerr says that it is not set up as often as it is asked before it says that it is
# $1 = how often
_not_set_up_times() {
    local n
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
    for ((n = 1; n < $1; n++)); do
        fake_http_then 200 '{"initialized":false,"mediaServerType":4}'
    done
    fake_http_then 200 '{"initialized":true,"mediaServerType":1}'
}

test_finish_links_the_apps_of_a_seerr_that_is_set_up() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":true,"mediaServerType":1}'
    _finish "Radarr" 1
    _expect_finished 0 0
    # It is not signed in to, and keeps the login options it has
    t_nofile "$HOME/.fake/sent"
    t_called '^links: login defaults 0, lock 0$'
    t_eq "" "$(_said)" "what was printed"
}

test_finish_leaves_a_seerr_that_is_set_up_alone_without_the_tick() {
    _signin_plex
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":true,"mediaServerType":1}'
    _finish "Radarr" 0
    _expect_finished 0 0
    t_not_called '^links:'
    _finish "" 1
    _expect_finished 0 0
    t_not_called '^links:'
    t_nofile "$HOME/.fake/sent"
}

test_finish_signs_in_and_then_links_the_apps() {
    _signin_plex
    _seerr_answers plex 1
    # Asked here, then by the sign-in, which sets it up
    _not_set_up_times 2
    _finish "Radarr, Sonarr" 1
    _expect_finished 0 0
    _expect_sent "GET /settings/public" "POST /auth/plex" "POST /settings/plex" \
        "POST /settings/plex/library/sync" "PUT /settings/plex/library/1" "PUT /settings/plex/library/2" \
        "POST /settings/plex/sync" "POST /settings/initialize" "GET /settings/public" "POST /auth/logout"
    t_contains "$(_said)" "Seerr is set up with Plex: 2 libraries enabled"
    # The links are made with the login options of a Seerr this run set up, once the lock is let go of
    t_called '^links: login defaults 1, lock 0$'
    t_eq 1 "$MEDIA_BOOTSTRAPPED" "MEDIA_BOOTSTRAPPED"
}

test_finish_signs_in_when_the_apps_are_not_to_be_linked() {
    _signin_plex
    _seerr_answers plex 1
    _not_set_up_times 2
    _finish "Radarr" 0
    _expect_finished 0 0
    t_contains "$(_said)" "Seerr is set up with Plex: 2 libraries enabled"
    t_not_called '^links:'
}

test_finish_signs_in_when_no_app_was_found() {
    _signin_plex
    _seerr_answers plex 1
    _not_set_up_times 2
    _finish "" 1
    _expect_finished 0 0
    t_contains "$(_said)" "Seerr is set up with Plex: 2 libraries enabled"
    t_not_called '^links:'
}

test_finish_holds_the_lock_while_it_signs_in() {
    _signin_plex
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
    # shellcheck disable=SC2329 # called by seerr.sh
    _media_bootstrap() {
        _t_record "sign-in: lock $LOCK_HELD $([[ -e "$LOCK_FILE" ]] && printf 'there')"
        MEDIA_BOOTSTRAPPED=0
        return 1
    }
    _finish "Radarr" 1
    _expect_finished 0 0
    t_called '^sign-in: lock 1 there$'
    t_not_called '^links:'
}

test_finish_without_a_sign_in_says_what_to_do() {
    _signin_seerr
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
    _finish "Radarr, Sonarr" 1
    _expect_finished 1 0
    t_contains "$(_said)" "Seerr is not set up yet"
    t_contains "$(_said)" "administrator"
    t_contains "$(_said)" "Radarr, Sonarr"
    t_contains "$(_said)" '"Auto-Configure Apps"'
    t_not_called '^links:'
    t_nofile "$HOME/.fake/sent"
    # Asked three times at the most before, and once after
    t_eq 2 "$(_media_requests)" "requests"
}

test_finish_without_a_sign_in_says_nothing_of_apps_that_were_not_to_be_linked() {
    _signin_seerr
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
    _finish "Radarr" 0
    _expect_finished 1 0
    t_contains "$(_said)" "Seerr is not set up yet"
    t_eq "" "$(_said | grep -E 'Radarr|Auto-Configure' || true)" "rows about the apps"
    _finish "" 1
    _expect_finished 1 0
    t_eq "" "$(_said | grep -E 'not linked|Auto-Configure' || true)" "rows about the apps"
    t_not_called '^links:'
}

test_finish_sign_in_that_fails_keeps_the_install_and_links_nothing() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":false,"mediaServerType":4}'
    fake_http 'POST /api/v1/auth/plex$' 500 '{"message":"boom"}'
    _finish "Radarr" 1
    _expect_finished 0 1
    t_contains "$(_said)" "Seerr refused the sign-in with Plex (HTTP 500: boom)"
    t_contains "$(_said)" "Seerr was not set up by this script, and the apps were not linked. The install is kept."
    t_not_called '^links:'
    _expect_no_secret plextoken0123456789a
}

# Whoever signs in first is Seerr's administrator. Where Seerr was not set up when it was asked
# first and is set up afterwards, and this run did not do it, somebody else did.

test_finish_seerr_that_somebody_else_set_up_before_the_sign_in() {
    _signin_plex
    _seerr_answers plex 1
    # Asked here, and set up by the time the sign-in asks
    _not_set_up_times 1
    _finish "Radarr" 1
    _expect_finished 0 1
    _expect_sent "GET /settings/public"
    t_contains "$(_said)" "Seerr was set up by someone else while this ran"
    t_contains "$(_said)" "the apps were not linked"
    t_contains "$(_said)" "check who its administrator is"
    t_contains "$(_said)" '"Auto-Configure Apps Now"'
    t_not_called '^links:'
    t_eq 0 "$MEDIA_BOOTSTRAPPED" "MEDIA_BOOTSTRAPPED"
}

test_finish_seerr_that_somebody_else_set_up_after_a_sign_in_that_failed() {
    _signin_plex
    _seerr_answers plex 1
    _not_set_up_times 2
    # Somebody else signed in first, and goes on to complete the setup
    fake_http 'POST /api/v1/auth/plex$' 200 '{"id":2,"permissions":32,"userType":1,"displayName":"someone"}'
    _finish "Radarr" 1
    _expect_finished 0 2
    t_contains "$(_said)" "somebody else signed in to this Seerr first"
    t_contains "$(_said)" "Seerr was set up by someone else while this ran"
    t_not_called '^links:'
}

test_finish_seerr_that_somebody_else_set_up_while_no_sign_in_was_ready() {
    _signin_seerr
    _not_set_up_times 1
    _finish "Radarr" 1
    _expect_finished 1 1
    t_contains "$(_said)" "Seerr is not set up yet"
    t_contains "$(_said)" "Seerr was set up by someone else while this ran"
    t_not_called '^links:'
    # Said also where no app was to be linked: who the administrator is matters all the same
    _not_set_up_times 1
    _finish "" 1
    _expect_finished 1 1
    t_contains "$(_said)" "Seerr was set up by someone else while this ran"
    t_eq "" "$(_said | grep -E 'not linked|Auto-Configure' || true)" "rows about the apps"
}

# The tick for the apps stays on, so the next "Reinstall / Update" would link them as
# "Auto-Configure Apps Now" does: the warning names both
test_finish_seerr_that_somebody_else_set_up_names_every_action_that_links_the_apps() {
    _signin_seerr
    _not_set_up_times 1
    _finish "Radarr" 1
    _expect_finished 1 1
    t_contains "$(_said)" "check who its administrator is before you run"
    t_contains "$(_said)" '"Auto-Configure Apps Now"'
    t_contains "$(_said)" '"Reinstall / Update"'
    # A new Seerr that is set up when it is first asked gets the same words
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":true,"mediaServerType":1}'
    _finish "Radarr" 1 1
    _expect_finished 0 1
    t_contains "$(_said)" '"Auto-Configure Apps Now"'
    t_contains "$(_said)" '"Reinstall / Update"'
}

test_finish_seerr_that_does_not_say_whether_it_is_set_up() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'GET /api/v1/settings/public$' 500 '{"message":"boom"}'
    echo '{broken' > "$HOME/.config/seerr/settings.json"
    _finish "Radarr" 1
    _expect_finished 0 1
    t_contains "$(_said)" "Seerr's setup could not be read"
    t_contains "$(_said)" "did not sign in to Seerr and did not link the apps"
    t_nofile "$HOME/.fake/sent"
    t_not_called '^links:'
    # Three times before, two seconds apart, and once after
    t_eq 4 "$(_media_requests)" "requests"
    t_eq 2 "$(grep -c '^sleep 2$' "$HOME/.fake/calls")" "waits"
}

# Where no app was to be linked here, nothing is said of links: the tick is off, or an update wrote
# them inside its change, and "did not link the apps" would be untrue of that
test_finish_seerr_that_does_not_say_whether_it_is_set_up_says_nothing_of_links_that_were_not_to_be_made() {
    _signin_plex
    _seerr_answers plex 1
    fake_http 'GET /api/v1/settings/public$' 500 '{"message":"boom"}'
    echo '{broken' > "$HOME/.config/seerr/settings.json"
    _finish "Radarr" 0
    _expect_finished 0 1
    t_contains "$(_said)" "Seerr's setup could not be read, so this script did not sign in to Seerr."
    t_contains "$(_said)" "Check that Seerr is running (Status / Help)."
    t_eq "" "$(_said | grep -E 'link|Auto-Configure' || true)" "rows about the apps"
    _finish "" 1
    _expect_finished 0 1
    t_eq "" "$(_said | grep -E 'link|Auto-Configure' || true)" "rows about the apps, with none found"
    t_nofile "$HOME/.fake/sent"
    t_not_called '^links:'
}

test_finish_seerr_that_answers_too_late_is_not_linked() {
    # Nothing was known when it was asked first, so nothing says who set it up
    _signin_plex
    _seerr_answers plex 1
    fake_http 'GET /api/v1/settings/public$' 500 '{"message":"boom"}'
    fake_http_then 500 '{"message":"boom"}'
    fake_http_then 500 '{"message":"boom"}'
    fake_http_then 200 '{"initialized":true,"mediaServerType":1}'
    echo '{broken' > "$HOME/.config/seerr/settings.json"
    _finish "Radarr" 1
    _expect_finished 0 1
    t_contains "$(_said)" "Seerr's setup could not be read"
    t_nofile "$HOME/.fake/sent"
    t_not_called '^links:'
}

test_finish_seerr_that_no_longer_says_it_is_set_up() {
    _signin_plex
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":true,"mediaServerType":1}'
    fake_http_then 500 '{"message":"boom"}'
    echo '{broken' > "$HOME/.config/seerr/settings.json"
    _finish "Radarr" 1
    _expect_finished 0 1
    t_contains "$(_said)" "Seerr no longer says that it is set up, so the apps were not linked"
    t_contains "$(_said)" '"Auto-Configure Apps Now"'
    t_not_called '^links:'
    # Nothing was to be linked: nothing is said
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":true,"mediaServerType":1}'
    fake_http_then 500 '{"message":"boom"}'
    _finish "Radarr" 0
    _expect_finished 0 0
    t_eq "" "$(_said)" "what was printed"
}

test_finish_ends_while_another_copy_of_the_script_runs() {
    _signin_plex
    _seerr_answers plex 1
    # shellcheck disable=SC2154 # set by seerr.sh
    mkdir -p "$BACKUP_ROOT"
    echo "4321 500" > "$LOCK_FILE"
    fake_proc_stat 4321 500
    # shellcheck disable=SC2329 # called by seerr.sh
    kill() {
        [[ "$1" == "-0" ]]
    }
    (_finish "Radarr" 1)
    t_eq 1 "$?" "status"
    t_contains "$(_said)" "Another copy of seerr.sh is changing this install"
    t_nofile "$HOME/.fake/sent"
    t_not_called '^links:'
    t_eq "4321 500" "$(< "$LOCK_FILE")" "the lock of the other copy"
}
# A Seerr that this run installed anew has no data from before, so nobody but this run can have set
# it up rightly. Where it says that it is set up when it is first asked, somebody else did.

test_finish_new_seerr_that_is_set_up_when_it_is_first_asked_was_set_up_by_somebody_else() {
    _signin_plex
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":true,"mediaServerType":1}'
    _finish "Radarr" 1 1
    _expect_finished 0 1
    t_contains "$(_said)" "Seerr was set up by someone else while this ran, so the apps were not linked"
    t_contains "$(_said)" "check who its administrator is"
    t_not_called '^links:'
    t_nofile "$HOME/.fake/sent"
    # Said without the tick as well: who the administrator is matters all the same
    _finish "Radarr" 0 1
    _expect_finished 0 1
    t_contains "$(_said)" "Seerr was set up by someone else while this ran."
    t_eq "" "$(_said | grep -E 'not linked|Auto-Configure' || true)" "rows about the apps"
    t_not_called '^links:'
}

test_finish_new_seerr_is_signed_in_to_and_linked_as_any_other() {
    _signin_plex
    _seerr_answers plex 1
    _not_set_up_times 2
    _finish "Radarr, Sonarr" 1 1
    _expect_finished 0 0
    t_contains "$(_said)" "Seerr is set up with Plex: 2 libraries enabled"
    t_called '^links: login defaults 1, lock 0$'
}

# A Seerr that stays in use over an update is not new: set up when it is first asked is what it was
# before, and it is linked as it always was
test_finish_seerr_that_is_not_new_is_linked_when_it_is_set_up() {
    _signin_plex
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":true,"mediaServerType":1}'
    _finish "Radarr" 1 0
    _expect_finished 0 0
    t_called '^links: login defaults 0, lock 0$'
    t_eq "" "$(_said)" "what was printed"
}

# An update could not read whether Seerr was set up before it. Nobody can say afterwards who set it
# up, so it gets no links: but nothing says that somebody else did, and the warning does not say so.
test_finish_seerr_whose_setup_could_not_be_read_before_is_not_said_to_be_somebody_elses() {
    _signin_plex
    fake_http 'GET /api/v1/settings/public$' 200 '{"initialized":true,"mediaServerType":1}'
    _finish "Radarr" 1 2
    _expect_finished 0 1
    t_contains "$(_said)" "Seerr's setup could not be read before the update, so the apps were not linked."
    t_contains "$(_said)" '"Auto-Configure Apps Now" links them'
    t_contains "$(_said)" "If this Seerr is your own"
    t_eq "" "$(_said | grep -E 'someone else|somebody else' || true)" "rows about somebody else"
    t_not_called '^links:'
    t_nofile "$HOME/.fake/sent"
    # Without an app to link nothing is said of the apps
    _finish "Radarr" 0 2
    _expect_finished 0 1
    t_contains "$(_said)" "Seerr's setup could not be read before the update."
    t_contains "$(_said)" "check that you are its administrator"
    t_eq "" "$(_said | grep -E 'not linked|Auto-Configure|someone else' || true)" "rows about the apps or somebody else"
    t_not_called '^links:'
}

test_finish_seerr_whose_setup_could_not_be_read_before_and_is_set_up_while_this_runs_was_set_up_by_somebody_else() {
    _signin_plex
    _seerr_answers plex 1
    # Not set up when it is first asked, and set up by the time the sign-in asks
    _not_set_up_times 1
    _finish "Radarr" 1 2
    _expect_finished 0 1
    t_contains "$(_said)" "Seerr was set up by someone else while this ran"
    t_eq "" "$(_said | grep -F 'could not be read' || true)" "rows about what could not be read"
    t_not_called '^links:'
}

test_finish_seerr_whose_setup_could_not_be_read_before_is_signed_in_to_when_it_is_not_set_up() {
    _signin_plex
    _seerr_answers plex 1
    _not_set_up_times 2
    _finish "Radarr, Sonarr" 1 2
    _expect_finished 0 0
    t_contains "$(_said)" "Seerr is set up with Plex: 2 libraries enabled"
    t_called '^links: login defaults 1, lock 0$'
}
