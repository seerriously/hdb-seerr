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
# port at that address before the proxy starts (s_blocker_ends frees it). With S_BLOCK set to
# 127.0.0.1 the proxy cannot listen there, and is not waited for.
s_proxy_up() {
    local i upstream_port="" upstream_host="${1:-127.0.0.1}"
    (($# == 0)) || shift
    rm -f "$HOME/upstream.port" "$HOME/blocker.up" "$HOME/upstream.requests" "$HOME/upstream.connections"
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

// An answer of 20 MB, which fits into no buffer on its way, and one of 40 MB of text
const big = Buffer.alloc(20 * 1024 * 1024, 'b');
const huge = Buffer.alloc(40 * 1024 * 1024, 'h');

// Answers as no server writes them by itself, sent as they stand here
const odd = {
  '/status-50': 'HTTP/1.1 050 Odd\r\nContent-Length: 0\r\n\r\n',
  '/switch': 'HTTP/1.1 101 Switching Protocols\r\nUpgrade: test\r\nConnection: Upgrade\r\n\r\nhello from upstream',
  '/cut-text': 'HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 50\r\n\r\nhalf',
  '/cut': 'HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: 50\r\n\r\nhalf',
  '/hang-up': '',
};

// What an answer says of how it may be kept
const keeping = {
  '/no-store': 'private, no-cache, no-store, max-age=0, must-revalidate',
  '/private': 'private, max-age=600',
  '/public': 'public, max-age=600',
  '/_next/static/gone.js': 'private, no-store',
};

// Every request that arrives is written down, so that a test can tell that none did
const seen = new URL('./upstream.requests', import.meta.url);

const server = http.createServer((req, res) => {
  fs.appendFileSync(seen, `${req.url}\n`);
  // The headers of the request as they arrived, a line for each
  if (req.url === '/headers') {
    res.writeHead(200, { 'content-type': 'application/octet-stream' });
    res.end(Object.entries(req.headers).map(([name, value]) => `${name}=${value}\n`).join(''));
    return;
  }
  if (odd[req.url] !== undefined) {
    req.socket.end(odd[req.url]);
    return;
  }
  if (req.url === '/big' || req.url === '/huge') {
    res.writeHead(200, { 'content-type': req.url === '/big' ? 'application/octet-stream' : 'text/plain' });
    res.end(req.url === '/big' ? big : huge);
    return;
  }
  // How long the body of a request was, and what it began and ended with
  if (req.url === '/echo') {
    const parts = [];
    req.on('data', (part) => parts.push(part));
    req.on('end', () => {
      const body = Buffer.concat(parts).toString();
      res.writeHead(200, { 'content-type': 'application/octet-stream' });
      res.end(`upstream saw /echo: ${body.length} ${body.slice(0, 5)} ${body.slice(-5)}`);
    });
    return;
  }
  // An answer after which the upstream itself closes the connection
  if (req.url === '/last') {
    res.writeHead(200, { 'content-type': 'text/plain', connection: 'close' });
    res.end('upstream saw /last');
    return;
  }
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
  if (req.url === '/late') {
    setTimeout(() => res.end('late'), 3000);
    return;
  }
  if (req.url === '/later') {
    setTimeout(() => res.end('later'), 5000);
    return;
  }
  const headers = { 'content-type': types[req.url] || 'text/plain' };
  if (cookies[req.url]) headers['set-cookie'] = cookies[req.url];
  if (keeping[req.url]) headers['cache-control'] = keeping[req.url];
  const known = cookies[req.url] || ['/plain', '/_next/static/here.js'].includes(req.url);
  res.writeHead(known ? 200 : 404, headers);
  res.end(`upstream saw ${req.url}`);
});
// And every connection that is made to it
server.on('connection', () => fs.appendFileSync(new URL('./upstream.connections', import.meta.url), 'connection\n'));
server.on('upgrade', (req, socket) => {
  fs.appendFileSync(seen, `upgrade ${req.url}\n`);
  socket.end('HTTP/1.1 101 Switching Protocols\r\nUpgrade: test\r\nConnection: Upgrade\r\n\r\nhello from upstream');
});
process.on('SIGTERM', () => process.exit(0));
server.listen(0, process.argv[3], () => fs.writeFileSync(process.argv[2], `${server.address().port}\n`));
EOF
    cat > "$HOME/upgrade.mjs" << 'EOF'
// upgrade.mjs <port> <path>: ask for another protocol on the connection, which is closed after the
// answer, and print all that comes back
import net from 'node:net';

const [port, path] = process.argv.slice(2);
setTimeout(() => { console.error('no answer in 10 seconds'); process.exit(3); }, 10000);
let out = '';
const socket = net.connect(Number(port), '127.0.0.1', () =>
  socket.write(`GET ${path} HTTP/1.1\r\nHost: test\r\nConnection: Upgrade, close\r\nUpgrade: test\r\n\r\n`));
socket.on('data', (c) => { out += c; });
socket.on('close', () => { console.log(out); process.exit(0); });
socket.on('error', (err) => { console.error(String(err)); process.exit(1); });
EOF
    cat > "$HOME/raw.mjs" << 'EOF'
// raw.mjs <port> <request>...: send each request as it is written on one connection, the next one
// when the answer to the one before has come, and print all that came back. The last line says
// whether the other side closed the connection within a second after the last answer.
import net from 'node:net';

const [port, ...requests] = process.argv.slice(2);
setTimeout(() => { console.error('no answer in 10 seconds'); process.exit(3); }, 10000);
let out = '';
let sent = 0;
let closed = false;
const done = () => {
  console.log(out);
  console.log(closed ? 'the other side closed the connection' : 'the other side keeps the connection');
  process.exit(0);
};
const socket = net.connect(Number(port), '127.0.0.1', () => socket.write(requests[sent++]));
socket.on('data', (c) => {
  out += c;
  // Every answer of the upstream has these words in it once
  if ((out.match(/upstream saw /g) || []).length < sent) return;
  if (sent < requests.length) socket.write(requests[sent++]);
  else setTimeout(done, 1000);
});
socket.on('end', () => { closed = true; });
socket.on('close', () => { closed = true; done(); });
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
    cat > "$HOME/many.mjs" << 'EOF'
// many.mjs <port> <path> <n> <how>: n requests, and a line with how many ended in which way and the
// milliseconds it took. how = close (one after another, each on a connection of its own), kept (one
// after another on one connection that is kept), burst (all at once) or leave (one after another,
// and the client gives each up after 5 ms)
import http from 'node:http';

const [port, path, n, how] = process.argv.slice(2);
setTimeout(() => { console.error('not done in 30 seconds'); process.exit(3); }, 30000);
const agent = how === 'kept' ? new http.Agent({ keepAlive: true, maxSockets: 1 }) : false;
const ends = {};
const one = () => new Promise((done) => {
  const count = (end) => { ends[end] = (ends[end] || 0) + 1; done(); };
  const req = http.get({ hostname: '127.0.0.1', port, path, agent }, (res) => {
    res.resume();
    res.on('end', () => count(res.statusCode));
  });
  req.on('error', () => count('left'));
  if (how === 'leave') setTimeout(() => req.destroy(), 5);
});
const began = Date.now();
if (how === 'burst') await Promise.all(Array.from({ length: Number(n) }, one));
else for (let i = 0; i < Number(n); i++) await one();
console.log(`${Object.entries(ends).map(([end, times]) => `${end}x${times}`).join(' ')} ms: ${Date.now() - began}`);
process.exit(0);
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
        S_BLOCKER="${T_STARTED[-1]}"
    fi
    t_background "$HOME/proxy.log" env PROXY_PORT="$S_PORT" TARGET_PORT="$upstream_port" BASE_PATH="$S_BASE" "$@" \
        "$S_NODE" "$SEERR_DIR/proxy.mjs"
    [[ "${S_BLOCK:-}" != "127.0.0.1" ]] || return 0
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

# End the program that holds the proxy's port (S_BLOCK), and wait until it is gone
s_blocker_ends() {
    local pid
    pid="$(command pgrep -P "$S_BLOCKER")" || _t_die "nothing holds the port any more"
    kill -TERM "$pid"
    wait "$S_BLOCKER" 2> /dev/null
    return 0
}

# True while the proxy that was started last runs
s_proxy_runs() {
    command pgrep -P "${T_STARTED[-1]}" > /dev/null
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

# The address it tries is the one in its environment, and no other
test_proxy_asks_seerr_at_no_other_address_than_the_one_it_is_given() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    local out
    s_proxy_up 127.0.0.1 TARGET_HOST=127.0.0.2
    out="$(s_get /plain)"
    t_contains "$out" "status: 502"; t_contains "$out" "body: Seerr is not answering yet."
    s_proxy_up 127.0.0.2
    out="$(s_get /plain)"
    t_contains "$out" "status: 502"; t_contains "$out" "body: Seerr is not answering yet."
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

# The second address is held by another program: the proxy says so once, serves on 127.0.0.1, and
# takes the second address as soon as it is free
test_proxy_goes_on_serving_on_loopback_when_the_second_address_cannot_be_listened_on() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    S_BLOCK=127.0.0.2
    s_proxy_up 127.0.0.1 LISTEN_HOST=127.0.0.2
    s_logged "Could not listen on 127.0.0.2:$S_PORT"
    t_contains "$(cat "$HOME/proxy.log")" "The proxy goes on serving on 127.0.0.1:$S_PORT alone, and tries that address again each second."
    [[ "$(cat "$HOME/proxy.log")" != *"also listening"* ]] || _t_die "the proxy says it listens where it cannot"
    local out
    out="$(s_get /plain)"
    t_contains "$out" "status: 200"; t_contains "$out" "body: upstream saw /plain"
    # Some tries later: it serves as before, and has said it once
    command sleep 2.3
    t_contains "$(s_get /plain)" "status: 200"
    t_eq 1 "$(grep -c 'Could not listen' "$HOME/proxy.log")" "lines about the address that is held"
    s_blocker_ends
    s_logged "Seerr subpath proxy also listening on http://127.0.0.2:$S_PORT"
    t_contains "$(s_get /plain 127.0.0.2)" "body: upstream saw /plain"
    t_eq 3 "$(wc -l < "$HOME/proxy.log")" "lines of the log: [$(cat "$HOME/proxy.log")]"
    s_proxy_stop; t_eq 0 "$?" "stopped after the second address was taken"
}

# The proxy's own port is held by another program, as by an Ombi that was turned on again. The proxy
# does not end over it: it stays up, says so once, and takes the port as soon as it is free. One
# that ended would be started again by systemd only a few times, and the port would then stay free,
# for any account of the host, until somebody ran the script.
test_proxy_waits_for_its_port_while_another_program_holds_it_and_takes_it_once_it_is_free() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    local began took
    S_BLOCK=127.0.0.1
    s_proxy_up
    s_logged "Could not listen on 127.0.0.1:$S_PORT: another program holds the port"
    t_contains "$(cat "$HOME/proxy.log")" "The proxy stays up and tries again each second."
    # Some tries later: it still runs, and has said it once
    command sleep 2.5
    s_proxy_runs || _t_die "the proxy ended while its port was held: $(cat "$HOME/proxy.log")"
    t_eq 1 "$(wc -l < "$HOME/proxy.log")" "lines of the log while the port is held: [$(cat "$HOME/proxy.log")]"
    s_blocker_ends
    began="$(date +%s%N)"
    s_logged "Seerr subpath proxy listening on http://127.0.0.1:$S_PORT "
    took=$((($(date +%s%N) - began) / 1000000))
    # A try each second, so about a second at the most: more is allowed for a machine that is busy
    ((took < 4000)) || _t_die "the proxy took the port only after $took ms"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    t_eq 2 "$(wc -l < "$HOME/proxy.log")" "lines of the log: [$(cat "$HOME/proxy.log")]"
    s_proxy_stop; t_eq 0 "$?" "stopped after the port was taken"
}

# One that is stopped while it waits for its port ends at once and well, as systemd expects of it
test_proxy_that_waits_for_its_port_ends_well_when_it_is_stopped() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    S_BLOCK=127.0.0.1
    s_proxy_up
    s_logged "Could not listen on 127.0.0.1:$S_PORT: another program holds the port"
    command sleep 1.2
    local began="$EPOCHSECONDS"
    s_proxy_stop; t_eq 0 "$?" "stopped while the port was held"
    ((EPOCHSECONDS - began < 3)) || _t_die "the proxy took $((EPOCHSECONDS - began)) seconds to end"
    # The port is not taken behind the stop
    s_blocker_ends
    command sleep 1.5
    t_eq 1 "$(wc -l < "$HOME/proxy.log")" "lines of the log: [$(cat "$HOME/proxy.log")]"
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
# kernel's list of sockets, and sends nothing to a listener that is not its own account's. The
# tests give it a list of their own in place of /proc/net/tcp and /proc/net/tcp6 (SOCKET_TABLE,
# SOCKET_TABLE6), written as the kernel writes it on a little-endian machine, which is what these
# tests run on: 127.0.0.1 is 0100007F there.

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
# does, they hold what is so: the upstream, as a listener of this account at its address.
# $@ = as for s_proxy_up
s_proxy_up_with_tables() {
    S_OWN_UID="$(id -u)"
    S_OTHER_UID="$((S_OWN_UID + 1))"
    S_UPSTREAM_PORT=1
    s_table "$HOME/tcp"; s_table "$HOME/tcp6" "$S_ANY6:$S_OTHER_UID"
    local address="${1:-127.0.0.1}"
    (($# == 0)) || shift
    s_proxy_up "$address" SOCKET_TABLE="$HOME/tcp" SOCKET_TABLE6="$HOME/tcp6" "$@"
    s_table "$HOME/tcp"; s_table "$HOME/tcp6"
    case "$address" in
        ::) s_table "$HOME/tcp6" "$S_ANY6:$S_OWN_UID" ;;
        127.0.0.*) s_table "$HOME/tcp" "0${address##*.}00007F:$S_OWN_UID" ;;
        *) _t_die "no row is known for an upstream at [$address]" ;;
    esac
}

# As s_proxy_up_with_tables, with a proxy whose reads of the lists a test can follow and steer:
#   - a read of the two lists is a line "read" in $HOME/table.reads when it begins with the first
#     list, and a line "done" when it is through with the second. The read that the proxy makes as
#     it starts is not in that file;
#   - each time the proxy opens a list, that is a line in $HOME/table.opens;
#   - with a number in $HOME/tables.slow, a read of the first list takes that many milliseconds
#     longer;
#   - with the name of a file in $HOME/tables.accepted, to which the program at the other end adds a
#     line for each connection that it has accepted, a read begins once there is a line more than
#     at the read before, and after a second without one. So a read that is made for a connection
#     finds it accepted, which matters on a kernel that names no account for its other end before;
#   - with the code of an error in $HOME/tables.fail, as EMFILE, a read of a list fails with it;
#   - a file <list>.next takes the place of the list as soon as the list was read, so the read
#     after that one finds it;
#   - while $HOME/tables.live is there, a read gives the kernel's own list as it is at that moment,
#     with the owners which that file names for the sockets on the upstream's port: "listener <uid>"
#     for what listens there, "end <uid>" for the other end of a connection made to it. With "gone"
#     in place of the uid, those rows are left out.
# $@ = as for s_proxy_up
s_proxy_up_with_steered_tables() {
    rm -f "$HOME/table.reads" "$HOME/table.opens" "$HOME/tables.live" "$HOME/tables.slow" "$HOME/tables.fail" "$HOME/tables.accepted" \
        "$HOME/tcp.next" "$HOME/tcp6.next"
    cat > "$HOME/tables.mjs" << 'EOF'
import fs from 'node:fs';

// What this file reads for itself is not the proxy's doing: a file that Node reads whole is opened
// with the same function that the proxy opens its lists with
let own = false;
const readWhole = fs.readFileSync.bind(fs);
const plain = (...args) => {
  own = true;
  try {
    return readWhole(...args);
  } finally {
    own = false;
  }
};
const beside = (name) => new URL(`./${name}`, import.meta.url);
const kernels = { [process.env.SOCKET_TABLE]: '/proc/net/tcp', [process.env.SOCKET_TABLE6]: '/proc/net/tcp6' };
const port = Number(process.env.TARGET_PORT).toString(16).toUpperCase().padStart(4, '0');

const live = (file) => {
  const owners = Object.fromEntries(
    plain(beside('tables.live'), 'utf8').split('\n').filter(Boolean).map((line) => line.split(' ')));
  return plain(file, 'latin1').split('\n').map((line) => {
    const fields = line.trim().split(/\s+/);
    if (fields.length < 8 || !fields[1].endsWith(`:${port}`)) return line;
    const uid = fields[3] === '0A' ? owners.listener : owners.end;
    if (uid === 'gone') return null;
    if (uid !== undefined) fields[7] = uid;
    return fields.join(' ');
  }).filter((line) => line !== null).join('\n');
};

const first = (file) => file === process.env.SOCKET_TABLE;
const note = (word) => fs.appendFileSync(beside('table.reads'), `${word}\n`);

// A list as a read finds it, from its beginning
const whole = (file) => {
  if (first(file)) note('read');
  if (fs.existsSync(beside('tables.fail'))) {
    const code = plain(beside('tables.fail'), 'utf8').trim();
    throw Object.assign(new Error(`${code}: a read that the test has fail`), { code });
  }
  const text = fs.existsSync(beside('tables.live')) ? live(kernels[file]) : plain(file, 'latin1');
  if (fs.existsSync(`${file}.next`)) fs.renameSync(`${file}.next`, file);
  return text;
};

// The proxy opens each list and reads it through that handle, from position 0 on. Here a read from
// 0 takes the list as it is then, and the reads after it give the rest of that.
const opened = new Map();
const plainOpen = fs.openSync.bind(fs);
fs.openSync = (file, ...rest) => {
  const handle = plainOpen(file, ...rest);
  if (!own && file in kernels) {
    opened.set(handle, { file, text: Buffer.alloc(0) });
    fs.appendFileSync(beside('table.opens'), `${file}\n`);
  }
  return handle;
};
let accepted = 0;
const onceAccepted = async () => {
  if (!fs.existsSync(beside('tables.accepted'))) return;
  const file = plain(beside('tables.accepted'), 'utf8').trim();
  const lines = () => (fs.existsSync(file) ? plain(file, 'utf8').split('\n').length - 1 : 0);
  for (let i = 0; i < 100 && lines() <= accepted; i++) await new Promise((go) => setTimeout(go, 10));
  accepted = lines();
};
const plainRead = fs.read.bind(fs);
fs.read = (handle, buffer, offset, length, position, done) => {
  const list = opened.get(handle);
  if (!list) return plainRead(handle, buffer, offset, length, position, done);
  const answer = () => {
    let copied = 0;
    try {
      if (position === 0) list.text = Buffer.from(whole(list.file), 'latin1');
      if (position < list.text.length) {
        copied = list.text.copy(buffer, offset, position, Math.min(list.text.length, position + length));
      }
    } catch (err) {
      if (!first(list.file)) note('done');
      done(err);
      return;
    }
    if (copied === 0 && !first(list.file)) note('done');
    done(null, copied, buffer);
  };
  const begins = position === 0 && first(list.file);
  const slow = begins && fs.existsSync(beside('tables.slow'));
  const go = () => setTimeout(answer, slow ? Number(plain(beside('tables.slow'), 'utf8')) : 0);
  if (begins) onceAccepted().then(go);
  else go();
};

// A proxy that reads a whole list by its name at each read is steered in the same way
const plainLater = fs.promises.readFile.bind(fs.promises);
fs.promises.readFile = async (file, ...rest) => {
  if (!(file in kernels)) return plainLater(file, ...rest);
  if (first(file) && fs.existsSync(beside('tables.slow'))) {
    await new Promise((go) => setTimeout(go, Number(plain(beside('tables.slow'), 'utf8'))));
  }
  try {
    return whole(file);
  } finally {
    if (!first(file)) note('done');
  }
};
EOF
    local address="${1:-127.0.0.1}"
    (($# == 0)) || shift
    s_proxy_up_with_tables "$address" NODE_OPTIONS="--import=$HOME/tables.mjs" "$@"
    rm -f "$HOME/table.reads"
}
# Print how often the proxy has read the lists since it was started with s_proxy_up_with_steered_tables
s_reads() {
    grep -c '^read$' "$HOME/table.reads" 2> /dev/null
}

# Make many requests of the proxy. Sets S_MANY to how they ended, as many.mjs prints it, and
# S_SECONDS to the whole seconds they took.  $1 = the path below the base path  $2 = how many
# $3 = how
s_many() {
    local out
    out="$("$S_NODE" "$HOME/many.mjs" "$S_PORT" "$S_BASE$1" "$2" "$3")" || _t_die "the requests for $1 were not all made: $out"
    S_SECONDS=$((${out##* ms: } / 1000))
    S_MANY="${out% ms: *}"
}

# Print what the proxy answers to a request for another protocol  $1 = the path below the base path
s_upgrade() {
    "$S_NODE" "$HOME/upgrade.mjs" "$S_PORT" "$S_BASE$1" || _t_die "no answer to an upgrade for $1"
}

# Fails unless the proxy answered that Seerr is not running, and the upstream was sent nothing
# $1 = the answer
s_expect_nothing_sent() {
    t_contains "$1" "status: 502"; t_contains "$1" "body: Seerr is not running, so nothing was sent."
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
    t_contains "$(s_upgrade /socket)" "upstream saw /socket"
    t_eq "/plain|/socket|" "$(tr '\n' '|' < "$HOME/upstream.requests")"
    # Nothing is said of a listener that is its own
    t_eq 1 "$(wc -l < "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
}

test_proxy_sends_nothing_to_a_listener_of_another_account() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables
    s_table "$HOME/tcp" "0100007F:$S_OTHER_UID"
    local out
    out="$(s_get /plain)"; s_expect_nothing_sent "$out"
    t_contains "$out" "content-type: text/plain"
    s_expect_nothing_sent "$(s_get /api/v1/auth/me)"
    out="$(s_upgrade /socket)"
    t_contains "$out" "HTTP/1.1 502"; [[ "$out" != *"upstream saw"* ]] || _t_die "the upgrade reached the upstream"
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
    s_table "$HOME/tcp"; s_table "$HOME/tcp6" "$S_ANY6:$S_OTHER_UID"
    s_expect_nothing_sent "$(s_get /plain)"
    s_proxy_up_with_tables
    s_table "$HOME/tcp"; s_table "$HOME/tcp6" "0000000000000000FFFF00000100007F:$S_OTHER_UID"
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

# A listener on the address through IPv6 (::ffff:<address>) takes the connection before one on every
# IPv4 address and before one on every address, so it is the one that decides
test_proxy_goes_by_a_listener_on_the_address_through_ipv6_before_one_on_every_address() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    local mapped=0000000000000000FFFF00000100007F
    s_proxy_up_with_tables
    s_table "$HOME/tcp" "00000000:$S_OTHER_UID"; s_table "$HOME/tcp6" "$mapped:$S_OWN_UID" "$S_ANY6:$S_OTHER_UID"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    t_eq 1 "$(wc -l < "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
    s_proxy_up_with_tables
    s_table "$HOME/tcp" "00000000:$S_OWN_UID"; s_table "$HOME/tcp6" "$mapped:$S_OTHER_UID" "$S_ANY6:$S_OWN_UID"
    s_expect_nothing_sent "$(s_get /plain)"
}

test_proxy_looks_for_the_listener_at_the_address_it_connects_to() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables 127.0.0.2 TARGET_HOST=127.0.0.2
    s_table "$HOME/tcp" "0100007F:$S_OTHER_UID" "0200007F:$S_OWN_UID"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    s_proxy_up_with_tables 127.0.0.2 TARGET_HOST=127.0.0.2
    s_table "$HOME/tcp" "0100007F:$S_OWN_UID" "0200007F:$S_OTHER_UID"
    s_expect_nothing_sent "$(s_get /plain)"
    s_logged "Port $S_UPSTREAM_PORT on 127.0.0.2 is held by a program of another account"
}

# --- A list that cannot be read --------------------------------------------------
# Requests are forwarded without the check only on a host that gives no list of its sockets at all,
# which is decided once, as the proxy starts: a list that is not there then, or may not be read
# then. From then on a list that cannot be read never means "forward": another account can make a
# read fail, and would be sent the request with the session cookie for it.

# A host that gives no list when the proxy starts: it forwards as it always did, and says so once
test_proxy_forwards_as_before_on_a_host_that_gives_no_list_of_its_sockets() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables 127.0.0.1 SOCKET_TABLE="$HOME/no-list" SOCKET_TABLE6="$HOME/no-list6"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    t_contains "$(s_get /one)" "status: 200"
    t_contains "$(s_upgrade /socket)" "upstream saw /socket"
    s_logged "Could not read who listens on 127.0.0.1:$S_UPSTREAM_PORT: this host gives no list of its sockets"
    t_contains "$(cat "$HOME/proxy.log")" "so requests are forwarded without that check."
    command sleep 1.2
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    t_eq 1 "$(grep -c 'Could not read who listens' "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
    t_eq 2 "$(wc -l < "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
    # A list that this account may not read is one the host does not give either
    [[ "$(command id -u)" -ne 0 ]] || return 0
    : > "$HOME/closed"; chmod 000 "$HOME/closed"
    s_proxy_up_with_tables 127.0.0.1 SOCKET_TABLE="$HOME/closed" SOCKET_TABLE6="$HOME/no-list6"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    s_logged "this host gives no list of its sockets (EACCES"
}

# The host gives one of the two lists: what that one holds counts
test_proxy_goes_by_the_list_the_host_gives_where_it_does_not_give_the_other() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    [[ "$(command id -u)" -ne 0 ]] || { echo "skip: root reads every file"; return 0; }
    local out
    : > "$HOME/closed"; chmod 000 "$HOME/closed"
    # The second list may not be read, and the first names a listener of another account
    s_proxy_up_with_tables 127.0.0.1 SOCKET_TABLE6="$HOME/closed"
    s_table "$HOME/tcp" "0100007F:$S_OTHER_UID"
    out="$(s_get /plain)"; s_expect_nothing_sent "$out"
    out="$(s_upgrade /socket)"
    t_contains "$out" "HTTP/1.1 502"; [[ "$out" != *"upstream saw"* ]] || _t_die "the upgrade reached the upstream"
    t_nofile "$HOME/upstream.requests"
    s_logged "is held by a program of another account (uid $S_OTHER_UID)"
    # The first list is not there, and the second names another account's listener on every address
    s_proxy_up_with_tables 127.0.0.1 SOCKET_TABLE="$HOME/no-list"
    s_table "$HOME/tcp6" "$S_ANY6:$S_OTHER_UID"
    s_expect_nothing_sent "$(s_get /plain)"
    # A listener of this account in the list that the host gives: forwarded, and nothing is said, as
    # no listener in the other list would be reached before that one
    s_proxy_up_with_tables 127.0.0.1 SOCKET_TABLE6="$HOME/closed"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    t_eq 1 "$(wc -l < "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
    # No listener in the list that the host gives: not known, so forwarded, and that is said
    s_table "$HOME/tcp"
    command sleep 1.2
    t_contains "$(s_get /one)" "status: 200"
    s_logged "Could not read who listens on 127.0.0.1:$S_UPSTREAM_PORT: this host gives no list of its sockets"
}

# A list that the proxy read as it started and cannot read later: every new connection is closed
# with nothing sent on it, whatever the error is, and that is said once. A read that works again
# ends it.
test_proxy_sends_nothing_once_a_list_that_it_read_at_its_start_cannot_be_read() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    local out code
    for code in EMFILE EIO; do
        s_proxy_up_with_steered_tables
        # A look that says nothing against a connection, and no connection to Seerr that is kept
        t_contains "$(s_get /last)" "upstream saw /last"
        printf '%s\n' "$code" > "$HOME/tables.fail"
        out="$(s_get /plain)"
        t_contains "$out" "status: 502"; t_contains "$out" "content-type: text/plain"
        t_contains "$out" "body: Seerr was not reached: the proxy could not make sure that it is Seerr that answers, so nothing was sent."
        t_eq "down" "$(_proxy_own_answer "${out#*body: }")" "$out"
        out="$(s_upgrade /socket)"
        t_contains "$out" "HTTP/1.1 502"; [[ "$out" != *"upstream saw"* ]] || _t_die "the upgrade reached the upstream"
        command sleep 1.2
        t_contains "$(s_get /one)" "status: 502"
        t_eq "/last|" "$(tr '\n' '|' < "$HOME/upstream.requests")" "what the upstream was sent with $code"
        s_logged "Could not read who listens on 127.0.0.1:$S_UPSTREAM_PORT ($code"
        t_contains "$(cat "$HOME/proxy.log")" "nothing is forwarded to Seerr until the host's list of sockets can be read again."
        t_eq 1 "$(grep -c 'Could not read who listens' "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
        [[ "$(cat "$HOME/proxy.log")" != *"forwarded without that check"* ]] || _t_die "the proxy says that it forwards: $(cat "$HOME/proxy.log")"
        # The lists can be read again
        rm "$HOME/tables.fail"
        command sleep 1.2
        t_contains "$(s_get /plain)" "body: upstream saw /plain"
    done
    # A second list that fails beside a first that reads, and names this account's listener
    s_proxy_up_with_tables
    s_table "$HOME/tcp" "0100007F:$S_OWN_UID"
    rm "$HOME/tcp6"; mkdir "$HOME/tcp6"
    s_proxy_up 127.0.0.1 SOCKET_TABLE="$HOME/tcp" SOCKET_TABLE6="$HOME/tcp6"
    s_table "$HOME/tcp" "0100007F:$S_OWN_UID"
    out="$(s_get /plain)"
    t_contains "$out" "status: 502"; t_contains "$out" "the proxy could not make sure that it is Seerr that answers"
    t_nofile "$HOME/upstream.requests"
    rmdir "$HOME/tcp6"
}

# A list that names no account for the listener was not read: nothing says whose the listener is
test_proxy_sends_nothing_where_the_list_names_no_account_for_the_listener() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables
    s_table "$HOME/tcp" "0100007F:-"
    local out
    out="$(s_get /plain)"
    t_contains "$out" "status: 502"; t_contains "$out" "the proxy could not make sure that it is Seerr that answers"
    t_nofile "$HOME/upstream.requests"
    s_logged "Could not read who listens on 127.0.0.1:$S_UPSTREAM_PORT (the list names no account for the listener)"
}

# Write a list with a listener of another account on the upstream's port at each of 130,000
# addresses that a connection to 127.0.0.1 does not reach, and behind them the one at 127.0.0.1.
# $1 = the file  $2 = the account of the listener at 127.0.0.1
s_long_table() {
    awk -v port="$(printf '%04X' "$S_UPSTREAM_PORT")" -v other="$S_OTHER_UID" -v last="$2" 'BEGIN {
        row = "%6d: %s:%s 00000000:0000 0A 00000000:00000000 00:00000000 00000000 %5d        0 3333 1 0000000000000000 100 0 0 10 0\n"
        print "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode"
        for (i = 2; i <= 130001; i++)
            printf row, i, sprintf("%02X%02X%02X7F", i % 256, int(i / 256) % 256, int(i / 65536)), port, other
        printf row, 130002, "0100007F", port, last
    }' > "$1"
}

