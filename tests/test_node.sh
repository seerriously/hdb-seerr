#!/bin/bash
# Node, pnpm and sqlite3 follow what the Seerr release being installed asks for.

# The LTS listing as nvm prints it
s_listing() {
    printf '   v20.20.2   (Latest LTS: Iron)\n   v22.23.0   (LTS: Jod)\n   v22.24.0   (Latest LTS: Jod)\n   v24.24.0   (Latest LTS: Krypton)\n   v26.15.1   (Latest LTS: Lithium)\n'
}

s_lts() {
    # shellcheck disable=SC2329 # called by seerr.sh
    nvm() { case "$1 ${2:-}" in "ls-remote --lts") s_listing ;; esac; }
}

# The same listing, with the other nvm commands _deps uses recorded and answered. nvm is installed,
# and says it is version $1; without $1 it does not say.
s_nvm() {
    # shellcheck disable=SC2329 # called by seerr.sh
    nvm() {
        _t_record "nvm $*"
        case "$1" in
            ls-remote) s_listing ;;
            which) printf '%s\n' "$HOME/.fake/bin/node" ;;
            --version) cat "$HOME/.nvm/version" 2>/dev/null ;;
        esac
    }
    rm -rf "$HOME/.nvm"
    mkdir -p "$HOME/.nvm"
    printf ':\n' > "$HOME/.nvm/nvm.sh"
    [[ -z "${1:-}" ]] || printf '%s\n' "$1" > "$HOME/.nvm/version"
}

S_NVM_LATEST="api.github.com/repos/nvm-sh/nvm/releases/latest"

# What GitHub says nvm's latest release is  $1 = tag
s_nvm_latest() {
    fake_http "$S_NVM_LATEST" 200 "{\"tag_name\":\"$1\"}"
}

# What downloading the installer of an nvm release gives  $1 = tag  $2 = HTTP status  $3 = the script
s_nvm_installer() {
    fake_http "raw.githubusercontent.com/nvm-sh/nvm/$1/install.sh" "$2" "$3"
}

# nvm's latest release is $1, and its installer works: it is recorded, and it leaves an nvm that says
# it is that version and that records being loaded
s_nvm_release() {
    local script
    script="$(cat <<EOF
printf 'nvm installer $1 into %s\n' "\$NVM_DIR" >> "\$HOME/.fake/calls"
mkdir -p "\$NVM_DIR"
printf '%s\n' 'printf "nvm.sh loaded\n" >> "\$HOME/.fake/calls"' > "\$NVM_DIR/nvm.sh"
printf '%s\n' '${1#v}' > "\$NVM_DIR/version"
EOF
)"
    s_nvm_latest "$1"
    s_nvm_installer "$1" 200 "$script"
}

# The archive of the release as its folder is now
s_pack() {
    tar -czf "$HOME/rel.tgz" -C "$HOME/src" seerr-3.5.2
}

# A downloaded release whose package.json is $1
s_release() {
    # A folder of their own for what is downloaded, so that what is left of a download is seen
    mkdir -p "$HOME/src/seerr-3.5.2" "$T_TMP/downloads"
    export TMPDIR="$T_TMP/downloads"
    printf '%s\n' "$1" > "$HOME/src/seerr-3.5.2/package.json"
    printf '// new release\n' > "$HOME/src/seerr-3.5.2/new-release"
    printf 'export default {\n  experimental: {\n    scrollRestoration: true,\n  },\n};\n' \
        > "$HOME/src/seerr-3.5.2/next.config.mjs"
    s_pack
    # shellcheck disable=SC2034 # read by seerr.sh
    LATEST_RELEASE_TAG=v3.5.2
    # shellcheck disable=SC2329 # called by seerr.sh
    curl() {
        local a o="" p=""
        _t_record "curl $*"
        for a in "$@"; do
            [[ "$p" == "-o" ]] && o="$a"
            p="$a"
        done
        cp "$HOME/rel.tgz" "$o"
    }
}

test_semver_satisfies() {
    local v r want
    while IFS='/' read -r v r want; do
        _semver_satisfies "$v" "$r"; t_eq "$want" "$?" "$v vs $r"
    done <<'EOF'
v22.24.0/^22.19.0/0
v22.18.9/^22.19.0/1
v23.0.0/^22.19.0/1
v24.24.0/^22.19.0 || ^24.22.1/0
v24.22.0/^22.19.0 || ^24.22.1/1
v26.15.1/^22.19.0 || ^24.22.1/1
v22.24.0/>=22.0/0
v20.20.2/>=22.0/1
v22.24.0/>=22 <25/0
v25.0.0/>=22 <25/1
v22.24.0/22.x/0
v22.24.0/~22.24.0/0
v22.25.0/~22.24.0/1
v22.24.0/latest/2
EOF
}

test_semver_operators_wildcards_and_unreadable_ranges() {
    local v r want
    while IFS='/' read -r v r want; do
        _semver_satisfies "$v" "$r"; t_eq "$want" "$?" "$v vs [$r]"
    done <<'EOF'
22.24.0/*/0
v22.24.0/x/0
v22.24.0/22/0
v22.24.0/22.24/0
v22.24.0/=22.24.0/0
v22.24.1/22.24.0/1
v22.24.0/22.*/0
v23.0.0/22.x.x/1
v22.0.0/>22/1
v23.0.0/>22/0
v22.24.0/>22.23/0
v22.24.9/>22.24/1
v22.24.0/>22.24.0/1
v22.24.0/<=22/0
v23.0.0/<=22/1
v22.24.0/<22.24.0/1
v22.23.9/<22.24/0
v22.24.0/~22/0
v22.24.0/^22/0
v22.24.0/>= 22.19.0 < 23/0
v22.24.0/>=v22.19.0/0
v22.24.0/  ^20 || ^22  /0
v22.08.0/^22.8.0/0
v0.2.5/^0.2.3/0
v0.3.0/^0.2.3/1
v0.0.4/^0.0.3/1
v22.0.0-rc.1/>=20/1
v22.0.0-rc.1/*/1
garbage/>=20/1
v22.24.0//2
v22.24.0/^22 ||/2
v22.24.0/|| ^22/2
v22.24.0/18 - 22/2
v22.24.0/>=/2
v22.24.0/^22.19.0 || latest/2
v22.24.0/>=22.0.0-0/2
v22.24.0/22.24.0.1/2
EOF
}

test_semver_refuses_a_number_after_a_wildcard() {
    local v r want
    while IFS='/' read -r v r want; do
        _semver_satisfies "$v" "$r"; t_eq "$want" "$?" "$v vs [$r]"
    done <<'EOF'
v2.1.22/2.x.22/2
v0.1.0/=0.*.0/2
v22.24.0/x.24/2
v22.24.0/*.*.0/2
v22.24.0/x.24.0/2
v22.24.0/^22.x.0/2
v22.24.0/~22.*.0/2
v22.24.0/>=22.x.1/2
v22.24.0/^22 || 22.x.1/2
v22.24.0/22.x.x/0
v22.24.0/22.*.*/0
v22.24.0/x.x.x/0
EOF
}

test_pick_newest_lts_in_range() {
    s_lts
    t_eq "v22.24.0" "$(_node_pick_version '^22.19.0')"
    t_eq "v24.24.0" "$(_node_pick_version '^22.19.0 || ^24.22.1')"
    _node_pick_version '^30.0.0' >/dev/null; t_eq 1 "$?"
}

