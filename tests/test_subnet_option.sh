#!/bin/bash
# The option "Subnet Everywhere", as Install, Reinstall / Update and Configure Subpath Proxy apply it.
# With it, Seerr behind the proxy listens on this user's subnet address, where the proxy connects to
# it, and the proxy listens there beside 127.0.0.1. Without it both are on 127.0.0.1, as they always
# were. Behind the proxy Seerr never listens on every interface, whatever was installed before and
# whether or not a subnet address is found. Without the proxy the option decides who can reach Seerr:
# with it Seerr is on the subnet address alone, without it on every interface, open to the web.
# shellcheck source=tests/lib.sh
# shellcheck disable=SC2317,SC2329 # tests and their stubs are called by tests/run.sh and seerr.sh
# shellcheck disable=SC2034 # the variables the stubs set are read by seerr.sh

# What n_addresses prints behind the proxy without the option, with it, and with it when no subnet
# address is found
N_OFF="HOST=127.0.0.1 target=(none) also=(none) SEERR_HOST=127.0.0.1 LISTEN_ALL=0 SUBNET_ALL=0"
N_ON="HOST=10.0.0.5 target=10.0.0.5 also=10.0.0.5 SEERR_HOST=10.0.0.5 LISTEN_ALL=0 SUBNET_ALL=1"
N_NOT_APPLIED="HOST=127.0.0.1 target=(none) also=(none) SEERR_HOST=127.0.0.1 LISTEN_ALL=0 SUBNET_ALL=1"

# The download, Node and the build are replaced, as a build that moves the app folder aside and
# leaves a new one. A terminal accepts that Ombi is turned off, Ombi's route is in place, and Seerr,
# the proxy and the public address all answer. The subnet address that is found is N_SUBNET, which a
# test empties for a host where none is found.
n_setup() {
    N_SUBNET=10.0.0.5
    T_NODE="$HOME/.fake/node22/bin/node"
    mkdir -p "${T_NODE%/*}"
    # A Node that makes the settings.json Seerr would make
    # shellcheck disable=SC2016 # the variables belong to the script being written
    printf '%s\n' '#!/bin/sh' 'if [ "$1" = "-v" ]; then echo v22.24.0; fi' \
        'case "$2" in *getSettings*)' \
        '  [ -f "$CONFIG_DIRECTORY/settings.json" ] ||' \
        '    echo "{\"main\":{\"applicationUrl\":\"\"},\"network\":{\"trustProxy\":false}}" > "$CONFIG_DIRECTORY/settings.json" ;;' \
        'esac' 'exit 0' > "$T_NODE"
    chmod +x "$T_NODE"
    _release_fetch() { REL_TAG=v9.9.9; REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0; }
    _deps() { SEERR_NODE_BIN="$T_NODE"; }
    _seerr_build() {
        if [[ -d "$SEERR_DIR" ]]; then
            rm -rf "$SEERR_PREVIOUS_DIR"
            mv -T "$SEERR_DIR" "$SEERR_PREVIOUS_DIR"
        fi
        mkdir -p "$SEERR_DIR/dist" "$SEERR_DIR/config/db" "$SEERR_DIR/config/logs"
        echo '{"commitTag":"v9.9.9"}' > "$SEERR_DIR/committag.json"
    }
    _resolve_subnet_ip() {
        echo "looked up" >> "$HOME/lookups"
        SUBNET_IP="$N_SUBNET"
        [[ -n "$SUBNET_IP" ]] || _warn "Could not determine your subnet IP"
    }
    # A first install is given this port
    _port() { echo 15000; }
    _can_ask() { return 0; }
    _confirm_ombi_disable() { :; }
    n_route
    # Seerr and the proxy answer where each listens, and nowhere else: the public address is the
    # host's web server, which sends it to the proxy
    fake_seerr_answers /api/v1/status 200 '{"version":"9.9.9"}'
    fake_proxy_answers "$OMBI_BASE_PATH/api/v1/status" 200 '{"version":"9.9.9"}'
    fake_http "https://host.test$OMBI_BASE_PATH/api/v1/status" 200 '{"version":"9.9.9"}'
    fake_http /api/v1/settings/public 200 '{"initialized":true}'
}