# Another account can make the list long: it listens on Seerr's port at every other address of
# 127.0.0.0/8 that it likes. However long the list is, it is read, and the listener that a
# connection reaches decides. A list that could not be held would be one that was not read.
test_proxy_reads_a_list_of_any_length() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables
    s_long_table "$HOME/tcp" "$S_OTHER_UID"
    t_eq 130002 "$(wc -l < "$HOME/tcp")" "rows of the list"
    local out
    out="$(s_get /plain)"; s_expect_nothing_sent "$out"
    out="$(s_upgrade /socket)"
    t_contains "$out" "HTTP/1.1 502"; [[ "$out" != *"upstream saw"* ]] || _t_die "the upgrade reached the upstream"
    t_nofile "$HOME/upstream.requests"
    s_logged "is held by a program of another account (uid $S_OTHER_UID)"
    [[ "$(cat "$HOME/proxy.log")" != *"Could not read"* ]] || _t_die "the long list was not read: $(cat "$HOME/proxy.log")"
    # The same list with this account's listener at 127.0.0.1: forwarded
    s_long_table "$HOME/tcp" "$S_OWN_UID"
    command sleep 1.2
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    t_contains "$(s_upgrade /socket)" "upstream saw /socket"
    [[ "$(cat "$HOME/proxy.log")" != *"Could not read"* ]] || _t_die "the long list was not read: $(cat "$HOME/proxy.log")"
}

