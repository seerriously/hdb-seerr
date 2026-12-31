#!/bin/bash
# proxy.mjs as the script writes it, run by a real Node between a client and a small upstream that
# stands in for Seerr. Without a Node on this machine these tests are skipped, and say so.
# shellcheck source=tests/lib.sh
# shellcheck disable=SC2317,SC2329 # tests and their stubs are called by tests/run.sh, not from here

S_BASE=/tester/ombi
S_NO_NODE="skip: no Node on PATH or under ~/.nvm/versions/node to run proxy.mjs with"

# Write proxy.mjs with the script's own function and set S_NODE to a real Node. Status 1 without one.
s_proxy_written() {
    mkdir -p "$SEERR_DIR"
    _write_proxy_script
    t_file "$SEERR_DIR/proxy.mjs"
    S_NODE="$(t_real_node)"
}

# Start the upstream and the proxy on ports that are free now. Both are stopped when the test ends.
# Sets S_PORT, the port the proxy listens on, and S_UPSTREAM_PORT, the port of the upstream.
# $1 = the address the upstream listens on (default 127.0.0.1)  $2... = more for the environment of
# the proxy, each as NAME=value. With S_BLOCK set to an address, another program holds the proxy's
# port at that address before the proxy starts.
s_proxy_up() {
    local i upstream_port="" upstream_host="${1:-127.0.0.1}"
    (($# == 0)) || shift
    rm -f "$HOME/upstream.port" "$HOME/blocker.up" "$HOME/upstream.requests"
    cat > "$HOME/upstream.mjs" << 'EOF'
import http from 'node:http';
import fs from 'node:fs';

const cookies = {
  '/one': ['connect.sid=s%3Aabc.def%2Fghi; Path=/; Expires=Wed, 30 Dec 2026 10:00:00 GMT; HttpOnly; Secure; SameSite=Lax'],
  '/two': ['first=1; Path=/; HttpOnly', 'second=2; Secure; PATH=/'],
  '/bare': ['bare=3; HttpOnly; Secure; SameSite=Lax'],
  '/other': ['under=4; Path=/tester/ombi/api', 'elsewhere=5; Path=/api', 'path=/; Secure'],
};
// "/two" is passed through as it comes, the others go the way of a text body that is rewritten
const types = { '/two': 'application/octet-stream' };

// A page of Seerr's, as a test wrote it beside this file
const chunk = new URL('./chunk.js', import.meta.url);

// Every request that arrives is written down, so that a test can tell that none did
const seen = new URL('./upstream.requests', import.meta.url);

const server = http.createServer((req, res) => {
  fs.appendFileSync(seen, `${req.url}\n`);
  if (req.url === '/chunk.js' && fs.existsSync(chunk)) {
    res.writeHead(200, { 'content-type': 'application/javascript' });
    res.end(fs.readFileSync(chunk));
    return;
  }
  if (req.url === '/redirect') {
    res.writeHead(302, { location: '/setup' });
    res.end();
    return;
  }
  const headers = { 'content-type': types[req.url] || 'text/plain' };
  if (cookies[req.url]) headers['set-cookie'] = cookies[req.url];
  res.writeHead(cookies[req.url] || req.url === '/plain' ? 200 : 404, headers);
  res.end(`upstream saw ${req.url}`);
});
server.on('upgrade', (req, socket) => {
  fs.appendFileSync(seen, `upgrade ${req.url}\n`);
  socket.end('HTTP/1.1 101 Switching Protocols\r\nUpgrade: test\r\nConnection: Upgrade\r\n\r\nhello from upstream');
});
process.on('SIGTERM', () => process.exit(0));
server.listen(0, process.argv[3], () => fs.writeFileSync(process.argv[2], `${server.address().port}\n`));
EOF
    cat > "$HOME/upgrade.mjs" << 'EOF'
// upgrade.mjs <port> <path>: ask for another protocol on the connection, and print all that comes back
import net from 'node:net';

const [port, path] = process.argv.slice(2);
setTimeout(() => { console.error('no answer in 10 seconds'); process.exit(3); }, 10000);
let out = '';
const socket = net.connect(Number(port), '127.0.0.1', () =>
  socket.write(`GET ${path} HTTP/1.1\r\nHost: test\r\nConnection: Upgrade\r\nUpgrade: test\r\n\r\n`));
socket.on('data', (c) => { out += c; });
socket.on('close', () => { console.log(out); process.exit(0); });
socket.on('error', (err) => { console.error(String(err)); process.exit(1); });
EOF
    cat > "$HOME/get.mjs" << 'EOF'
// get.mjs <port> <path> [address]: print the status, every header of the answer on a line of its own,
// and the body
import http from 'node:http';

const [port, path, hostname = '127.0.0.1'] = process.argv.slice(2);
setTimeout(() => { console.error('no answer in 10 seconds'); process.exit(3); }, 10000);
http.get({ hostname, port, path, agent: false }, (res) => {
  console.log(`status: ${res.statusCode}`);
  for (let i = 0; i < res.rawHeaders.length; i += 2) {
    console.log(`${res.rawHeaders[i].toLowerCase()}: ${res.rawHeaders[i + 1]}`);
  }
  let body = '';
  res.on('data', (c) => { body += c; });
  res.on('end', () => { console.log(`body: ${body}`); process.exit(0); });
}).on('error', (err) => { console.error(String(err)); process.exit(1); });
EOF
    t_background "$HOME/upstream.log" "$S_NODE" "$HOME/upstream.mjs" "$HOME/upstream.port" "$upstream_host"
    for ((i = 0; i < 200; i++)); do
        [[ ! -s "$HOME/upstream.port" ]] || break
        command sleep 0.05
    done
    [[ -s "$HOME/upstream.port" ]] || _t_die "the upstream did not start: $(cat "$HOME/upstream.log")"
    read -r upstream_port < "$HOME/upstream.port"
    S_UPSTREAM_PORT="$upstream_port"
    # A port that is free at every address of this machine, as some tests use two of them
    S_PORT="$("$S_NODE" -e 'const s = require("node:net").createServer(); s.listen(0, () => { console.log(s.address().port); s.close(); });')"
    [[ "$S_PORT" =~ ^[0-9]+$ ]] || _t_die "no free port for the proxy: [$S_PORT]"
    if [[ -n "${S_BLOCK:-}" ]]; then
        t_background "$HOME/blocker.log" "$S_NODE" -e 'const s = require("node:net").createServer(); s.listen(Number(process.argv[1]), process.argv[2], () => require("node:fs").writeFileSync(process.argv[3], "up\n"));' \
            "$S_PORT" "$S_BLOCK" "$HOME/blocker.up"
        for ((i = 0; i < 200; i++)); do
            [[ ! -s "$HOME/blocker.up" ]] || break
            command sleep 0.05
        done
        [[ -s "$HOME/blocker.up" ]] || _t_die "nothing could hold $S_BLOCK:$S_PORT: $(cat "$HOME/blocker.log")"
    fi
    t_background "$HOME/proxy.log" env PROXY_PORT="$S_PORT" TARGET_PORT="$upstream_port" BASE_PATH="$S_BASE" "$@" \
        "$S_NODE" "$SEERR_DIR/proxy.mjs"
    for ((i = 0; i < 200; i++)); do
        ! grep -q "listening on http://127.0.0.1:$S_PORT " "$HOME/proxy.log" || return 0
        command sleep 0.05
    done
    _t_die "the proxy did not start: $(cat "$HOME/proxy.log")"
}

# Print what the proxy answers  $1 = the path below the base path  $2 = the address it is asked at
# (default 127.0.0.1)
s_get() {
    "$S_NODE" "$HOME/get.mjs" "$S_PORT" "$S_BASE$1" "${2:-127.0.0.1}" || _t_die "no answer for $1 at ${2:-127.0.0.1}"
}

# True when nothing listens on the proxy's port at this address  $1 = the address
s_refused() {
    local out
    out="$("$S_NODE" "$HOME/get.mjs" "$S_PORT" "$S_BASE/plain" "$1" 2>&1)" && return 1
    [[ "$out" == *ECONNREFUSED* ]] || _t_die "asked at $1, the answer was neither one of the proxy nor a refusal: $out"
}

# Wait until the proxy has written this to its log  $1 = the text
s_logged() {
    local i
    for ((i = 0; i < 200; i++)); do
        ! grep -qF -- "$1" "$HOME/proxy.log" || return 0
        command sleep 0.05
    done
    _t_die "the proxy did not log [$1]: $(cat "$HOME/proxy.log")"
}

# Stop the proxy that was started last, as systemd stops it, and return the status it ends with
s_proxy_stop() {
    local wrapper="${T_STARTED[-1]}" pid
    pid="$(command pgrep -P "$wrapper")" || _t_die "the proxy is not running"
    kill -TERM "$pid"
    wait "$wrapper"
}

# Print the values of every Set-Cookie header in an answer, one per line  $1 = the answer
s_cookies() {
    sed -n 's/^set-cookie: //p' <<< "$1"
}

test_proxy_script_is_valid_javascript() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    local out
    out="$("$S_NODE" --check "$SEERR_DIR/proxy.mjs" 2>&1)" || _t_die "node --check refuses proxy.mjs: $out"
}

# Seerr sets its session cookie for "/", which on a shared hostname is every other account's app too
test_proxy_scopes_a_cookie_for_the_root_to_the_base_path() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    local out
    out="$(s_get /one)"
    t_contains "$out" "status: 200"
    t_contains "$out" "body: upstream saw /one"
    # The value and every other attribute are as the upstream sent them
    t_eq "connect.sid=s%3Aabc.def%2Fghi; Path=$S_BASE; Expires=Wed, 30 Dec 2026 10:00:00 GMT; HttpOnly; Secure; SameSite=Lax" \
        "$(s_cookies "$out")"
}

