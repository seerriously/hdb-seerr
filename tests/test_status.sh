#!/bin/bash
# Status / Help: what it prints, the advice at its end, and that it changes nothing. Also the quick
# check behind the menu's notice.
# shellcheck source=tests/lib.sh
# shellcheck disable=SC2317,SC2329 # tests and their stubs are called by tests/run.sh and seerr.sh

# Seerr answers on its own port
_t_seerr_answers() {
    fake_http 127.0.0.1:12345/api/v1/status 200 '{"version":"3.5.2"}'
    fake_http 127.0.0.1:12345/api/v1/settings/public 200 '{"initialized":true}'
}

s_healthy_proxy() {
    fx_ours proxy
    fake_unit seerr.service active enabled 4242 0
    fake_unit seerr-proxy.service active enabled 4300 0
    jq '.network.trustProxy=true' "$HOME/.config/seerr/settings.json" > "$HOME/t" &&
        mv "$HOME/t" "$HOME/.config/seerr/settings.json"
    fake_http /api/v1/status 200 '{"version":"3.5.2"}'
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
    fake_listen 5054 node 4300
    # While its unit runs, Seerr is the program on its port: only then is it asked about its setup
    fake_seerr_listens
    loginctl() { echo "Linger=yes"; }
}

s_healthy_standalone() {
    fx_ours standalone
    fake_unit seerr.service active enabled 4242 0
    fake_http /api/v1/status 200 '{"version":"3.5.2"}'
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
    fake_seerr_listens
    loginctl() { echo "Linger=yes"; }
}

# A name and its value as Status / Help prints them  $1 = name  $2 = value
_t_field() {
    printf '  %s%-15s%s %s' "$C_TEXT" "$1:" "$C_RESET" "$2"
}

# Every file and folder of the sandbox HOME, with the content of each file
_t_tree() {
    (cd "$HOME" && find . -not -path './.fake*' | sort && find . -type f -not -path './.fake/*' | sort | xargs cksum)
}

# No call that starts, stops or changes anything. The one privileged call allowed asks box for
# Ombi's state.
_t_no_state_change() {
    t_not_called '^systemctl( --user)? (start|stop|restart|enable|disable|daemon-reload|reload|reset-failed|mask|kill)( |$)'
    # Asking whether a process is there (kill -0) sends it nothing
    t_eq "" "$(grep -E '^(pkill|kill) ' "$HOME/.fake/calls" 2> /dev/null | grep -v '^kill -0 ' || true)" "signals sent"
    t_not_called '^loginctl (enable|disable)'
    t_eq "" "$(grep '^sudo ' "$HOME/.fake/calls" | grep -v '^sudo -n box status ombi$' || true)"
}

# What a killed run leaves behind: none of it may be touched by looking
_t_leftovers_of_a_killed_run() {
    mkdir -p "$BACKUP_ROOT/20260101-000000-update.partial" "$BACKUP_ROOT/replaced-20260101-000000/config-home"
    echo 'PHASE=changing' > "$MARKER_FILE"
    echo 'seerr' > "$STOPPED_FILE"
    echo 'enable start' > "$OMBI_OFF_FILE"
    echo 1 > "$LOCK_FILE"
    echo KEPT > "$BACKUP_ROOT/replaced-20260101-000000/config-home/settings.json"
}

test_status_names_ombi_and_the_fix() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service active enabled 4300 0; fake_ombi 1
    _t_seerr_answers
    local out; out="$(_action_status)"
    t_contains "$out" "SUBPATH PROXY"; t_contains "$out" "running again and holding port 5054"
    t_contains "$out" "Swizzin panel"; t_contains "$out" 'Start with: run "Configure Subpath Proxy"'
}

test_status_all_passing_gives_the_cache_advice() {
    s_healthy_proxy; local out; out="$(_action_status)"
    t_contains "$out" "clear its cache and cookies"; t_contains "$out" "$(_t_field "Open Seerr at" "https://host.test$OMBI_BASE_PATH")"
    t_eq "" "$(grep 'problem' <<< "$out" || true)"
    t_contains "$out" "Browsers keep pages from Ombi and from the moments Seerr was still starting."
}

# Where to open Seerr is the first thing on the page, in every mode and with a problem too
test_status_begins_with_the_address_to_open_seerr_at() {
    s_start() { _action_status | t_shown | sed '/^$/d' | head -n "$1"; }
    s_healthy_proxy
    t_eq "  Open Seerr at:  https://host.test$OMBI_BASE_PATH"$'\n'"  SEERR" "$(s_start 2)" "behind the proxy"
    fake_unit seerr.service failed enabled
    t_eq "  Open Seerr at:  https://host.test$OMBI_BASE_PATH" "$(s_start 1)" "with a problem"
    # On one address it is reached through a tunnel, and the command is there
    s_healthy_standalone; rm -f "$HOME/.config/systemd/user/seerr-proxy.service"
    t_eq "  Open Seerr at:  http://10.0.0.5:12345"$'\n'"  From elsewhere: ssh -L 12345:10.0.0.5:12345 $(whoami)@host.test"$'\n'"  Then open:      http://localhost:12345"$'\n'"  SEERR" "$(s_start 4)" "the subnet address"
    # On every interface: the name of the host
    sed -i '/^HOST=/d' "$HOME/seerr/env.conf"
    t_eq "  Open Seerr at:  http://host.test:12345"$'\n'"  SEERR" "$(s_start 2)" "every interface"
    # Without a port there is no address to name, and the check says what is wrong
    sed -i 's/^PORT=.*/PORT=nothing/' "$HOME/seerr/env.conf"
    t_eq "  SEERR" "$(s_start 1)" "no port"
    fx_none; rm -rf "$HOME/seerr" "$HOME/.config/seerr" "$HOME/.config/systemd/user/seerr.service"
    [[ "$(_action_status)" != *"Open Seerr at"* ]] || _t_die "an address without an install"
}

