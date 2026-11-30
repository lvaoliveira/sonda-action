#!/usr/bin/env bash
# Writes the job summary and gives the workflow its status, after the
# SARIF upload has had its turn.
#
# The status is sonda's: 1 when the quality gate failed and `quality-gate`
# is true. A gate failure with `quality-gate: false` is a warning. A SARIF
# upload that failed is an error too, with what to do about it, since it
# was asked for and didn't happen.
#
# Inputs (environment):
#   INPUT_QUALITY_GATE, INPUT_SARIF, INPUT_UPLOAD_SARIF   true | false
#   UPLOAD_OUTCOME        the upload step's outcome: success, failure,
#                         skipped, or empty when it didn't run
#   IS_FORK               true when the pull request comes from a fork
#   REPORT_FILE, SARIF_FILE, SONDA_VERSION, DURATION, NEW_CODE
# Output: sarif-upload (uploaded | failed | skipped | disabled).
set -euo pipefail
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

report=$(unix_path "${REPORT_FILE:?REPORT_FILE is not set: the scan step did not run}")
[ -f "$report" ] || die "the report $report is gone"
command -v jq > /dev/null 2>&1 || die "this runner has no jq, which the action needs to read sonda's report"

measure() { # NAME
  jq -r --arg m "$1" '.measures[$m] | if . == null then "n/a" else floor end' "$report"
}

# Markdown's table cells can't hold a pipe; everything else goes in code
# spans, where a backtick would end it.
cell() { sanitize | sed 's/|/\\|/g; s/`/'"'"'/g'; }

# How the SARIF upload went, from the inputs and the upload step's outcome.
upload_status() {
  if ! is_true sarif "${INPUT_SARIF:-true}" || ! is_true upload-sarif "${INPUT_UPLOAD_SARIF:-true}"; then
    echo disabled
  elif [ "${IS_FORK:-false}" = true ]; then
    echo skipped
  else
    case ${UPLOAD_OUTCOME:-} in
      success) echo uploaded ;;
      failure) echo failed ;;
      *) echo skipped ;;
    esac
  fi
}

upload_text() { # STATUS
  case $1 in
    uploaded) echo "uploaded to GitHub code scanning" ;;
    failed) echo "**upload failed** (see the step's log)" ;;
    skipped)
      if [ "${IS_FORK:-false}" = true ]; then
        echo "not uploaded: a pull request from a fork has no token that may write code scanning results"
      else
        echo "not uploaded"
      fi
      ;;
    disabled)
      if ! is_true sarif "${INPUT_SARIF:-true}"; then echo "not generated (\`sarif: false\`)"; else echo "generated, not uploaded (\`upload-sarif: false\`)"; fi
      ;;
  esac
}

summary() { # GATE_STATUS UPLOAD_STATUS
  local gate=$1 upload=$2 icon
  if [ "$gate" = passed ]; then icon="✅"; else icon="❌"; fi
  cat <<MD
## sonda ${SONDA_VERSION:-} · quality gate $icon ${gate}

| | |
|---|---|
| New code | $(printf '%s' "${NEW_CODE:-}" | cell) |
| Files analyzed | $(measure files) |
| Lines of code | $(measure ncloc) |
| Issues | $(measure issues) total, $(measure new_issues) new |
| Bugs | $(measure bugs) ($(measure new_bugs) new) |
| Vulnerabilities | $(measure vulnerabilities) ($(measure new_vulnerabilities) new) |
| Code smells | $(measure code_smells) ($(measure new_code_smells) new) |
| By severity | blocker $(measure blocker_issues), critical $(measure critical_issues), major $(measure major_issues) (new: $(measure new_blocker_issues), $(measure new_critical_issues), $(measure new_major_issues)) |
| Duplication | $(jq -r "$jq_num"'.measures.duplicated_lines_density | num + (if . == null then "" else "%" end)' "$report") |
| Coverage | $(jq -r "$jq_num"'.measures.coverage | num + (if . == null then "" else "%" end)' "$report") (new code: $(jq -r "$jq_num"'.measures.new_coverage | num + (if . == null then "" else "%" end)' "$report")) |
| Duration | ${DURATION:-?}s |
| SARIF | $(upload_text "$upload") |

### Quality gate conditions

| | Condition | Actual |
|---|---|---|
$(jq -r "$jq_num"'.gate.conditions[] |
  "| " + (if .status == "ok" then "✅" elif .status == "error" then "❌" else "➖" end)
  + " | fails if " + .metric + " " + (if .op == "gt" then ">" else "<" end) + " " + (.threshold | num)
  + " | " + (.actual | num)
  + (if .reason then " (" + (if .status == "ignored" then "ignored: " else "" end) + .reason + ")" else "" end) + " |"' "$report")
MD
  local new
  new=$(measure new_issues)
  if [ "$new" != 0 ] && [ "$new" != n/a ]; then
    cat <<MD

### New issues (up to 30, most severe first)

| Severity | Where | Rule | Message |
|---|---|---|---|
$(jq -r '
  def rank: {blocker: 0, critical: 1, major: 2, minor: 3, info: 4}[.severity] // 5;
  def cell: explode | map(select(. >= 32 and . != 127)) | implode | gsub("\\|"; "\\|") | gsub("`"; "\u0027");
  [.issues[] | select(.is_new)] | sort_by(rank, .path, .line) | .[:30][] |
  "| " + (.severity | ascii_upcase) + " " + .category + " | `" + (.path | cell) + ":" + (.line | tostring) + "` | `" + (.rule | cell) + "` | " + (.message | cell) + " |"' "$report")
MD
  fi
}

main() {
  local gate_status upload
  if [ "$(jq -r '.gate.passed' "$report")" = true ]; then gate_status=passed; else gate_status=failed; fi
  upload=$(upload_status)
  output sarif-upload "$upload"

  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    summary "$gate_status" "$upload" >> "$GITHUB_STEP_SUMMARY"
  fi

  local status=0
  if [ "$gate_status" = failed ]; then
    local failing
    failing=$(jq -r "$jq_num"'[.gate.conditions[] | select(.status == "error") |
      "fails if " + .metric + " " + (if .op == "gt" then ">" else "<" end) + " " + (.threshold | num) + " (actual: " + (.actual | num) + ")"] | join("; ")' "$report")
    if is_true quality-gate "${INPUT_QUALITY_GATE:-true}"; then
      printf '::error title=sonda quality gate::Quality gate FAILED: %s\n' "$failing"
      status=1
    else
      warn "sonda's quality gate FAILED ($failing); not enforced (quality-gate: false)"
    fi
  fi
  if [ "$upload" = failed ]; then
    printf '::error title=sonda SARIF upload::%s\n' "The SARIF report wasn't uploaded to code scanning (the upload step's log has GitHub's answer). Usual causes: the job lacks 'permissions: security-events: write'; or code scanning isn't available on this repository (private repositories need GitHub Advanced Security): then set 'upload-sarif: false'. The scan itself ran; its outputs are set."
    status=1
  fi
  exit "$status"
}

main "$@"