test_proxy_scopes_every_cookie_of_one_answer() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    local out
    out="$(s_get /two)"
    t_contains "$out" "status: 200"
    # The name of the attribute is matched whatever its case, and at the end of the cookie too
    t_eq "first=1; Path=$S_BASE; HttpOnly"$'\n'"second=2; Secure; PATH=$S_BASE" "$(s_cookies "$out")"
}

test_proxy_leaves_other_cookies_alone() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    local out
    out="$(s_get /bare)"
    t_eq "bare=3; HttpOnly; Secure; SameSite=Lax" "$(s_cookies "$out")" "a cookie without a Path"
    out="$(s_get /other)"
    # A path under the base path, another path, and a cookie that is itself called "path"
    t_eq "under=4; Path=$S_BASE/api"$'\n'"elsewhere=5; Path=/api"$'\n'"path=/; Secure" "$(s_cookies "$out")"
    out="$(s_get /plain)"
    t_contains "$out" "status: 200"
    t_eq "" "$(s_cookies "$out")" "an answer without a cookie gets none"
}

test_proxy_still_rewrites_a_redirect() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    local out
    out="$(s_get /redirect)"
    t_contains "$out" "status: 302"
    t_contains "$out" "location: $S_BASE/setup"
    t_eq "" "$(s_cookies "$out")"
}