test_pick_fails_quietly_without_a_listing_or_a_readable_range() {
    local out
    s_lts
    # A range that cannot be read has a status of its own: it is not a range that nothing fits
    out="$(_node_pick_version 'latest')"; t_eq 3 "$?"; t_eq "" "$out"
    # shellcheck disable=SC2329 # called by seerr.sh
    nvm() { return 0; }
    out="$(_node_pick_version '*')"; t_eq 2 "$?"; t_eq "" "$out"
    # shellcheck disable=SC2329 # called by seerr.sh
    nvm() { printf '            N/A\n'; }
    out="$(_node_pick_version '*')"; t_eq 2 "$?"; t_eq "" "$out"
    # shellcheck disable=SC2329 # called by seerr.sh
    nvm() { printf 'v22.24.0\n'; return 3; }
    out="$(_node_pick_version '*')"; t_eq 2 "$?"; t_eq "" "$out"
}

# An nvm that is not written for "set -u", as v0.40.3 was. A new install gets nvm's latest release,
# but an older nvm that cannot be updated is kept, so this is still one the script meets: listing
# reads an unset variable in a subshell of its own and answers N/A, and the other commands read one
# in the calling shell, which ends it.
s_nvm_unset() {
    s_nvm
    # shellcheck disable=SC2329 # called by seerr.sh
    nvm() {
        local PATTERN
        _t_record "nvm $*"
        case "$1" in
            ls-remote)
                (printf '%s' "${PATTERN}"; s_listing) || { printf '            N/A\n'; return 3; }
                ;;
            which) printf '%s%s\n' "${PATTERN}" "$HOME/.fake/bin/node" ;;
            *) : "${PATTERN}" ;;
        esac
    }
}

test_pick_reads_the_list_under_nvms_own_rules() {
    s_nvm_unset
    t_eq "v22.24.0" "$(_node_pick_version '^22.19.0')"
    [[ $- == *u* ]] || _t_die "set -u was left off"
}

test_deps_runs_every_nvm_command_under_nvms_own_rules() {
    fx_ours standalone; s_nvm_unset; REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    # not in a subshell, so that what _deps leaves behind can be seen
    _deps > /dev/null; t_eq 0 "$?"
    [[ $- == *u* ]] || _t_die "set -u was left off"
    t_eq "v22.24.0" "$SEERR_NODE_VERSION"
    t_eq "$HOME/.fake/bin/node" "$SEERR_NODE_BIN"
}

# The script brings nvm to each new release, and a later nvm.sh may read an unset variable while it is
# loaded, as the commands of today's already do. Under "set -u" that would end the script.
test_load_nvm_loads_an_nvm_that_reads_an_unset_variable() {
    s_nvm
    # shellcheck disable=SC2016 # the text of the nvm.sh that is written
    printf '%s\n' ': "$S_NVM_NEVER_SET"' 'printf "nvm.sh loaded\n" >> "$HOME/.fake/calls"' > "$HOME/.nvm/nvm.sh"
    # not in a subshell, so that what _load_nvm leaves behind can be seen
    _load_nvm; t_eq 0 "$?"
    t_called '^nvm\.sh loaded$'
    [[ $- == *u* ]] || _t_die "set -u was left off"
}

test_load_nvm_switches_set_u_on_again_when_nvm_does_not_load() {
    s_nvm
    # shellcheck disable=SC2016 # the text of the nvm.sh that is written
    printf '%s\n' ': "$S_NVM_NEVER_SET"' 'return 3' > "$HOME/.nvm/nvm.sh"
    _load_nvm; t_eq 3 "$?"
    [[ $- == *u* ]] || _t_die "set -u was left off"
    rm -rf "$HOME/.nvm"
    _load_nvm; t_eq 1 "$?"
    [[ $- == *u* ]] || _t_die "set -u was left off"
}

# What nvm says while it is loaded goes to the log, and not between the lines of an action
test_load_nvm_sends_what_nvm_says_to_the_log() {
    s_nvm
    printf '%s\n' 'echo "nvm says this"' 'echo "and this" >&2' > "$HOME/.nvm/nvm.sh"
    _load_nvm > "$HOME/said" 2>&1; t_eq 0 "$?"
    t_eq "" "$(cat "$HOME/said")"
    # shellcheck disable=SC2154 # set by seerr.sh
    t_contains "$(cat "$log")" "nvm says this"; t_contains "$(cat "$log")" "and this"
}

# An installer that was cut off can leave a part of nvm.sh: that is no nvm, whatever its size
test_deps_stops_when_the_installer_leaves_a_part_of_nvm() {
    fx_ours standalone; s_nvm; s_nvm_latest v0.42.0
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    # shellcheck disable=SC2016 # the installer's own text
    s_nvm_installer v0.42.0 200 'mkdir -p "$NVM_DIR"; printf "nvm_cut() {\n  echo half\n" > "$NVM_DIR/nvm.sh"'
    rm -rf "$HOME/.nvm"
    local out; out="$( (_deps) 2>&1 )"; t_eq 1 "$?" "a new nvm"
    t_contains "$out" "left an nvm that does not load"
    t_not_called '^nvm (install|use|which|ls-remote)'
    # The same where there was an nvm before
    s_nvm 0.40.3
    out="$( (_deps) 2>&1 )"; t_eq 1 "$?" "an update"
    t_contains "$out" "left no nvm that works"
    t_not_called '^nvm (install|use|which|ls-remote)'
}

