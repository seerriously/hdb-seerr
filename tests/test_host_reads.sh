#!/bin/bash
# What the script reads of the host with its own code and the real programs: a port that nothing
# listens on, the user's subnet address from the kernel's tables, and the users in a real database.

# --- A port that nothing listens on ------------------------------------------

test_port_gives_the_port_of_the_range_that_nothing_listens_on() {
    # As ss writes them: an IPv4 address, an IPv6 address in brackets, and every address
    fake_listen 15000 radarr 10 10.0.0.5; fake_listen 15001 node 11 '[::1]'; fake_listen 15003 sonarr 12 '*'
    local i
    for ((i = 0; i < 10; i++)); do
        t_eq 15002 "$(_port 15000 15003)" "the only port of the range that is free"
    done
    t_called '^ss -Htan$'
}

# The port is picked at random among those that are free: 40 picks that leave one of three ports out
# are not to be expected (3 x (2/3)^40, less than once in a million runs)
test_port_gives_every_free_port_of_the_range_in_turn() {
    local i port seen=""
    for ((i = 0; i < 40; i++)); do
        port="$(_port 15000 15002)" || _t_die "no port was given"
        [[ "$port" =~ ^1500[012]$ ]] || _t_die "not a port of the range: $port"
        [[ " $seen " == *" $port "* ]] || seen+=" $port"
    done
    t_eq 3 "$(wc -w <<< "$seen")" "the ports that were given:$seen"
}

test_port_never_gives_the_port_to_leave_out() {
    local i
    for ((i = 0; i < 20; i++)); do
        t_eq 15001 "$(_port 15000 15001 15000)"
    done
}

test_port_gives_none_where_every_port_of_the_range_is_taken() {
    fake_listen 15000 radarr; fake_listen 15001 sonarr
    local out
    out="$(_port 15000 15001)"; t_eq 1 "$?"
    t_eq "" "$out"
}

# The one port that is free is the one to leave out: there is none, and that is said at once
test_port_gives_none_where_only_the_port_to_leave_out_is_free() {
    fake_listen 15001 radarr
    ( _port 15000 15001 15000 > "$HOME/out"; echo "$?" > "$HOME/rc" ) &
    local pid=$! i
    for ((i = 0; i < 100; i++)); do
        [[ ! -s "$HOME/rc" ]] || break
        command sleep 0.1
    done
    if [[ ! -s "$HOME/rc" ]]; then
        builtin kill -KILL "$pid" 2> /dev/null
        wait "$pid" 2> /dev/null
        _t_die "_port had not ended after 10 seconds"
    fi
    wait "$pid"
    t_eq 1 "$(< "$HOME/rc")"; t_eq "" "$(< "$HOME/out")"
}

# A list of listeners that cannot be read names no port as taken: a port of the range is given all
# the same, and never the one to leave out
test_port_gives_a_port_of_the_range_where_ss_fails() {
    fake_listen 15000 radarr
    # shellcheck disable=SC2329 # called by seerr.sh
    ss() { _t_record "ss $*"; echo "Cannot open netlink socket: Protocol not supported" >&2; return 255; }
    local out
    out="$(_port 15000 15001 15001 2> /dev/null)"; t_eq 0 "$?"
    t_eq 15000 "$out"; t_called '^ss -Htan$'
    # No ss at all
    # shellcheck disable=SC2329 # called by seerr.sh
    ss() { return 127; }
    out="$(_port 15000 15000 2> /dev/null)"; t_eq 0 "$?"
    t_eq 15000 "$out"
}

# --- Whose a listener is -----------------------------------------------------