# The host's route for Ombi
n_route() {
    mkdir -p "$HOME/.install"; echo 'OMBIPORT=5054' > "$HOME/.install/.ombi.lock"
}

# One of the installs there can be, running  $1 = none, ours (this script's, without the proxy),
# proxy (this script's, behind the proxy), base (made by the original script, which listens on every
# interface) or carried (the same, after this script updated it without the proxy: it still does)
n_install() {
    case "$1" in
        none) fx_none ;;
        ours) fx_ours standalone; fake_unit seerr.service active enabled 4242 0 ;;
        proxy)
            fx_ours proxy; fake_unit seerr.service active enabled 4242 0
            fake_unit seerr-proxy.service active enabled 4300 0
            ;;
        base) fx_base; fake_unit seerr.service active enabled 4242 0; fake_proc_env 4242 PORT=2725 ;;
        carried)
            n_install base
            USE_SUBNET_ALL=0
            _action_update 0 0 1 > /dev/null 2>&1 || _t_die "the original install could not be updated"
            t_eq 1 "$(_env_conf_get HOST > /dev/null; echo $?)" "it still listens on every interface"
            t_eq 1 "$(grep -c '^LISTEN_ALL=1$' "$HOME/.config/seerr/install.conf")"
            ;;
        *) _t_die "n_install: unknown install $1" ;;
    esac
}

# Start again in the same sandbox with nothing installed. What answers, and the stand-ins, stay.
n_start_over() {
    rm -rf "$HOME/seerr" "$HOME/seerr.previous" "$HOME/.config" "$HOME/.install" "$HOME/.fake/units" \
        "$HOME/.fake/proc" "$HOME/.fake/calls" "$HOME/.fake/last_pid" "$HOME/lookups"
    mkdir -p "$HOME/.fake/units" "$HOME/.fake/proc"
    fake_proc_stat "$$" 1000
    n_route
}

# Print what env.conf, the proxy's unit and the ledger say about addresses, on one line. A line that
# is not there is (none), and a unit that is not there is -.
n_addresses() {
    local unit="$HOME/.config/systemd/user/seerr-proxy.service" host target="-" also="-" ledger
    host="$(_env_conf_get HOST)" || host="(none)"
    if [[ -f "$unit" ]]; then
        target="$(_env_conf_get Environment=TARGET_HOST "$unit")" || target="(none)"
        also="$(_env_conf_get Environment=LISTEN_HOST "$unit")" || also="(none)"
    fi
    ledger="$(grep -E '^(SEERR_HOST|LISTEN_ALL|SUBNET_ALL)=' "$HOME/.config/seerr/install.conf" | paste -sd' ')"
    printf 'HOST=%s target=%s also=%s %s\n' "$host" "$target" "$also" "$ledger"
}

