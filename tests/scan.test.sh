#!/usr/bin/env bash
# scripts/scan.sh with a fake sonda (fixtures/fake-sonda.sh) that records
# its arguments and writes canned reports.
# shellcheck source=tests/helpers.sh
. "$(dirname "$0")/helpers.sh"
script="$scripts/scan.sh"
mkdir -p "$tmp/runner_temp"
ws="$tmp/workspace"
rm -rf "$ws" && mkdir -p "$ws/sub" "$ws/my project" && cp "$fixtures/project/src/orders.js" "$ws/sub/" && echo '[scan]' > "$ws/sonda.toml"

RUN_IN="$ws"
scan() { # [VAR=VALUE...]
  ARGV="$tmp/argv.$RANDOM"
  rm -f "$ARGV".*
  run_script "$script" SONDA="$fixtures/fake-sonda.sh" SONDA_VERSION=0.4.0 GITHUB_WORKSPACE="$ws" FAKE_SONDA_ARGV="$ARGV" "$@"
}
# The fake sonda's argument records: how many calls, and the arguments of call I.
calls() { local n=0; while [ -e "$ARGV.$((n + 1))" ]; do n=$((n + 1)); done; echo "$n"; }
argv() { tr '\0' '\n' < "$ARGV.$1"; }
argv_has() { argv "$1" | grep -q -x -F -e "$2"; }        # RECORD ARG: an argument exactly
argv_lacks() { ! argv "$1" | grep -q -F -e "$2"; }

scan
check "a passing scan: outputs from the JSON report, the SARIF from a second run" all \
  status_is 0 -- output_is quality-gate-status passed -- output_is issues-total 3 -- output_is issues-new 0 \
  -- output_is files-analyzed 1 -- output_is sarif-category sonda -- output_is new-code "changes since the merge base with origin/main" \
  -- test -s "$(get_output report-file)" -- test -s "$(get_output sarif-file)" \
  -- has "Quality gate    PASSED" -- has "✓ fails if new_bugs > 0 (actual: 0)" -- has "ignored: no advisory data" \
  -- has "SARIF report    3 results" -- lacks "New issues" -- has "::stop-commands::"
check "both runs take --no-gate and the same cache, JSON first" all \
  test "$(calls)" = 2 -- argv_has 1 scan -- argv_has 1 . -- argv_has 1 --no-gate -- argv_has 1 json -- argv_has 2 sarif \
  -- argv_has 1 --format -- test "$(argv 1 | grep -- '--cache=')" = "$(argv 2 | grep -- '--cache=')"
duration_ok() { [[ "$(get_output analysis-duration)" =~ ^[0-9]+\.[0-9]$ ]]; }
check "the duration is seconds with a decimal" duration_ok

scan FAKE_SONDA_MODE=fail
check "a failed gate is reported, not failed here (the verdict step does, after the upload)" all \
  status_is 0 -- output_is quality-gate-status failed -- output_is issues-new 2 \
  -- has "Quality gate    FAILED" -- has "✗ fails if new_vulnerabilities > 0 (actual: 2)" \
  -- has "New issues (up to 50, most severe first)" -- has "src/dir with space/or|ders\`.js:8:3  BLOCKER  vulnerability  js/sql-injection"

scan FAKE_SONDA_MODE=error
check "an analysis error fails the step with sonda's status 2 and message" all \
  status_is 2 -- has "::error::sonda scan failed (exit status 2)" -- has "invalid configuration" \
  -- test -z "$(get_output quality-gate-status)"
scan INPUT_CONFIG=sonda.toml FAKE_SONDA_MODE=error
check "an invalid configuration is sonda's error, passed through" all status_is 2 -- has "unknown field"

scan FAKE_SONDA_MODE=badjson
check "a report that isn't JSON is an error" all status_is 2 -- has "can't read"
scan FAKE_SONDA_MODE=nosarif
check "a missing SARIF report is an error" all status_is 2 -- has "didn't write the SARIF report"
scan FAKE_SONDA_MODE=warnings
check "sonda's warnings become the step's warnings" all status_is 0 -- has "::warning::sonda: src/huge.js: over the size limit"

scan INPUT_SARIF=false
check "sarif: false runs sonda once and leaves sarif-file empty" all \
  status_is 0 -- test "$(calls)" = 1 -- output_is sarif-file "" -- lacks "SARIF report"

scan INPUT_PATH="my project"
check "a path with a space is one argument" all status_is 0 -- argv_has 1 "my project" -- output_is sarif-category "sonda:my project"
scan INPUT_PATH=nowhere
check "a path that isn't a directory is an error before sonda runs" all status_is 2 -- has "isn't a directory" -- test "$(calls)" = 0