# The lists are opened once, as the proxy starts, and read through those handles: a read needs no
# descriptor, which another account could have used up by then
test_proxy_opens_the_lists_once() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_steered_tables
    s_many /plain 20 close; t_eq "200x20" "$S_MANY"
    t_contains "$(s_upgrade /socket)" "upstream saw /socket"
    command sleep 1.2
    t_contains "$(s_get /one)" "status: 200"
    (($(s_reads) >= 3)) || _t_die "the lists were read $(s_reads) times"
    t_eq "$HOME/tcp|$HOME/tcp6|" "$(tr '\n' '|' < "$HOME/table.opens")" "the lists that were opened"
}

# A host without IPv6 has no second list: the first one is gone by, and nothing is said
test_proxy_needs_no_second_list_on_a_host_without_ipv6() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables 127.0.0.1 SOCKET_TABLE6="$HOME/no-list6"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    t_contains "$(s_upgrade /socket)" "upstream saw /socket"
    t_eq 1 "$(wc -l < "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
    # And what the first one holds decides
    s_table "$HOME/tcp" "0100007F:$S_OTHER_UID"
    command sleep 1.2
    s_proxy_up_with_tables 127.0.0.1 SOCKET_TABLE6="$HOME/no-list6"
    s_table "$HOME/tcp" "0100007F:$S_OTHER_UID"
    s_expect_nothing_sent "$(s_get /plain)"
}
# No listener on the port at all, and nothing answers there, as while Seerr is down: what the proxy
# says is what it always said, and nothing is logged
test_proxy_says_as_before_that_seerr_does_not_answer_where_nothing_listens() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables 127.0.0.1 TARGET_HOST=127.0.0.2
    s_table "$HOME/tcp"
    local out
    out="$(s_get /plain)"
    t_contains "$out" "status: 502"; t_contains "$out" "body: Seerr is not answering yet."
    t_eq 1 "$(wc -l < "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
}