# Without room for the installer there is no installer to run, and that is said
test_deps_says_when_no_temporary_file_can_be_made_for_the_installer() {
    fx_ours standalone; s_nvm 0.40.3; s_nvm_latest v0.42.0
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    # shellcheck disable=SC2329 # called by seerr.sh
    mktemp() { [[ $# -gt 0 ]] || return 1; command mktemp "$@"; }
    local out; out="$(_deps)"; t_eq 0 "$?"
    t_contains "$out" "nvm 0.40.3 is kept as it is"
    t_contains "$(cat "$log")" "No temporary file could be made for the nvm installer"
    t_not_called 'install\.sh'
    rm -rf "$HOME/.nvm"
    out="$( (_deps) 2>&1 )"; t_eq 1 "$?"
    t_contains "$out" "No temporary file could be made for the nvm installer"
    t_not_called 'install\.sh'
}

test_deps_goes_on_with_an_nvm_that_reads_an_unset_variable_while_loading() {
    fx_ours standalone; s_nvm 0.42.0; s_nvm_latest v0.42.0
    # shellcheck disable=SC2016 # the text of the nvm.sh that is written
    printf '%s\n' ': "$S_NVM_NEVER_SET"' > "$HOME/.nvm/nvm.sh"
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local out; out="$(_deps)"; t_eq 0 "$?"
    t_contains "$out" "nvm 0.42.0 is the latest release"
    t_called '^nvm install -b v22\.24\.0$'
}

test_deps_says_which_nvm_step_failed() {
    fx_ours standalone; s_nvm; REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local step out
    for step in 'install/failed to install' 'use/Failed to activate' 'which/did not say where'; do
        FAILING="${step%%/*}"
        # shellcheck disable=SC2329 # called by seerr.sh
        nvm() {
            [[ "$1" != "$FAILING" ]] || return 1
            case "$1" in
                ls-remote) s_listing ;;
                which) printf '%s\n' "$HOME/.fake/bin/node" ;;
            esac
        }
        out="$( (_deps) 2>&1 )"; t_eq 1 "$?" "$FAILING"
        t_contains "$out" "${step#*/}"
    done
    t_not_called '^npm '
}

test_deps_says_when_the_list_of_node_versions_cannot_be_read() {
    fx_ours standalone; s_nvm; REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local answer out
    for answer in fails empty; do
        ANSWER="$answer"
        # shellcheck disable=SC2329 # called by seerr.sh
        nvm() {
            _t_record "nvm $*"
            printf 'nvm: could not reach the mirror (%s)\n' "$ANSWER" >&2
            [[ "$ANSWER" == empty ]] || { printf '            N/A\n'; return 3; }
        }
        out="$( (_deps) 2>&1 )"; t_eq 1 "$?" "$answer"
        t_contains "$out" "Could not read the list of Node versions"
        # shellcheck disable=SC2154 # set by seerr.sh
        t_contains "$out" "$log"
        [[ "$out" != *"no Node LTS version matches"* ]] || _t_die "reported as a mismatch: $out"
        t_contains "$(cat "$log")" "could not reach the mirror ($answer)"
    done
    t_not_called '^nvm (install|alias|uninstall)'
}

test_deps_stops_before_any_change_when_no_node_fits() {
    fx_ours standalone; s_nvm; REL_NODE_RANGE='^30.0.0'; REL_PNPM_VERSION=10.24.0; local before out
    before="$(cksum < "$HOME/seerr/env.conf")"
    out="$( (_deps) 2>&1 )"; t_eq 1 "$?"; t_contains "$out" "no Node LTS version matches"
    [[ "$out" != *"Could not read the list"* ]] || _t_die "reported as an unreadable list: $out"
    t_eq "$before" "$(cksum < "$HOME/seerr/env.conf")"; t_not_called '^nvm (install|alias|uninstall)'
}

# A range this script cannot read is not a range that no Node fits: it is shown, and said as that
test_deps_says_that_the_node_range_cannot_be_read() {
    fx_ours standalone; s_nvm; REL_NODE_RANGE='latest'; REL_PNPM_VERSION=10.24.0; local out
    out="$( (_deps) 2>&1 )"; t_eq 1 "$?"
    t_contains "$out" "This Seerr release names the Node it needs as \"latest\", which this script cannot read as a range of versions, so no Node was chosen. Nothing was changed."
    [[ "$out" != *"no Node LTS version matches"* ]] || _t_die "reported as a range that nothing fits: $out"
    t_not_called '^nvm (install|alias|uninstall)'
}

# nvm, Node and pnpm are outside the install and stay when a run ends before its build. What the run
# installed of them is noted, and a run that ends there names it where it would say that nothing
# was changed.
# An nvm whose Node is not there until it is installed
s_nvm_without_the_node() {
    s_nvm "${1:-}"
    # shellcheck disable=SC2329 # called by seerr.sh
    nvm() {
        _t_record "nvm $*"
        case "$1" in
            ls-remote) s_listing ;;
            install) : > "$HOME/.fake/node-installed" ;;
            which)
                [[ -e "$HOME/.fake/node-installed" ]] || { printf 'N/A: version "%s" is not yet installed.\n' "$2" >&2; return 3; }
                printf '%s\n' "$HOME/.fake/bin/node"
                ;;
            --version) cat "$HOME/.nvm/version" 2>/dev/null ;;
        esac
    }
}
test_deps_notes_the_tools_it_installed() {
    fx_ours standalone; s_nvm_without_the_node; rm -rf "$HOME/.nvm"; s_nvm_release v0.42.0
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    # shellcheck disable=SC2329 # called by seerr.sh
    pnpm() { _t_record "pnpm $*"; printf '10.1.0\n'; }
    _deps > /dev/null; t_eq 0 "$?"
    # shellcheck disable=SC2154 # set by seerr.sh
    t_eq "nvm 0.42.0, Node v22.24.0, pnpm 10.24.0" "$BUILD_TOOLS_ADDED"
}
test_deps_notes_an_nvm_it_updated() {
    fx_ours standalone; s_nvm 0.40.3; s_nvm_release v0.42.0
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    # shellcheck disable=SC2329 # called by seerr.sh
    pnpm() { _t_record "pnpm $*"; printf '10.24.0\n'; }
    _deps > /dev/null; t_eq 0 "$?"
    t_eq "nvm 0.42.0 (updated from 0.40.3)" "$BUILD_TOOLS_ADDED"
}
test_deps_notes_nothing_where_every_tool_was_there() {
    fx_ours standalone; s_nvm 0.42.0; s_nvm_latest v0.42.0
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    # shellcheck disable=SC2329 # called by seerr.sh
    pnpm() { _t_record "pnpm $*"; printf '10.24.0\n'; }
    _deps > /dev/null; t_eq 0 "$?"
    t_eq "" "$BUILD_TOOLS_ADDED"
    # Nor an nvm that was kept as it is because its update failed
    s_nvm 0.40.3; s_nvm_installer v0.42.0 200 "exit 1"
    _deps > /dev/null; t_eq 0 "$?"
    t_eq "" "$BUILD_TOOLS_ADDED"
}
# After nvm was installed, a run that ends in _deps itself no longer says that nothing was changed
test_deps_that_ends_after_it_installed_nvm_says_so() {
    fx_ours standalone; s_nvm; rm -rf "$HOME/.nvm"; s_nvm_release v0.42.0
    REL_NODE_RANGE='^30.0.0'; REL_PNPM_VERSION=10.24.0
    local out; out="$( (_deps) 2>&1 )"; t_eq 1 "$?"
    t_contains "$out" "no Node LTS version matches. Nothing of Seerr was changed. Installed for the build before that, and left in place: nvm 0.42.0."
    [[ "$out" != *"Nothing was changed."* ]] || _t_die "said that nothing was changed: $out"
}
# Without anything installed the sentence is as it was, and what a build has begun to change is no
# longer the place for it
test_fail_names_the_tools_only_where_a_run_installed_some_before_its_build() {
    local out
    out="$( (_fail "It did not work. Nothing was changed.") 2>&1 )"
    t_contains "$out" "It did not work. Nothing was changed."
    out="$( (_build_tool_added "Node v22.24.0"; _build_tool_added "pnpm 10.24.0"; _fail "It did not work. Nothing was changed.") 2>&1 )"
    t_contains "$out" "It did not work. Nothing of Seerr was changed. Installed for the build before that, and left in place: Node v22.24.0, pnpm 10.24.0."
    # Only that sentence is changed
    out="$( (_build_tool_added "Node v22.24.0"; _fail "It did not work.") 2>&1 )"
    t_contains "$out" "It did not work."; [[ "$out" != *"left in place"* ]] || _t_die "said of a message that claims nothing: $out"
    # The build changes Seerr: from there on nothing is said of it
    fx_ours standalone; _build_tool_added "Node v22.24.0"
    _build_make_way > /dev/null; t_eq 0 "$?"
    t_eq "" "$BUILD_TOOLS_ADDED"
}

test_deps_installs_the_node_and_pnpm_the_release_names() {
    fx_ours standalone; s_nvm; REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    # shellcheck disable=SC2329 # called by seerr.sh
    pnpm() { _t_record "pnpm $*"; printf '10.1.0\n'; }
    _deps > /dev/null; t_eq 0 "$?"
    t_eq "v22.24.0" "$SEERR_NODE_VERSION"
    t_eq "$HOME/.fake/bin/node" "$SEERR_NODE_BIN"
    t_called '^nvm install -b v22\.24\.0$'
    t_called '^nvm use v22\.24\.0$'
    t_called '^nvm which v22\.24\.0$'
    t_called '^npm install -g --force pnpm@10\.24\.0$'
    t_not_called '^nvm (alias|uninstall)'
}

test_deps_stops_when_pnpm_does_not_run_after_its_install() {
    fx_ours standalone; s_nvm; REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    # shellcheck disable=SC2329 # called by seerr.sh
    pnpm() { _t_record "pnpm $*"; return 127; }
    local out; out="$( (_deps) 2>&1 )"; t_eq 1 "$?"
    t_called '^npm install -g --force pnpm@10\.24\.0$'
    t_contains "$out" "the pnpm command does not run"
    [[ "$out" != *"pnpm  active"* ]] || _t_die "pnpm was called active"
}