# --- Addresses that name Jellyfin or Emby -------------------------------------
# A web server in front can take every address that holds /jellyfin/ or /emby/ for the media server's
# own and never hand it to the proxy. So a browser is given those two segments of Seerr's API with a
# "~" behind the name, and the proxy takes that away again before Seerr.

test_proxy_gives_a_browser_another_spelling_of_jellyfin_and_emby_in_the_api() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    local out
    # shellcheck disable=SC2016 # the page is JavaScript, and ${...} is its own
    printf '%s' 'h.f.post("/api/v1/settings/jellyfin/library/sync");' \
        'h.f.put(`/api/v1/settings/jellyfin/library/${e}`,{enabled:!0});' \
        'U("/api/v1/settings/jellyfin/sync");' \
        'f.f.post(`/api/v1/user/${l?.id}/settings/linked-accounts/jellyfin/quickconnect`);' \
        'x("/api/v1/settings/emby/users");' \
        'r={route:"/settings/jellyfin",regex:/^\/settings\/jellyfin/};' \
        'a="/api/v1/auth/jellyfin";b="see /docs/jellyfin/setup or /emby/web";' \
        'c="/api/v1/settings/plex/library";d="/api/v1/x" + "/jellyfin/y"' > "$HOME/chunk.js"
    out="$(s_get /chunk.js)"
    t_contains "$out" "status: 200"
    # shellcheck disable=SC2016 # as above
    t_eq 'body: h.f.post("/tester/ombi/api/v1/settings/jellyfin~/library/sync");h.f.put(`/tester/ombi/api/v1/settings/jellyfin~/library/${e}`,{enabled:!0});U("/tester/ombi/api/v1/settings/jellyfin~/sync");f.f.post(`/tester/ombi/api/v1/user/${l?.id}/settings/linked-accounts/jellyfin~/quickconnect`);x("/tester/ombi/api/v1/settings/emby~/users");r={route:"/settings/jellyfin",regex:/^\/settings\/jellyfin/};a="/tester/ombi/api/v1/auth/jellyfin";b="see /docs/jellyfin/setup or /emby/web";c="/tester/ombi/api/v1/settings/plex/library";d="/tester/ombi/api/v1/x" + "/jellyfin/y"' \
        "$(grep '^body: ' <<< "$out")"
}

