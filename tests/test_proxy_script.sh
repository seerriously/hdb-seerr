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
    rm -f "$HOME/upstream.port" "$HOME/blocker.up"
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

const server = http.createServer((req, res) => {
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
process.on('SIGTERM', () => process.exit(0));
server.listen(0, process.argv[3], () => fs.writeFileSync(process.argv[2], `${server.address().port}\n`));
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