# The kernel's lists of sockets name the account of every listener, to every account of the host.
# Only they say whose a listener is: that ss names no process for one says nothing, as nothing is
# known of what the host's ss names. The lists are files of the sandbox, in the kernel's own layout.
test_listener_owner_goes_by_the_account_that_the_kernels_lists_name() {
    local me
    me="$(id -u)"
    _listener_owner 12345 10.0.0.5; t_eq "none" "$LISTENER_OWNER"
    # This account's, though ss shows no process of it
    fake_listen 12345 - 1 10.0.0.5 "$me"
    _listener_owner 12345 10.0.0.5; t_eq "own" "$LISTENER_OWNER"
    _listener_owner 12346 10.0.0.5; t_eq "none" "$LISTENER_OWNER" "another port"
    _listener_owner 12345 10.0.0.6; t_eq "none" "$LISTENER_OWNER" "another address"
    # Another account's, and root's
    fake_listen_none; fake_listen 12345 node 7 10.0.0.5 "$T_OTHER_UID"
    _listener_owner 12345 10.0.0.5; t_eq "foreign" "$LISTENER_OWNER"
    fake_listen_none; fake_listen 12345 - 1 10.0.0.5 0
    _listener_owner 12345 10.0.0.5; t_eq "foreign" "$LISTENER_OWNER" "the account of root"
    # A connection is no listener
    fake_listen_none
    printf '   1: 0500000A:3039 0500000A:C350 01 00000000:00000000 00:00000000 00000000 %5d        0 5001 1 0000000000000000 100 0 0 10 0\n' \
        "$T_OTHER_UID" >> "$SEERR_PROC_ROOT/net/tcp"
    _listener_owner 12345 10.0.0.5; t_eq "none" "$LISTENER_OWNER" "a connection"
    # No port
    _listener_owner '' 10.0.0.5; t_eq "unknown" "$LISTENER_OWNER" "no port"
}

# A connection to an address is taken by the listener on that address, then by one on it through
# IPv6, and only without those by one on every address: the nearest one decides, as in the proxy
test_listener_owner_is_that_of_the_nearest_listener_a_connection_reaches() {
    fake_listen 12345 - 1 '*'
    _listener_owner 12345 10.0.0.5; t_eq "foreign" "$LISTENER_OWNER" "every address, through IPv6"
    fake_listen 12345 node 7 0.0.0.0
    _listener_owner 12345 10.0.0.5; t_eq "own" "$LISTENER_OWNER" "every IPv4 address before every address"
    fake_listen 12345 - 1 '[::ffff:10.0.0.5]'
    _listener_owner 12345 10.0.0.5; t_eq "foreign" "$LISTENER_OWNER" "the address through IPv6 before every address"
    fake_listen 12345 node 7 10.0.0.5
    _listener_owner 12345 10.0.0.5; t_eq "own" "$LISTENER_OWNER" "the address itself first"
    _listener_owner 12345 10.0.0.6; t_eq "own" "$LISTENER_OWNER" "another address: the one on every IPv4 address"
    # Without an address every listener on the port counts, and one of this account before the rest
    _listener_owner 12345 ''; t_eq "own" "$LISTENER_OWNER" "every listener, one of them this account's"
    fake_listen_none; fake_listen 12345 - 1 '[::1]'
    _listener_owner 12345 ''; t_eq "foreign" "$LISTENER_OWNER" "every listener, none of them this account's"
    _listener_owner 12345 127.0.0.1; t_eq "none" "$LISTENER_OWNER" "one that takes no connection to the address"
}

