#!/usr/bin/env bash
# Integration tests for the !command passthrough.
# v0.18.8: output streams while the command runs, and Esc stops only that
# child instead of the whole REPL.
set -euo pipefail
source "$(dirname "$0")/../lib/config.sh"
source "$(dirname "$0")/../lib/harness.sh"

# The echoed command line contains the printf format ("STREAM_%s"), never the
# finished marker, so "STREAM_A not on screen yet" is a real assertion.
test_shell_output_streams_before_exit() {
  setup_home; trap teardown_home EXIT
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send "!bash -c 'printf \"STREAM_%s\n\" A; sleep 2; printf \"STREAM_%s\n\" B'"
  tmux_wait_for 'STREAM_A' 6
  tmux_assert_contains 'STREAM_A'
  tmux_assert_not_contains 'STREAM_B'
  tmux_wait_for 'STREAM_B' 8
  tmux_wait_for 'exit 0' 6
  tmux_kill
}

test_shell_escape_cancels_only_the_command() {
  setup_home; trap teardown_home EXIT
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '!sleep 30'
  tmux_wait_for '\[shell\] [0-9]' 6
  tmux send-keys -t "$SESSION_ID" Escape
  tmux_wait_for 'cancelled after' 8
  tmux_assert_contains 'cancelled after'
  # The REPL itself must still be alive and able to run another command.
  tmux_send '!echo ALIVE_AFTER_CANCEL'
  tmux_wait_for 'ALIVE_AFTER_CANCEL' 6
  tmux_kill
}

test_shell_missing_command_shows_error() {
  setup_home; trap teardown_home EXIT
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '!definitely-no-such-command-for-shell-test'
  tmux_wait_for 'command not found' 8
  tmux_assert_contains 'command not found'
  tmux_kill
}

test_case "shell output streams before the command exits" test_shell_output_streams_before_exit
test_case "Esc cancels only the running command"          test_shell_escape_cancels_only_the_command
test_case "missing command error is visible"              test_shell_missing_command_shows_error
run_tests "$@"