# A listener on every IPv6 address takes IPv4 connections too unless it was told not to, and the
# list does not say which. So one of another account does not decide before a connection is made:
# where it takes none at Seerr's address, nothing answers there, and the proxy says that, and not
# that a program of another account answers. Where it does take one, nothing is sent on it
# (test_proxy_sends_nothing_to_a_listener_of_another_account_on_every_address).
test_proxy_says_that_seerr_does_not_answer_where_another_accounts_listener_takes_no_connection() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables 127.0.0.1 TARGET_HOST=127.0.0.2
    s_table "$HOME/tcp"; s_table "$HOME/tcp6" "$S_ANY6:$S_OTHER_UID"
    local out
    out="$(s_get /plain)"
    t_contains "$out" "status: 502"; t_contains "$out" "body: Seerr is not answering yet."
    [[ "$out" != *"another account"* ]] || _t_die "the proxy says that a program of another account answers: $out"
    # Nothing is logged of a program that holds the port
    t_eq 1 "$(wc -l < "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
}

# --- The connection itself -----------------------------------------------------
# What the list says before a connection is made says nothing of the program that then takes it: a
# listener can appear in between, and one connection that another account took can be kept open
# while Seerr starts. So the proxy reads the list again for every connection it has made, and writes
# nothing on one that was not made to a program of its own account. In each of these tests the
# upstream listens and would take the request: that it was sent nothing is what they are about.

# A connection that was made though the list names no listener there was not made to a Seerr that
# runs. It is what a Seerr that stops at that moment leaves too, so it is said as that: Seerr does
# not answer. Nothing is logged that would read like a program of another account.
test_proxy_sends_nothing_on_a_connection_that_no_listed_listener_took() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables
    s_table "$HOME/tcp"
    local out
    out="$(s_get /plain)"
    t_contains "$out" "status: 502"; t_contains "$out" "content-type: text/plain"
    t_contains "$out" "body: Seerr is not answering yet."
    t_eq "down" "$(_proxy_own_answer "${out#*body: }")" "$out"
    out="$(s_upgrade /socket)"
    t_contains "$out" "HTTP/1.1 502"; [[ "$out" != *"upstream saw"* ]] || _t_die "the upgrade reached the upstream"
    t_nofile "$HOME/upstream.requests"
    t_eq 1 "$(wc -l < "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
    # Nothing of a connection that was refused is used again: with the listener listed, the next
    # request is forwarded
    s_table "$HOME/tcp" "0100007F:$S_OWN_UID"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    t_contains "$(s_get /one)" "status: 200"
}