# A cookie that an HTTPS page of the host left keeps the sign-in over plain HTTP at the same name from
# working. The way out is said only where Seerr is opened at that name over plain HTTP.
test_status_explains_the_old_cookie_where_seerr_is_opened_at_the_host_name() {
    local out
    s_healthy_standalone; rm -f "$HOME/.config/systemd/user/seerr-proxy.service"
    [[ "$(_action_status)" != *"connect.sid"* ]] || _t_die "said of a Seerr on the subnet address"
    sed -i '/^HOST=/d' "$HOME/seerr/env.conf"
    out="$(_action_status)"
    t_contains "$out" "connect.sid"; t_contains "$out" "https://host.test"; t_contains "$out" "private window"
    t_contains "$(_print_ready 0)" 'If signing in fails there, see "Status / Help"'
    s_healthy_proxy
    [[ "$(_action_status)" != *"connect.sid"* ]] || _t_die "said behind the proxy"
}

# Seerr and the proxy on the subnet address: every line names the address in use, and nothing is a problem
test_status_names_the_subnet_address_when_seerr_and_the_proxy_are_on_it() {
    s_healthy_proxy
    sed -i 's/^HOST=.*/HOST=10.0.0.5/' "$HOME/seerr/env.conf"
    sed -i 's|^Environment=BASE_PATH=.*|&\nEnvironment=TARGET_HOST=10.0.0.5\nEnvironment=LISTEN_HOST=10.0.0.5|' "$HOME/.config/systemd/user/seerr-proxy.service"
    local out; out="$(_action_status)"
    t_eq "" "$(grep -E 'problem|Why:|Fix:' <<< "$out" || true)"
    t_contains "$out" "port 12345 on"; t_contains "$out" "10.0.0.5:12345/api/v1/status"
    t_contains "$out" "10.0.0.5:5054"; t_contains "$out" "match the configuration above"
    # The proxy is asked where it always listens, and at the second address it is to listen on
    t_called "^curl .*http://127\.0\.0\.1:5054$OMBI_BASE_PATH/api/v1/status"
    t_called "^curl .*http://10\.0\.0\.5:5054$OMBI_BASE_PATH/api/v1/status"; t_contains "$out" "Proxy answers        http://10.0.0.5:5054"
    t_called '^curl .*http://10\.0\.0\.5:12345/api/v1/status'
    t_not_called '^curl .*http://127\.0\.0\.1:12345/'
}

# --- What is configured behind the proxy, and the fallback apart from it ------------

# Seerr and the proxy as the option "Subnet Everywhere" leaves them
s_healthy_subnet() {
    s_healthy_proxy
    sed -i 's/^HOST=.*/HOST=10.0.0.5/' "$HOME/seerr/env.conf"
    sed -i 's|^Environment=BASE_PATH=.*|&\nEnvironment=TARGET_HOST=10.0.0.5\nEnvironment=LISTEN_HOST=10.0.0.5|' "$HOME/.config/systemd/user/seerr-proxy.service"
}

# The page as it is read, from the heading of the proxy on. What it writes as an error is left in
# $HOME/err.
s_proxy_part() {
    _action_status 2> "$HOME/err" | sed -e 's/\x1b\[[0-9;]*[mK]//g' | sed -n '/^  SUBPATH PROXY$/,$p'
}

# A row of a check as it is read  $1 = mark  $2 = name  $3 = detail
s_row() {
    printf '  %s  %-20s %s\n' "$1" "$2" "$3"
}

# A name and its value above the checks of the proxy  $1 = name  $2 = value
s_set() {
    printf '  %-23s %s\n' "$1" "$2"
}

# Loopback: what is configured first, every address 127.0.0.1, one row for the answer of the proxy
test_status_states_what_is_configured_behind_the_proxy_on_loopback() {
    s_healthy_proxy
    local part base="$OMBI_BASE_PATH"
    part="$(s_proxy_part)"; t_eq "" "$(cat "$HOME/err")"
    t_eq "$(
        printf '  SUBPATH PROXY\n'
        s_set "Mode" "Loopback"
        s_set "Seerr listens on" "127.0.0.1:12345"
        s_set "Proxy listens on" "127.0.0.1:5054"
        s_set "Proxy serves" "$base"
        printf '\n'
        s_row "$G_CHECK" "Ombi route" "port 5054"
        s_row "$G_CHECK" "Ombi" "not enabled and not running"
        s_row "$G_CHECK" "Proxy service" "enabled and running"
        s_row "$G_CHECK" "Proxy settings" "match the configuration above"
        s_row "$G_CHECK" "Proxy port" "port 5054 is held by this script's proxy"
        s_row "$G_CHECK" "Trust proxy" "on"
        s_row "$G_CHECK" "Proxy answers" "http://127.0.0.1:5054$base/api/v1/status"
        s_row "$G_CHECK" "Public address" "https://host.test$base/api/v1/status"
    )" "$(head -n 14 <<< "$part")"
    local out; out="$(_action_status)"
    [[ "$out" != *"FALLBACK"* && "$out" != *"Kept so"* && "$out" != *"Proxy on 127.0.0.1"* ]] || _t_die "a fallback on loopback"
    [[ "$out" != *"10.0.0.5"* ]] || _t_die "a subnet address on loopback"
    t_boxes_stand_alone "$out"
}