test_deps_keeps_a_pnpm_that_already_matches() {
    fx_ours standalone; s_nvm; REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    # shellcheck disable=SC2329 # called by seerr.sh
    pnpm() { _t_record "pnpm $*"; printf '10.24.0\n'; }
    _deps > /dev/null; t_eq 0 "$?"
    t_not_called '^npm '
}

test_deps_refuses_a_node_outside_the_range() {
    fx_ours standalone; s_nvm; REL_NODE_RANGE='^24.22.1'; REL_PNPM_VERSION=10.24.0; local out
    # the node fake still answers v22.24.0 after nvm use
    out="$( (_deps) 2>&1 )"; t_eq 1 "$?"; t_contains "$out" "v22.24.0"
    t_not_called '^npm '
}

# For example an npm "prefix" in ~/.npmrc: the binary is there, and nvm refuses to work with it
test_deps_names_the_log_when_nvm_will_not_use_the_downloaded_node() {
    fx_ours standalone; REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local step out
    for step in 'install/failed to install' 'use/Failed to activate' 'which/did not say where'; do
        s_nvm; FAILING="${step%%/*}"
        # shellcheck disable=SC2329 # called by seerr.sh
        nvm() {
            if [[ "$1" == "$FAILING" ]]; then
                printf 'nvm is not compatible with the npm config "prefix" (%s)\n' "$FAILING" >&2
                return 11
            fi
            case "$1" in
                ls-remote) s_listing ;;
                which) printf '%s\n' "$HOME/.fake/bin/node" ;;
            esac
        }
        out="$( (_deps) 2>&1 )"; t_eq 1 "$?" "$FAILING"
        t_contains "$out" "${step#*/}"
        # shellcheck disable=SC2154 # set by seerr.sh
        t_contains "$out" "see $log"
        t_contains "$(cat "$log")" "npm config \"prefix\" ($FAILING)"
    done
}

# A source build of Node would take longer and more CPUs than the shared host allows
test_deps_installs_node_from_a_binary_only() {
    fx_ours standalone; s_nvm; REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    # shellcheck disable=SC2329 # called by seerr.sh
    nvm() {
        _t_record "nvm $*"
        case "$1" in
            ls-remote) s_listing ;;
            install) [[ "${2:-}" == "-b" && "${3:-}" == "v22.24.0" ]] ;;
            which) printf '%s\n' "$HOME/.fake/bin/node" ;;
        esac
    }
    _deps > /dev/null; t_eq 0 "$?"
    t_called '^nvm install -b v22\.24\.0$'
}

# nvm with -b when the binary cannot be downloaded: "install" says what INSTALL_SAYS holds and ends
# with INSTALL_STATUS, and the version is not there afterwards. v0.40.3 said nothing and could end
# with 0; an nvm that says why on stderr is the same case with INSTALL_SAYS set.
s_nvm_download_fails() {
    s_nvm
    # shellcheck disable=SC2329 # called by seerr.sh
    nvm() {
        _t_record "nvm $*"
        case "$1" in
            ls-remote) s_listing ;;
            install)
                [[ -z "$INSTALL_SAYS" ]] || printf '%s\n' "$INSTALL_SAYS" >&2
                return "$INSTALL_STATUS"
                ;;
            use | which) printf 'N/A: version "%s" is not yet installed.\n' "$2" >&2; return 3 ;;
        esac
    }
}

test_deps_says_that_the_node_download_failed() {
    fx_ours standalone; s_nvm_download_fails; REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local out
    INSTALL_SAYS='Binary download failed. Download from source aborted.'
    for INSTALL_STATUS in 0 3; do
        out="$( (_deps) 2>&1 )"; t_eq 1 "$?" "install status $INSTALL_STATUS"
        t_contains "$out" "Node v22.24.0 download failed"
        # shellcheck disable=SC2154 # set by seerr.sh
        t_contains "$out" "see $log"
        t_contains "$out" "Nothing was changed."
        t_contains "$(cat "$log")" "$INSTALL_SAYS"
    done
    t_not_called '^npm '
}

test_deps_does_not_send_the_user_to_a_log_nvm_left_empty() {
    fx_ours standalone; s_nvm_download_fails; REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local out
    # the log already holds what ran earlier
    printf 'an earlier step\n' > "$log"
    INSTALL_SAYS="" INSTALL_STATUS=3
    out="$( (_deps) 2>&1 )"; t_eq 1 "$?"
    t_contains "$out" "Node v22.24.0 download failed: the download server could not be reached"
    t_contains "$out" "Nothing was changed."
    [[ "$out" != *"$log"* ]] || _t_die "sent to a log with nothing about it: $out"

    printf 'an earlier step\n' > "$log"
    # shellcheck disable=SC2329 # called by seerr.sh
    nvm() { printf '            N/A\n'; return 3; }
    out="$( (_deps) 2>&1 )"; t_eq 1 "$?"
    t_contains "$out" "Could not read the list of Node versions: the download server could not be reached"
    [[ "$out" != *"$log"* ]] || _t_die "sent to a log with nothing about it: $out"
}

test_deps_installs_the_latest_nvm_when_there_is_none() {
    fx_ours standalone; s_nvm; rm -rf "$HOME/.nvm"; s_nvm_release v0.42.0
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local out; out="$(_deps)"; t_eq 0 "$?"
    t_called "^nvm installer v0\.42\.0 into $HOME/\.nvm\$"
    t_called '^nvm\.sh loaded$'
    t_contains "$out" "nvm 0.42.0 installed"
    t_called '^nvm install -b v22\.24\.0$'
}

# nvm goes on answering as the old version until it is loaded again
test_deps_updates_an_older_nvm_and_loads_it_again() {
    fx_ours standalone; s_nvm 0.40.3; s_nvm_release v0.42.0
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local out; out="$(_deps)"; t_eq 0 "$?"
    t_called "^nvm installer v0\.42\.0 into $HOME/\.nvm\$"
    t_called '^nvm\.sh loaded$'
    t_contains "$out" "nvm updated from 0.40.3 to 0.42.0"
    t_called '^nvm install -b v22\.24\.0$'
}

test_deps_leaves_an_nvm_alone_that_is_the_latest_or_newer() {
    fx_ours standalone; REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local have out
    for have in 0.42.0 0.42.1 1.0.0; do
        s_nvm "$have"; s_nvm_release v0.42.0
        out="$(_deps)"; t_eq 0 "$?" "$have"
        t_contains "$out" "nvm $have"
    done
    t_not_called '^nvm installer'
    t_not_called 'install\.sh'
    t_called '^nvm install -b v22\.24\.0$'
}

# An nvm that does not say which version it is may be a broken one, which the installer puts right
test_deps_installs_over_an_nvm_that_does_not_say_its_version() {
    fx_ours standalone; s_nvm; s_nvm_release v0.42.0
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local out; out="$(_deps)"; t_eq 0 "$?"
    t_called '^nvm installer v0\.42\.0 '
    t_contains "$out" "nvm updated to 0.42.0"
}

test_deps_keeps_the_nvm_that_is_there_when_the_latest_cannot_be_found() {
    fx_ours standalone; s_nvm 0.40.3; REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local answer out
    # GitHub names nothing, or something that is no tag at all
    for answer in none 'v0.42.0/../../x'; do
        [[ "$answer" == none ]] || s_nvm_latest "$answer"
        out="$(_deps)"; t_eq 0 "$?" "$answer"
        t_contains "$out" "Could not find the latest nvm release (GitHub API and releases page gave no answer)."
        t_contains "$out" "nvm 0.40.3 is kept as it is"
    done
    t_not_called 'install\.sh'
    t_called '^nvm install -b v22\.24\.0$'
}