test_proxy_hands_seerr_the_address_as_seerr_knows_it() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    t_contains "$(s_get '/api/v1/settings/jellyfin~/library/sync')" "body: upstream saw /api/v1/settings/jellyfin/library/sync"
    t_contains "$(s_get '/api/v1/settings/emby~/users')" "body: upstream saw /api/v1/settings/emby/users"
    t_contains "$(s_get '/api/v1/user/7/settings/linked-accounts/jellyfin~/quickconnect')" \
        "body: upstream saw /api/v1/user/7/settings/linked-accounts/jellyfin/quickconnect"
    # An address that reaches the proxy as Seerr knows it, as at the proxy's own port, is handed on
    t_contains "$(s_get /api/v1/settings/jellyfin/sync)" "body: upstream saw /api/v1/settings/jellyfin/sync"
    # Only that segment, only in the path, and only in Seerr's API
    t_contains "$(s_get '/api/v1/settings/jellyfin~')" "body: upstream saw /api/v1/settings/jellyfin~"
    t_contains "$(s_get '/api/v1/settings/plex~/sync')" "body: upstream saw /api/v1/settings/plex~/sync"
    t_contains "$(s_get '/api/v1/search?query=/jellyfin~/x')" "body: upstream saw /api/v1/search?query=/jellyfin~/x"
    t_contains "$(s_get '/api/v1/settings/emby~/users?take=5&q=/emby~/')" \
        "body: upstream saw /api/v1/settings/emby/users?take=5&q=/emby~/"
    t_contains "$(s_get '/x/jellyfin~/y')" "body: upstream saw /x/jellyfin~/y"
}

# --- The addresses -----------------------------------------------------------
# 127.0.0.2 stands in for the subnet address: like every address in 127.0.0.0/8 it can be listened on
# on any Linux machine, and what listens on one of them is not reached at another.

# With nothing about addresses in its environment, as in a unit that an earlier version wrote
test_proxy_with_no_address_in_its_environment_uses_loopback_alone() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    t_eq "Seerr subpath proxy listening on http://127.0.0.1:$S_PORT -> :$S_UPSTREAM_PORT (base: $S_BASE)" "$(cat "$HOME/proxy.log")"
    s_refused 127.0.0.2 || _t_die "the proxy answers at a second address"
}

test_proxy_connects_to_seerr_at_the_address_in_its_environment() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    # The upstream is at 127.0.0.2 alone
    s_proxy_up 127.0.0.2 TARGET_HOST=127.0.0.2
    local out
    out="$(s_get /plain)"
    t_contains "$out" "status: 200"; t_contains "$out" "body: upstream saw /plain"
    t_contains "$(s_get /redirect)" "location: $S_BASE/setup"
    t_eq "Seerr subpath proxy listening on http://127.0.0.1:$S_PORT -> 127.0.0.2:$S_UPSTREAM_PORT (base: $S_BASE)" "$(cat "$HOME/proxy.log")"
    s_refused 127.0.0.2 || _t_die "the proxy listens where it only connects to"
}

# What it says of a Seerr that does not answer names the address it really tried
test_proxy_names_the_address_at_which_seerr_does_not_answer() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    local out
    s_proxy_up 127.0.0.1 TARGET_HOST=127.0.0.2
    out="$(s_get /plain)"
    t_contains "$out" "status: 502"; t_contains "$out" "Seerr is not answering on 127.0.0.2:$S_UPSTREAM_PORT yet."
    s_proxy_up 127.0.0.2
    out="$(s_get /plain)"
    t_contains "$out" "status: 502"; t_contains "$out" "Seerr is not answering on 127.0.0.1:$S_UPSTREAM_PORT yet."
}

test_proxy_listens_on_a_second_address_beside_loopback() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up 127.0.0.1 LISTEN_HOST=127.0.0.2
    s_logged "Seerr subpath proxy also listening on http://127.0.0.2:$S_PORT"
    local out address
    for address in 127.0.0.1 127.0.0.2; do
        out="$(s_get /plain "$address")"
        t_contains "$out" "status: 200"; t_contains "$out" "body: upstream saw /plain"
        t_contains "$(s_get /redirect "$address")" "location: $S_BASE/setup"
        t_eq "connect.sid=s%3Aabc.def%2Fghi; Path=$S_BASE; Expires=Wed, 30 Dec 2026 10:00:00 GMT; HttpOnly; Secure; SameSite=Lax" \
            "$(s_cookies "$(s_get /one "$address")")" "asked at $address"
    done
    t_eq 2 "$(wc -l < "$HOME/proxy.log")"
}

test_proxy_with_both_addresses_in_its_environment_serves_seerr_from_the_second() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up 127.0.0.2 TARGET_HOST=127.0.0.2 LISTEN_HOST=127.0.0.2
    s_logged "also listening on http://127.0.0.2:$S_PORT"
    t_contains "$(s_get /plain 127.0.0.1)" "body: upstream saw /plain"
    t_contains "$(s_get /plain 127.0.0.2)" "body: upstream saw /plain"
}

