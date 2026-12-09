#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../lib/config.sh"
source "$(dirname "$0")/../lib/harness.sh"

# v0.18.11 (#48): an explicit update/--check must ask the remote even when the
# startup cache is fresh. A fresh cache naming an old tag used to be reported
# as "latest" without a single request.
test_check_ignores_fresh_startup_cache() {
  setup_home; trap teardown_home EXIT
  unset PAR_NO_UPDATE_CHECK
  mkdir -p "$HOME/.par"
  printf '{"last_checked": %s.0, "latest_tag": "v9.9.9", "etag": null}\n' \
    "$(date +%s)" > "$HOME/.par/.latest-cache.json"
  local out rc=0
  out="$(PAR_MIRROR=127.0.0.1:9 "$PAR_BIN" update --check 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || fail "check should fail when the remote is unreachable, got exit 0"
  printf '%s\n' "$out" | assert_not_contains 'v9\.9\.9'
}

# The documented offline mode still reads the cache: PAR_NO_UPDATE_CHECK=1 is
# the only way to ask for cache-only behaviour.
test_offline_check_reads_cache() {
  setup_home; trap teardown_home EXIT
  mkdir -p "$HOME/.par"
  printf '{"last_checked": %s.0, "latest_tag": "v0.0.1", "etag": null}\n' \
    "$(date +%s)" > "$HOME/.par/.latest-cache.json"
  PAR_NO_UPDATE_CHECK=1 "$PAR_BIN" update --check 2>&1 | assert_contains 'v0\.0\.1'
}

test_case "check ignores a fresh startup cache" test_check_ignores_fresh_startup_cache
test_case "offline check still reads the cache" test_offline_check_reads_cache
run_tests "$@"
