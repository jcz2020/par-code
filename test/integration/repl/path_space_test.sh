#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../lib/config.sh"
source "$(dirname "$0")/../lib/harness.sh"

# v0.18.11 (#54): a checkout path may contain spaces. tmux_spawn used to paste
# $PAR_BIN into a shell command unquoted, so every REPL test timed out at the
# first prompt.
test_spawn_from_path_with_space() {
  setup_home; trap teardown_home EXIT
  local spaced="$TEST_HOME/checkout with space"
  mkdir -p "$spaced"
  cp "$PAR_BIN" "$spaced/par"
  chmod +x "$spaced/par"
  PAR_BIN="$spaced/par"
  [ -x "$PAR_BIN" ] || fail "copied binary is not executable"
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_assert_contains 'Ask anything'
  tmux_kill
}

test_case "stands up a REPL from a path with a space" test_spawn_from_path_with_space
run_tests "$@"
