#!/usr/bin/env bash
# Runs sonda on the project and reads the result from its JSON report.
#
# sonda writes one format per run. The JSON report is the source for every
# output and the summary (the gate with its conditions, the measures, the
# issues, how new code was chosen); SARIF is a second run with the same
# arguments and the same --cache directory, which reuses every file's
# analysis, so it costs a fraction of a second. Both runs take --no-gate:
# here the exit status tells a scan that ran from one that didn't (0 or
# 2), and `gate.passed` in the report says what the gate decided. The
# verdict step turns that into the workflow's status, after the SARIF is
# uploaded, so a failed gate never stops the upload.
#
# Inputs (environment):
#   SONDA, SONDA_VERSION   from the install step
#   INPUT_PATH             directory to analyze, relative to the workspace
#   INPUT_CONFIG           sonda.toml to use, or empty
#   INPUT_ARGS             more `sonda scan` arguments, shell-quoted
#   INPUT_SARIF            true | false
# Outputs: report-file, sarif-file, sarif-category, quality-gate-status,
# issues-total, issues-new, files-analyzed, analysis-duration, new-code.
set -euo pipefail
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

# INPUT_ARGS, as a shell would split it, with quotes and backslashes, but
# never run: xargs only splits, and printf hands each word back whole. A
# word that is a flag the action itself sets is refused, so there is one
# way to set each thing.
split_args() { # STRING -> $args
  args=()
  [ -n "$1" ] || return 0
  if ! printf '%s' "$1" | xargs -r -n 1 printf '%s\0' > "$work/args" 2> "$work/args.err"; then
    die "input 'args' couldn't be split into arguments ($(cat "$work/args.err")): check its quotes"
  fi
  local tok
  while IFS= read -r -d '' tok; do
    [ -n "$tok" ] || continue
    case $tok in
      -f | --format | --format=* | -o | --output | --output=*)
        die "input 'args' has '$tok', but the action chooses the report's format and file itself; the 'sarif' input turns the SARIF report on or off" ;;
      -c | --config | --config=*)
        die "input 'args' has '$tok': give the config file with the 'config' input instead" ;;
      --cache | --cache=*)
        die "input 'args' has '$tok', but the action manages the cache itself (a fresh one per scan)" ;;
      --write-baseline | --write-baseline=*)
        die "input 'args' has '$tok': writing a baseline exits 0 whatever the gate says, which hides a gate failure; run it outside the action" ;;
    esac
    args+=("$tok")
  done < "$work/args"
}