# A listener on every IPv6 address takes IPv4 connections too unless it was told not to. The
# kernel's list does not say which, and ss does: it writes the one that takes both as * and the
# one for IPv6 alone as [::]. One that takes no connection to the address does not hold the port
# there. Where a listener of another account is on the port and does not decide, that is left in
# LISTENER_ELSEWHERE: it listens at another address.
test_listener_owner_leaves_out_a_listener_that_takes_no_connection_to_the_address() {
    fake_listen 12345 - 1 '[::]'
    _listener_owner 12345 10.0.0.5; t_eq "none 1" "$LISTENER_OWNER $LISTENER_ELSEWHERE" "for IPv6 alone"
    fake_listen_none; fake_listen 12345 - 1 '*'
    _listener_owner 12345 10.0.0.5; t_eq "foreign 0" "$LISTENER_OWNER $LISTENER_ELSEWHERE" "takes IPv4 as well"
    # Where ss cannot say, such a listener counts as one that takes the connection
    fake_listen_none; fake_listen 12345 - 1 '[::]'
    # shellcheck disable=SC2329 # called by seerr.sh
    ss() { return 1; }
    _listener_owner 12345 10.0.0.5; t_eq "foreign 0" "$LISTENER_OWNER $LISTENER_ELSEWHERE" "ss cannot be read"
    # shellcheck disable=SC2329 # called by seerr.sh
    ss() { _t_ss "$@"; }
    # Another address, and one beside the nearest listener
    local address
    for address in 10.0.0.6 '[::1]' '[::ffff:10.0.0.6]'; do
        fake_listen_none; fake_listen 12345 - 1 "$address"
        _listener_owner 12345 10.0.0.5; t_eq "none 1" "$LISTENER_OWNER $LISTENER_ELSEWHERE" "$address"
    done
    fake_listen_none; fake_listen 12345 node 7 10.0.0.5; fake_listen 12345 - 1 0.0.0.0
    _listener_owner 12345 10.0.0.5; t_eq "own 1" "$LISTENER_OWNER $LISTENER_ELSEWHERE" "beside this account's on the address"
    # None of another account anywhere on the port
    fake_listen_none; fake_listen 12345 node 7 10.0.0.5; fake_listen 12346 - 1 10.0.0.6
    _listener_owner 12345 10.0.0.5; t_eq "own 0" "$LISTENER_OWNER $LISTENER_ELSEWHERE" "another port"
    _listener_owner '' 10.0.0.5; t_eq "unknown 0" "$LISTENER_OWNER $LISTENER_ELSEWHERE" "no port"
}

# Where the lists cannot be read, or name no account, nothing says whose the listener is: that is
# "could not tell", and never "another account's"
test_listener_owner_could_not_be_told_where_the_lists_do_not_say() {
    fake_listen 12345 - 1 10.0.0.5; fake_socket_lists_unreadable
    _listener_owner 12345 10.0.0.5; t_eq "unknown" "$LISTENER_OWNER" "no lists"
    # A host without IPv6 has no second list
    fake_listen_none; rm "$SEERR_PROC_ROOT/net/tcp6"
    _listener_owner 12345 10.0.0.5; t_eq "none" "$LISTENER_OWNER" "no second list"
    fake_listen 12345 - 1 10.0.0.5
    _listener_owner 12345 10.0.0.5; t_eq "foreign" "$LISTENER_OWNER" "no second list, a listener in the first"
    # A row that names no account
    fake_listen_none; fake_listen 12345 - 1 10.0.0.5 '-'
    _listener_owner 12345 10.0.0.5; t_eq "unknown" "$LISTENER_OWNER" "a row without an account"
    # A list that is there and cannot be read (root reads every file, so this is not run as root)
    if [[ "$(command id -u)" -ne 0 ]]; then
        fake_listen_none; fake_listen 12345 - 1 '*'; chmod 000 "$SEERR_PROC_ROOT/net/tcp"
        _listener_owner 12345 10.0.0.5; t_eq "foreign" "$LISTENER_OWNER" "the list that could be read names a listener"
        _listener_owner 12346 10.0.0.5; t_eq "unknown" "$LISTENER_OWNER" "one list unreadable and no listener in the other"
        chmod 600 "$SEERR_PROC_ROOT/net/tcp"; chmod 000 "$SEERR_PROC_ROOT/net/tcp6"
        _listener_owner 12346 10.0.0.5; t_eq "unknown" "$LISTENER_OWNER" "the second list unreadable"
        chmod 600 "$SEERR_PROC_ROOT/net/tcp6"
    fi
}

# --- The subnet address ------------------------------------------------------

