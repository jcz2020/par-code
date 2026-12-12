#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../lib/config.sh"
source "$(dirname "$0")/../lib/harness.sh"

test_no_update_notice() {
  setup_home; trap teardown_home EXIT
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_assert_not_contains 'is available'
  tmux_assert_not_contains "par upgrade"
  tmux_kill
}

test_banner_present() {
  setup_home; trap teardown_home EXIT
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_assert_contains 'par'
  tmux_kill
}

test_placeholder_moves_to_border() {
  setup_home; trap teardown_home EXIT
  tmux_spawn
  tmux_wait_for '›' 8
  local pane
  pane="$(tmux_capture)"
  printf '%s\n' "$pane" | grep -qE '╭─.*(Ask anything|/help)' \
    || fail "placeholder is not in the composer border"
  if printf '%s\n' "$pane" | grep -E '^[[:space:]]*›' \
       | grep -qE 'Ask anything|/help'; then
    fail "placeholder is still on the input row"
  fi
  tmux_resize 40 20
  tmux_wait_for 'Ask anything|/help' 8
  pane="$(tmux_capture)"
  printf '%s\n' "$pane" | grep -qE '╭─.*(Ask anything|/help)' \
    || fail "narrow composer lost the border hint"
  if printf '%s\n' "$pane" | grep -E '^[[:space:]]*›' \
       | grep -qE 'Ask anything|/help'; then
    fail "narrow composer put the hint back on the input row"
  fi
  tmux_kill
}

test_case "no update notice with PAR_NO_UPDATE_CHECK"  test_no_update_notice
test_case "banner present on startup"                   test_banner_present
test_case "placeholder moves to composer border"       test_placeholder_moves_to_border
run_tests "$@"