# The second address is held by another program: the proxy says so and serves on 127.0.0.1
test_proxy_goes_on_serving_on_loopback_when_the_second_address_cannot_be_listened_on() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    S_BLOCK=127.0.0.2
    s_proxy_up 127.0.0.1 LISTEN_HOST=127.0.0.2
    s_logged "Could not listen on 127.0.0.2:$S_PORT"
    t_contains "$(cat "$HOME/proxy.log")" "The proxy goes on serving on 127.0.0.1:$S_PORT alone."
    [[ "$(cat "$HOME/proxy.log")" != *"also listening"* ]] || _t_die "the proxy says it listens where it cannot"
    local out
    out="$(s_get /plain)"
    t_contains "$out" "status: 200"; t_contains "$out" "body: upstream saw /plain"
    command sleep 0.3
    t_contains "$(s_get /plain)" "status: 200"
    s_proxy_stop; t_eq 0 "$?" "stopped after the second address could not be listened on"
}

# Whatever its environment names, it never listens on every interface and never connects to "any"
# address: such a value counts as none, and so does a name in place of an address
test_proxy_never_uses_an_address_that_stands_for_every_interface() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    local value
    for value in 0.0.0.0 '::' '[::]' '*' '' 0.0.0.00 localhost; do
        s_proxy_up 127.0.0.1 "TARGET_HOST=$value" "LISTEN_HOST=$value"
        t_contains "$(s_get /plain)" "body: upstream saw /plain"
        s_refused 127.0.0.2 || _t_die "with [$value] the proxy answers at a second address"
        t_eq "Seerr subpath proxy listening on http://127.0.0.1:$S_PORT -> :$S_UPSTREAM_PORT (base: $S_BASE)" \
            "$(cat "$HOME/proxy.log")" "with [$value]"
    done
    # The file itself names no such address to listen on or connect to
    t_eq 0 "$(grep -cE "(listen|connect|hostname)[^;]*('0\.0\.0\.0'|'::'|'')" "$SEERR_DIR/proxy.mjs")"
}

test_proxy_ends_cleanly_when_it_is_stopped() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    t_contains "$(s_get /plain)" "status: 200"
    s_proxy_stop; t_eq 0 "$?" "listening on 127.0.0.1 alone"
    s_proxy_up 127.0.0.1 LISTEN_HOST=127.0.0.2
    s_logged "also listening"
    t_contains "$(s_get /plain 127.0.0.2)" "status: 200"
    s_proxy_stop; t_eq 0 "$?" "listening on two addresses"
}
# --- Who listens where Seerr is expected ---------------------------------------
# While Seerr is down another account of the host can listen on its port. The proxy reads the
# kernel's list of sockets before it forwards, and sends nothing to a listener that is not its own
# account's. The tests give it a list of their own in place of /proc/net/tcp and /proc/net/tcp6
# (SOCKET_TABLE, SOCKET_TABLE6), written as the kernel writes it on a little-endian machine, which
# is what these tests run on: 127.0.0.1 is 0100007F there.

S_ANY6=00000000000000000000000000000000

