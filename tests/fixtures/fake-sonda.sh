#!/usr/bin/env bash
# Stands in for the sonda binary in the scan tests. It records its argv
# (NUL-separated) to $FAKE_SONDA_ARGV.N, N counting its calls from 1, and
# does what $FAKE_SONDA_MODE says:
#   pass      a report whose gate passed, SARIF with its 3 results
#   fail      a report whose gate failed (2 new issues)
#   error     exit 2 with an error message, writing nothing
#   nosarif   the JSON report, but nothing on the SARIF run
#   badjson   a file that isn't JSON
#   warnings  like pass, with a warning in the report
# $FAKE_SONDA_BASIS, when set, replaces the JSON report's new_code_basis.
# `--version` reports $FAKE_SONDA_VERSION (default 0.4.0).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
if [ "${1:-}" = --version ]; then echo "sonda ${FAKE_SONDA_VERSION:-0.4.0}"; exit 0; fi
if [ -n "${FAKE_SONDA_ARGV:-}" ]; then
  n=1
  while [ -e "$FAKE_SONDA_ARGV.$n" ]; do n=$((n + 1)); done
  printf '%s\0' "$@" > "$FAKE_SONDA_ARGV.$n"
fi
format=text out=''
while [ $# -gt 0 ]; do
  case $1 in
    --format) format=$2; shift 2 ;;
    --output) out=$2; shift 2 ;;
    *) shift ;;
  esac
done
mode=${FAKE_SONDA_MODE:-pass}
case $mode in
  error) echo "sonda: error: invalid configuration: unknown field \`nonsense\`" >&2; exit 2 ;;
esac
[ -n "$out" ] || { echo "fake sonda: no --output" >&2; exit 9; }
case "$format:$mode" in
  json:badjson) echo "this is not json" > "$out" ;;
  json:fail) cp "$here/report-fail.json" "$out" ;;
  json:warnings) jq '.warnings = ["src/huge.js: over the size limit, skipped"]' "$here/report-pass.json" > "$out" ;;
  json:*) cp "$here/report-pass.json" "$out" ;;
  sarif:nosarif) : ;;
  sarif:*) cp "$here/report.sarif" "$out" ;;
  *) echo "fake sonda: unexpected format $format" >&2; exit 9 ;;
esac
if [ "$format" = json ] && [ -n "${FAKE_SONDA_BASIS:-}" ] && [ "$mode" != badjson ]; then
  jq --arg b "$FAKE_SONDA_BASIS" '.new_code_basis = $b' "$out" > "$out.tmp" && mv "$out.tmp" "$out"
fi
echo "sonda: quality gate PASSED — report written to $out" >&2