# The host of these tests: the user id is 1234, whose range of addresses is 10.123.4.x. The kernel's
# tables are files of the sandbox, and the script's own functions read them.
s_host() {
    mkdir -p "$HOME/.install" "$HOME/.config/seerr"
    # shellcheck disable=SC2329 # called by seerr.sh
    id() { if [[ "$*" == "-u" ]]; then echo 1234; else command id "$@"; fi; }
    eval "_t_local_ipv4_addresses() $(declare -f _local_ipv4_addresses | tail -n +2)"
    eval "_t_listening_ipv4_addresses() $(declare -f _listening_ipv4_addresses | tail -n +2)"
    # shellcheck disable=SC2329 # called by seerr.sh
    _local_ipv4_addresses() { _t_local_ipv4_addresses "${1:-$HOME/fib_trie}"; }
    # shellcheck disable=SC2329 # called by seerr.sh
    _listening_ipv4_addresses() { _t_listening_ipv4_addresses "${1:-$HOME/tcp}"; }
}

# Write the kernel's table of addresses (/proc/net/fib_trie) of a machine that has these addresses
# and 127.0.0.1, each in both of its tables, as the kernel lists them  $@ = addresses
s_addresses() {
    local table addr
    for table in Main Local; do
        printf '%s:\n  +-- 0.0.0.0/0 3 0 5\n' "$table"
        printf '     +-- 127.0.0.0/8 2 0 2\n        |-- 127.0.0.1\n           /32 host LOCAL\n'
        printf '        |-- 127.255.255.255\n           /32 link BROADCAST\n'
        for addr in "$@"; do
            printf '     +-- %s/24 2 0 2\n        |-- %s\n           /24 link UNICAST\n' "${addr%.*}.0" "${addr%.*}.0"
            printf '        |-- %s\n           /32 host LOCAL\n' "$addr"
            printf '        |-- %s\n           /32 link BROADCAST\n' "${addr%.*}.255"
        done
    done > "$HOME/fib_trie"
}

# Write the kernel's table of TCP sockets (/proc/net/tcp)  $@ = "<address> <port> <uid> [<state>]",
# the state as the kernel writes it: 0A listens (the default), 01 is a connection
s_sockets() {
    local row addr port uid state a b c d n=0
    printf '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n' > "$HOME/tcp"
    for row in "$@"; do
        read -r addr port uid state <<< "$row"
        IFS=. read -r a b c d <<< "$addr"
        # The address is written back to front, as on x86
        printf '%4d: %02X%02X%02X%02X:%04X 00000000:0000 %s 00000000:00000000 00:00000000 00000000 %5d        0 %d 1 0000000000000000 100 0 0 10 0\n' \
            "$n" "$d" "$c" "$b" "$a" "$port" "${state:-0A}" "$uid" "$((5000 + n))" >> "$HOME/tcp"
        n=$((n + 1))
    done
}

# $1 = radarr|sonarr  $2 = the address its config has it listen on
s_app_binds() {
    mkdir -p "$HOME/.config/$1"
    printf '<Config>\n  <BindAddress>%s</BindAddress>\n  <Port>7878</Port>\n</Config>\n' "$2" > "$HOME/.config/$1/config.xml"
}

s_ledger_holds() {
    printf 'SUBNET_IP=%s\n' "$1" > "$LEDGER_FILE"
}

# Run _resolve_subnet_ip and print what it said, as a terminal shows it. SUBNET_IP is set here.
s_resolve() {
    _resolve_subnet_ip > "$HOME/out" 2>&1
    S_SAID="$(t_shown < "$HOME/out")"
}

test_user_id_lookup_gives_the_lowest_address_of_the_users_own_range() {
    s_host; s_addresses 10.99.0.1 10.123.4.9 10.123.4.7 10.123.40.1 172.16.0.5
    t_eq "10.123.4.7 10.123.4.9 10.123.40.1 10.99.0.1 127.0.0.1 172.16.0.5" "$(_local_ipv4_addresses | paste -sd' ')"
    t_eq "10.123.4.7" "$(_subnet_ip_from_uid)"
    # No address of that range: none, and not one that only begins alike
    s_addresses 10.99.0.1 10.123.40.1 10.12.34.1
    t_eq "" "$(_subnet_ip_from_uid)"
}