# Subnet Everywhere: the subnet address alone above, and 127.0.0.1 under a heading of its own, with
# what it is kept for in a box
test_status_states_the_subnet_configuration_and_keeps_the_fallback_apart() {
    s_healthy_subnet
    local part base="$OMBI_BASE_PATH"
    part="$(s_proxy_part)"; t_eq "" "$(cat "$HOME/err")"
    t_eq "$(
        printf '  SUBPATH PROXY\n'
        s_set "Mode" "Subnet Everywhere"
        s_set "Seerr listens on" "10.0.0.5:12345"
        s_set "Proxy listens on" "10.0.0.5:5054"
        s_set "Proxy serves" "$base"
        printf '\n'
        s_row "$G_CHECK" "Ombi route" "port 5054"
        s_row "$G_CHECK" "Ombi" "not enabled and not running"
        s_row "$G_CHECK" "Proxy service" "enabled and running"
        s_row "$G_CHECK" "Proxy settings" "match the configuration above"
        s_row "$G_CHECK" "Proxy port" "port 5054 is held by this script's proxy"
        s_row "$G_CHECK" "Trust proxy" "on"
        s_row "$G_CHECK" "Proxy answers" "http://10.0.0.5:5054$base/api/v1/status"
        s_row "$G_CHECK" "Public address" "https://host.test$base/api/v1/status"
        printf '\n'
        printf '  FALLBACK\n'
        s_row "$G_CHECK" "Proxy on 127.0.0.1" "http://127.0.0.1:5054$base/api/v1/status"
        printf '\n'
        printf '  %s%s %s  INFO\n' "$G_TL" "$G_HZ" "$G_INFO"
        printf '  %s  Kept so a host whose route leads to 127.0.0.1 keeps working.\n' "$G_VT"
        printf '  %s%s\n' "$G_BL" "$(_repeat_char "$G_HZ" 70)"
    )" "$(head -n 21 <<< "$part")"
    # Nothing above the fallback names 127.0.0.1, in the checks of Seerr either
    local out; out="$(_action_status)"
    [[ "${out%%FALLBACK*}" != *"127.0.0.1"* ]] || _t_die "127.0.0.1 is named above the fallback"
    t_contains "$out" "${C_BLUE}${G_INFO}  INFO${C_RESET}"
    t_boxes_stand_alone "$out"
}

# The proxy does not answer on its second address: the problem is the row of the main group
test_status_shows_a_second_address_that_does_not_answer_as_the_answer_of_the_proxy() {
    s_healthy_subnet
    curl() { [[ "$*" != *"//10.0.0.5:5054"* ]] || return 7; _t_curl "$@"; }
    local part; part="$(s_proxy_part)"
    t_contains "$part" "$(s_row "$G_CROSS" "Proxy answers" "the proxy does not answer on 10.0.0.5:5054")"$'\n'"       Why:  The proxy is not reached at 10.0.0.5. A host whose route for Ombi leads to"
    t_contains "$part" "       Fix:  run 'systemctl --user restart seerr-proxy', then read"
    t_contains "$part" "  FALLBACK"$'\n'"$(s_row "$G_CHECK" "Proxy on 127.0.0.1" "http://127.0.0.1:5054$OMBI_BASE_PATH/api/v1/status")"$'\n\n'"  ${G_TL}${G_HZ} ${G_INFO}  INFO"
    t_contains "$part" "1 problem(s) found."
    t_boxes_stand_alone "$(_action_status)"
}

# The proxy does not answer on 127.0.0.1 while it does on its second address: the problem is the
# row of the fallback
test_status_shows_a_proxy_that_does_not_answer_on_loopback_as_the_fallback() {
    s_healthy_subnet
    curl() { [[ "$*" != *"//127.0.0.1:5054"* ]] || return 7; _t_curl "$@"; }
    local part; part="$(s_proxy_part)"
    t_contains "$part" "$(s_row "$G_CHECK" "Proxy answers" "http://10.0.0.5:5054$OMBI_BASE_PATH/api/v1/status")"$'\n'"$(s_row "$G_CHECK" "Public address" "https://host.test$OMBI_BASE_PATH/api/v1/status")"
    t_contains "$part" "  FALLBACK"$'\n'"$(s_row "$G_CROSS" "Proxy on 127.0.0.1" "Seerr does not answer through the proxy (port 5054)")"$'\n'"       Why:  Without this, $OMBI_BASE_PATH does not reach Seerr."$'\n'"       Fix:  run \"Configure Subpath Proxy\""$'\n\n'"  ${G_TL}${G_HZ} ${G_INFO}  INFO"
    t_contains "$part" '1 problem(s) found. Start with: run "Configure Subpath Proxy"'
    t_boxes_stand_alone "$(_action_status)"
}

# What cannot be read is said to be not set: nothing is guessed, and nothing fails
test_status_says_what_of_the_configuration_is_not_set() {
    s_healthy_proxy
    local unit="$HOME/.config/systemd/user/seerr-proxy.service" part
    # A port that is no number, no path, an address the proxy does not use, and Seerr without a port
    sed -i -e 's|^Environment=PROXY_PORT=.*|Environment=PROXY_PORT=abc|' -e 's|^Environment=BASE_PATH=.*|Environment=LISTEN_HOST=0.0.0.0|' "$unit"
    sed -i 's/^PORT=.*/PORT=nothing/' "$HOME/seerr/env.conf"
    part="$(s_proxy_part)"; t_eq "" "$(cat "$HOME/err")"
    t_eq "$(
        printf '  SUBPATH PROXY\n'
        s_set "Mode" "Loopback"
        s_set "Seerr listens on" "not set"
        s_set "Proxy listens on" "not set"
        s_set "Proxy serves" "not set"
    )" "$(head -n 5 <<< "$part")"
    [[ "$part" != *"FALLBACK"* ]] || _t_die "a fallback without a second address"
    # Seerr without an address of its own listens on every interface
    printf '%s\n' PORT=12345 "CONFIG_DIRECTORY=$HOME/.config/seerr" > "$HOME/seerr/env.conf"
    t_contains "$(s_proxy_part)" "$(s_set "Seerr listens on" "every interface, port 12345")"
    # No unit, and no env.conf
    rm "$unit" "$HOME/seerr/env.conf"
    part="$(s_proxy_part)"; t_eq "" "$(cat "$HOME/err")"
    t_eq "$(
        printf '  SUBPATH PROXY\n'
        s_set "Mode" "not set"
        s_set "Seerr listens on" "not set"
        s_set "Proxy listens on" "not set"
        s_set "Proxy serves" "not set"
    )" "$(head -n 5 <<< "$part")"
    t_contains "$part" "seerr-proxy.service does not exist"
}