# A listener that another account of this machine really owns, with the kernel's own lists and
# nothing written in their place: the proxy is told its account by the kernel, as on a host. It
# needs a second account to run a program as without being asked for a password (sudo -n -u nobody)
# and a python3 for that program, and is skipped without them. The listener counts what each
# connection brought it, and ends by itself.
S_NO_OTHER_ACCOUNT="skip: no second account to run a listener as (sudo -n -u nobody needs no password here?) or no python3"

# Start a listener of the account nobody on a port that is free. Sets S_OTHER_PORT and S_OTHER_PID.
# Status 1 where that cannot be done here.
s_listener_of_another_account() {
    local i
    command sudo -n -u nobody true 2> /dev/null || return 1
    command -v python3 > /dev/null 2>&1 || return 1
    S_OTHER_PORT="$("$S_NODE" -e 'const s = require("node:net").createServer(); s.listen(0, "127.0.0.1", () => { console.log(s.address().port); s.close(); });')"
    [[ "$S_OTHER_PORT" =~ ^[0-9]+$ ]] || _t_die "no free port for the listener: [$S_OTHER_PORT]"
    command sudo -n -u nobody python3 -c '
import os, signal, socket, sys
signal.alarm(30)
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1])))
s.listen(16)
print("listening %d" % os.getpid(), flush=True)
while True:
    c, _ = s.accept()
    print("accepted", file=sys.stderr, flush=True)
    c.settimeout(1)
    try:
        d = c.recv(65536)
    except Exception:
        d = b""
    print("a connection that brought %d bytes" % len(d), flush=True)
    c.close()
' "$S_OTHER_PORT" > "$HOME/other.log" 2> "$HOME/other.accepted" &
    for ((i = 0; i < 200; i++)); do
        ! grep -q '^listening ' "$HOME/other.log" || break
        command sleep 0.05
    done
    grep -q '^listening ' "$HOME/other.log" || _t_die "the listener of the other account did not start: $(cat "$HOME/other.log" "$HOME/other.accepted")"
    S_OTHER_PID="$(grep -m1 -oP '^listening \K[0-9]+' "$HOME/other.log")"
}

# End that listener, which this account may not signal itself
s_listener_of_another_account_ends() {
    command sudo -n -u nobody kill "$S_OTHER_PID" 2> /dev/null
    wait 2> /dev/null
}

test_proxy_sends_nothing_to_a_listener_that_another_account_really_owns() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_listener_of_another_account || { echo "$S_NO_OTHER_ACCOUNT"; return 0; }
    local out other i
    other="$(command id -u nobody)"
    # The look before a connection finds it: it is not even connected to
    s_proxy_up 127.0.0.1 TARGET_PORT="$S_OTHER_PORT"
    out="$(s_get /api/v1/auth/me)"
    t_contains "$out" "status: 502"; t_contains "$out" "body: Seerr is not running, so nothing was sent."
    s_logged "Port $S_OTHER_PORT on 127.0.0.1 is held by a program of another account (uid $other)"
    t_eq 1 "$(wc -l < "$HOME/other.log")" "$(cat "$HOME/other.log")"
    # A proxy that is not shown the listener makes the connection, and is told by the kernel whose
    # its other end is once that was accepted: nothing is sent on it
    s_proxy_up_with_steered_tables 127.0.0.1 TARGET_PORT="$S_OTHER_PORT"
    echo "$HOME/other.accepted" > "$HOME/tables.accepted"
    echo "listener gone" > "$HOME/tables.live"
    out="$(s_get /api/v1/auth/me)"
    t_contains "$out" "status: 502"; t_contains "$out" "body: Seerr is not running, so nothing was sent."
    s_logged "Port $S_OTHER_PORT on 127.0.0.1 is held by a program of another account (uid $other)"
    for ((i = 0; i < 60; i++)); do
        [[ "$(wc -l < "$HOME/other.log")" -lt 2 ]] || break
        command sleep 0.05
    done
    t_eq "a connection that brought 0 bytes" "$(sed -n 2p "$HOME/other.log")" "$(cat "$HOME/other.log")"
    t_eq 2 "$(wc -l < "$HOME/other.log")" "$(cat "$HOME/other.log")"
    s_listener_of_another_account_ends
}

# The list names a listener of this account when the proxy looks before it connects, and one of
# another account once the connection is made
test_proxy_sends_nothing_to_a_listener_that_appeared_after_it_looked() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_steered_tables
    s_table "$HOME/tcp.next" "0100007F:$S_OTHER_UID"
    local out
    out="$(s_get /plain)"; s_expect_nothing_sent "$out"
    t_eq 2 "$(s_reads)" "one look before the connection, and one at it"
    s_logged "is held by a program of another account (uid $S_OTHER_UID)"
    # A request for another protocol, to a proxy that has looked at nothing yet
    s_proxy_up_with_steered_tables
    s_table "$HOME/tcp.next" "0100007F:$S_OTHER_UID"
    out="$(s_upgrade /socket)"
    t_contains "$out" "HTTP/1.1 502"; [[ "$out" != *"upstream saw"* ]] || _t_die "the upgrade reached the upstream"
    t_eq 2 "$(s_reads)" "one look before the connection, and one at it"
    t_nofile "$HOME/upstream.requests"
}

# The lists are the kernel's own here, read as they are at each read, so the listener in them is
# the upstream that really listens, and the connection in them the one the proxy really made.
test_proxy_goes_by_the_other_end_of_the_connection_it_made() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    [[ -r /proc/net/tcp ]] || _t_die "/proc/net/tcp cannot be read"
    local out address addresses=(127.0.0.1)
    [[ ! -r /proc/net/tcp6 ]] || addresses+=(::)
    # An upstream on every address through IPv6 has its connections from 127.0.0.1 in the second list
    for address in "${addresses[@]}"; do
        # As the kernel has it: listener and connection are this account's
        s_proxy_up_with_steered_tables "$address"
        : > "$HOME/tables.live"
        t_contains "$(s_get /plain)" "body: upstream saw /plain"
        t_contains "$(s_upgrade /socket)" "upstream saw /socket"
        t_eq 1 "$(wc -l < "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
        # No account is named for the other end, as some kernels do until the connection is accepted:
        # the listener decides, and it is this account's
        s_proxy_up_with_steered_tables "$address"
        printf 'end 0\n' > "$HOME/tables.live"
        t_contains "$(s_get /plain)" "body: upstream saw /plain"
        t_contains "$(s_upgrade /socket)" "upstream saw /socket"
        # The listener is this account's, as when Seerr has started since, and the connection was
        # taken by a program of another account before that
        s_proxy_up_with_steered_tables "$address"
        printf 'end %s\n' "$S_OTHER_UID" > "$HOME/tables.live"
        out="$(s_get /plain)"; s_expect_nothing_sent "$out"
        out="$(s_upgrade /socket)"
        t_contains "$out" "HTTP/1.1 502"; [[ "$out" != *"upstream saw"* ]] || _t_die "the upgrade reached the upstream"
        t_nofile "$HOME/upstream.requests"
        s_logged "is held by a program of another account (uid $S_OTHER_UID)"
        # The other end is this account's and the list holds no listener: used, as the other end
        # says more than the listener does. It is this account's once the upstream has accepted it
        s_proxy_up_with_steered_tables "$address"
        echo "$HOME/upstream.connections" > "$HOME/tables.accepted"
        printf 'listener gone\n' > "$HOME/tables.live"
        t_contains "$(s_get /plain)" "body: upstream saw /plain"
        t_contains "$(s_upgrade /socket)" "upstream saw /socket"
        t_eq 1 "$(wc -l < "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
        # Neither a listener nor the other end is listed: not known to be Seerr
        s_proxy_up_with_steered_tables "$address"
        printf 'listener gone\nend gone\n' > "$HOME/tables.live"
        t_contains "$(s_get /plain)" "body: Seerr is not answering"
        t_nofile "$HOME/upstream.requests"
    done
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

# --- How often the lists are read ----------------------------------------------
# On a host with many connections a read of the lists takes time. A new connection to Seerr needs
# one, and so does the look before a connection, once a second at the most. Nothing else does: not a
# request on a connection that is kept, not a connection that failed, not a client that left. There
# is never more than one read under way, and connections that are made during one share the next.

test_proxy_reads_the_lists_once_for_a_connection_that_it_keeps() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_steered_tables
    s_many /plain 40 kept; t_eq "200x40" "$S_MANY"
    # One look before the connection and one at it, and the look again once a second
    (($(s_reads) <= 2 + S_SECONDS + 1)) || _t_die "$(s_reads) reads for 40 requests on one connection in $S_SECONDS s"
    t_eq 40 "$(grep -c '^/plain$' "$HOME/upstream.requests")"
}

