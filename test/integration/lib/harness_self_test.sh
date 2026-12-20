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

# Fixture: prints a FAIL detail line and returns 1. The runner must preserve
# the detail and keep executing later cases instead of aborting on set -e.
t_failure_detail_case() {
  echo "FAIL: detail" >&2
  return 1
}

t_after_failure_detail_case() {
  : # later case must still run
}

test_case "helper returning 1 fails the case" t_helper_failure_is_a_failure
test_case "clean case passes" t_clean_case
test_case "failure detail fixture" t_failure_detail_case
test_case "case after failure detail" t_after_failure_detail_case

set +e
# Run the runner under `set -e` like a real test file does; otherwise a
# failing assignment inside run_tests would not exercise the abort bug.
out="$( ( set -e; run_tests ) 2>&1 )"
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
printf '%s\n' "$out" | grep -q '^Results: 2 passed, 2 failed, 4 total$' \
  || check_failed
printf '%s\n' "$out" | grep -q '^  failure detail fixture *FAIL$' \
  || check_failed
printf '%s\n' "$out" | grep -q '^    FAIL: detail$' \
  || check_failed
printf '%s\n' "$out" | grep -q '^  case after failure detail *PASS$' \
  || check_failed

echo "harness runner fails a case whose helper returns 1 and preserves failure detail"