# Print the files that hold an address, each with its checksum
n_files() {
    (cd "$HOME" && cksum seerr/env.conf .config/systemd/user/*.service .config/seerr/install.conf)
}

# Nothing in env.conf or in a unit names every interface, or leaves HOST without a value. Then the
# health check for HOST, which asks that Seerr listens where the proxy connects.
n_one_address_behind_the_proxy() {
    local unit="$HOME/.config/systemd/user/seerr-proxy.service"
    t_eq "" "$(grep -E '0\.0\.0\.0|::|HOST=[[:space:]]*$|=\*' "$HOME/seerr/env.conf" "$unit" || true)" "${1:-}"
    _env_conf_get HOST > /dev/null || _t_die "${1:-}: env.conf has no HOST, so Seerr listens on every interface"
    _detect; CHK_MODE=1; _chk_reset; _chk_env_conf
    t_eq "pass" "$(_chk_state env_conf)" "${1:-}: ${CHK_DETAIL[0]}"
}

# --- A first install ---------------------------------------------------------

test_first_install_with_the_option_puts_seerr_and_the_proxy_on_the_subnet_address() {
    n_setup; n_install none; USE_SUBNET_ALL=1
    _action_install 1 0 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$N_ON" "$(n_addresses)"; n_one_address_behind_the_proxy
    t_eq "15000" "$(_env_conf_get PORT)"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    # Seerr is waited for and asked where it listens, the proxy where it always listens
    t_contains "$(cat "$HOME/out")" "Waiting for Seerr to answer on 10.0.0.5:15000"
    t_called '^curl .*http://10\.0\.0\.5:15000/api/v1/status'; t_not_called '^curl .*http://127\.0\.0\.1:15000/'
    t_called "^curl .*http://127\.0\.0\.1:5054$OMBI_BASE_PATH/api/v1/status"
    t_contains "$(cat "$HOME/out")" "Ready:"; t_contains "$(cat "$HOME/out")" "https://host.test$OMBI_BASE_PATH"
    [[ "$(cat "$HOME/out")" != *"could not be applied"* ]] || _t_die "the option is said not to be applied"
}

test_first_install_without_the_option_is_on_loopback_as_before() {
    n_setup; n_install none
    _action_install 1 0 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$N_OFF" "$(n_addresses)"; n_one_address_behind_the_proxy
    # The unit is the one that was always written
    t_eq "$(printf '%s\n' "Environment=PROXY_PORT=5054" "Environment=TARGET_PORT=15000" "Environment=BASE_PATH=$OMBI_BASE_PATH" "Type=exec")" \
        "$(sed -n '/^\[Service\]$/,/^Type=/p' "$HOME/.config/systemd/user/seerr-proxy.service" | sed 1d)"
    t_contains "$(cat "$HOME/out")" "Waiting for Seerr to answer on 127.0.0.1:15000"
    t_called '^curl .*http://127\.0\.0\.1:15000/api/v1/status'; t_not_called '10\.0\.0\.5'
    # The subnet address is looked up without a word, for the ledger alone
    t_eq 1 "$(grep -c '^SUBNET_IP=10.0.0.5$' "$HOME/.config/seerr/install.conf")"
    t_eq "" "$(grep -E 'subnet|Subnet' "$HOME/out" || true)"
}

test_first_install_with_the_option_and_no_subnet_address_stays_on_loopback_and_says_so() {
    n_setup; n_install none; N_SUBNET=""; USE_SUBNET_ALL=1
    _action_install 1 0 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$N_NOT_APPLIED" "$(n_addresses)"; n_one_address_behind_the_proxy
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "Could not determine your subnet IP"
    t_contains "$out" 'The option "Subnet Everywhere" could not be applied, as no subnet address was found for this account: Seerr and the subpath proxy stay on 127.0.0.1'
    t_contains "$out" "Ready:"
    [[ "$out" != *"listen on all interfaces"* ]] || _t_die "every interface was named behind the proxy"
}

# --- Reinstall / Update --------------------------------------------------------

test_update_applies_the_option_and_takes_it_back() {
    n_setup; n_install proxy
    USE_SUBNET_ALL=1
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$N_ON" "$(n_addresses)"; n_one_address_behind_the_proxy
    t_eq "12345 TARGET_PORT=12345" "$(_env_conf_get PORT) $(grep -oE 'TARGET_PORT=[0-9]+' "$HOME/.config/systemd/user/seerr-proxy.service")"
    t_called '^curl .*http://10\.0\.0\.5:12345/api/v1/status'
    t_contains "$(cat "$HOME/out")" "Ready:"; t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    USE_SUBNET_ALL=0; rm "$HOME/.fake/calls"
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$N_OFF" "$(n_addresses)"; n_one_address_behind_the_proxy
    # Seerr is asked where it listens now (and before the change, where it listened then)
    t_called '^curl .*http://127\.0\.0\.1:12345/api/v1/status'
    t_contains "$(cat "$HOME/out")" "Ready:"
}

# An update that is declined, as the release is installed already, applies nothing. An option that
# was set on the menu is then not in use, so the run says what applies it without a rebuild. Not
# said when the option is as it is recorded.
test_update_that_is_declined_says_that_the_option_was_not_applied() {
    n_setup; n_install proxy
    local files said="Subnet Everywhere was not changed"
    _resolve_latest_tag() { LATEST_RELEASE_TAG="$DET_VERSION"; }
    files="$(n_files)"
    USE_SUBNET_ALL=1
    _action_update 1 0 0 < <(printf 'n\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Skipping reinstall"
    t_contains "$(cat "$HOME/out")" "$said, as nothing was reinstalled. Configure Subpath Proxy applies it without a rebuild."
    t_eq "$files" "$(n_files)" "a declined update changed a file"; t_nofile "$LOCK_FILE"
    USE_SUBNET_ALL=0
    _action_update 1 0 0 < <(printf 'n\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(cat "$HOME/out")" "Skipping reinstall"
    [[ "$(cat "$HOME/out")" != *"$said"* ]] || _t_die "said of an option that is as it is recorded"
}

test_update_that_moves_an_install_behind_the_proxy_applies_the_option() {
    n_setup; n_install ours; USE_SUBNET_ALL=1
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$N_ON" "$(n_addresses)"; n_one_address_behind_the_proxy
    t_eq 1 "$(grep -c '^USE_OMBI_PROXY=1$' "$HOME/.config/seerr/install.conf")"
}

# The subnet address was there when the option was applied, and is not found any more
test_update_with_the_option_and_no_subnet_address_goes_back_to_loopback_and_says_so() {
    n_setup; n_install proxy; USE_SUBNET_ALL=1
    _action_update 1 0 1 > /dev/null 2>&1; t_eq "$N_ON" "$(n_addresses)"
    N_SUBNET=""
    _action_update 1 0 1 > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$N_NOT_APPLIED" "$(n_addresses)"; n_one_address_behind_the_proxy
    t_contains "$(cat "$HOME/out")" 'The option "Subnet Everywhere" could not be applied'
    t_contains "$(cat "$HOME/out")" "Ready:"
}

# The new version does not answer at the new address: everything is as it was before
test_update_that_is_undone_puts_the_old_addresses_back() {
    n_setup; n_install proxy
    USE_SUBNET_ALL=1
    local before; before="$(n_files)"
    curl() { [[ "$*" != *"//10.0.0.5:"* ]] || return 7; _t_curl "$@"; }
    ( _action_update 1 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "The change was undone"; t_eq "" "$(grep Ready "$HOME/out" || true)"
    t_eq "$before" "$(n_files)"
    t_eq "127.0.0.1 127.0.0.1" "$(_env_conf_get HOST) $(_proxy_target_host)"
    t_eq '{"commitTag":"v3.5.2"}' "$(cat "$HOME/seerr/committag.json")"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    # And the other way: on the subnet address, turned off, and Seerr does not answer on 127.0.0.1
    _t_fakes
    _action_update 1 0 1 > /dev/null 2>&1; t_eq "$N_ON" "$(n_addresses)"
    before="$(n_files)"; USE_SUBNET_ALL=0
    curl() { [[ "$*" != *"//127.0.0.1:12345"* ]] || return 7; _t_curl "$@"; }
    ( _action_update 1 0 1 ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq "$before" "$(n_files)"; t_eq "$N_ON" "$(n_addresses)"
}

# --- Configure Subpath Proxy ---------------------------------------------------

test_configure_proxy_applies_the_option_and_takes_it_back() {
    n_setup; n_install proxy
    USE_SUBNET_ALL=1
    _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$N_ON" "$(n_addresses)"; n_one_address_behind_the_proxy
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" "Stopping Seerr, which moves to 10.0.0.5:12345"
    # The subnet address alone in the line of the proxy, and 127.0.0.1 in a line of its own under it
    t_contains "$out" "Subpath proxy: 10.0.0.5:5054 -> 10.0.0.5:12345${C_RESET}"$'\n'"     ${C_MUTED}Fallback: 127.0.0.1:5054, kept for a host whose route leads there${C_RESET}"
    t_eq "" "$(grep '127\.0\.0\.1' "$HOME/out" | grep '10\.0\.0\.5' || true)" "a line that names both addresses"
    t_contains "$out" "Ready:"; t_contains "$out" "https://host.test$OMBI_BASE_PATH"
    t_eq 1 "$(grep -cE '^systemctl --user stop seerr$' "$HOME/.fake/calls")"
    t_eq 1 "$(grep -cE '^systemctl --user (start|restart) seerr$' "$HOME/.fake/calls")"
    t_called '^systemctl --user restart seerr-proxy'
    t_called '^curl .*http://10\.0\.0\.5:12345/api/v1/status'
    t_called "^curl .*http://127\.0\.0\.1:5054$OMBI_BASE_PATH/api/v1/status"
    t_eq "settings proxy" "$(_manifest_get "$(_backup_list | head -n1)" KIND) $(_manifest_get "$(_backup_list | head -n1)" ACTION)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    # A second time nothing has changed, and Seerr is left running
    : > "$HOME/.fake/calls"
    _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$N_ON" "$(n_addresses)"; t_not_called '^systemctl --user (stop|start|restart) seerr$'
    # Turned off: back to 127.0.0.1, with the unit that was always written
    USE_SUBNET_ALL=0; : > "$HOME/.fake/calls"
    _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$N_OFF" "$(n_addresses)"; n_one_address_behind_the_proxy
    out="$(cat "$HOME/out")"
    t_contains "$out" "Stopping Seerr, which moves to 127.0.0.1:12345"
    t_contains "$out" "Subpath proxy: 127.0.0.1:5054 -> 127.0.0.1:12345"; t_contains "$out" "Ready:"
    [[ "$out" != *"Fallback"* ]] || _t_die "a fallback is named on loopback"
    t_eq "$(printf '%s\n' "Environment=PROXY_PORT=5054" "Environment=TARGET_PORT=12345" "Environment=BASE_PATH=$OMBI_BASE_PATH" "Type=exec")" \
        "$(sed -n '/^\[Service\]$/,/^Type=/p' "$HOME/.config/systemd/user/seerr-proxy.service" | sed 1d)"
    t_called '^curl .*http://127\.0\.0\.1:12345/api/v1/status'
}

# Without the option the action is what it was: 127.0.0.1, and no subnet address is looked up
test_configure_proxy_without_the_option_is_as_before() {
    n_setup; n_install ours
    _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$N_OFF" "$(n_addresses)"; n_one_address_behind_the_proxy
    t_nofile "$HOME/lookups"
    t_contains "$(cat "$HOME/out")" "Stopping Seerr, which moves to 127.0.0.1:12345"
    t_contains "$(cat "$HOME/out")" "Subpath proxy: 127.0.0.1:5054 -> 127.0.0.1:12345"
    t_eq "" "$(grep -E 'subnet|Subnet' "$HOME/out" || true)"
    # The subnet address that was recorded stays recorded
    t_eq 1 "$(grep -c '^SUBNET_IP=10.0.0.5$' "$HOME/.config/seerr/install.conf")"
}

test_configure_proxy_with_the_option_and_no_subnet_address_stays_on_loopback_and_says_so() {
    n_setup; n_install proxy; N_SUBNET=""; USE_SUBNET_ALL=1
    local env; env="$(cksum < "$HOME/seerr/env.conf")"
    _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_eq "$N_NOT_APPLIED" "$(n_addresses)"; n_one_address_behind_the_proxy
    t_eq "$env" "$(cksum < "$HOME/seerr/env.conf")" "env.conf is as it was"
    [[ "$(cat "$HOME/out")" != *"which moves to"* ]] || _t_die "Seerr was said to move"
    local out; out="$(cat "$HOME/out")"
    t_contains "$out" 'The option "Subnet Everywhere" could not be applied, as no subnet address was found for this account: Seerr and the subpath proxy stay on 127.0.0.1'
    t_contains "$out" "Subpath proxy: 127.0.0.1:5054 -> 127.0.0.1:12345"; t_contains "$out" "Ready:"
    t_not_called '^curl .*http://10\.0\.0\.5:'
}

# Seerr does not answer at the new address: the change is undone, and every file is as it was
test_configure_proxy_that_is_undone_puts_the_old_addresses_back() {
    n_setup; n_install proxy
    USE_SUBNET_ALL=1
    local before; before="$(n_files)"
    curl() { [[ "$*" != *"//10.0.0.5:"* ]] || return 7; _t_curl "$@"; }
    ( _action_proxy ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "The change was undone"; t_eq "" "$(grep Ready "$HOME/out" || true)"
    t_eq "$before" "$(n_files)"
    t_eq "127.0.0.1 127.0.0.1" "$(_env_conf_get HOST) $(_proxy_target_host)"
    t_eq 0 "$(grep -c '^SUBNET_ALL=' "$HOME/.config/seerr/install.conf")" "the ledger is the one of before"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
    t_nofile "$MARKER_FILE"; t_nofile "$LOCK_FILE"
    # And the other way: on the subnet address, turned off, and Seerr does not answer on 127.0.0.1
    _t_fakes
    _action_proxy > /dev/null 2>&1; t_eq "$N_ON" "$(n_addresses)"
    before="$(n_files)"; USE_SUBNET_ALL=0
    curl() { [[ "$*" != *"//127.0.0.1:12345"* ]] || return 7; _t_curl "$@"; }
    ( _action_proxy ) > "$HOME/out" 2>&1; t_eq 1 "$?"
    t_contains "$(cat "$HOME/out")" "The change was undone"
    t_eq "$before" "$(n_files)"; t_eq "$N_ON" "$(n_addresses)"
    t_eq "active active" "$(systemctl --user is-active seerr) $(systemctl --user is-active seerr-proxy)"
}

# --- Never every interface behind the proxy --------------------------------------

# Whatever is installed, with the option or without, with a subnet address or none: behind the proxy
# Seerr listens on one address, the one the proxy connects to. An install that listened on every
# interface is among them, before and after this script took it over.
# $1 = the action: install (which updates what is installed) or proxy
n_every_combination() {
    local action="$1" from option subnet want what
    n_setup
    for from in none ours proxy base carried; do
        # Configure Subpath Proxy changes an install that is built
        [[ "$action" != "proxy" || "$from" != "none" ]] || continue
        for option in 0 1; do
            for subnet in 10.0.0.5 ""; do
                what="$action of [$from], option $option, subnet address [$subnet]"
                n_start_over; N_SUBNET=10.0.0.5
                n_install "$from"
                N_SUBNET="$subnet"; USE_SUBNET_ALL="$option"
                if [[ "$action" == "proxy" ]]; then
                    _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?" "$what: $(tail -n 5 "$HOME/out")"
                else
                    _action_install 1 0 > "$HOME/out" 2>&1; t_eq 0 "$?" "$what: $(tail -n 5 "$HOME/out")"
                fi
                want=127.0.0.1
                [[ "$option" -eq 0 || -z "$subnet" ]] || want=10.0.0.5
                t_eq "$want" "$(_env_conf_get HOST)" "$what"
                t_eq "$want" "$(_proxy_target_host)" "$what"
                t_eq "SEERR_HOST=$want LISTEN_ALL=0 SUBNET_ALL=$option" "$(n_addresses | cut -d' ' -f4-)" "$what"
                n_one_address_behind_the_proxy "$what"
                t_eq 1 "$(grep -c '^USE_OMBI_PROXY=1$' "$HOME/.config/seerr/install.conf")" "$what"
                [[ "$(cat "$HOME/out")" != *"listen on all interfaces"* ]] || _t_die "$what: every interface was named"
            done
        done
    done
}

test_install_and_update_never_leave_seerr_on_every_interface_behind_the_proxy() {
    n_every_combination install
}

test_configure_proxy_never_leaves_seerr_on_every_interface_behind_the_proxy() {
    n_every_combination proxy
}

# Whatever the step that names the address hands on, an address that is none is not written
test_an_address_that_is_not_one_is_never_written_behind_the_proxy() {
    n_setup
    local bad
    for bad in "" 0.0.0.0 "::" "*"; do
        N_BAD="$bad"
        _action_proxy_host() { ACTION_PROXY_HOST="$N_BAD"; }
        n_start_over; n_install none; USE_SUBNET_ALL=1
        _action_install 1 0 > "$HOME/out" 2>&1; t_eq 0 "$?" "install with [$bad]"
        t_eq "127.0.0.1 127.0.0.1" "$(_env_conf_get HOST) $(_proxy_target_host)" "install with [$bad]"
        n_one_address_behind_the_proxy "install with [$bad]"
        n_start_over; n_install carried; USE_SUBNET_ALL=1
        _action_proxy > "$HOME/out" 2>&1; t_eq 0 "$?" "proxy with [$bad]"
        t_eq "127.0.0.1 127.0.0.1" "$(_env_conf_get HOST) $(_proxy_target_host)" "proxy with [$bad]"
        n_one_address_behind_the_proxy "proxy with [$bad]"
        t_eq 1 "$(grep -c '^SEERR_HOST=127.0.0.1$' "$HOME/.config/seerr/install.conf")" "proxy with [$bad]"
    done
}

# --- Without the proxy -------------------------------------------------------------

# Whatever is installed: without the option Seerr listens on every interface, so that it can be
# reached at the host's name, and with it on the subnet address alone
test_without_the_proxy_the_option_decides_who_can_reach_seerr() {
    n_setup
    local from subnet what out
    for from in none ours base proxy carried; do
        for subnet in 10.0.0.5 ""; do
            what="[$from] with the subnet address [$subnet]"
            n_start_over; N_SUBNET=10.0.0.5; n_install "$from"
            N_SUBNET="$subnet"; USE_SUBNET_ALL=0
            _action_install 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?" "$what: $(tail -n 5 "$HOME/out")"
            t_eq "HOST=(none) target=- also=- SEERR_HOST= LISTEN_ALL=1 SUBNET_ALL=0" "$(n_addresses)" "$what"
            out="$(t_shown < "$HOME/out")"
            t_contains "$out" "http://host.test:$(_env_conf_get PORT)"; t_contains "$out" "is open to the web"
            [[ "$out" != *"Could not determine your subnet IP"* ]] || _t_die "$what: an address that is not used is said to be missing"

            n_start_over; N_SUBNET=10.0.0.5; n_install "$from"
            N_SUBNET="$subnet"; USE_SUBNET_ALL=1
            _action_install 0 0 > "$HOME/out" 2>&1; t_eq 0 "$?" "$what: $(tail -n 5 "$HOME/out")"
            # Without a subnet address it is not opened to everybody: that is the one thing not asked for
            t_eq "HOST=${subnet:-127.0.0.1} target=- also=- SEERR_HOST=${subnet:-127.0.0.1} LISTEN_ALL=0 SUBNET_ALL=1" \
                "$(n_addresses)" "$what, option on"
            out="$(t_shown < "$HOME/out")"
            [[ "$out" != *"open to the web"* ]] || _t_die "$what: said to be open with the option on"
            [[ -n "$subnet" ]] || t_contains "$out" 'The option "Subnet Everywhere" could not be applied'
        done
    done
}

# An update that is declined says so of the option without the proxy too, and how it is applied there
test_declined_update_without_the_proxy_says_that_the_option_was_not_applied() {
    n_setup; n_install ours
    local files; files="$(n_files)"
    _resolve_latest_tag() { LATEST_RELEASE_TAG="$DET_VERSION"; }
    USE_SUBNET_ALL=0
    _action_update 0 0 0 < <(printf 'n\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    t_contains "$(t_shown < "$HOME/out")" "Subnet Everywhere was not changed, as nothing was reinstalled. Run \"Reinstall / Update\" again and answer yes to apply it."
    t_eq "$files" "$(n_files)"
    USE_SUBNET_ALL=1
    _action_update 0 0 0 < <(printf 'n\n') > "$HOME/out" 2>&1; t_eq 0 "$?"
    [[ "$(cat "$HOME/out")" != *"Subnet Everywhere"* ]] || _t_die "said of an option that is as it is in use"
}
