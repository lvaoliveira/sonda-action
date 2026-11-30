#!/usr/bin/env bash
# The real thing, with the network: installs sonda 0.4.0 and the latest
# release from GitHub (checksums and, where gh is signed in, attestations),
# then scans the fixture project with it, through the same scripts the
# action runs. Needs a platform with a release binary.
# shellcheck source=tests/helpers.sh
. "$(dirname "$0")/helpers.sh"
mkdir -p "$tmp/runner_temp"

run_script "$scripts/install.sh" INPUT_VERSION=0.4.0 INPUT_VERIFY_ATTESTATION=true GH_TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-$(gh auth token 2> /dev/null || true)}}"
check "installs the real sonda 0.4.0 from GitHub, checksum and attestation verified" all \
  status_is 0 -- output_is version 0.4.0 -- has "checksum OK" -- has "attestation OK" -- test -x "$(get_output sonda)"
sonda=$(get_output sonda)

run_script "$scripts/install.sh" INPUT_VERSION=latest INPUT_VERIFY_ATTESTATION=false
check "resolves and installs the latest release" all status_is 0 -- has "latest release:" -- test -n "$(get_output version)"
latest=$(get_output version)
echo "   (latest is $latest)"

# The fixture, as a git repository with the findings committed: in a
# checkout of this repository the files aren't new code, so the gate
# passes; --new-code none makes the whole project new, so it fails.
# core.autocrlf is off: Git for Windows turns it on, the checkout's files
# then have CRLF on disk while the blobs have LF, and sonda, which reads
# the blobs, sees every line as changed (docs/UPSTREAM.md).
ws="$tmp/ws"
rm -rf "$ws" && mkdir -p "$ws" && cp -R "$fixtures/project/." "$ws/"
(cd "$ws" && git init -q && git config core.autocrlf false && git -c user.email=t@t -c user.name=t add -A && git -c user.email=t@t -c user.name=t commit -qm fixture)
live_scan() { RUN_IN="$ws" run_script "$scripts/scan.sh" SONDA="$sonda" SONDA_VERSION=0.4.0 GITHUB_WORKSPACE="$ws" "$@"; }

live_scan
check "scans the fixture: findings, a passing gate on no new code, SARIF with as many results as issues" all \
  status_is 0 -- output_is quality-gate-status passed -- output_is files-analyzed 2 \
  -- test "$(get_output issues-total)" -gt 3 -- output_is issues-new 0 \
  -- test "$(jq '.runs[0].results | length' "$(get_output sarif-file)")" = "$(get_output issues-total)" \
  -- test "$(jq -r '.runs[0].tool.driver.version' "$(get_output sarif-file)")" = 0.4.0
live_scan INPUT_ARGS="--new-code none"
check "--new-code none: the whole project is new and the gate fails on the vulnerabilities" all \
  status_is 0 -- output_is quality-gate-status failed -- has "✗ fails if new_vulnerabilities > 0" -- has "js/sql-injection" \
  -- test "$(get_output issues-new)" = "$(get_output issues-total)"
report=$(get_output report-file)
run_script "$scripts/verdict.sh" REPORT_FILE="$report" SONDA_VERSION=0.4.0 DURATION="$(get_output analysis-duration)" NEW_CODE="$(get_output new-code)" UPLOAD_OUTCOME= INPUT_UPLOAD_SARIF=false
check "the verdict on the real report fails the gate and writes the summary" all \
  status_is 1 -- has "Quality gate FAILED" -- summary_has "js/sql-injection"

live_scan INPUT_PATH="sub dir" INPUT_ARGS="--new-code none"
check "a subdirectory with a space: scanned, SARIF locations from the repository's root" all \
  status_is 0 -- output_is files-analyzed 1 -- output_is sarif-category "sonda:sub dir" \
  -- test "$(jq -r '.runs[0].results[0].locations[0].physicalLocation.artifactLocation.uri' "$(get_output sarif-file)")" = "sub dir/index.js"

printf 'nonsense = 1\n' > "$ws/bad.toml"
live_scan INPUT_CONFIG=bad.toml
check "an invalid sonda.toml is sonda's error, status 2" all status_is 2 -- has "exit status 2" -- has "unknown field"

finish