# Write a list of sockets with one listener on the upstream's port for each argument, and around
# them what a real list also holds: a connection on that port and a listener on another port, both
# of another account.  $1 = the file  $2... = <address as the kernel prints it>:<uid>
s_table() {
    local file="$1" entry zero=00000000 n=2 port
    shift
    port="$(printf '%04X' "$S_UPSTREAM_PORT")"
    [[ $# -eq 0 || ${#1} -lt 30 ]] || zero="$S_ANY6"
    {
        printf '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n'
        printf '   0: %s:%s %s:C001 01 00000000:00000000 00:00000000 00000000 %5d        0 1111 1 0000000000000000 20 4 30 10 -1\n' \
            "${zero%0}1" "$port" "${zero%0}1" "$S_OTHER_UID"
        printf '   1: %s:0001 %s:0000 0A 00000000:00000000 00:00000000 00000000 %5d        0 2222 1 0000000000000000 100 0 0 10 0\n' \
            "$zero" "$zero" "$S_OTHER_UID"
        for entry in "$@"; do
            printf '%4d: %s:%s %s:0000 0A 00000000:00000000 00:00000000 00000000 %5s        0 3333 1 0000000000000000 100 0 0 10 0\n' \
                "$n" "${entry%:*}" "$port" "$zero" "${entry#*:}"
            n=$((n + 1))
        done
    } > "$file"
}

# Start the upstream and the proxy, the proxy with lists of sockets that a test writes. Until it
# does, they hold no listener at all.  $@ = as for s_proxy_up
s_proxy_up_with_tables() {
    S_OWN_UID="$(id -u)"
    S_OTHER_UID="$((S_OWN_UID + 1))"
    S_UPSTREAM_PORT=1
    s_table "$HOME/tcp"; s_table "$HOME/tcp6" "$S_ANY6:$S_OTHER_UID"
    local address="${1:-127.0.0.1}"
    (($# == 0)) || shift
    s_proxy_up "$address" SOCKET_TABLE="$HOME/tcp" SOCKET_TABLE6="$HOME/tcp6" "$@"
    s_table "$HOME/tcp"; s_table "$HOME/tcp6"
}

# Print what the proxy answers to a request for another protocol  $1 = the path below the base path
s_upgrade() {
    "$S_NODE" "$HOME/upgrade.mjs" "$S_PORT" "$S_BASE$1" || _t_die "no answer to an upgrade for $1"
}

# Fails unless the proxy answered that Seerr is not running, and the upstream was sent nothing
# $1 = the answer
s_expect_nothing_sent() {
    t_contains "$1" "status: 502"; t_contains "$1" "Seerr is not running"
    t_contains "$1" "belongs to another account of this host"
    [[ "$1" != *"upstream saw"* ]] || _t_die "the answer came from the upstream: $1"
    t_nofile "$HOME/upstream.requests"
}

test_proxy_forwards_to_a_listener_of_its_own_account() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables
    s_table "$HOME/tcp" "0100007F:$S_OWN_UID"
    local out
    out="$(s_get /plain)"
    t_contains "$out" "status: 200"; t_contains "$out" "body: upstream saw /plain"
    t_contains "$(s_upgrade /socket)" "hello from upstream"
    t_eq "/plain|upgrade /socket|" "$(tr '\n' '|' < "$HOME/upstream.requests")"
    # Nothing is said of a listener that is its own
    t_eq 1 "$(wc -l < "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
}

test_proxy_sends_nothing_to_a_listener_of_another_account() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables
    s_table "$HOME/tcp" "0100007F:$S_OTHER_UID"
    local out
    out="$(s_get /plain)"; s_expect_nothing_sent "$out"
    t_contains "$out" "content-type: text/plain"; t_contains "$out" "127.0.0.1:$S_UPSTREAM_PORT"
    s_expect_nothing_sent "$(s_get /api/v1/auth/me)"
    out="$(s_upgrade /socket)"
    t_contains "$out" "HTTP/1.1 502"; [[ "$out" != *"hello from upstream"* ]] || _t_die "the upgrade reached the upstream"
    t_nofile "$HOME/upstream.requests"
    # Said once, with the account that holds the port
    s_logged "is held by a program of another account (uid $S_OTHER_UID)"
    t_eq 1 "$(grep -c 'another account' "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
}

test_proxy_sends_nothing_to_a_listener_of_another_account_on_every_address() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables
    s_table "$HOME/tcp" "00000000:$S_OTHER_UID"
    s_expect_nothing_sent "$(s_get /plain)"
    # Through IPv6, where a listener on every address takes IPv4 connections as well
    s_proxy_up_with_tables
    s_table "$HOME/tcp6" "$S_ANY6:$S_OTHER_UID"
    s_expect_nothing_sent "$(s_get /plain)"
    s_proxy_up_with_tables
    s_table "$HOME/tcp6" "0000000000000000FFFF00000100007F:$S_OTHER_UID"
    s_expect_nothing_sent "$(s_get /plain)"
}

# A connection goes to the listener on the address itself before one on every address. So another
# account cannot stop the proxy by listening beside a Seerr that runs, as through IPv6 alone.
test_proxy_goes_by_the_listener_that_a_connection_reaches() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables
    s_table "$HOME/tcp" "00000000:$S_OTHER_UID" "0100007F:$S_OWN_UID" "0200007F:$S_OTHER_UID"
    s_table "$HOME/tcp6" "$S_ANY6:$S_OTHER_UID"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    command sleep 1.2
    s_table "$HOME/tcp" "00000000:$S_OWN_UID"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    t_eq 1 "$(wc -l < "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
}

test_proxy_looks_for_the_listener_at_the_address_it_connects_to() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables 127.0.0.2 TARGET_HOST=127.0.0.2
    s_table "$HOME/tcp" "0100007F:$S_OTHER_UID" "0200007F:$S_OWN_UID"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    s_proxy_up_with_tables 127.0.0.2 TARGET_HOST=127.0.0.2
    s_table "$HOME/tcp" "0100007F:$S_OWN_UID" "0200007F:$S_OTHER_UID"
    local out
    out="$(s_get /plain)"; s_expect_nothing_sent "$out"; t_contains "$out" "127.0.0.2:$S_UPSTREAM_PORT"
}