# The kernel's table cannot be read: what hostname -I prints is the second source
test_user_id_lookup_reads_hostname_where_the_address_table_cannot_be_read() {
    s_host
    # shellcheck disable=SC2329 # called by seerr.sh
    hostname() { if [[ "${1:-}" == "-I" ]]; then printf '172.16.0.5 10.123.4.8 fe80::1 \n'; else printf 'host.test\n'; fi; }
    t_nofile "$HOME/fib_trie"
    _local_ipv4_addresses > /dev/null; t_eq 1 "$?"
    t_eq "10.123.4.8" "$(_subnet_ip_from_uid)"
}

test_listening_addresses_are_those_of_this_users_listeners_most_used_first() {
    s_host
    s_sockets "127.0.0.1 8080 1234" "10.123.4.7 7878 1234" "10.123.4.7 8989 1234" "10.123.4.7 9117 1234" \
        "10.50.0.1 80 1234" "10.50.0.1 443 1234" \
        "10.9.9.9 1 999" "10.9.9.9 2 999" "10.9.9.9 3 999" "10.9.9.9 4 999" \
        "10.8.8.8 50000 1234 01" "0.0.0.0 22 0"
    # Not the listeners of another account, and not a connection
    t_eq "10.123.4.7 10.50.0.1 127.0.0.1" "$(_listening_ipv4_addresses | paste -sd' ')"
    t_eq "10.123.4.7" "$(_subnet_ip_from_sockets)"
    # None of this user's listeners is on a 10.x address
    s_sockets "127.0.0.1 8080 1234" "192.168.1.5 80 1234" "10.9.9.9 7878 999"
    t_eq "" "$(_subnet_ip_from_sockets)"
    # A table that cannot be read is told from one without a listener
    rm "$HOME/tcp"
    _listening_ipv4_addresses > /dev/null; t_eq 1 "$?"
    t_eq "" "$(_subnet_ip_from_sockets)"
}

test_subnet_address_is_the_one_of_subnet_lock_and_the_sources_that_agree_are_named() {
    s_host; s_addresses 10.123.4.7; s_sockets "10.123.4.7 7878 1234"
    echo '10.123.4.7' > "$HOME/.install/subnet.lock"
    s_app_binds radarr 10.123.4.7; s_app_binds sonarr '*'; s_ledger_holds 10.123.4.7
    s_resolve
    t_eq "10.123.4.7" "$SUBNET_IP"
    t_contains "$S_SAID" "Subnet IP 10.123.4.7 (from subnet.lock; confirmed by the user id lookup, your apps' listening sockets, the Radarr config, the ledger)"
    t_eq "" "$(grep -E 'WARNING|instead|not found' <<< "$S_SAID" || true)"
}

test_subnet_address_is_found_where_subnet_lock_is_gone() {
    s_host; s_addresses 10.123.4.7 172.16.0.5
    s_resolve
    t_eq "10.123.4.7" "$SUBNET_IP"
    t_contains "$S_SAID" "$HOME/.install/subnet.lock not found — checking the other sources"
    t_contains "$S_SAID" "Subnet IP 10.123.4.7 (from the user id lookup)"
    # Each later source alone finds it too: the user's listeners, an app's config, the ledger
    s_addresses 10.50.0.1; s_sockets "10.50.0.1 7878 1234"
    s_resolve; t_eq "10.50.0.1" "$SUBNET_IP"; t_contains "$S_SAID" "(from your apps' listening sockets)"
    rm "$HOME/tcp"; s_app_binds sonarr 10.50.0.1
    s_resolve; t_eq "10.50.0.1" "$SUBNET_IP"; t_contains "$S_SAID" "(from the Sonarr config)"
    rm -r "$HOME/.config/sonarr"; s_ledger_holds 10.50.0.1
    s_resolve; t_eq "10.50.0.1" "$SUBNET_IP"; t_contains "$S_SAID" "(from the ledger)"
}

