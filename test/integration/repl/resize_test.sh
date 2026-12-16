#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../lib/config.sh"
source "$(dirname "$0")/../lib/harness.sh"

test_status_reflows_after_resize() {
  setup_home; trap teardown_home EXIT
  tmux_spawn
  tmux_wait_for '›' 8

  tmux_resize 40 12
  tmux_wait_for 'gpt-4o.*build' 5
  tmux_assert_contains 'Ask anything'

  local status
  status="$(tmux_capture | tail -n 1)"
  if printf '%s\n' "$status" | grep -qE '│[[:space:]]*$'; then
    fail "status bar kept a dangling separator after resize: $status"
  fi

  tmux_resize 100 40
  local project
  project="$(basename "$PROJECT_ROOT")"
  tmux_wait_for "$project" 5
  local branch
  branch="$(git -C "$PROJECT_ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
  if [ -n "$branch" ]; then
    tmux_assert_contains "$branch"
  fi
  tmux_kill
}

test_case "status reflows after resize" test_status_reflows_after_resize
run_tests "$@"