# Where the list cannot be read the proxy forwards as it always did, and says so once
test_proxy_forwards_as_before_where_the_listeners_cannot_be_read() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables
    rm "$HOME/tcp"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    t_contains "$(s_get /one)" "status: 200"
    t_contains "$(s_upgrade /socket)" "hello from upstream"
    s_logged "Could not read who listens on 127.0.0.1:$S_UPSTREAM_PORT"
    t_contains "$(cat "$HOME/proxy.log")" "requests are forwarded without that check"
    command sleep 1.2
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    t_eq 1 "$(grep -c 'Could not read who listens' "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
}

# A list that names no owner for the listener says nothing about it either
test_proxy_forwards_as_before_where_the_list_names_no_owner() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables
    s_table "$HOME/tcp" "0100007F:-"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    s_logged "Could not read who listens on 127.0.0.1:$S_UPSTREAM_PORT"
}

# No listener on the port at all, as while Seerr is down, and a host without IPv6, which has no
# second list: forwarded as before, and nothing is said
test_proxy_forwards_as_before_where_no_listener_is_listed() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables
    rm "$HOME/tcp6"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    t_eq 1 "$(wc -l < "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
    # What it says while nothing answers there is what it always said
    s_proxy_up_with_tables 127.0.0.1 TARGET_HOST=127.0.0.2
    local out
    out="$(s_get /plain)"
    t_contains "$out" "status: 502"; t_contains "$out" "Seerr is not answering on 127.0.0.2:$S_UPSTREAM_PORT yet."
}

# What it read is used for a second at the most, so a port that changed hands is seen
test_proxy_reads_the_listeners_again_after_a_second() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables
    s_table "$HOME/tcp" "0100007F:$S_OTHER_UID"
    t_contains "$(s_get /plain)" "status: 502"
    s_table "$HOME/tcp" "0100007F:$S_OWN_UID"
    command sleep 1.2
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    s_table "$HOME/tcp" "0100007F:$S_OTHER_UID"
    command sleep 1.2
    t_contains "$(s_get /plain)" "status: 502"
    t_eq "/plain|" "$(tr '\n' '|' < "$HOME/upstream.requests")"
    # Said again, as it was not so in between
    t_eq 2 "$(grep -c 'another account' "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
}

# The second is counted on a clock that only runs forward. The clock of the day can be set back, as
# when a host corrects its time, and what was read would then be used for longer than a second. Here
# the proxy is started with a clock of the day that the test sets back by the milliseconds in a file.
test_proxy_reads_the_listeners_again_after_a_second_though_the_clock_of_the_day_is_set_back() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    cat > "$HOME/clock.mjs" << 'EOF'
import fs from 'node:fs';

const real = Date.now.bind(Date);
const back = new URL('./clock.back', import.meta.url);
Date.now = () => {
  try {
    return real() - Number(fs.readFileSync(back, 'utf8'));
  } catch {
    return real();
  }
};
EOF
    s_proxy_up_with_tables 127.0.0.1 NODE_OPTIONS="--import=$HOME/clock.mjs"
    s_table "$HOME/tcp" "0100007F:$S_OTHER_UID"
    t_contains "$(s_get /plain)" "status: 502"
    s_table "$HOME/tcp" "0100007F:$S_OWN_UID"
    printf '700\n' > "$HOME/clock.back"
    command sleep 1.2
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
}

# A connection that is refused means the listener is gone: the next request reads the list again
# at once, and does not go by what was read before
test_proxy_reads_the_listeners_again_after_a_refused_connection() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables 127.0.0.2
    # The upstream is at 127.0.0.2, so nothing answers at 127.0.0.1, where the proxy connects
    s_table "$HOME/tcp" "0100007F:$S_OWN_UID"
    t_contains "$(s_get /plain)" "Seerr is not answering on 127.0.0.1:$S_UPSTREAM_PORT yet."
    s_table "$HOME/tcp" "0100007F:$S_OTHER_UID"
    t_contains "$(s_get /plain)" "Seerr is not running"
}

# The kernel's own list, as it is on this machine: the upstream is listed there as a listener of
# this account, and the same list with another owner for that one socket is refused
test_proxy_finds_the_listener_in_the_kernels_own_list() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    [[ -r /proc/net/tcp ]] || { echo "skip: /proc/net/tcp cannot be read here"; return 0; }
    s_proxy_up
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    t_eq 1 "$(wc -l < "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
    local port rows
    port="$(printf '%04X' "$S_UPSTREAM_PORT")"
    rows="$(awk -v port="$port" '$2 ~ (":" port "$") && $4 == "0A"' /proc/net/tcp)"
    t_eq "0100007F:$port $(id -u)" "$(awk '{ print $2, $8 }' <<< "$rows")" "the upstream in /proc/net/tcp"
    # A new upstream and a new proxy, which is given a copy of the kernel's list
    s_proxy_up_with_tables
    [[ ! -r /proc/net/tcp6 ]] || cp /proc/net/tcp6 "$HOME/tcp6"
    port="$(printf '%04X' "$S_UPSTREAM_PORT")"
    awk -v port="$port" '$2 ~ (":" port "$") && $4 == "0A" { $8 = $8 + 1 } { print }' /proc/net/tcp > "$HOME/tcp"
    s_expect_nothing_sent "$(s_get /plain)"
    cp /proc/net/tcp "$HOME/tcp"
    command sleep 1.2
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
}