test_subnet_address_names_every_source_that_has_another() {
    s_host; s_addresses 10.123.4.7
    echo 'SUBNET=10.123.4.7' > "$HOME/.install/subnet.lock"
    s_app_binds radarr 10.123.4.7; s_app_binds sonarr 10.9.9.9; s_ledger_holds 10.123.4.8
    s_resolve
    t_eq "10.123.4.7" "$SUBNET_IP"
    t_contains "$S_SAID" "Subnet IP 10.123.4.7 (from subnet.lock; confirmed by the user id lookup, the Radarr config)"
    t_contains "$S_SAID" "the Sonarr config has 10.9.9.9 instead — using 10.123.4.7, check which is right"
    t_contains "$S_SAID" "the ledger has 10.123.4.8 instead — using 10.123.4.7, check which is right"
    t_eq 1 "$(grep -c 'WARNING' <<< "$S_SAID")" "boxes"
}

# The first source whose address this machine has is taken: a subnet.lock that names an address of
# another machine is passed over, and is named as one that has another
test_subnet_address_of_a_source_is_passed_over_where_this_machine_does_not_have_it() {
    s_host; s_addresses 10.123.4.7
    echo '10.5.5.5' > "$HOME/.install/subnet.lock"; s_ledger_holds 10.123.4.7
    s_resolve
    t_eq "10.123.4.7" "$SUBNET_IP"
    t_contains "$S_SAID" "Subnet IP 10.123.4.7 (from the user id lookup; confirmed by the ledger)"
    t_contains "$S_SAID" "subnet.lock has 10.5.5.5 instead — using 10.123.4.7, check which is right"
}

# Loopback, "every address" and an address of another machine are none that Seerr could be given
test_no_subnet_address_where_no_source_names_one_of_this_machine() {
    s_host; s_addresses 172.16.0.5
    echo '127.0.0.1' > "$HOME/.install/subnet.lock"
    s_app_binds radarr 0.0.0.0; s_app_binds sonarr '*'; s_ledger_holds 10.5.5.5
    SUBNET_IP=10.1.1.1
    s_resolve
    t_eq "" "$SUBNET_IP"
    t_contains "$S_SAID" "Could not determine your subnet IP"
    t_eq "" "$(grep -F 'Subnet IP ' <<< "$S_SAID" || true)"
}

# Without the kernel's table of addresses there is nothing to hold an address against: the first
# source is taken at its word
test_subnet_address_is_taken_at_its_word_where_the_address_table_cannot_be_read() {
    s_host
    echo '10.123.4.7' > "$HOME/.install/subnet.lock"; s_ledger_holds 10.5.5.5
    s_resolve
    t_eq "10.123.4.7" "$SUBNET_IP"
    t_contains "$S_SAID" "Subnet IP 10.123.4.7 (from subnet.lock)"
    t_contains "$S_SAID" "the ledger has 10.5.5.5 instead"
}

# --- The users of a real database --------------------------------------------

S_NO_SQLITE3="skip: no sqlite3 program on PATH to make a real database with and to count its users (on Debian and Ubuntu: sudo apt-get install sqlite3)"
S_SQLITE3=""

# From here on the script runs the real sqlite3, as it does on a host, and each call is recorded.
# Status 1 where the machine of the tests has none.
s_real_sqlite3() {
    S_SQLITE3="$(type -P sqlite3)" || return 1
    # shellcheck disable=SC2329 # called by seerr.sh
    sqlite3() { _t_record "sqlite3 $*"; "$S_SQLITE3" "$@"; }
    mkdir -p "$HOME/.config/seerr/db"
}

# Run the real sqlite3 as a test does: without a start file  $1 = database  stdin = what to run
s_sql() {
    "$S_SQLITE3" -batch -init /dev/null "$1" > /dev/null || _t_die "sqlite3 failed on $1"
}

# Make a database as a Seerr that was stopped leaves it: one file, with the table of its users
# $1 = path  $2 = number of users
s_database() {
    local i
    mkdir -p "${1%/*}"
    {
        printf 'create table "user" (id integer primary key, email text not null);\n'
        for ((i = 1; i <= $2; i++)); do
            printf "insert into \"user\" (email) values ('user%d@example.test');\n" "$i"
        done
    } | s_sql "$1"
}

S_NO_WAL="skip: the sqlite3 program on PATH leaves no -wal beside a database as it closes (it does not know \".dbconfig no_ckpt_on_close\", or does not keep to it), so a database as a running Seerr has it cannot be made here"