# GitHub answered, with a tag that is not the version of an nvm release: that is not "no answer". The
# tag is said, and it is in the log.
test_deps_says_what_github_named_when_that_is_no_version_of_nvm() {
    fx_ours standalone; s_nvm 0.40.3; REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local answer out
    for answer in nightly v0.42 v1.0.0-rc.1; do
        s_nvm_latest "$answer"
        out="$(_deps)"; t_eq 0 "$?" "$answer"
        t_contains "$out" "Could not read the latest nvm release: GitHub names \"$answer\", which is not a version of the form v1.2.3."
        t_contains "$out" "nvm 0.40.3 is kept as it is"
        [[ "$out" != *"gave no answer"* ]] || _t_die "called no answer: $out"
        # shellcheck disable=SC2154 # set by seerr.sh
        t_contains "$(cat "$log")" "The latest nvm release as GitHub names it: $answer"
    done
    t_not_called 'install\.sh'
    t_called '^nvm install -b v22\.24\.0$'
    # Without an nvm the run ends there
    rm -rf "$HOME/.nvm"
    out="$( (_deps) 2>&1 )"; t_eq 1 "$?"
    t_contains "$out" "Could not read the latest nvm release: GitHub names \"v1.0.0-rc.1\", which is not a version of the form v1.2.3. Nothing was changed."
    t_not_called 'install\.sh'
}

# The installer left an nvm that does not say which version it is: the version of the installer is
# not given as the version of that nvm
test_deps_names_no_version_for_a_new_nvm_that_does_not_say_its_own() {
    fx_ours standalone; s_nvm; rm -rf "$HOME/.nvm"; s_nvm_latest v0.42.0
    # shellcheck disable=SC2016 # the installer's own text
    s_nvm_installer v0.42.0 200 'mkdir -p "$NVM_DIR"; printf ":\n" > "$NVM_DIR/nvm.sh"'
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local out; out="$(_deps)"; t_eq 0 "$?"
    t_contains "$out" "nvm installed by the installer of 0.42.0 (it does not say which version it is)"
    [[ "$out" != *"nvm 0.42.0 installed"* ]] || _t_die "named a version that nvm did not confirm: $out"
    t_called '^nvm install -b v22\.24\.0$'
}

test_deps_keeps_the_nvm_that_is_there_when_the_update_fails() {
    fx_ours standalone; s_nvm 0.40.3; s_nvm_latest v0.42.0
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local how out
    for how in download run; do
        case "$how" in
            download) s_nvm_installer v0.42.0 404 "" ;;
            run) s_nvm_installer v0.42.0 200 "printf 'fatal: unable to access the repository\n' >&2; exit 1" ;;
        esac
        out="$(_deps)"; t_eq 0 "$?" "$how"
        t_contains "$out" "nvm could not be updated to 0.42.0"
        # shellcheck disable=SC2154 # set by seerr.sh
        t_contains "$out" "see $log"
        t_contains "$out" "nvm 0.40.3 is kept as it is"
        [[ "$out" != *"nvm updated"* ]] || _t_die "called an update: $out"
    done
    t_contains "$(cat "$log")" "fatal: unable to access the repository"
    t_called '^nvm install -b v22\.24\.0$'
}

# nvm's installer fetches with git, which can wait for ever on a network that says nothing. The fake
# installer is run by a real bash under the real timeout, and has a child that it waits for, as
# nvm's has its git: the limit has to stop that child too.
# shellcheck disable=SC2016 # expanded by the shell that runs the installer
S_INSTALLER_WAITS='bash -c '\''echo "$$" > "$HOME/installer-child.pid"; exec sleep 300'\'
_t_the_installer_left_no_child() {
    local pid; pid="$(cat "$HOME/installer-child.pid" 2> /dev/null)"
    [[ "$pid" =~ ^[0-9]+$ ]] || _t_die "the installer's child never ran"
    if builtin kill -0 "$pid" 2> /dev/null; then
        builtin kill -KILL "$pid" 2> /dev/null
        _t_die "the installer's child was left running"
    fi
}
test_deps_keeps_the_nvm_that_is_there_when_its_installer_does_not_end() {
    fx_ours standalone; s_nvm 0.40.3; s_nvm_latest v0.42.0
    s_nvm_installer v0.42.0 200 "$S_INSTALLER_WAITS"
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    # shellcheck disable=SC2034 # read by seerr.sh
    NVM_INSTALL_LIMIT=1
    local out; out="$(_deps)"; t_eq 0 "$?"
    t_contains "$out" "nvm could not be updated to 0.42.0"
    t_contains "$out" "see $log"
    t_contains "$out" "nvm 0.40.3 is kept as it is"
    [[ "$out" != *"nvm updated"* ]] || _t_die "called an update: $out"
    t_contains "$(cat "$log")" "The nvm installer did not finish within 1 second"
    t_called '^nvm install -b v22\.24\.0$'
    _t_the_installer_left_no_child
}

test_deps_stops_when_there_is_no_nvm_and_its_installer_does_not_end() {
    fx_ours standalone; s_nvm; rm -rf "$HOME/.nvm"; s_nvm_latest v0.42.0
    s_nvm_installer v0.42.0 200 "$S_INSTALLER_WAITS"
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    # shellcheck disable=SC2034 # read by seerr.sh
    NVM_INSTALL_LIMIT=1
    local out; out="$( (_deps) 2>&1 )"; t_eq 1 "$?"
    t_contains "$out" "The nvm installer did not finish within 1 second"
    t_not_called '^nvm (install|use|which|ls-remote)'
    _t_the_installer_left_no_child
}

# A run that is ended while it waits for the installer ends at once, and takes the installer and
# its child with it
test_a_run_that_is_ended_while_nvm_is_installed_leaves_no_installer_behind() {
    fx_ours standalone; s_nvm 0.40.3; s_nvm_latest v0.42.0
    s_nvm_installer v0.42.0 200 "$S_INSTALLER_WAITS"
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    ( trap _cleanup EXIT; trap 'exit 143' TERM; _deps ) > "$HOME/out" 2>&1 &
    # The clock of these tests stands still, so the real one is read
    local run=$! waited=0 began=$EPOCHSECONDS rc=0
    until [[ -s "$HOME/installer-child.pid" ]]; do
        ((waited++ < 100)) || { builtin kill -KILL "$run" 2> /dev/null; _t_die "the installer never ran: $(cat "$HOME/out")"; }
        command sleep 0.1
    done
    builtin kill -TERM "$run"; wait "$run" || rc=$?
    t_eq 143 "$rc" "$(cat "$HOME/out")"
    ((EPOCHSECONDS - began < 20)) || _t_die "the run waited for the installer: $((EPOCHSECONDS - began)) s"
    _t_the_installer_left_no_child
}

# An installer that does not end when it is told to is killed, with what it started, and is still
# one that ran out of time
test_deps_kills_an_nvm_installer_that_does_not_end_when_told_to() {
    fx_ours standalone; s_nvm 0.40.3; s_nvm_latest v0.42.0
    s_nvm_installer v0.42.0 200 "trap '' TERM; $S_INSTALLER_WAITS"
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    # shellcheck disable=SC2034 # read by seerr.sh
    NVM_INSTALL_LIMIT=1
    local out; out="$(_deps 2>&1)"; t_eq 0 "$?"
    t_contains "$out" "nvm 0.40.3 is kept as it is"
    t_contains "$(cat "$log")" "The nvm installer did not finish within 1 second"
    t_eq "" "$(grep -i 'Killed' <<< "$out" || true)" "$out"
    _t_the_installer_left_no_child
}

