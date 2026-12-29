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
# Sets S_PORT, the port the proxy listens on.
s_proxy_up() {
    local i upstream_port=""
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

const server = http.createServer((req, res) => {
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
server.listen(0, '127.0.0.1', () => fs.writeFileSync(process.argv[2], `${server.address().port}\n`));
EOF
    cat > "$HOME/get.mjs" << 'EOF'
// get.mjs <port> <path>: print the status, every header of the answer on a line of its own, and the body
import http from 'node:http';

const [port, path] = process.argv.slice(2);
setTimeout(() => { console.error('no answer in 10 seconds'); process.exit(3); }, 10000);
http.get({ hostname: '127.0.0.1', port, path, agent: false }, (res) => {
  console.log(`status: ${res.statusCode}`);
  for (let i = 0; i < res.rawHeaders.length; i += 2) {
    console.log(`${res.rawHeaders[i].toLowerCase()}: ${res.rawHeaders[i + 1]}`);
  }
  let body = '';
  res.on('data', (c) => { body += c; });
  res.on('end', () => { console.log(`body: ${body}`); process.exit(0); });
}).on('error', (err) => { console.error(String(err)); process.exit(1); });
EOF
    t_background "$HOME/upstream.log" "$S_NODE" "$HOME/upstream.mjs" "$HOME/upstream.port"
    for ((i = 0; i < 200; i++)); do
        [[ ! -s "$HOME/upstream.port" ]] || break
        command sleep 0.05
    done
    [[ -s "$HOME/upstream.port" ]] || _t_die "the upstream did not start: $(cat "$HOME/upstream.log")"
    read -r upstream_port < "$HOME/upstream.port"
    S_PORT="$("$S_NODE" -e 'const s = require("node:net").createServer(); s.listen(0, "127.0.0.1", () => { console.log(s.address().port); s.close(); });')"
    [[ "$S_PORT" =~ ^[0-9]+$ ]] || _t_die "no free port for the proxy: [$S_PORT]"
    t_background "$HOME/proxy.log" env PROXY_PORT="$S_PORT" TARGET_PORT="$upstream_port" BASE_PATH="$S_BASE" \
        "$S_NODE" "$SEERR_DIR/proxy.mjs"
    for ((i = 0; i < 200; i++)); do
        ! grep -q "listening on http://127.0.0.1:$S_PORT " "$HOME/proxy.log" || return 0
        command sleep 0.05
    done
    _t_die "the proxy did not start: $(cat "$HOME/proxy.log")"
}

# Print what the proxy answers  $1 = the path below the base path
s_get() {
    "$S_NODE" "$HOME/get.mjs" "$S_PORT" "$S_BASE$1" || _t_die "no answer for $1"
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