# Make a database as a running Seerr has it: $2 users are in the file, and $3 more only in the -wal
# beside it, which sqlite3 is told to leave there as it closes  $1 = path
# Status 1 where this sqlite3 wrote them into the file as it closed all the same: the test then
# skips, as it has nothing to read (S_NO_WAL). An older sqlite3 answers the line it does not know
# with an error and goes on, so its status is not looked at: the database says what it did.
s_database_with_wal() {
    local i
    s_database "$1" "$2"
    printf 'pragma journal_mode=wal;\n' | s_sql "$1"
    {
        printf '.dbconfig no_ckpt_on_close on\npragma wal_autocheckpoint=0;\n'
        for ((i = 1; i <= $3; i++)); do
            printf "insert into \"user\" (email) values ('later%d@example.test');\n" "$i"
        done
    } | "$S_SQLITE3" -batch -init /dev/null "$1" > /dev/null 2>&1
    [[ ! -s "$1-wal" ]] || return 0
    # Anything but all users in the file is a fault of the helper, not a sqlite3 that cannot do it
    [[ "$("$S_SQLITE3" -batch -init /dev/null -noheader -list "$1" 'select count(*) from "user";' 2> /dev/null)" == "$(($2 + $3))" ]] \
        || _t_die "sqlite3 left no -wal beside $1, and the users are not in the file either"
    return 1
}