# An installer that dies of something else has not run out of time, and is not said to have
test_deps_does_not_call_an_installer_that_was_killed_one_that_ran_out_of_time() {
    fx_ours standalone; s_nvm 0.40.3; s_nvm_latest v0.42.0
    s_nvm_installer v0.42.0 200 'kill -KILL "$$"'
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local out; out="$(_deps 2>&1)"; t_eq 0 "$?"
    t_contains "$out" "nvm could not be updated to 0.42.0"; t_contains "$out" "nvm 0.40.3 is kept as it is"
    t_eq "" "$(grep 'did not finish within' "$log" || true)"
    t_eq "" "$(grep 'did not finish within' <<< "$out" || true)" "$out"
    # Nothing of the shell's own word on a job that was killed
    t_eq "" "$(grep -i 'Killed' <<< "$out" || true)" "$out"
}

# A signal that the run traps and goes on after ends the wait for the installer early. Where the
# installer ends while that trap still runs, the shell takes its status then: the status of the
# installer is still the one that counts, not that of the signal.
test_an_installer_that_ends_while_a_trap_runs_keeps_its_own_status() {
    local status run waited
    for status in 0 3; do
        rm -f "$HOME/installer.up" "$HOME/installer.done" "$HOME/rc"
        # shellcheck disable=SC2016 # expanded by the shell that runs the installer
        printf '%s\n' ': > "$HOME/installer.up"' 'sleep 0.5' ': > "$HOME/installer.done"' "exit $status" > "$HOME/installer"
        # The trap ends only once the installer and the timeout over it are gone
        ( trap 'until [[ -e "$HOME/installer.done" ]]; do command sleep 0.05; done; command sleep 0.5' CONT
          _nvm_installer_run "$HOME/installer"; printf '%s\n' "$?" > "$HOME/rc" ) > /dev/null 2>&1 &
        run=$!; waited=0
        until [[ -e "$HOME/installer.up" ]]; do
            ((waited++ < 100)) || { builtin kill -KILL "$run" 2> /dev/null; _t_die "the installer never ran"; }
            command sleep 0.05
        done
        builtin kill -CONT "$run"; wait "$run"
        t_eq "$status" "$(cat "$HOME/rc")" "the status of an installer that ended with $status while the trap ran"
    done
}

test_deps_gives_the_download_of_the_nvm_installer_a_time_limit() {
    fx_ours standalone; s_nvm 0.40.3; s_nvm_release v0.42.0
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    _deps > /dev/null; t_eq 0 "$?"
    t_called '^curl .*--max-time [1-9][0-9]* .*nvm-sh/nvm/v0\.42\.0/install\.sh'
}

# The installer ended well and nvm still says the old version: said as it is, not as an update
test_deps_does_not_call_an_nvm_updated_that_still_says_the_old_version() {
    fx_ours standalone; s_nvm 0.40.3; s_nvm_latest v0.42.0; s_nvm_installer v0.42.0 200 ":"
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local out; out="$(_deps)"; t_eq 0 "$?"
    t_contains "$out" "nvm says it is 0.40.3"
    [[ "$out" != *"nvm updated"* ]] || _t_die "called an update: $out"
    t_called '^nvm install -b v22\.24\.0$'
}

# The installer ended with an error after it had put the new nvm in place: nvm says the new version,
# so it is not called kept, and the error is not passed over
test_deps_says_that_the_installer_of_an_nvm_that_is_now_the_latest_ended_with_an_error() {
    fx_ours standalone; s_nvm 0.40.3; s_nvm_latest v0.42.0
    # shellcheck disable=SC2016 # the installer's own text
    s_nvm_installer v0.42.0 200 'printf "0.42.0\n" > "$NVM_DIR/version"; printf "error: could not write the profile\n" >&2; exit 3'
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local out; out="$(_deps)"; t_eq 0 "$?"
    # shellcheck disable=SC2154 # set by seerr.sh
    t_contains "$out" "nvm is now 0.42.0, but its installer ended with an error; see $log."
    [[ "$out" != *"nvm updated"* && "$out" != *"is kept as it is"* ]] || _t_die "called an update, or a kept nvm: $out"
    t_contains "$(cat "$log")" "error: could not write the profile"
    t_called '^nvm install -b v22\.24\.0$'
}

# The installer took the nvm that was there away and put none in its place: nothing is left to go
# on with, so the run ends, before Node is asked for
test_deps_stops_when_the_update_of_nvm_leaves_no_nvm_behind() {
    fx_ours standalone; s_nvm 0.40.3; s_nvm_latest v0.42.0
    REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local status out
    for status in 1 0; do
        s_nvm 0.40.3
        # shellcheck disable=SC2016 # the installer's own text
        s_nvm_installer v0.42.0 200 'rm -rf "$NVM_DIR"; exit '"$status"
        out="$( (_deps) 2>&1 )"; t_eq 1 "$?" "installer status $status"
        # shellcheck disable=SC2154 # set by seerr.sh
        t_contains "$out" "The update of nvm to 0.42.0 failed and left no nvm that works; see $log."
        t_nofile "$HOME/.nvm/nvm.sh"
    done
    t_not_called '^nvm (install|use|which|ls-remote)'
    t_not_called '^npm '
}

test_deps_stops_when_there_is_no_nvm_and_none_can_be_installed() {
    fx_ours standalone; REL_NODE_RANGE='^22.19.0'; REL_PNPM_VERSION=10.24.0
    local how out
    # in this order: once GitHub has said what the latest release is, it goes on saying so
    for how in 'lookup/Could not find the latest nvm release' 'download/Failed to download nvm installer' \
        'run/nvm failed to install' 'nothing/nvm failed to install'; do
        s_nvm; rm -rf "$HOME/.nvm"
        case "${how%%/*}" in
            download) s_nvm_latest v0.42.0; s_nvm_installer v0.42.0 404 "" ;;
            run) s_nvm_installer v0.42.0 200 "exit 1" ;;
            nothing) s_nvm_installer v0.42.0 200 ":" ;;
        esac
        out="$( (_deps) 2>&1 )"; t_eq 1 "$?" "$how"
        t_contains "$out" "${how#*/}"
    done
    t_not_called '^nvm (install|use|which|ls-remote)'
    t_not_called '^npm '
}

test_latest_tag_comes_from_the_api_and_else_from_the_releases_page() {
    s_nvm_latest v0.42.0
    t_eq "v0.42.0" "$(_github_latest_tag nvm-sh/nvm)"
    # shellcheck disable=SC2329 # called by seerr.sh
    curl() {
        case "${!#}" in
            https://api.github.com/repos/nvm-sh/nvm/releases/latest) return 22 ;;
            https://github.com/nvm-sh/nvm/releases/latest) printf 'https://github.com/nvm-sh/nvm/releases/tag/v0.42.1' ;;
        esac
    }
    t_eq "v0.42.1" "$(_github_latest_tag nvm-sh/nvm)"
    # shellcheck disable=SC2329 # called by seerr.sh
    curl() { printf 'https://github.com/login'; }
    _github_latest_tag nvm-sh/nvm > /dev/null; t_eq 1 "$?"
}

