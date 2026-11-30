#!/usr/bin/env bash
# Runs every test that needs no network: tests/*.test.sh, except live.test.sh.
# `tests/run.sh --live` runs that one too (it downloads real releases).
set -u
cd "$(dirname "$0")" || exit 1
failed=0
for t in install.test.sh scan.test.sh verdict.test.sh; do
  echo "== $t"
  bash "$t" || failed=1
  echo
done
if [ "${1:-}" = --live ]; then
  echo "== live.test.sh"
  bash live.test.sh || failed=1
fi
exit "$failed"