# Where the scanned directory sits in the workspace: SARIF locations are
# relative to the scanned directory, code scanning wants them relative to
# the repository.
relative_to_workspace() { # PATH -> prints the relative path, or nothing for the root
  local ws target
  ws=$(cd "$(unix_path "${GITHUB_WORKSPACE:-.}")" && pwd -P)
  target=$(cd "$1" && pwd -P)
  case $target in
    "$ws") ;;
    "$ws"/*) printf '%s\n' "${target#"$ws"/}" ;;
    *) warn "'$1' is outside the workspace ($ws): SARIF locations stay relative to it, so code scanning may not match them to files" ;;
  esac
}

# (The ${a[@]+"${a[@]}"} form is an empty array under `set -u` in bash 3.2,
# where "${a[@]}" alone is "unbound variable".)
run_sonda() { # FORMAT OUT
  local status=0
  "$SONDA" scan "$path" --no-gate --format "$1" --output "$(native_path "$2")" \
    --cache="$(native_path "$work/cache")" ${config_args[@]+"${config_args[@]}"} ${args[@]+"${args[@]}"} || status=$?
  return $status
}

# The report's numbers, as integers; the measures are floats in JSON.
measure() { # NAME
  jq -r --arg m "$1" '.measures[$m] | if . == null then "n/a" else floor end' "$report"
}

# The gate's conditions, one per line, as the text report shows them.
gate_lines() {
  jq -r "$jq_num"'.gate.conditions[] |
    (if .status == "ok" then "✓" elif .status == "error" then "✗" else "–" end)
    + " fails if " + .metric + " " + (if .op == "gt" then ">" else "<" end) + " " + (.threshold | num)
    + " (actual: " + (.actual | num)
    + (if .reason then (if .status == "ignored" then ", ignored: " else ", " end) + .reason else "" end) + ")"' "$report"
}

# New issues, one per line, most severe first; LIMIT lines at most.
new_issue_lines() { # LIMIT
  jq -r --argjson limit "$1" '
    def rank: {blocker: 0, critical: 1, major: 2, minor: 3, info: 4}[.severity] // 5;
    [.issues[] | select(.is_new)] | sort_by(rank, .path, .line) | .[:$limit][] |
    "\(.path):\(.line):\(.column)  \(.severity | ascii_upcase)  \(.category)  \(.rule)  \(.message)"' "$report" | sanitize
}

# A GitHub Actions pull request or push whose new code fell through to the
# default branch or to uncommitted changes (ADR-0010's last two steps):
# the base commit wasn't in the clone, which a shallow checkout causes,
# and the gate judged something else, most often nothing. A reference
# given with --new-code (`given`, or `none` for the whole project) is a
# choice, not a fall-through, and isn't warned about.
check_new_code_basis() { # BASIS
  local event=${GITHUB_EVENT_NAME:-}
  case "$event:$1" in
    pull_request:default_branch | pull_request:uncommitted | push:default_branch | push:uncommitted)
      warn "New code is '$new_code' rather than this $event's changes: the base commit isn't in the checkout. Use actions/checkout with 'fetch-depth: 0' so the gate judges what changed."
      ;;
  esac
}

main() {
  [ -n "${SONDA:-}" ] || die "SONDA isn't set: the install step didn't run"
  command -v jq > /dev/null 2>&1 || die "this runner has no jq, which the action needs to read sonda's report"
  SONDA=$(unix_path "$SONDA")
  path=${INPUT_PATH:-.}
  [ -n "$path" ] || path=.
  [ -d "$path" ] || die "input 'path' is '$path', which isn't a directory in the workspace ($(pwd))"

  local root
  root=$(work_root)
  mkdir -p "$root/sonda-action"
  work=$(mktemp -d "$root/sonda-action/scan.XXXXXX")
  mkdir -p "$work/cache"
  report="$work/report.json"
  sarif="$work/sonda.sarif"

  config_args=()
  if [ -n "${INPUT_CONFIG:-}" ]; then
    [ -f "$INPUT_CONFIG" ] || die "input 'config' is '$INPUT_CONFIG', which isn't a file in the workspace ($(pwd))"
    config_args=(--config "$(native_path "$INPUT_CONFIG")")
  fi
  split_args "${INPUT_ARGS:-}"
  is_true sarif "${INPUT_SARIF:-true}" && want_sarif=true || want_sarif=false

  local started ended status=0
  echo "::group::sonda scan $path"
  started=$(now_ms)
  run_sonda json "$report" || status=$?
  if [ "$status" -ne 0 ]; then
    echo "::endgroup::"
    die "sonda scan failed (exit status $status); its message is above" "$status"
  fi
  jq -e '.report_version == 1 and (.gate.passed | type) == "boolean"' "$report" > /dev/null 2>&1 ||
    die "sonda wrote a report the action can't read (not report_version 1 JSON with a gate): $report"

  if [ "$want_sarif" = true ]; then
    run_sonda sarif "$sarif" || status=$?
    [ "$status" -eq 0 ] || die "sonda's SARIF run failed (exit status $status); its message is above" "$status"
    [ -s "$sarif" ] || die "sonda didn't write the SARIF report at $sarif"
    jq -e '.version == "2.1.0" and (.runs | length) > 0' "$sarif" > /dev/null 2>&1 ||
      die "the SARIF report isn't SARIF 2.1.0 with a run: $sarif"
  fi
  ended=$(now_ms)
  echo "::endgroup::"

  local rel category=sonda
  rel=$(relative_to_workspace "$path")
  if [ -n "$rel" ]; then
    category="sonda:$rel"
    if [ "$want_sarif" = true ]; then
      # Locations get the scanned directory in front, so code scanning
      # finds the files from the repository's root.
      jq --arg p "$rel" 'walk(
        if type == "object" and (.artifactLocation | type) == "object"
           and .artifactLocation.uriBaseId == "%SRCROOT%" and (.artifactLocation.uri | type) == "string"
        then .artifactLocation.uri = $p + "/" + .artifactLocation.uri else . end)' "$sarif" > "$sarif.tmp"
      mv -f "$sarif.tmp" "$sarif"
    fi
  fi

  local passed gate_status new_code basis files issues new_issues duration
  passed=$(jq -r '.gate.passed' "$report")
  if [ "$passed" = true ]; then gate_status=passed; else gate_status=failed; fi
  new_code=$(jq -r '.new_code_description' "$report" | sanitize)
  basis=$(jq -r '.new_code_basis' "$report")
  files=$(measure files)
  issues=$(measure issues)
  new_issues=$(measure new_issues)
  duration=$(printf '%d.%d' $(((ended - started) / 1000)) $(((ended - started) % 1000 / 100)))

  # The log: the numbers people look for first, then the gate as sonda
  # states it, then the new issues. Repository content (paths) is printed
  # between stop-commands markers, so none of it can be a workflow command.
  local token
  token=$(od -An -N 16 -tx1 /dev/urandom | tr -d ' \n')
  echo "::stop-commands::$token"
  echo
  echo "sonda $SONDA_VERSION"
  echo "  New code        $new_code"
  echo "  Files analyzed  $files"
  echo "  Issues          $issues ($new_issues new): bugs $(measure bugs), vulnerabilities $(measure vulnerabilities), code smells $(measure code_smells)"
  echo "  Quality gate    $(echo "$gate_status" | tr '[:lower:]' '[:upper:]')"
  gate_lines | sed 's/^/    /'
  if [ "$want_sarif" = true ]; then
    echo "  SARIF report    $(jq '.runs[0].results | length' "$sarif") results, $(native_path "$sarif")"
  fi
  echo "  Duration        ${duration}s"
  if [ "$new_issues" != 0 ] && [ "$new_issues" != n/a ]; then
    echo
    echo "New issues (up to 50, most severe first):"
    new_issue_lines 50 | sed 's/^/  /'
  fi
  echo
  echo "::$token::"

  check_new_code_basis "$basis"
  jq -r '.warnings[]' "$report" | sanitize | while IFS= read -r line; do
    [ -n "$line" ] && warn "sonda: $line"
  done

  output report-file "$(native_path "$report")"
  if [ "$want_sarif" = true ]; then output sarif-file "$(native_path "$sarif")"; else output sarif-file ""; fi
  output sarif-category "$category"
  output quality-gate-status "$gate_status"
  output issues-total "$issues"
  output issues-new "$new_issues"
  output files-analyzed "$files"
  output analysis-duration "$duration"
  output new-code "$new_code"
}

main "$@"