test_resolve_latest_tag_asks_for_the_seerr_release_once() {
    LATEST_RELEASE_TAG=""
    fake_http "api.github.com/repos/seerr-team/seerr/releases/latest" 200 '{"tag_name":"v3.5.2"}'
    _resolve_latest_tag; t_eq 0 "$?"; t_eq "v3.5.2" "$LATEST_RELEASE_TAG"
    fake_http "api.github.com/repos/seerr-team/seerr/releases/latest" 200 '{"tag_name":"v3.6.0"}'
    _resolve_latest_tag; t_eq 0 "$?"; t_eq "v3.5.2" "$LATEST_RELEASE_TAG"
}

test_release_fetch_reads_engines_and_pnpm() {
    s_release '{"engines":{"node":"^22.19.0"},"packageManager":"pnpm@10.24.0+sha512.abc"}'
    fx_ours standalone
    _release_fetch > /dev/null
    t_eq "^22.19.0" "$REL_NODE_RANGE"; t_eq "10.24.0" "$REL_PNPM_VERSION"; t_eq "v3.5.2" "$REL_TAG"
    t_nofile "$HOME/seerr/new-release"
    t_nofile "$HOME/seerr.previous"
    t_not_called '^systemctl'
    # Neither the download nor a redirect of it may leave HTTPS
    t_called "^curl .*--proto =https --proto-redir =https .*\.tar\.gz"
}

test_release_fetch_refuses_a_release_that_does_not_say_what_it_needs() {
    local pkg out
    for pkg in '{"packageManager":"pnpm@10.24.0"}' \
        '{"engines":{"node":"^22.19.0"}}' \
        '{"engines":{"node":"^22.19.0"},"packageManager":"yarn@4.0.0"}' \
        'not json'; do
        s_release "$pkg"
        out="$( (_release_fetch) 2>&1 )"; t_eq 1 "$?" "$pkg"
        t_contains "$out" "does not say"
        t_eq "" "$(find "$T_TMP/downloads" -type f)" "left behind: $pkg"
    done
}

test_release_fetch_removes_a_download_it_cannot_use() {
    s_release '{}'
    fx_ours standalone
    local out
    # no package.json in the archive
    rm "$HOME/src/seerr-3.5.2/package.json"; s_pack
    out="$( (_release_fetch) 2>&1 )"; t_eq 1 "$?"
    t_contains "$out" "Could not read package.json"
    t_eq "" "$(find "$T_TMP/downloads" -type f)" "unreadable archive"
    # a download that stops part way
    # shellcheck disable=SC2329 # called by seerr.sh
    curl() { local o="${!#}"; printf 'part' > "$o"; return 18; }
    out="$( (_release_fetch) 2>&1 )"; t_eq 1 "$?"
    t_contains "$out" "Download failed"
    t_eq "" "$(find "$T_TMP/downloads" -type f)" "partial download"
}

test_release_fetch_stops_without_a_temporary_file() {
    s_release '{"engines":{"node":"^22.19.0"},"packageManager":"pnpm@10.24.0"}'
    fx_ours standalone
    local out
    # shellcheck disable=SC2329 # called by seerr.sh
    mktemp() { return 1; }
    out="$( (_release_fetch) 2>&1 )"; t_eq 1 "$?"
    t_contains "$out" "temporary file"
    t_not_called '^curl .*\.tar\.gz'
}

# A base install, its data inside the app folder, about to be replaced by the downloaded release.
# $1, when given, is the release's next.config.mjs; "none" leaves the release without one.
s_build() {
    s_release '{"engines":{"node":"^22.19.0"},"packageManager":"pnpm@10.24.0"}'
    case "${1:-}" in
        "") ;;
        none) rm -f "$HOME/src/seerr-3.5.2/next.config.mjs"; s_pack ;;
        *) printf '%s\n' "$1" > "$HOME/src/seerr-3.5.2/next.config.mjs"; s_pack ;;
    esac
    fx_base
    SEERR_NODE_BIN="$HOME/.fake/bin/node"
    _release_fetch > /dev/null
}

# Every file and folder below $1, with what the files hold
t_tree() {
    (cd "$1" && find . | sort && find . -type f -exec cksum {} + | sort)
}

# A build that failed leaves the old install whole and does not look finished
t_old_install_kept() {
    t_eq "$1" "$(t_tree "$HOME/seerr.previous")" "the old install changed"
    t_nofile "$HOME/seerr/committag.json"
    # The new folder says itself that its build did not finish
    t_file "$HOME/seerr/.seerr-build-unfinished"
}

# The flag is there from the moment the new folder exists, names the release and the time, and goes
# only when the build has finished
test_build_flags_its_folder_as_unfinished_until_it_is_done() {
    s_build
    # shellcheck disable=SC2329 # called by seerr.sh
    pnpm() {
        _t_record "pnpm $*"
        [[ ! -f "$HOME/seerr/.seerr-build-unfinished" ]] ||
            _t_record "flag at pnpm ${!#}: $(tr '\n' ' ' < "$HOME/seerr/.seerr-build-unfinished")"
    }
    # shellcheck disable=SC2329 # called by seerr.sh
    tar() { [[ ! -f "$HOME/seerr/.seerr-build-unfinished" ]] || _t_record "flag at tar"; command tar "$@"; }
    _seerr_build > /dev/null; t_eq 0 "$?"
    t_called '^flag at tar$'
    t_called '^flag at pnpm --frozen-lockfile: TAG=v3\.5\.2 TIME=20[0-9]{6}-[0-9]{6} $'
    t_called '^flag at pnpm build: TAG=v3\.5\.2 '
    t_file "$HOME/seerr/committag.json"; t_nofile "$HOME/seerr/.seerr-build-unfinished"
    t_nofile "$HOME/seerr.previous/.seerr-build-unfinished"
}
test_build_that_cannot_flag_its_folder_does_not_go_on() {
    s_build
    local out
    # shellcheck disable=SC2329 # called by seerr.sh
    date() { return 1; }
    out="$( (_seerr_build) 2>&1 )"; t_eq 1 "$?"
    t_contains "$out" "not finished"; t_not_called '^pnpm '
}

test_build_refuses_while_an_older_copy_cannot_be_removed() {
    s_build
    mkdir -p "$HOME/seerr.previous/stuck"
    : > "$HOME/seerr.previous/stuck/file"
    local before out status
    before="$(t_tree "$HOME/seerr")"
    # rm reports the failure, or says nothing and the folder is still there
    for status in 1 0; do
        RM_STATUS="$status"
        # shellcheck disable=SC2329 # called by seerr.sh
        rm() { [[ "${!#}" != "$HOME/seerr.previous" ]] || return "$RM_STATUS"; command rm "$@"; }
        out="$( (_seerr_build) 2>&1 )"; t_eq 1 "$?" "rm status $status"
        t_contains "$out" "Could not remove $HOME/seerr.previous"
        t_eq "$before" "$(t_tree "$HOME/seerr")" "the install changed"
        t_nofile "$HOME/seerr.previous/seerr"
    done
    t_not_called '^pnpm '
}

test_build_never_moves_the_install_inside_a_leftover_folder() {
    s_build
    local before out
    before="$(t_tree "$HOME/seerr")"
    # a folder turns up between the removal and the move
    # shellcheck disable=SC2329 # called by seerr.sh
    mv() {
        mkdir -p "$HOME/seerr.previous/leftover"
        : > "$HOME/seerr.previous/leftover/file"
        command mv "$@"
    }
    out="$( (_seerr_build) 2>&1 )"; t_eq 1 "$?"
    t_contains "$out" "Could not move the existing install aside"
    t_eq "$before" "$(t_tree "$HOME/seerr")" "the install changed"
    t_nofile "$HOME/seerr.previous/seerr"
}