# The names and check sums of all that lies in a folder
s_folder() {
    (cd "$1" && find . -mindepth 1 | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s\n' "$f" "$(cksum < "$f")"; done)
}

test_users_of_a_real_database_are_counted() {
    s_real_sqlite3 || { echo "$S_NO_SQLITE3"; return 0; }
    local db="$HOME/.config/seerr/db/db.sqlite3"
    s_database "$db" 0
    _seerr_db_users; t_eq "none" "$SEERR_DB_USERS" "$SEERR_DB_WHY"; t_eq "" "$SEERR_DB_WHY"
    rm "$db"; s_database "$db" 3
    _seerr_db_users; t_eq "some" "$SEERR_DB_USERS" "$SEERR_DB_WHY"; t_eq "" "$SEERR_DB_WHY"
    t_called '^sqlite3 -batch -init /dev/null -noheader -list -readonly file:'
}

# A database that was closed is read as a file that nobody changes: nothing is made beside it, also
# where nothing could be. Its path is given to sqlite3 as an address, so every character of it that
# means something in an address is written out.
test_reading_a_real_database_leaves_it_and_its_folder_as_they_were() {
    s_real_sqlite3 || { echo "$S_NO_SQLITE3"; return 0; }
    local dir="$HOME/odd folder?mode=rwc#part%41&x" db before
    db="$dir/db.sqlite3"; s_database "$db" 2
    before="$(s_folder "$dir")"
    _seerr_db_users "$db"; t_eq "some" "$SEERR_DB_USERS" "$SEERR_DB_WHY"
    t_eq "$before" "$(s_folder "$dir")" "the folder of the database"
    [[ "$EUID" -ne 0 ]] || return 0
    # The answer is read before anything is asserted, so that the folder can be removed again
    chmod a-w "$dir" "$db"; _seerr_db_users "$db"; chmod u+w "$dir" "$db"
    t_eq "some" "$SEERR_DB_USERS" "from a folder that cannot be written to: $SEERR_DB_WHY"
    t_eq "$before" "$(s_folder "$dir")" "the folder of the database"
}

# A running Seerr keeps what was written last in a -wal beside the database: the users in it count
test_users_of_a_real_database_in_use_are_read_with_its_wal() {
    s_real_sqlite3 || { echo "$S_NO_SQLITE3"; return 0; }
    local db="$HOME/.config/seerr/db/db.sqlite3"
    s_database_with_wal "$db" 0 1 || { echo "$S_NO_WAL"; return 0; }
    # The file alone has no user
    cp "$db" "$HOME/alone.sqlite3"
    _seerr_db_users "$HOME/alone.sqlite3"; t_eq "none" "$SEERR_DB_USERS" "$SEERR_DB_WHY"
    _seerr_db_users; t_eq "some" "$SEERR_DB_USERS" "$SEERR_DB_WHY"
    t_file "$db-wal"
}

# Nothing is ever written into a backup: its database that has a -wal is read from a copy of the
# two, which is removed again
test_users_of_a_real_database_in_a_backup_are_read_from_a_copy() {
    s_real_sqlite3 || { echo "$S_NO_SQLITE3"; return 0; }
    local dir="$HOME/backup/config-home/db" db before
    db="$dir/db.sqlite3"; s_database_with_wal "$db" 0 2 || { echo "$S_NO_WAL"; return 0; }
    rm -f "$db-shm"
    before="$(s_folder "$dir")"
    _seerr_db_users "$db" backup
    t_eq "some" "$SEERR_DB_USERS" "$SEERR_DB_WHY"
    t_eq "$before" "$(s_folder "$dir")" "the folder of the backup's database"
    t_eq "" "$DB_COPY_DIR"; t_eq "" "$(find "$HOME/.config/seerr" -mindepth 1 -maxdepth 1 -name '.seerr-work.*')" "copies left behind"
    t_called "^sqlite3 .* $HOME/\.config/seerr/\.seerr-work\.db\.[A-Za-z0-9]+/db\.sqlite3 "
    # Without a -wal it is read where it lies, as a file that nobody changes
    rm "$db-wal"; before="$(s_folder "$dir")"
    _seerr_db_users "$db" backup
    t_eq "none" "$SEERR_DB_USERS" "$SEERR_DB_WHY"; t_eq "$before" "$(s_folder "$dir")" "the folder of the backup's database"
}

# What is no database of Seerr's has no count, and none is guessed
test_a_real_sqlite3_counts_nothing_in_what_is_no_database_of_seerr() {
    s_real_sqlite3 || { echo "$S_NO_SQLITE3"; return 0; }
    local db="$HOME/.config/seerr/db/db.sqlite3"
    echo 'this is no database' > "$db"
    _seerr_db_users; t_eq "unknown" "$SEERR_DB_USERS"; t_contains "$SEERR_DB_WHY" "sqlite3 could not count the users in $db"
    # A database without the table of the users
    rm "$db"; printf 'create table "session" (id text);\n' | s_sql "$db"
    _seerr_db_users; t_eq "unknown" "$SEERR_DB_USERS"; t_contains "$SEERR_DB_WHY" "sqlite3 could not count the users in $db"
    # An empty file is a database without a table
    : > "$db"
    _seerr_db_users; t_eq "unknown" "$SEERR_DB_USERS"
}

# The user's own start file of sqlite3 can print, and can lay an answer out so that it is no number:
# it is not read. sqlite3 looks for it in the folder of the user's settings, and older versions only
# in the home folder that the list of accounts names, which no test can stand in for.
test_a_real_sqlite3_does_not_read_the_users_start_file() {
    s_real_sqlite3 || { echo "$S_NO_SQLITE3"; return 0; }
    local db="$HOME/.config/seerr/db/db.sqlite3" file
    export XDG_CONFIG_HOME="$HOME/.config"
    mkdir -p "$XDG_CONFIG_HOME/sqlite3"
    for file in "$HOME/.sqliterc" "$XDG_CONFIG_HOME/sqlite3/sqliterc"; do
        printf '%s\n' '.headers on' '.mode box' '.print from the start file' "select 'from the start file';" > "$file"
    done
    s_database "$db" 1
    # It is one that this sqlite3 reads when it is not told otherwise
    if [[ "$("$S_SQLITE3" -batch "$db" 'select 1' 2> /dev/null)" != *"from the start file"* ]]; then
        echo "skip: this sqlite3 looks for no start file below \$HOME, so that the script keeps it from reading one cannot be shown"
        return 0
    fi
    _seerr_db_users; t_eq "some" "$SEERR_DB_USERS" "$SEERR_DB_WHY"
    rm "$db"; s_database "$db" 0
    _seerr_db_users; t_eq "none" "$SEERR_DB_USERS" "$SEERR_DB_WHY"
}