test_proxy_reads_the_lists_once_a_second_at_the_most_while_seerr_does_not_answer() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    # The upstream is at 127.0.0.2, so nothing answers at 127.0.0.1, where the proxy connects
    s_proxy_up_with_steered_tables 127.0.0.2
    s_many /plain 40 close; t_eq "502x40" "$S_MANY"
    (($(s_reads) <= 1 + S_SECONDS + 1)) || _t_die "$(s_reads) reads for 40 refused connections in $S_SECONDS s"
}

# A client that leaves has its connection to Seerr closed, so the next request makes a new one, which
# is judged: one read for each, and none more
test_proxy_reads_the_lists_no_more_often_for_a_client_that_left() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_steered_tables
    s_many /late 30 leave; t_eq "leftx30" "$S_MANY"
    (($(s_reads) <= 30 + S_SECONDS + 2)) || _t_die "$(s_reads) reads for 30 requests that the client gave up, in $S_SECONDS s"
}

# Thirty requests at once, each on a connection of its own, while a read takes 40 ms
test_proxy_never_reads_the_lists_twice_at_a_time() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_steered_tables
    printf '40\n' > "$HOME/tables.slow"
    s_many /plain 30 burst; t_eq "200x30" "$S_MANY"
    t_eq 30 "$(grep -c '^/plain$' "$HOME/upstream.requests")"
    # Each read is through before the next begins
    t_eq "" "$(awk 'NR % 2 == 1 && $0 != "read" || NR % 2 == 0 && $0 != "done" { print NR ": " $0 }' "$HOME/table.reads")" "$(tr '\n' ' ' < "$HOME/table.reads")"
    (($(s_reads) <= 8)) || _t_die "$(s_reads) reads for 30 connections that were made at once"
    # A listener of another account that appears is still seen by every one of them
    s_proxy_up_with_steered_tables
    printf '40\n' > "$HOME/tables.slow"
    s_table "$HOME/tcp.next" "0100007F:$S_OTHER_UID"
    s_many /plain 30 burst; t_eq "502x30" "$S_MANY"
    t_nofile "$HOME/upstream.requests"
}

# --- The proxy's connections to Seerr are its own -------------------------------
# What a client says of its own connection is meant for the proxy: "Connection: close", which the
# host's web server says with every request, and "Keep-Alive". Neither is passed on to Seerr. So
# the proxy keeps its connections to Seerr whatever the client says, and a new one, which costs a
# read of the lists, is made only where none is free. In the same way, what Seerr says of its
# connection is meant for the proxy, and the client's connection is closed or kept as the client
# asked.

# Fifty requests, each on a connection of its own that says "Connection: close"
test_proxy_keeps_its_connections_to_seerr_for_a_client_that_closes_its_own() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_steered_tables
    s_many /plain 50 close; t_eq "200x50" "$S_MANY"
    t_eq 50 "$(grep -c '^/plain$' "$HOME/upstream.requests")"
    (($(wc -l < "$HOME/upstream.connections") <= 2)) || _t_die "$(wc -l < "$HOME/upstream.connections") connections to the upstream for 50 requests"
    # One look before the connection and one at it, and the look again once a second
    (($(s_reads) <= 2 + S_SECONDS + 1)) || _t_die "$(s_reads) reads for 50 requests in $S_SECONDS s"
}

# Seerr closes a connection that is idle for its 5 seconds or a little longer. A request that is
# sent on one at that moment is lost, so the proxy lets go of an idle one before that. An answer
# that takes longer than this is waited for all the same.
test_proxy_lets_go_of_an_idle_connection_before_seerr_does() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    command sleep 4.6
    t_contains "$(s_get /later)" "body: later"
    t_eq 2 "$(wc -l < "$HOME/upstream.connections")" "connections to the upstream"
}

# However many requests come at once, 64 are under way at Seerr at the most, and the others wait
# for their turn
test_proxy_sends_no_more_than_64_requests_to_seerr_at_once() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    s_many /plain 300 burst; t_eq "200x300" "$S_MANY"
    t_eq 300 "$(grep -c '^/plain$' "$HOME/upstream.requests")"
    (($(wc -l < "$HOME/upstream.connections") <= 64)) || _t_die "$(wc -l < "$HOME/upstream.connections") connections to the upstream at 300 requests at once"
}

# A request that ends in any other way than with Seerr's answer gives its turn back as well: after
# more than 64 of each kind, the next request is still sent on
test_proxy_gives_the_turn_of_a_request_that_failed_to_the_next() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    # The client leaves
    s_proxy_up_with_steered_tables
    s_many /late 70 leave; t_eq "leftx70" "$S_MANY"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    # A connection that was refused as it was judged
    s_proxy_up_with_steered_tables
    printf 'listener gone\nend gone\n' > "$HOME/tables.live"
    s_many /plain 70 burst; t_eq "502x70" "$S_MANY"
    rm "$HOME/tables.live"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
}

# Print what the proxy answers to requests that are sent as they are written here, on one
# connection, and whether it then closed that connection  $@ = the requests
s_raw() {
    "$S_NODE" "$HOME/raw.mjs" "$S_PORT" "$@" || _t_die "no answer to [$*]"
}

test_proxy_does_not_pass_on_what_the_client_says_of_its_connection() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    local out
    out="$(s_raw $'GET '"$S_BASE"$'/headers HTTP/1.1\r\nHost: test\r\nConnection: close\r\nKeep-Alive: timeout=77\r\nCookie: a=b\r\nX-Other: kept\r\n\r\n')"
    t_contains "$out" "HTTP/1.1 200"
    [[ "$out" != *"connection=close"* ]] || _t_die "the upstream was told to close the connection: $out"
    [[ "$out" != *"timeout=77"* ]] || _t_die "the upstream was sent the client's Keep-Alive: $out"
    # The proxy asks Seerr to keep the connection, and every other header is passed on
    t_contains "$out" "connection=keep-alive"
    t_contains "$out" "cookie=a=b"; t_contains "$out" "x-other=kept"; t_contains "$out" "host=test"
    # Nor is a wish for another protocol
    out="$(s_upgrade /headers)"
    t_contains "$out" "HTTP/1.1 200"; t_contains "$out" "connection=keep-alive"
    [[ "$out" != *"upgrade="* ]] || _t_die "the upstream was asked for another protocol: $out"
}

# A request that announces a trailer ends the proxy where the header is passed on without a body in
# chunks, as Node refuses to write such a request. Every account of the host can send one, and the
# port of a proxy that ended is free for a program of another account.
test_proxy_stays_up_through_a_request_that_announces_a_trailer() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    local out
    out="$(s_raw $'GET '"$S_BASE"$'/headers HTTP/1.1\r\nHost: test\r\nTrailer: foo\r\nX-Other: kept\r\n\r\n')"
    t_contains "$out" "HTTP/1.1 200"; t_contains "$out" "x-other=kept"
    [[ "$out" != *"trailer=foo"* ]] || _t_die "the upstream was sent the header: $out"
    out="$(s_raw $'POST '"$S_BASE"$'/plain HTTP/1.1\r\nHost: test\r\nTrailer: foo\r\nContent-Length: 2\r\n\r\nhi')"
    t_contains "$out" "upstream saw /plain"
    out="$(s_raw $'POST '"$S_BASE"$'/plain HTTP/1.1\r\nHost: test\r\nTrailer: foo\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nhi\r\n0\r\nfoo: bar\r\n\r\n')"
    t_contains "$out" "upstream saw /plain"
    # The same proxy, which was not started again
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
}

# An answer to HEAD has no body, so the size of what the proxy would send for GET is not known: it
# says none, and not 0
test_proxy_names_no_size_in_an_answer_to_head() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    local out
    out="$("$S_NODE" -e '
        const [port, path] = process.argv.slice(1);
        const req = require("node:http").request({ method: "HEAD", hostname: "127.0.0.1", port, path, agent: false }, (res) => {
          console.log(res.statusCode, JSON.stringify(res.headers));
          process.exit(0);
        });
        req.setTimeout(10000, () => process.exit(3));
        req.end();
    ' "$S_PORT" "$S_BASE/plain")"; t_eq 0 "$?"
    t_contains "$out" "200 "
    [[ "$out" != *content-length* ]] || _t_die "a size was named: $out"
    t_contains "$(s_get /plain)" "content-length: 19"
}

