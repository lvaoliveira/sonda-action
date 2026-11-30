#!/usr/bin/env bash
# scripts/verdict.sh: the job summary and the workflow's status.
# shellcheck source=tests/helpers.sh
. "$(dirname "$0")/helpers.sh"
script="$scripts/verdict.sh"

verdict() { # REPORT [VAR=VALUE...]
  local report=$1
  shift
  run_script "$script" REPORT_FILE="$fixtures/$report" SARIF_FILE="$tmp/sonda.sarif" SONDA_VERSION=0.4.0 DURATION=4.2 \
    NEW_CODE="changes since the merge base with origin/main" "$@"
}

verdict report-pass.json UPLOAD_OUTCOME=success
check "a passed gate with an upload: status 0, summary, sarif-upload=uploaded" all \
  status_is 0 -- output_is sarif-upload uploaded -- lacks "::error" -- lacks "::warning" \
  -- summary_has "## sonda 0.4.0 · quality gate ✅ passed" -- summary_has "| Files analyzed | 1 |" -- summary_has "| Issues | 3 total, 0 new |" \
  -- summary_has "| Duration | 4.2s |" -- summary_has "uploaded to GitHub code scanning" -- summary_has "| ✅ | fails if new_bugs > 0 | 0 |" \
  -- summary_has "| ➖ | fails if new_coverage < 80 | no data (ignored: fewer than 20 new lines) |"

verdict report-fail.json UPLOAD_OUTCOME=success
check "a failed gate, enforced: status 1 with the failing conditions" all \
  status_is 1 -- has "::error title=sonda quality gate::Quality gate FAILED: fails if new_vulnerabilities > 0 (actual: 2)" \
  -- summary_has "❌ failed" -- summary_has "### New issues" -- summary_has "| BLOCKER vulnerability |" \
  -- summary_has 'src/dir with space/or\|ders'"'"'.js:8' -- output_is sarif-upload uploaded
verdict report-fail.json UPLOAD_OUTCOME=success INPUT_QUALITY_GATE=false
check "a failed gate, not enforced: status 0 with a warning" all \
  status_is 0 -- has "::warning::sonda's quality gate FAILED" -- has "not enforced" -- lacks "::error"
verdict report-fail.json UPLOAD_OUTCOME=success INPUT_QUALITY_GATE=yes
check "quality-gate must be true or false" all status_is 2 -- has "must be 'true' or 'false', not 'yes'"

verdict report-pass.json UPLOAD_OUTCOME=failure
check "a failed upload: status 1, with the usual causes" all \
  status_is 1 -- has "::error title=sonda SARIF upload::" -- has "security-events: write" -- has "upload-sarif: false" \
  -- output_is sarif-upload failed -- summary_has "**upload failed**"
verdict report-fail.json UPLOAD_OUTCOME=failure INPUT_QUALITY_GATE=false
check "a failed upload fails the step even when the gate isn't enforced" all status_is 1 -- output_is sarif-upload failed

verdict report-pass.json UPLOAD_OUTCOME= IS_FORK=true
check "a fork's pull request: skipped, and the summary says why" all \
  status_is 0 -- output_is sarif-upload skipped -- summary_has "pull request from a fork"
verdict report-pass.json UPLOAD_OUTCOME= INPUT_UPLOAD_SARIF=false
check "upload-sarif: false is disabled, generated but not uploaded" all \
  status_is 0 -- output_is sarif-upload disabled -- summary_has "generated, not uploaded"
verdict report-pass.json UPLOAD_OUTCOME= INPUT_SARIF=false
check "sarif: false is disabled, not generated" all status_is 0 -- output_is sarif-upload disabled -- summary_has "not generated"
verdict report-pass.json UPLOAD_OUTCOME=skipped
check "an upload step that was skipped for another reason is skipped" all status_is 0 -- output_is sarif-upload skipped

run_script "$script" REPORT_FILE="$tmp/gone.json"
check "a missing report is an error" all status_is 2 -- has "is gone"
run_script "$script"
check "without the scan step's output it stops" all status_is 1 -- has "REPORT_FILE is not set"

finish