test_build_limits_the_cpus_of_the_build() {
    s_build
    _seerr_build > /dev/null; t_eq 0 "$?"
    t_contains "$(cat "$HOME/seerr/next.config.mjs")" "cpus: 6,"
    t_file "$HOME/seerr/committag.json"
}

test_build_edits_another_cpu_limit_to_its_own() {
    local shipped
    for shipped in 'cpus: 32,' 'cpus: 60' 'cpus:1,' 'cpus: 6,' '// cpus: 2'; do
        rm -rf "$HOME/seerr" "$HOME/seerr.previous"
        s_build "$(printf 'export default {\n  experimental: {\n    %s\n  },\n};' "$shipped")"
        _seerr_build > /dev/null; t_eq 0 "$?" "$shipped"
        t_eq "1" "$(grep -cE '^[[:space:]]*cpus: 6,?$' "$HOME/seerr/next.config.mjs")" "$shipped"
    done
}

t_refuses_to_build_unlimited() {
    local before out
    before="$(t_tree "$HOME/seerr")"
    out="$( (_seerr_build) 2>&1 )"; t_eq 1 "$?"
    t_contains "$out" "build configuration is not one this script can limit"
    t_not_called '^pnpm .* build$'
    t_old_install_kept "$before"
}

test_build_refuses_a_release_without_the_known_configuration_file() {
    s_build none
    t_refuses_to_build_unlimited
}

test_build_refuses_a_configuration_the_limit_cannot_go_into() {
    s_build 'export default { reactStrictMode: true };'
    t_refuses_to_build_unlimited
}

# A value that is not a plain number cannot be set to the limit
test_build_refuses_a_cpu_limit_it_cannot_set() {
    local shipped
    for shipped in 'cpus: os.cpus().length,' 'cpus: 6 * 4,' 'cpus: 4 * 8,' 'cpus: 1.5,' '"cpus": 32,'; do
        rm -rf "$HOME/seerr" "$HOME/seerr.previous"
        s_build "$(printf 'export default {\n  experimental: {\n    %s\n  },\n};' "$shipped")"
        t_refuses_to_build_unlimited
    done
}

# $1 = what the failure must say
t_build_fails_and_keeps_the_old_install() {
    local before out
    before="$(t_tree "$HOME/seerr")"
    out="$( (_seerr_build) 2>&1 )"; t_eq 1 "$?"
    t_contains "$out" "$1"
    t_file "$HOME/seerr.previous/config/settings.json"
    t_file "$HOME/seerr.previous/config/db/db.sqlite3"
    t_old_install_kept "$before"
}

test_build_that_cannot_extract_keeps_the_old_install() {
    s_build
    printf 'not an archive\n' > "$TMP_TARBALL"
    t_build_fails_and_keeps_the_old_install "Extraction failed"
}

test_build_whose_pnpm_install_fails_keeps_the_old_install() {
    s_build
    # shellcheck disable=SC2329 # called by seerr.sh
    pnpm() { _t_record "pnpm $*"; [[ "$*" != *" install "* ]]; }
    t_build_fails_and_keeps_the_old_install "Failed to install dependencies"
}

test_build_without_a_working_sqlite_keeps_the_old_install() {
    s_build
    printf '#!/bin/sh\nexit 1\n' > "$HOME/.fake/bin/node"
    t_build_fails_and_keeps_the_old_install "sqlite3 could not be loaded or rebuilt"
}

test_build_whose_pnpm_build_fails_keeps_the_old_install() {
    s_build
    # shellcheck disable=SC2329 # called by seerr.sh
    pnpm() { _t_record "pnpm $*"; [[ "${!#}" != build ]]; }
    t_build_fails_and_keeps_the_old_install "Failed to build Seerr"
}

test_build_that_cannot_record_its_version_is_a_failed_build() {
    s_build
    local before how
    before="$(t_tree "$HOME/seerr")"
    # jq fails or succeeds, having written nothing, part of the file, or something that is not JSON
    for how in '1/' '0/' '1/{"commitTag":' '0/{"commitTag":'; do
        JQ_STATUS="${how%%/*}" JQ_TEXT="${how#*/}"
        # shellcheck disable=SC2329 # called by seerr.sh
        jq() {
            if [[ "${1:-}" == "-n" ]]; then
                printf '%s' "$JQ_TEXT"
                return "$JQ_STATUS"
            fi
            command jq "$@"
        }
        # the old install is put back between the attempts
        if [[ -e "$HOME/seerr.previous" ]]; then
            rm -rf "$HOME/seerr"
            mv "$HOME/seerr.previous" "$HOME/seerr"
            _release_fetch > /dev/null
        fi
        out="$( (_seerr_build) 2>&1 )"; t_eq 1 "$?" "jq $how"
        t_contains "$out" "Could not record"
        t_old_install_kept "$before"
    done
}

test_build_keeps_the_previous_install_and_leaves_services_alone() {
    s_release '{"engines":{"node":"^22.19.0"},"packageManager":"pnpm@10.24.0"}'
    fx_ours standalone
    SEERR_NODE_BIN="$HOME/.fake/bin/node"
    _release_fetch > /dev/null
    _seerr_build > /dev/null; t_eq 0 "$?"
    t_file "$HOME/seerr/new-release"
    t_eq "v3.5.2" "$(command jq -r .commitTag < "$HOME/seerr/committag.json" | tr -d '\r')"
    t_file "$HOME/seerr.previous/dist/index.js"
    t_called '^pnpm --dir .*/seerr install --frozen-lockfile'
    t_called '^pnpm --dir .*/seerr build'
    t_not_called '^systemctl'
}

test_sqlite_is_rebuilt_only_when_it_does_not_load() {
    fx_ours standalone; SEERR_NODE_BIN="$HOME/node"; printf '#!/bin/sh\nexit 0\n' > "$HOME/node"; chmod +x "$HOME/node"
    _sqlite_ensure; t_eq 0 "$?"; t_not_called 'rebuild sqlite3'
    printf '#!/bin/sh\n[ -f "%s/.fake/sqlite-built" ]\n' "$HOME" > "$HOME/node"
    # shellcheck disable=SC2329 # called by seerr.sh
    pnpm() { echo "pnpm $*" >> "$HOME/.fake/calls"; [[ "$*" == *"rebuild sqlite3"* ]] && touch "$HOME/.fake/sqlite-built"; return 0; }
    _sqlite_ensure; t_eq 0 "$?"; t_called 'rebuild sqlite3'
}

test_sqlite_still_failing_reports_failure() {
    fx_ours standalone; SEERR_NODE_BIN="$HOME/node"; printf '#!/bin/sh\nexit 1\n' > "$HOME/node"; chmod +x "$HOME/node"
    _sqlite_ensure; t_eq 1 "$?"
}

test_service_runs_the_node_chosen_for_the_release() {
    fx_ours standalone; fake_http /api/v1/status 200 '{}'
    SEERR_NODE_BIN=/opt/node-new/bin/node
    _service 12345 10.0.0.5 > /dev/null; t_eq 0 "$?"
    t_contains "$(cat "$HOME/.config/systemd/user/seerr.service")" "ExecStart=/opt/node-new/bin/node dist/index.js"
}

test_chk_node_compares_the_service_node_with_the_release() {
    fx_ours standalone; _detect
    # shellcheck disable=SC2034 # read by seerr.sh
    CHK_MODE=0
    _chk_reset; _chk_node; t_eq "pass" "$(_chk_state node)"
    printf '#!/bin/sh\necho v26.15.1\n' > "$HOME/.fake/bin/node"
    _chk_reset; _chk_node; t_eq "problem" "$(_chk_state node)"; t_eq 'run "Reinstall / Update"' "${CHK_FIX[0]}"
}