# --- While the script changes the install -------------------------------------
# Through an update the proxy stays up while Seerr is stopped, so that its port is never free. Its
# unit names the files that say a change is in progress (CHANGE_FILES). While one of them is there
# and Seerr does not answer, the browser is told that Seerr is being updated, with 503 and a time to
# try again, and not that Seerr may have a fault.

test_proxy_says_that_seerr_is_being_updated_while_a_change_is_in_progress() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    # The upstream is at 127.0.0.2, so nothing answers at 127.0.0.1, where the proxy connects
    s_proxy_up 127.0.0.2 CHANGE_FILES="$HOME/marker:$HOME/app/unfinished"
    local out
    out="$(s_get /plain)"
    t_contains "$out" "status: 502"; t_contains "$out" "Seerr is not answering on 127.0.0.1:$S_UPSTREAM_PORT yet."
    : > "$HOME/marker"
    out="$(s_get /plain)"
    t_contains "$out" "status: 503"; t_contains "$out" "retry-after: 30"; t_contains "$out" "content-type: text/plain"
    t_contains "$out" "body: Seerr is being installed or updated."
    [[ "$out" != *"not answering"* && "$out" != *ECONNREFUSED* ]] || _t_die "a connection error was shown: $out"
    t_contains "$(s_upgrade /plain)" "HTTP/1.1 503"
    # The second file alone says the same: a build that is not finished
    rm "$HOME/marker"; mkdir -p "$HOME/app"; : > "$HOME/app/unfinished"
    t_contains "$(s_get /plain)" "status: 503"
    rm "$HOME/app/unfinished"
    t_contains "$(s_get /plain)" "status: 502"
    [[ "$(s_upgrade /plain)" != *"HTTP/1.1 503"* ]] || _t_die "an upgrade was told of a change that is over"
    t_eq 1 "$(wc -l < "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
}

# Status / Help tells the proxy's own 502 and 503 at the public address from those of the host's web
# server by their words (_proxy_own_answer). So the words the proxy really sends are held against
# it here: each of its three answers is known as what it is, and an answer of Seerr's is not.
test_the_answers_the_proxy_gives_itself_are_known_as_its_own() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables 127.0.0.2 CHANGE_FILES="$HOME/marker"
    local out
    out="$(s_get /plain)"; t_contains "$out" "status: 502"
    t_eq "down" "$(_proxy_own_answer "${out#*body: }")" "$out"
    : > "$HOME/marker"
    out="$(s_get /plain)"; t_contains "$out" "status: 503"
    t_eq "changing" "$(_proxy_own_answer "${out#*body: }")" "$out"
    # A connection that was refused has the proxy read the listeners again at the next request
    s_table "$HOME/tcp" "0100007F:$S_OTHER_UID"
    out="$(s_get /plain)"; t_contains "$out" "status: 502"
    t_eq "foreign" "$(_proxy_own_answer "${out#*body: }")" "$out"
    t_eq "" "$(_proxy_own_answer "upstream saw /plain")"
    t_eq "" "$(_proxy_own_answer "<html><h1>502 Bad Gateway</h1></html>")"
    t_eq "" "$(_proxy_own_answer "")"
}

# A Seerr that answers is served as ever, whatever the files say: the change may be over but for its
# record, or Seerr was started by it already
test_proxy_forwards_as_ever_to_a_seerr_that_answers_while_a_change_is_in_progress() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up 127.0.0.1 CHANGE_FILES="$HOME/marker"
    : > "$HOME/marker"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    t_contains "$(s_upgrade /plain)" "hello from upstream"
}

# A program of another account on Seerr's port is named as that, during a change as at any time
test_proxy_names_a_listener_of_another_account_during_a_change_too() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables 127.0.0.1 CHANGE_FILES="$HOME/marker"
    : > "$HOME/marker"
    s_table "$HOME/tcp" "0100007F:$S_OTHER_UID"
    s_expect_nothing_sent "$(s_get /plain)"
}

# A unit that an earlier version of the script wrote names no such file: nothing is taken for a change
test_proxy_without_such_files_never_speaks_of_a_change() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up 127.0.0.2
    t_contains "$(s_get /plain)" "status: 502"
}