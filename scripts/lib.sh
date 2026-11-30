# Shared by the action's scripts. Sourced, not run.
#
# Written for bash 3.2 (macOS's /bin/bash) as well as 5: no mapfile, no
# associative arrays, no ${var,,}. Works under Git Bash on Windows, where
# paths handed to Windows programs (sonda.exe, the SARIF upload action)
# go through native_path.

# A line in the step's log, prefixed so it's told apart from sonda's own.
say() { printf 'sonda-action: %s\n' "$*"; }

# Workflow commands: GitHub shows these on the run's summary and, for a
# pull request, on the Checks tab.
notice() { printf '::notice::%s\n' "$*"; }
warn() { printf '::warning::%s\n' "$*"; }

# Fails the step with a message GitHub shows as an error annotation.
# Exit status 2 by default: sonda's own code for "an error, not a gate
# result" (docs/usage.md's exit codes), so the two stay distinguishable.
die() { # MESSAGE [STATUS]
  printf '::error::%s\n' "$1"
  exit "${2:-2}"
}

# A step output, in the heredoc form, which takes any value without
# quoting rules. Without GITHUB_OUTPUT (a local run), it's printed.
output() { # NAME VALUE
  local delim="sonda_$$_${RANDOM}_${RANDOM}"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s<<%s\n%s\n%s\n' "$1" "$delim" "$2" "$delim" >> "$GITHUB_OUTPUT"
  else
    printf 'output %s=%s\n' "$1" "$2"
  fi
}

# Boolean inputs are the strings `true` and `false`; anything else is a
# typo, and a typo in `quality-gate` must not pass silently.
is_true() { # NAME VALUE
  case $2 in
    true | True | TRUE) return 0 ;;
    false | False | FALSE) return 1 ;;
    *) die "input '$1' must be 'true' or 'false', not '$2'" ;;
  esac
}

# A path as the host's programs want it: on Windows, Git Bash's /d/a/x
# becomes D:\a\x for sonda.exe and the upload action; elsewhere unchanged.
native_path() { # PATH
  if command -v cygpath > /dev/null 2>&1; then cygpath -w "$1"; else printf '%s\n' "$1"; fi
}

# The reverse: a path the runner gives (RUNNER_TEMP is D:\a\_temp on
# Windows) as bash can cd into and test.
unix_path() { # PATH
  if command -v cygpath > /dev/null 2>&1; then cygpath -u "$1"; else printf '%s\n' "$1"; fi
}

# Milliseconds since the epoch. macOS's date has no %N and prints it as
# a literal N; then whole seconds have to do.
now_ms() {
  local n
  n=$(date +%s%N 2> /dev/null || true)
  case $n in
    '' | *[!0-9]*) echo $(($(date +%s) * 1000)) ;;
    *) echo $((n / 1000000)) ;;
  esac
}

# For jq programs: a report number as people read it. jq 1.7 and later
# keep a literal's own form (80.0, 2.0), so numbers go through arithmetic
# first; null is "no data".
# shellcheck disable=SC2034  # used by the scripts that source this
jq_num='def num: if . == null then "no data" elif (. + 0) == floor then (floor | tostring) else ((. * 100 | round) / 100 | tostring) end;'

# Repository content (paths, messages) reaches the log and the summary:
# control characters go, so a file name can't move the cursor or end a
# line, and with it start a workflow command.
sanitize() { tr -d '\000-\010\013-\037\177'; }

# The directory the action may write to: the runner's temp, or one of our
# own in a local run.
work_root() {
  if [ -n "${RUNNER_TEMP:-}" ]; then
    unix_path "$RUNNER_TEMP"
  else
    mktemp -d "${TMPDIR:-/tmp}/sonda-action.XXXXXX"
  fi
}
