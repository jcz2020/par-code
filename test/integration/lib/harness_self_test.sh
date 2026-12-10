#!/usr/bin/env bash
# Regression test for #58: a helper that reports failure with `return 1`
# (tmux_wait_for) must fail the case and the runner, even though the old
# `if ( "$func" )` idiom suppressed errexit inside test functions.
#
# This file deliberately exercises the runner itself instead of a product path.
set -euo pipefail
source "$(dirname "$0")/config.sh"
source "$(dirname "$0")/harness.sh"

helper_returns_one() { return 1; }

t_helper_failure_is_a_failure() {
  helper_returns_one
  echo "this line used to turn the case into a PASS"
}

t_clean_case() {
  : # success path must still pass
}

test_case "helper returning 1 fails the case" t_helper_failure_is_a_failure
test_case "clean case passes" t_clean_case

set +e
out="$(run_tests 2>&1)"
rc=$?
set -e

check_failed() {
  echo "FAIL: runner exit code was $rc (expected non-zero)" >&2
  printf '%s\n' "$out" >&2
  exit 1
}

[ "$rc" -ne 0 ] || check_failed
printf '%s\n' "$out" | grep -q '^  helper returning 1 fails the case *FAIL$' \
  || check_failed
printf '%s\n' "$out" | grep -q '^  clean case passes *PASS$' \
  || check_failed
printf '%s\n' "$out" | grep -q '^Results: 1 passed, 1 failed, 2 total$' \
  || check_failed

echo "harness runner fails a case whose helper returns 1"
