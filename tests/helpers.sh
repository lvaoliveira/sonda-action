# Shared by the test scripts. Sourced.
#
# Each test runs one of the action's scripts as GitHub would: inputs as
# INPUT_* variables, GITHUB_OUTPUT and GITHUB_STEP_SUMMARY as files, the
# output captured. Assertions read the captured output, the outputs file
# and the summary.
set -u
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck disable=SC2034  # used by the test scripts that source this
scripts="$root/scripts"
# shellcheck disable=SC2034  # used by the test scripts that source this
fixtures="$root/tests/fixtures"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/sonda-action-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

fails=0 passes=0
pass() { passes=$((passes + 1)); echo "ok: $1"; }
fail() { # NAME
  fails=$((fails + 1))
  echo "FAILED: $1" >&2
  echo "  --- output ---" >&2
  sed 's/^/  /' "$OUT" >&2
  echo "  --- outputs ---" >&2
  sed 's/^/  /' "$GITHUB_OUTPUT" >&2
}
# An assertion that names the test: `check "name" cond && cond...` is
# `if ...; then pass; else fail; fi` in one line.
check() { # NAME COMMAND...
  local name=$1
  shift
  if "$@"; then pass "$name"; else fail "$name"; fi
}
all() { # COMMAND...  -- every command (separated by --) succeeds
  local cmd=()
  while [ $# -gt 0 ]; do
    if [ "$1" = -- ]; then "${cmd[@]}" || return 1; cmd=(); else cmd+=("$1"); fi
    shift
  done
  [ ${#cmd[@]} -eq 0 ] || "${cmd[@]}"
}

# Runs SCRIPT with the given VAR=VALUE settings, in a fresh environment
# (no GitHub variables from the machine running the tests) and in $RUN_IN
# when set (the workspace), capturing its output in $OUT and its status in
# $STATUS.
RUN_IN=''
run_script() { # SCRIPT [VAR=VALUE...]
  local script=$1
  shift
  OUT="$tmp/out.$RANDOM"
  export GITHUB_OUTPUT="$tmp/github_output.$RANDOM" GITHUB_STEP_SUMMARY="$tmp/summary.$RANDOM" GITHUB_PATH="$tmp/github_path.$RANDOM"
  : > "$GITHUB_OUTPUT"; : > "$GITHUB_STEP_SUMMARY"; : > "$GITHUB_PATH"
  STATUS=0
  (
    cd "${RUN_IN:-.}" && exec env -i PATH="$PATH" HOME="$tmp" TMPDIR="$tmp" \
      GITHUB_OUTPUT="$GITHUB_OUTPUT" GITHUB_STEP_SUMMARY="$GITHUB_STEP_SUMMARY" GITHUB_PATH="$GITHUB_PATH" \
      RUNNER_TEMP="$tmp/runner_temp" "$@" bash "$script"
  ) > "$OUT" 2>&1 || STATUS=$?
}
has() { grep -q -F -e "$1" "$OUT"; }           # TEXT in the output
lacks() { ! grep -q -F -e "$1" "$OUT"; }
status_is() { [ "$STATUS" -eq "$1" ]; }
# The value of a step output, from GITHUB_OUTPUT's heredoc form.
get_output() { # NAME
  awk -v n="$1" 'index($0, n "<<") == 1 { d = substr($0, length(n) + 3); getline v; getline e; if (e == d) print v; exit }' "$GITHUB_OUTPUT"
}
output_is() { [ "$(get_output "$1")" = "$2" ]; }
summary_has() { grep -q -F -e "$1" "$GITHUB_STEP_SUMMARY"; }

# A file:// URL for DIR, as this machine's curl reads it: on Windows, Git
# Bash's /tmp/x is C:/Users/.../Temp/x to the native curl.exe.
file_url() { # DIR
  if command -v cygpath > /dev/null 2>&1; then
    printf 'file:///%s\n' "$(cygpath -m "$1")"
  else
    printf 'file://%s\n' "$1"
  fi
}

# PATH as the action reports it in its outputs: native on Windows.
native() { # PATH
  if command -v cygpath > /dev/null 2>&1; then cygpath -w "$1"; else printf '%s\n' "$1"; fi
}

finish() {
  echo
  if [ "$fails" -eq 0 ]; then
    echo "$(basename "$0"): $passes passed"
  else
    echo "$(basename "$0"): $fails FAILED, $passes passed" >&2
    exit 1
  fi
}