# The client's connection: closed where the client asked for that, kept where it did not, whatever
# Seerr says of the connection between the proxy and itself
test_proxy_closes_or_keeps_the_clients_connection_as_the_client_asked() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    local out path
    # "/plain" is rewritten on its way, "/two" is passed through as it comes
    for path in /plain /two; do
        out="$(s_raw $'GET '"$S_BASE$path"$' HTTP/1.1\r\nHost: test\r\nConnection: close\r\n\r\n')"
        t_contains "$out" "HTTP/1.1 200"; t_contains "$out" "upstream saw $path"
        t_contains "${out,,}" $'\r\nconnection: close\r\n'
        [[ "${out,,}" != *$'\r\nkeep-alive:'* ]] || _t_die "a connection that is closed is said to be kept: $out"
        t_contains "$out" "the other side closed the connection"
        # As the host's web server asks
        out="$(s_raw $'GET '"$S_BASE$path"$' HTTP/1.0\r\nHost: test\r\nConnection: close\r\n\r\n')"
        t_contains "$out" "upstream saw $path"; t_contains "$out" "the other side closed the connection"
        out="$(s_raw $'GET '"$S_BASE$path"$' HTTP/1.0\r\nHost: test\r\n\r\n')"
        t_contains "$out" "upstream saw $path"; t_contains "$out" "the other side closed the connection"
        # Nothing said, which in HTTP/1.1 asks for a connection that is kept: two requests on it
        out="$(s_raw $'GET '"$S_BASE$path"$' HTTP/1.1\r\nHost: test\r\n\r\n' $'GET '"$S_BASE$path"$' HTTP/1.1\r\nHost: test\r\n\r\n')"
        t_eq 2 "$(grep -c "upstream saw $path" <<< "$out")" "$out"
        t_contains "${out,,}" $'\r\nconnection: keep-alive\r\n'
        t_contains "$out" "the other side keeps the connection"
    done
    # Seerr closes its connection after an answer: that is between it and the proxy, and the
    # client's connection is kept
    out="$(s_raw $'GET '"$S_BASE"$'/last HTTP/1.1\r\nHost: test\r\n\r\n' $'GET '"$S_BASE"$'/plain HTTP/1.1\r\nHost: test\r\n\r\n')"
    t_contains "$out" "upstream saw /last"; t_contains "$out" "upstream saw /plain"
    t_contains "$out" "the other side keeps the connection"
}

# The kernel's own list, as it is on this machine: the upstream is listed there as a listener of
# this account, and the same list with another owner for that one socket is refused
test_proxy_finds_the_listener_in_the_kernels_own_list() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    [[ -r /proc/net/tcp ]] || _t_die "/proc/net/tcp cannot be read"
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
    t_contains "$out" "status: 502"; t_contains "$out" "body: Seerr is not answering yet."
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
    # The look before a connection reads the listeners again after a second
    s_table "$HOME/tcp" "0100007F:$S_OTHER_UID"
    command sleep 1.2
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
    t_contains "$(s_upgrade /plain)" "upstream saw /plain"
}

# A request for another protocol that the proxy refuses is answered, and then its connection is
# closed for good, as that of any request that asks for it. The client here keeps its own side of each connection open, as a browser's tab
# or a program that means harm can: an answer that only ends the proxy's side would leave every one
# of them open in the proxy for as long as the client likes.
# $1 = the status the proxy refuses with
s_refused_upgrades_leave_nothing_open() {
    local i pid before
    pid="$(command pgrep -P "${T_STARTED[-1]}")" || _t_die "the proxy is not running"
    cat > "$HOME/hold.mjs" << 'EOF'
// hold.mjs <port> <path> <n> <file>: n requests for another protocol at once. The first line of each
// answer is written to the file when the other side has ended, and this side of every connection is
// kept open for 8 seconds.
import net from 'node:net';
import fs from 'node:fs';

const [port, path, n, file] = process.argv.slice(2);
for (let i = 0; i < Number(n); i++) {
  let got = '';
  const socket = net.connect({ port: Number(port), host: '127.0.0.1', allowHalfOpen: true }, () =>
    socket.write(`GET ${path} HTTP/1.1\r\nHost: test\r\nConnection: Upgrade, close\r\nUpgrade: test\r\n\r\n`));
  socket.on('data', (c) => { got += c; });
  socket.on('end', () => fs.appendFileSync(file, `${got.split('\r\n')[0]}\n`));
  socket.on('error', () => {});
}
setTimeout(() => process.exit(0), 8000);
EOF
    # One request first, so that whatever the proxy opens once for itself is open already
    t_contains "$(s_upgrade /socket)" "HTTP/1.1 $1"
    command sleep 0.3
    before="$(command ls "/proc/$pid/fd" | wc -l)"
    rm -f "$HOME/hold.out"
    t_background "$HOME/hold.log" "$S_NODE" "$HOME/hold.mjs" "$S_PORT" "$S_BASE/socket" 25 "$HOME/hold.out"
    for ((i = 0; i < 200; i++)); do
        [[ "$(wc -l 2> /dev/null < "$HOME/hold.out")" != 25 ]] || break
        command sleep 0.05
    done
    t_eq 25 "$(grep -c "^HTTP/1.1 $1 " "$HOME/hold.out")" "$(cat "$HOME/hold.out" "$HOME/hold.log" 2>&1)"
    command sleep 0.3
    t_eq "$before" "$(command ls "/proc/$pid/fd" | wc -l)" "what the proxy has open after 25 refused upgrades whose client holds on"
}

test_proxy_closes_the_connection_of_an_upgrade_it_refused() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    # Another account's program is listed on Seerr's port
    s_proxy_up_with_tables
    s_table "$HOME/tcp" "0100007F:$S_OTHER_UID"
    s_refused_upgrades_leave_nothing_open 502
    t_nofile "$HOME/upstream.requests"
    # A connection that no listed listener took
    s_proxy_up_with_tables
    s_table "$HOME/tcp"
    s_refused_upgrades_leave_nothing_open 502
    t_nofile "$HOME/upstream.requests"
    # A change is in progress and nothing answers where the proxy connects
    s_proxy_up 127.0.0.2 CHANGE_FILES="$HOME/marker"
    : > "$HOME/marker"
    s_refused_upgrades_leave_nothing_open 503
}

# Seerr is stopped for the change while the proxy makes a connection to it: the connection is taken
# and no listener is listed any more. The browser is told of the change, as for a Seerr that is down
test_proxy_speaks_of_the_change_where_seerr_stopped_as_it_connected() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_with_tables 127.0.0.1 CHANGE_FILES="$HOME/marker"
    : > "$HOME/marker"
    s_table "$HOME/tcp"
    local out
    out="$(s_get /plain)"
    t_contains "$out" "status: 503"; t_contains "$out" "retry-after: 30"
    t_contains "$out" "body: Seerr is being installed or updated."
    t_contains "$(s_upgrade /socket)" "HTTP/1.1 503"
    t_nofile "$HOME/upstream.requests"
    t_eq 1 "$(wc -l < "$HOME/proxy.log")" "$(cat "$HOME/proxy.log")"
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

# --- What other accounts and odd answers can do -----------------------------------
# Any account of the host can send the proxy's port whatever it likes, and hold on to it.

# Hold connections to the proxy open for 20 seconds, and return once all of them are made and what
# they send was sent.  $1 = how many  $2 = how: body (a request whose body never ends) or deaf (a
# request for 20 MB, of which nothing is read)
s_hold() {
    local i
    cat > "$HOME/holder.mjs" << 'EOF'
import net from 'node:net';
import fs from 'node:fs';

const [port, base, n, how, file] = process.argv.slice(2);
const said = {
  body: `POST ${base}/echo HTTP/1.1\r\nHost: test\r\nContent-Length: 9\r\n\r\n1`,
  deaf: `GET ${base}/big HTTP/1.1\r\nHost: test\r\n\r\n`,
}[how];
let made = 0;
for (let i = 0; i < Number(n); i++) {
  const socket = net.connect(Number(port), '127.0.0.1');
  socket.on('error', () => {});
  if (how === 'body') socket.resume();
  socket.write(said, () => {
    made += 1;
    if (made === Number(n)) fs.writeFileSync(file, 'held\n');
  });
}
setTimeout(() => process.exit(0), 20000);
EOF
    rm -f "$HOME/held"
    t_background "$HOME/holder.log" "$S_NODE" "$HOME/holder.mjs" "$S_PORT" "$S_BASE" "$1" "$2" "$HOME/held"
    for ((i = 0; i < 200; i++)); do
        [[ ! -s "$HOME/held" ]] || break
        command sleep 0.05
    done
    [[ -s "$HOME/held" ]] || _t_die "the connections were not made: $(cat "$HOME/holder.log")"
    command sleep 0.5
}

# Start the upstream and a proxy whose own time limits are shorter by far: a test cannot wait for
# them as they are
s_proxy_up_in_a_hurry() {
    cat > "$HOME/hurry.mjs" << 'EOF'
import http from 'node:http';

const plainLimit = http.ServerResponse.prototype.setTimeout;
http.ServerResponse.prototype.setTimeout = function (ms, ...rest) {
  return plainLimit.call(this, ms / 20, ...rest);
};
const plainServer = http.createServer;
http.createServer = (options, ...rest) =>
  plainServer({ ...options, requestTimeout: options.requestTimeout / 40, connectionsCheckingInterval: 200 }, ...rest);
EOF
    s_proxy_up 127.0.0.1 NODE_OPTIONS="--import=$HOME/hurry.mjs"
}

# A request has one of the 64 turns only once all of it has arrived, so requests that never end hold
# nobody up
test_proxy_serves_others_while_requests_never_end() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    s_hold 100 body
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    t_eq "/plain|" "$(tr '\n' '|' < "$HOME/upstream.requests")" "what the upstream was sent"
}

# And such a request is ended after a time, so that they do not pile up
test_proxy_ends_a_request_that_does_not_arrive() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_in_a_hurry
    local out
    out="$(s_raw $'POST '"$S_BASE"$'/echo HTTP/1.1\r\nHost: test\r\nContent-Length: 9\r\n\r\n1')"
    t_contains "$out" "HTTP/1.1 408"; t_contains "$out" "the other side closed the connection"
    t_nofile "$HOME/upstream.requests"
}

