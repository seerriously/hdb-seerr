#!/bin/bash
# Runs every test_* function of every tests/test_*.sh, each in its own subshell and sandbox.
# Usage: tests/run.sh [name-filter]
set -uo pipefail

T_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 1
export T_ROOT

# shellcheck source=tests/lib.sh
source "$T_ROOT/tests/lib.sh"

filter="${1:-}"
passed=0
failed=0
skipped=0
# Everything a run makes lies in one folder of its own, which goes with the run: the marker below,
# and the sandbox of each test, which holds that test's temporary files (t_sandbox)
run_tmp="$(mktemp -d)" || exit 1
trap 'rm -rf "$run_tmp"' EXIT
export TMPDIR="$run_tmp"
# Written by a test that reaches its end: an early "exit 0" must not count as a pass
done_marker="$run_tmp/done"

for file in "$T_ROOT"/tests/test_*.sh; do
    name="${file##*/}"
    # shellcheck source=/dev/null
    # A file that ends the run as it is loaded ("exit 0" outside a function) would leave no test to
    # run and no failure: the list is whole only when the line after it was reached
    if ! tests="$(source "$file" && compgen -A function test_ && printf 'listed\n')" || [[ "$tests" != *$'\n'listed ]]; then
        printf 'FAIL %s\n  cannot be loaded, has no test_ function, or ends the run as it is loaded\n' "$name"
        failed=$((failed + 1))
        continue
    fi
    tests="${tests%listed}"
    for test in $tests; do
        if [[ "$name::$test" != *"$filter"* ]]; then
            continue
        fi
        : > "$done_marker"
        output="$(
            exec 2>&1 < /dev/null
            # shellcheck source=/dev/null
            source "$file"
            t_sandbox
            "$test"
            rc=$?
            # Left by command_not_found_handle, even when the test carried on
            if [[ -s "$T_TMP/not_found" ]]; then
                cat "$T_TMP/not_found"
                exit 1
            fi
            [[ $rc -eq 0 ]] && printf 'done' > "$done_marker"
        )"
        rc=$?
        if [[ $rc -eq 0 && -s "$done_marker" ]]; then
            printf 'ok %s::%s\n' "$name" "$test"
            passed=$((passed + 1))
            skips=0
            while IFS= read -r line; do
                if [[ "$line" == skip:* ]]; then
                    printf '%s::%s: %s\n' "$name" "$test" "$line"
                    skips=1
                fi
            done <<< "$output"
            skipped=$((skipped + skips))
        else
            printf 'FAIL %s::%s\n' "$name" "$test"
            if [[ -n "$output" ]]; then
                printf '%s\n' "$output" | sed 's/^/    /'
            fi
            printf '    (exit %d)\n' "$rc"
            failed=$((failed + 1))
        fi
    done
done

summary="$passed passed, $failed failed"
((skipped == 0)) || summary+=", $skipped skipped"
printf '%s\n' "$summary"
if ((passed + failed == 0)); then
    printf 'No test matched [%s]\n' "$filter"
    exit 1
fi
((failed == 0))