# At a terminal the values of the configuration start in the column of the details of the checks
test_status_sets_the_configuration_in_the_columns_of_the_checks_at_a_terminal() {
    s_healthy_subnet
    # shellcheck disable=SC2034 # read by seerr.sh
    STYLE_RICH=1
    tput() { [[ "${1:-}" != "cols" ]] || echo 80; }
    local part row
    part="$(s_proxy_part)"
    t_contains "$part" "$(s_set "Mode" "Subnet Everywhere")"$'\n'"$(s_set "Seerr listens on" "10.0.0.5:12345")"
    t_contains "$part" "$(s_set "Proxy serves" "$OMBI_BASE_PATH")"$'\n\n'"$(s_row "$G_CHECK" "Ombi route" "port 5054")"
    t_contains "$(_action_status)" "$(printf '  %s%-23s%s %s' "$C_TEXT" "Proxy serves" "$C_RESET" "${C_PATH}$OMBI_BASE_PATH${C_RESET}")"
    while IFS= read -r row; do
        ((${#row} < 80)) || _t_die "a row of ${#row} columns: [$row]"
    done <<< "$part"
}

# What the page shows is all that changed: the checks are the ones they were, in their order, each
# with its state and with whether an action is undone for it
test_the_checks_behind_the_page_are_as_they_were() {
    s_healthy_subnet
    _detect; _run_checks 1 full
    t_contains " ${CHK_ID[*]} " " ombi_route ombi_stopped proxy_service proxy_config port_owner trust_proxy proxy_answers proxy_subnet public_url "
    local i seen=""
    for ((i = 0; i < ${#CHK_ID[@]}; i++)); do
        case "${CHK_ID[i]}" in
            proxy_answers | proxy_subnet | proxy_config) seen+="${CHK_ID[i]}=${CHK_GROUP[i]},${CHK_STATE[i]},${CHK_CRITICAL[i]} " ;;
        esac
    done
    t_eq "proxy_config=proxy,pass,0 proxy_answers=proxy,pass,1 proxy_subnet=proxy,pass,0 " "$seen"
    t_eq pass "$(_chk_state proxy_answers)"
    # Without a second address there is no check of one, and the one on 127.0.0.1 is what it was
    s_healthy_proxy; _detect; _run_checks 1 full
    t_eq "na pass" "$(_chk_state proxy_subnet) $(_chk_state proxy_answers)"
    # The proxy answers on its second address alone: the check on 127.0.0.1 still fails, and is critical
    s_healthy_subnet
    curl() { [[ "$*" != *"//127.0.0.1:5054"* ]] || return 7; _t_curl "$@"; }
    _detect; _run_checks 1 full
    t_eq "problem pass" "$(_chk_state proxy_answers) $(_chk_state proxy_subnet)"
    ! _checks_critical_ok || _t_die "a proxy that does not answer on 127.0.0.1 is no longer critical"
}

test_status_blames_the_route_when_only_the_public_address_fails() {
    s_healthy_proxy
    fake_http "https://host.test$OMBI_BASE_PATH/api/v1/status" 502 ''
    local out; out="$(_action_status)"
    t_contains "$out" "1 problem(s) found. Start with: see the other checks of the proxy first. If they pass, the host's route leads somewhere else than to the proxy:"
    t_contains "$out" "Seerr and its proxy work on this machine, but the public address does not reach them. That route belongs to the host's web server, and this script cannot repair it. Contact your host's support and give them: https://host.test$OMBI_BASE_PATH should lead to port 5054."
    [[ "$out" != *"clear its cache"* ]] || _t_die "the cache advice was given with a problem open"
}

# A name that was not found, and no answer at all, showed nothing of the route: it is not blamed,
# and the user is sent to a browser to see
test_status_does_not_blame_the_route_when_the_public_address_was_not_reached_from_this_host() {
    s_healthy_proxy
    local rc out
    for rc in 6 7; do
        # shellcheck disable=SC2329 # called by seerr.sh
        curl() { [[ "$*" != *"https://host.test"* ]] || { printf '\n000'; return "$rc"; }; _t_curl "$@"; }
        out="$(_action_status)"
        t_contains "$out" "1 problem(s) found. Start with: open "
        t_contains "$out" "Seerr and its proxy work on this machine. Whether the public address reaches them was not seen from this host: open https://host.test$OMBI_BASE_PATH in a browser."
        [[ "$out" != *"does not reach them"* ]] || _t_die "the route was blamed unseen (curl $rc)"
    done
}

# What the proxy itself answered came through the route: no word of the host's web server
test_status_does_not_blame_the_route_for_an_answer_of_the_proxy() {
    s_healthy_proxy
    fake_http "https://host.test$OMBI_BASE_PATH/api/v1/status" 503 'Seerr is being installed or updated. It is back when that is done.'
    local out; out="$(_action_status)"
    t_contains "$out" "answers 503: Seerr is being installed or updated"
    [[ "$out" != *"host's web server"* && "$out" != *"support"* ]] || _t_die "the route was blamed for the proxy's own answer"
}

# Looking says what an earlier run could not say about Ombi, and leaves the record for the next action
test_status_says_that_an_earlier_run_left_ombi_off() {
    s_healthy_standalone; mkdir -p "$BACKUP_ROOT"; echo 'enable start' > "$OMBI_OFF_FILE"
    local out; out="$(_action_status)"
    t_contains "$out" "An earlier run turned Ombi off and ended before it could say so, and it is still off"
    t_contains "$out" "box enable ombi"; t_contains "$out" "box start ombi"
    t_eq 'enable start' "$(cat "$OMBI_OFF_FILE")"; t_not_called '^sudo box'
    # Nothing is said of an Ombi that is on again
    fake_ombi_unit active enabled; fake_ombi 1
    out="$(_action_status)"; t_eq "" "$(grep -E 'turned Ombi off|box [a-z]+ ombi' <<< "$out" || true)"
}
# Behind a proxy that works Ombi is meant to be off
test_status_says_nothing_of_ombi_behind_a_proxy_that_works() {
    s_healthy_proxy; mkdir -p "$BACKUP_ROOT"; echo 'enable start' > "$OMBI_OFF_FILE"
    local out; out="$(_action_status)"
    t_eq "" "$(grep 'problem' <<< "$out" || true)"; t_eq "" "$(grep -E 'turned Ombi off|box [a-z]+ ombi' <<< "$out" || true)"
}

# A run killed while it had Seerr stopped for its backup had not begun to change Seerr and left no
# marker: only the record of what it had stopped. Looking says what is still down and what starts
# it, and leaves the record for the next action. It does not say that the run had changed nothing:
# an uninstall can have had the host remove Ombi by then, and any run can have dealt with the one
# before it.
test_status_says_that_a_killed_run_left_seerr_stopped() {
    fx_ours standalone; fake_unit seerr.service inactive enabled; mkdir -p "$BACKUP_ROOT"; echo 'seerr' > "$STOPPED_FILE"
    local out; out="$(_action_status)"
    t_contains "$out" "An earlier run was killed while it had seerr stopped for a backup, and seerr is still stopped"
    t_contains "$out" "That run left nothing of Seerr half changed. To start seerr now, run: systemctl --user start seerr"
    [[ "$out" != *"had changed nothing"* ]] || _t_die "the run was said to have changed nothing"
    t_contains "$out" 'Otherwise the next action you run starts it again first, unless that is "Uninstall Seerr".'
    t_eq 1 "$(grep -c 'stopped for a backup' <<< "$out")"
    t_eq 'seerr' "$(cat "$STOPPED_FILE")"; t_not_called '^systemctl --user (start|restart|reset-failed)'
}
test_status_names_both_units_that_a_killed_run_left_stopped() {
    fx_ours proxy; fake_unit seerr.service inactive enabled; fake_unit seerr-proxy.service inactive enabled
    mkdir -p "$BACKUP_ROOT"; printf 'seerr\nseerr-proxy\n' > "$STOPPED_FILE"
    local out; out="$(_action_status)"
    t_contains "$out" "An earlier run was killed while it had seerr and seerr-proxy stopped for a backup, and they are still stopped"
    t_contains "$out" "To start them now, run: systemctl --user start seerr seerr-proxy"
    t_contains "$out" 'Otherwise the next action you run starts them again first, unless that is "Uninstall Seerr".'
    # Only what is still down is named as that
    fake_unit seerr.service active enabled 4242 0
    out="$(_action_status)"
    t_contains "$out" "An earlier run was killed while it had seerr and seerr-proxy stopped for a backup, and seerr-proxy is still stopped"
    t_contains "$out" "To start seerr-proxy now, run: systemctl --user start seerr-proxy"
    [[ "$out" != *"systemctl --user start seerr seerr-proxy"* ]] || _t_die "a unit that runs was told to be started"
}
# Nothing of the kind where nothing is down any more, where a marker says that a change was not
# finished (the next action deals with both), or where the record names nothing this script stops
test_status_says_nothing_of_a_stopped_record_that_needs_nothing_done() {
    local out
    fx_ours standalone; fake_unit seerr.service active enabled 4242 0; mkdir -p "$BACKUP_ROOT"; echo 'seerr' > "$STOPPED_FILE"
    out="$(_action_status)"; t_eq "" "$(grep 'stopped for a backup' <<< "$out" || true)" "Seerr runs again"
    fake_unit seerr.service inactive enabled; echo 'PHASE=changing' > "$MARKER_FILE"
    out="$(_action_status)"; t_eq "" "$(grep 'stopped for a backup' <<< "$out" || true)" "a marker says more"
    t_contains "$out" "An earlier change was not finished."
    rm -f "$MARKER_FILE"; printf 'sshd\n../x\n\n' > "$STOPPED_FILE"
    out="$(_action_status)"; t_eq "" "$(grep -E 'stopped for a backup|sshd' <<< "$out" || true)" "no unit of this script"
}
# The record of a run that is still going is that run's own: it starts Seerr again itself
test_status_says_nothing_of_what_a_run_that_is_still_going_has_stopped() {
    fx_ours standalone; fake_unit seerr.service inactive enabled; mkdir -p "$BACKUP_ROOT"; echo 'seerr' > "$STOPPED_FILE"
    # shellcheck disable=SC2034 # read by seerr.sh
    SEERR_PROC_ROOT=/proc
    command sleep 60 & local pid=$! start out
    start="$(_pid_start_time "$pid")"
    printf '%s %s\n' "$pid" "$start" > "$LOCK_FILE"
    out="$(_action_status)"
    command kill "$pid"
    [[ "$start" =~ ^[0-9]+$ ]] || _t_die "no start time was read for process $pid: [$start]"
    t_eq "" "$(grep 'stopped for a backup' <<< "$out" || true)"
    # Once that run is gone, its lock holds nobody, and the record is said
    wait "$pid" 2> /dev/null
    out="$(_action_status)"; t_contains "$out" "and seerr is still stopped"
}
test_status_changes_nothing() {
    fx_base_after_proxy; fake_unit seerr.service inactive enabled; mkdir -p "$BACKUP_ROOT"; echo 'PHASE=changing' > "$MARKER_FILE"
    local before; before="$(_t_tree)"
    _action_status >/dev/null
    t_eq "$before" "$(_t_tree)"
    t_not_called '^(systemctl --user (start|stop|restart|enable|disable|daemon-reload)|sudo )'
}

test_status_changes_nothing_in_standalone_mode() {
    fx_ours standalone; fake_unit seerr.service failed enabled
    _t_leftovers_of_a_killed_run
    local before; before="$(_t_tree)"
    _action_status >/dev/null
    _status_quick_problem
    t_eq "$before" "$(_t_tree)"
    _t_no_state_change
    t_not_called '^sudo '
}

test_status_changes_nothing_in_proxy_mode() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0; fake_unit seerr-proxy.service failed enabled; fake_ombi 1
    _t_leftovers_of_a_killed_run
    # systemctl says nothing about Ombi, so box has to be asked
    systemctl() { [[ "$1" == "--user" ]] || return 1; t_systemctl "$@"; }
    local before; before="$(_t_tree)"
    _action_status >/dev/null
    _status_quick_problem
    t_eq "$before" "$(_t_tree)"
    _t_no_state_change
    t_called '^sudo -n box status ombi$'
}

test_status_reports_a_killed_run_and_waiting_data() {
    fx_base_after_proxy; fake_unit seerr.service active enabled 4242 0; mkdir -p "$BACKUP_ROOT"; echo 'PHASE=started' > "$MARKER_FILE"
    local out; out="$(_action_status)"; t_contains "$out" "An earlier change was not finished. The next action you run deals with it first."
    t_contains "$out" 'run "Reinstall / Update"'
}

test_status_shows_one_line_per_check_with_its_mark() {
    s_healthy_standalone
    local out; out="$(_action_status)"
    t_contains "$out" "SEERR"
    [[ "$out" != *"SUBPATH PROXY"* ]] || _t_die "a proxy heading in standalone mode"
    t_contains "$out" "$G_CHECK$C_RESET  App                  v3.5.2"
    t_contains "$out" "Proxy leftovers      none"
    # shellcheck disable=SC2088 # the text that is printed, not a path
    t_contains "$out" "$(_t_field Logs "~/.logs/seerr.log, ~/.logs/seerr-runtime.log, ~/.logs/seerr-proxy.log")"
    t_contains "$out" "$(_t_field "Newest backup" none)"
    [[ "$out" != *"Why:"* && "$out" != *"Fix:"* ]] || _t_die "a passing check has a reason or a fix"
}

test_status_lists_every_fix_once_and_starts_with_a_critical_one() {
    s_healthy_standalone
    loginctl() { echo "Linger=no"; }
    fake_unit seerr.service inactive enabled
    sed -i '/^HOST=/d' "$HOME/seerr/env.conf"; echo 'PORT=nothing' >> "$HOME/seerr/env.conf"
    # With a backup to restore that holds a database: without one the fix for a lost database is another
    _detect; _backup_create update full > /dev/null || _t_die "no backup"
    rm "$HOME/.config/seerr/db/db.sqlite3"
    local out; out="$(_action_status)"
    # database (critical) comes before env_conf, service and linger in check order
    t_contains "$out" 'problem(s) found. Start with: run "Restore Backup"'
    # Each fix is a row of the box of that warning, under the row that says where to start
    local list; list="$(printf '%s\n' "${out#*Start with: }" | sed -e 's/\x1b\[[0-9;]*[mK]//g')"
    t_eq 1 "$(grep -c -- "^  ${G_VT}  - run \"Reinstall / Update\"\$" <<< "$list")" "fixes without repeats"
    t_eq 1 "$(grep -c -- "^  ${G_VT}  - run \"Restore Backup\"\$" <<< "$list")"
    t_eq 1 "$(grep -c -- "^  ${G_VT}  - loginctl enable-linger $(id -un)\$" <<< "$list")"
    t_contains "$out" "Why:"; t_contains "$out" "Fix:"
    t_boxes_stand_alone "$out"
    t_eq 1 "$(grep -c "$G_TL" <<< "$out")" "the fixes are in the box of the warning, not in boxes of their own"
}

# Every notice and warning under the checks is a box that stands alone
test_status_draws_its_notices_and_warnings_as_boxes_that_stand_alone() {
    s_healthy_proxy; mkdir -p "$BACKUP_ROOT/replaced-20261201-000000"
    local out; out="$(_action_status)"
    t_boxes_stand_alone "$out"
    t_contains "$out" "${C_GREEN}${G_TIP}  TIP${C_RESET}"; t_contains "$out" "${C_BLUE}${G_INFO}  INFO${C_RESET}"
    # A page starts with one blank row, and the box of a page without an install adds none to it
    [[ "$out" == $'\n'"  "* || "$out" == $'\033[K\n'"  "* ]] || _t_die "the page does not start with one blank row"
    fake_http "https://host.test$OMBI_BASE_PATH/api/v1/status" 502 ''
    printf 'BACKUP=x\nPHASE=changing\n' > "$MARKER_FILE"; echo 'enable start' > "$OMBI_OFF_FILE"
    out="$(_action_status)"
    t_boxes_stand_alone "$out"
    t_contains "$out" "${C_AMBER}${G_WARN}  WARNING${C_RESET}"; t_contains "$out" "${C_ACCENT}${G_NOTICE}  NOTICE${C_RESET}"
    rm -rf "$HOME/seerr" "$HOME/.config"
    out="$(_action_status)"
    t_boxes_stand_alone "$out"
    t_contains "$out" "${C_BLUE}${G_INFO}  INFO${C_RESET}"
}

test_status_does_not_count_unknown_but_explains_it() {
    s_healthy_proxy
    fake_http "https://host.test$OMBI_BASE_PATH/api/v1/status" 401 ''
    local out; out="$(_action_status)"
    t_contains "$out" "?$C_RESET  Public address"
    t_contains "$out" "The answer did not come from Seerr, possibly a login page."
    t_contains "$out" "contact your host's support: the web server route does not reach Seerr"
    [[ "$out" != *"problem(s)"* ]] || _t_die "an unknown check was counted as a problem"
    t_contains "$out" "clear its cache and cookies"
}

# A Seerr that is stopped or answers with an error says nothing about its setup: that is not a sign
# of lost settings, and no backup is to be restored for it
test_status_explains_a_setup_that_could_not_be_read() {
    s_healthy_standalone
    fake_unit seerr.service inactive enabled
    rm -rf "$HOME/.fake/http"; mkdir -p "$HOME/.fake/http"
    local why="Why:  Seerr gave no usable answer, so its setup state could not be read."
    local fix="Fix:  start Seerr if it is not running (systemctl --user start seerr), then open Status / Help again"
    local out; out="$(_action_status)"
    t_contains "$out" "$(printf '?%s  %-20s %s' "$C_RESET" Setup "could not tell: Seerr is not running")"
    t_contains "$out" "Why:  Seerr is not running, so it was not asked whether it is set up."; t_contains "$out" "$fix"
    t_contains "$out" "$(_t_field "Newest backup" none)"
    [[ "$out" != *"lost its settings"* && "$out" != *"Restore Backup"* ]] || _t_die "a stopped Seerr was said to have lost its settings"
    # Running, and answering with an error
    fake_unit seerr.service active enabled 4242 0; fake_seerr_listens
    fake_http /api/v1/status 200 '{"version":"3.5.2"}'
    fake_http /api/v1/settings/public 500 '{"message":"boom"}'
    out="$(_action_status)"
    t_contains "$out" "$(printf '?%s  %-20s %s' "$C_RESET" Setup "no usable answer (HTTP 500)")"
    t_contains "$out" "$why"; t_contains "$out" "$fix"
    [[ "$out" != *"lost its settings"* && "$out" != *"Restore Backup"* ]] || _t_die "an error reply was said to be lost settings"
    [[ "$out" != *"problem(s)"* ]] || _t_die "an unknown check was counted as a problem"
}

# While Seerr is down another account of the host can listen on its port. What answers there is not
# asked whether Seerr is set up: its "set up" would be shown as Seerr's own.
test_status_does_not_take_the_word_of_another_program_on_the_port_of_seerr() {
    s_healthy_standalone
    fake_unit seerr.service inactive enabled; fake_listen 12345 - 1 10.0.0.5
    local out; out="$(_action_status)"
    t_contains "$out" "$(printf '?%s  %-20s %s' "$C_RESET" Setup "could not tell: the program on port 12345 is not known to be this")"
    t_contains "$out" "Why:  Only this account's own seerr service is asked whether Seerr is set up"
    t_contains "$out" "Fix:  check that Seerr was started by seerr.service"
    [[ "$out" != *"$(printf '%-20s %s' Setup "set up")"* ]] || _t_die "Seerr was said to be set up"
    t_not_called '^curl .*/api/v1/settings/public'
}

# A Seerr that keeps stopping as it starts has no program on its port: the row says what its
# service does and where its log is, and speaks of no program
test_status_says_that_a_seerr_which_keeps_stopping_is_starting() {
    s_healthy_standalone
    fake_unit seerr.service activating enabled 0
    rm -rf "$HOME/.fake/http"; mkdir -p "$HOME/.fake/http"
    local out; out="$(_action_status)"
    t_contains "$out" "$(printf '?%s  %-20s %s' "$C_RESET" Setup "could not tell: Seerr is starting, or keeps stopping as it starts")"
    t_contains "$out" "Why:  Seerr does not answer yet, so it was not asked whether it is set up."
    t_contains "$out" "Fix:  wait a minute, then open Status / Help again."; t_contains "$out" "seerr-runtime.log"
    [[ "$out" != *"the program on port"* && "$out" != *"is not known to be"* ]] || _t_die "a program on the port was spoken of"
    [[ "$out" != *"lost its settings"* && "$out" != *"Restore Backup"* ]] || _t_die "a Seerr that is starting was said to have lost its settings"
    t_not_called '^curl .*/api/v1/settings/public'
}

# The same port is named as a problem of its own: Seerr is not what answers there
test_status_names_the_port_of_seerr_that_another_account_holds() {
    s_healthy_standalone
    fake_unit seerr.service inactive enabled; fake_listen 12345 - 1 10.0.0.5
    local out; out="$(_action_status)"
    t_contains "$out" "port 12345 is held by a program of another account"
    t_contains "$out" "Why:  Another account's program answers where Seerr is expected"
    t_contains "$out" 'Fix:  run "Reinstall / Update", which moves Seerr to a port that is free'
    t_not_called '^curl .*/api/v1/status'
}

test_status_without_an_install_says_so_in_one_line() {
    fx_none
    local out; out="$(_action_status)"
    t_contains "$out" 'Seerr is not installed. Run "Install Seerr" to install it.'
    t_contains "$out" "$(_t_field "Newest backup" none)"
    [[ "$out" != *"SEERR"* && "$out" != *"Why:"* && "$out" != *"problem"* ]] || _t_die "checks were listed"
    t_eq 0 "$(grep -c -- '^  .*-.*  [A-Z]' <<< "$out")"
    t_nofile "$BACKUP_ROOT"
    t_not_called '^curl '
}

test_status_names_the_newest_backup_and_set_aside_files() {
    s_healthy_standalone
    local d
    for d in 20260101-000000-update 20260301-000000-update; do
        mkdir -p "$BACKUP_ROOT/$d"; printf 'KIND=full\n' > "$BACKUP_ROOT/$d/manifest"
    done
    mkdir -p "$BACKUP_ROOT/replaced-20260201-000000" "$BACKUP_ROOT/replaced-20261201-000000"
    local out; out="$(_action_status)"
    t_contains "$out" "$(_t_field "Newest backup" "$BACKUP_ROOT/20260301-000000-update")"
    t_contains "$out" "Files set aside by an earlier recovery are kept in $BACKUP_ROOT/replaced-20261201-000000"
    [[ "$out" != *replaced-20260201* ]] || _t_die "more than the newest set-aside folder was named"
}

test_status_prints_no_secret() {
    fx_ours proxy; fake_unit seerr.service active enabled 4242 0
    local f="$HOME/.config/seerr/settings.json"
    jq '.main.apiKey="SECRETKEY123" | .radarr=[{"apiKey":"RADARRSECRET"}]' "$f" > "$HOME/t" && mv "$HOME/t" "$f"
    local out; out="$(_action_status 2>&1)"
    [[ "$out" != *SECRETKEY123* && "$out" != *RADARRSECRET* ]] || _t_die "a key was printed"
}

test_quick_problem_for_the_menu() {
    s_healthy_proxy; : > "$HOME/.fake/calls"
    _status_quick_problem; t_eq 1 "$?"; fake_ombi 1; _status_quick_problem; t_eq 0 "$?"; t_not_called '^curl '
    t_not_called '^node '
}

# The proxy's port in the hands of another account is a reason for the menu's notice
test_quick_problem_counts_a_proxy_port_that_another_account_holds() {
    s_healthy_proxy
    fake_listen_none; fake_listen 5054 -
    _status_quick_problem; t_eq 0 "$?"
    t_eq problem "$(_chk_state port_owner)"; t_not_called '^curl '
}

# A check that could not tell is no reason for the menu's notice
test_quick_problem_does_not_count_unknown() {
    s_healthy_proxy
    # Who holds the proxy's port cannot be read
    # shellcheck disable=SC2329 # called by seerr.sh
    ss() { return 1; }
    _status_quick_problem; t_eq 1 "$?"
    t_eq unknown "$(_chk_state port_owner)"
    local i states=""
    for ((i = 0; i < ${#CHK_ID[@]}; i++)); do states+="${CHK_STATE[i]} "; done
    [[ "$states" != *problem* ]] || _t_die "the fixture has a problem of its own: $states"
    # Every kind of result but a problem
    _run_checks() { _chk_reset; _chk_add one seerr unknown 1 "cannot tell"; _chk_add two proxy na 0 "-"; _chk_add three seerr pass 1 "fine"; }
    _status_quick_problem; t_eq 1 "$?"
    _run_checks() { _chk_reset; _chk_add one seerr unknown 1 "cannot tell"; _chk_add two proxy problem 0 "broken"; }
    _status_quick_problem; t_eq 0 "$?"
}

# A Seerr that crashed three times and has run since is healthy. One that is still crashing is not.
test_restarts_long_ago_are_no_problem() {
    s_healthy_standalone; fake_unit seerr.service active enabled 4242 3
    fake_unit_active_for seerr 600
    _status_quick_problem; t_eq 1 "$?"
    local out; out="$(_action_status)"
    t_contains "$out" "enabled and running, restarted 3 times since it was started"
    [[ "$out" != *"problem(s)"* && "$out" != *"keeps restarting"* ]] || _t_die "a Seerr that recovered was called a problem"
    fake_unit_active_for seerr 60
    _status_quick_problem; t_eq 0 "$?"
    out="$(_action_status)"
    t_contains "$out" "seerr.service keeps restarting (3 restarts)"
    t_contains "$out" '1 problem(s) found. Start with: read ~/.logs/seerr-runtime.log, which says why Seerr stops.'
}

test_quick_problem_for_a_marker() {
    s_healthy_standalone
    _status_quick_problem; t_eq 1 "$?"
    mkdir -p "$BACKUP_ROOT"; echo 'PHASE=started' > "$MARKER_FILE"
    local out; out="$(_status_quick_problem)"; t_eq 0 "$?"; t_eq "" "$out" "the quick check prints nothing"
}

# At a terminal the address, the logs and the advice are styled as everywhere else in the script
test_status_styles_the_address_the_logs_and_the_advice_at_a_terminal() {
    s_healthy_proxy
    # shellcheck disable=SC2034 # read by seerr.sh
    STYLE_RICH=1
    tput() { [[ "${1:-}" != "cols" ]] || echo 200; }
    local out; out="$(_action_status)"
    t_contains "$out" "$(_t_field "Open Seerr at" "${C_URL}https://host.test$OMBI_BASE_PATH${C_RESET}")"
    t_contains "$out" "${C_PATH}~/.logs/seerr.log${C_RESET}, ${C_PATH}~/.logs/seerr-runtime.log${C_RESET}, ${C_PATH}~/.logs/seerr-proxy.log${C_RESET}"
    t_contains "$out" "  ${C_GREEN}${G_VT}${C_RESET}  ${C_TEXT}If your browser still shows a proxy error"
}

# What an earlier run left behind is a notice where nothing has to be done, and a warning where
# something does
test_status_says_what_was_left_behind_as_a_notice_or_a_warning() {
    s_healthy_standalone; mkdir -p "$BACKUP_ROOT/replaced-20261201-000000"
    printf 'BACKUP=x\nPHASE=changing\n' > "$MARKER_FILE"
    local out; out="$(_action_status)"
    t_contains "$out" "${C_BLUE}${G_INFO}  INFO${C_RESET}"
    t_contains "$out" "  ${C_BLUE}${G_VT}${C_RESET}  ${C_TEXT}Files set aside by an earlier recovery are kept in $BACKUP_ROOT/replaced-20261201-000000"
    t_contains "$out" "${C_AMBER}${G_WARN}  WARNING${C_RESET}"
    t_contains "$out" "  ${C_AMBER}${G_VT}${C_RESET}  ${C_TEXT}An earlier change was not finished."
}