# An answer that its client does not take gives its turn back after a time
test_proxy_serves_others_once_a_client_takes_no_more_of_its_answer() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up_in_a_hurry
    s_hold 64 deaf
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
    # One that is taken arrives whole
    # shellcheck disable=SC2016 # ${...} is JavaScript's own
    t_contains "$("$S_NODE" -e '
        require("node:http").get({ hostname: "127.0.0.1", port: process.argv[1], path: process.argv[2], agent: false }, (res) => {
          let n = 0;
          res.on("data", (part) => { n += part.length; });
          res.on("close", () => { console.log(`${res.complete} ${n}`); process.exit(0); });
        });' "$S_PORT" "$S_BASE/big")" "true 20971520"
}

# 64 under way and 512 that wait are as many as it keeps: the next is told to come again
test_proxy_keeps_no_more_than_512_requests_waiting() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    local i out
    t_background "$HOME/first.log" "$S_NODE" "$HOME/many.mjs" "$S_PORT" "$S_BASE/later" 64 burst
    for ((i = 0; i < 200; i++)); do
        [[ "$(grep -c '^/later$' "$HOME/upstream.requests" 2> /dev/null)" != 64 ]] || break
        command sleep 0.05
    done
    s_many /plain 520 burst; t_eq "200x512 503x8" "$S_MANY"
    out="$(s_get /plain)"; t_contains "$out" "status: 200"
}

# The body of a request reaches Seerr as it was sent, whichever way its size is told
test_proxy_hands_seerr_the_whole_body() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    local out body
    out="$(s_raw $'POST '"$S_BASE"$'/echo HTTP/1.1\r\nHost: test\r\nContent-Length: 10\r\n\r\nfirstlast.')"
    t_contains "$out" "upstream saw /echo: 10 first last."
    out="$(s_raw $'PUT '"$S_BASE"$'/echo HTTP/1.1\r\nHost: test\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nfirst\r\n5\r\nlast.\r\n0\r\n\r\n')"
    t_contains "$out" "upstream saw /echo: 10 first last."
    out="$(s_raw $'POST '"$S_BASE"$'/echo HTTP/1.1\r\nHost: test\r\nContent-Length: 0\r\n\r\n')"
    t_contains "$out" "upstream saw /echo: 0"
    # Far more than Seerr takes itself, which is 100 KB
    printf -v body '%*s' 120000 ''
    out="$(s_raw $'POST '"$S_BASE"$'/echo HTTP/1.1\r\nHost: test\r\nContent-Length: 120000\r\n\r\n'"$body")"
    t_contains "$out" "upstream saw /echo: 120000"
}

# A body of more than 1 MB is not kept, and Seerr is sent nothing of it
test_proxy_refuses_a_body_that_seerr_would_never_take() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    t_eq "413" "$("$S_NODE" -e '
        const req = require("node:http").request({ method: "POST", hostname: "127.0.0.1", port: process.argv[1], path: process.argv[2], agent: false }, (res) => {
          console.log(res.statusCode);
          process.exit(0);
        });
        req.on("error", (err) => { console.log(String(err)); process.exit(1); });
        req.write(Buffer.alloc(1024 * 1024 + 1));' "$S_PORT" "$S_BASE/echo")"
    t_nofile "$HOME/upstream.requests"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
}

# A request for another protocol as a browser sends it is answered as any other, and is no
# connection of its own to Seerr that nothing limits
test_proxy_takes_a_request_for_another_protocol_as_any_other() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    local out ask
    ask=$'GET '"$S_BASE"$'/plain HTTP/1.1\r\nHost: test\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n'
    out="$(s_raw "$ask" "$ask")"
    t_eq 2 "$(grep -c "HTTP/1.1 200" <<< "$out")" "$out"
    t_eq "/plain|/plain|" "$(tr '\n' '|' < "$HOME/upstream.requests")"
    t_eq 1 "$(wc -l < "$HOME/upstream.connections")" "connections to the upstream"
}

# Of the addresses a request says it came by, the last is the one the host's web server wrote. Those
# before it are whatever the client wrote, and Seerr would take the first for the client's own.
test_proxy_passes_on_the_last_address_a_request_came_by() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    local out
    out="$(s_raw $'GET '"$S_BASE"$'/headers HTTP/1.1\r\nHost: test\r\nX-Forwarded-For: 6.6.6.6, 203.0.113.9\r\nX-Forwarded-Proto: https\r\nConnection: close\r\n\r\n')"
    t_contains "$out" $'\nx-forwarded-for=203.0.113.9\n'; t_contains "$out" "x-forwarded-proto=https"
    out="$(s_raw $'GET '"$S_BASE"$'/headers HTTP/1.1\r\nHost: test\r\nX-Forwarded-For: 6.6.6.6\r\nX-Forwarded-For: 2001:db8::1\r\nConnection: close\r\n\r\n')"
    t_contains "$out" $'\nx-forwarded-for=2001:db8::1\n'
    out="$(s_raw $'GET '"$S_BASE"$'/headers HTTP/1.1\r\nHost: test\r\nX-Forwarded-For: 6.6.6.6,\r\nConnection: close\r\n\r\n')"
    [[ "$out" != *"6.6.6.6"* && "$out" != *"x-forwarded-for"* ]] || _t_die "an address was passed on: $out"
}

# What Seerr says must not be kept is not kept. Everything else is asked for again each time, as the
# proxy changes it on its way
test_proxy_leaves_an_answer_that_must_not_be_kept_as_it_is() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    t_contains "$(s_get /no-store)" "cache-control: private, no-cache, no-store, max-age=0, must-revalidate"
    t_contains "$(s_get /private)" "cache-control: private, no-cache"$'\n'
    t_contains "$(s_get /public)" "cache-control: no-cache"$'\n'
    t_contains "$(s_get /plain)" "cache-control: no-cache"$'\n'
}

# A file that is not there during an update is asked for again after it
test_proxy_has_only_files_that_are_there_kept_for_a_day() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    local out
    out="$(s_get /_next/static/here.js)"
    t_contains "$out" "status: 200"; t_contains "$out" "cache-control: public, max-age=86400"
    out="$(s_get /_next/static/gone.js)"
    t_contains "$out" "status: 404"; t_contains "$out" "cache-control: private, no-store"$'\n'
    t_contains "$(s_get /_next/static/other.js)" "cache-control: no-cache"$'\n'
}

# Whatever answers it, the proxy stays up, answers its client and gives the turn back: after more
# than 64 of each kind the next request is still sent on
test_proxy_answers_for_a_seerr_whose_answer_cannot_be_used() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    local out path
    for path in /status-50 /switch /cut-text /hang-up; do
        s_proxy_up
        out="$(s_get "$path")"
        t_contains "$out" "status: 502"; t_contains "$out" "body: Seerr's answer could not be used."
        t_eq "down" "$(_proxy_own_answer "${out#*body: }")" "$out"
        s_many "$path" 70 burst; t_eq "502x70" "$S_MANY" "$path"
        t_contains "$(s_get /plain)" "body: upstream saw /plain"
        # The log says more, and says it once
        t_eq 2 "$(wc -l < "$HOME/proxy.log")" "$path: $(cat "$HOME/proxy.log")"
    done
    # A file that breaks off is broken off for the client too, and nothing is written behind it
    s_proxy_up
    # shellcheck disable=SC2016 # as above
    out="$("$S_NODE" -e '
        require("node:http").get({ hostname: "127.0.0.1", port: process.argv[1], path: process.argv[2], agent: false }, (res) => {
          let got = "";
          res.on("data", (part) => { got += part; });
          res.on("error", () => {});
          res.on("close", () => { console.log(`${res.complete} ${got}`); process.exit(0); });
        });' "$S_PORT" "$S_BASE/cut")"
    t_eq "false half" "$out"
}

# A text is held whole to be changed, so there is a size above which it is not
test_proxy_refuses_a_text_too_large_to_hold() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    s_proxy_up
    local out
    out="$(s_get /huge)"
    t_contains "$out" "status: 502"; t_contains "$out" "body: Seerr's answer could not be used."
    s_logged "larger than"
    t_contains "$(s_get /plain)" "body: upstream saw /plain"
}

# Anybody on the web can be shown the proxy's own pages: none names an address, a port, a file of
# the account or another account. The log does.
test_the_proxys_own_pages_say_nothing_of_the_host() {
    s_proxy_written || { echo "$S_NO_NODE"; return 0; }
    local out page
    local -a pages=()
    s_proxy_up; pages+=("$(s_get /status-50)" "$(s_get /hang-up)")
    s_proxy_up 127.0.0.2 CHANGE_FILES="$HOME/marker"; pages+=("$(s_get /plain)")
    : > "$HOME/marker"; pages+=("$(s_get /plain)")
    s_proxy_up_with_tables; s_table "$HOME/tcp" "0100007F:$S_OTHER_UID"; pages+=("$(s_get /plain)")
    s_proxy_up_with_tables; s_table "$HOME/tcp" "0100007F:-"; pages+=("$(s_get /plain)")
    t_eq 6 "${#pages[@]}"
    for page in "${pages[@]}"; do
        out="${page#*body: }"
        t_contains "$page" "status: 50"
        [[ "$out" != *"127.0.0."* && "$out" != *"$S_UPSTREAM_PORT"* && "$out" != *".logs"* && "$out" != *"account"* \
            && "$out" != *ECONN* && "$out" != *systemctl* ]] || _t_die "the page says too much: $out"
    done
}