scan INPUT_PATH=sub
check "a subdirectory: SARIF locations get it in front, for code scanning; the category names it" all \
  status_is 0 -- output_is sarif-category "sonda:sub" \
  -- test "$(jq -r '[.. | objects | select(has("artifactLocation")) | .artifactLocation.uri] | unique | join(",")' "$(get_output sarif-file)")" = "sub/src/orders.js" \
  -- test "$(jq '[.. | objects | select(has("artifactLocation"))] | length' "$(get_output sarif-file)")" = 5
scan INPUT_PATH=.
check "the workspace itself leaves SARIF locations alone" \
  test "$(jq -r '.runs[0].results[0].locations[0].physicalLocation.artifactLocation.uri' "$(get_output sarif-file)")" = "src/orders.js"

scan INPUT_CONFIG=sonda.toml
check "config becomes --config FILE" all status_is 0 -- argv_has 1 --config -- argv_has 1 sonda.toml -- argv_has 2 --config
scan INPUT_CONFIG=missing.toml
check "a config that doesn't exist is an error before sonda runs" all status_is 2 -- has "isn't a file" -- test "$(calls)" = 0

# args: split as a shell would, never run by one.
scan INPUT_ARGS="--new-code origin/main --coverage 'cov report/lcov.info' --only-new"
check "args are split with shell quoting and passed as given" all \
  status_is 0 -- argv_has 1 --new-code -- argv_has 1 origin/main -- argv_has 1 "cov report/lcov.info" -- argv_has 1 --only-new -- argv_has 2 --only-new
# xargs knows quotes and backslashes, not $(...) or backticks: those stay
# text, split on their spaces like any other word.
scan INPUT_ARGS="; touch $tmp/pwned1 \$(touch $tmp/pwned2) \`touch $tmp/pwned3\` | touch $tmp/pwned4 && touch $tmp/pwned5 > $tmp/pwned6"
check "shell metacharacters in args reach sonda as text and run nothing" all \
  status_is 0 -- argv_has 1 ";" -- argv_has 1 "\$(touch" -- argv_has 1 "$tmp/pwned2)" -- argv_has 1 "\`touch" -- argv_has 1 "|" -- argv_has 1 "&&" -- argv_has 1 ">" \
  -- test ! -e "$tmp/pwned1" -- test ! -e "$tmp/pwned2" -- test ! -e "$tmp/pwned3" -- test ! -e "$tmp/pwned4" -- test ! -e "$tmp/pwned5" -- test ! -e "$tmp/pwned6"
scan INPUT_ARGS="--new-code 'unterminated"
check "args with an unbalanced quote are an error" all status_is 2 -- has "couldn't be split" -- test "$(calls)" = 0
for reserved in "-o x.json" "--output=x" "-f text" "--format sarif" "-c other.toml" "--config=x" "--cache" "--cache=/tmp/c" "--write-baseline b.json"; do
  scan INPUT_ARGS="$reserved"
  check "args refuse '$reserved', which the action sets" all status_is 2 -- has "::error::input 'args' has '${reserved%% *}'" -- test "$(calls)" = 0
done
scan INPUT_ARGS="--no-gate"
check "--no-gate in args is harmless: the gate is read from the report" all status_is 0 -- output_is quality-gate-status passed

# New code in CI: the report says what it compared with. A fall-through to
# the default branch or uncommitted changes means the base commit wasn't
# there; a reference given on purpose is fine.
scan GITHUB_EVENT_NAME=pull_request
check "a pull request whose new code is the pull request's: no warning" all status_is 0 -- lacks "::warning::"
scan GITHUB_EVENT_NAME=push FAKE_SONDA_BASIS=uncommitted
check "a push whose new code fell through to uncommitted changes warns about fetch-depth" all status_is 0 -- has "::warning::New code is" -- has "fetch-depth: 0"
scan GITHUB_EVENT_NAME=pull_request FAKE_SONDA_BASIS=default_branch
check "a pull request whose new code fell through to the default branch warns too" all status_is 0 -- has "fetch-depth: 0"
for basis in given whole_project push; do
  scan GITHUB_EVENT_NAME=push FAKE_SONDA_BASIS=$basis
  check "a push with new code '$basis' doesn't warn" all status_is 0 -- lacks "::warning::"
done
scan FAKE_SONDA_BASIS=uncommitted
check "outside GitHub's events there's nothing to warn about" all status_is 0 -- lacks "::warning::"

scan SONDA=
check "without the install step's output it stops" all status_is 2 -- has "install step didn't run"

finish
