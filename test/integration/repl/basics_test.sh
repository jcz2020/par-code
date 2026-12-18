#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../lib/config.sh"
source "$(dirname "$0")/../lib/harness.sh"

test_startup_banner() {
  setup_home; trap teardown_home EXIT
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_assert_contains 'par'
  tmux_assert_contains 'par [0-9]+\.[0-9]+'
  tmux_kill
}

test_help_command() {
  setup_home; trap teardown_home EXIT
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '/help'
  tmux_wait_for '/quit' 5
  tmux_assert_contains '/cost'
  tmux_assert_contains '/connect'
  tmux_send '/help all'
  tmux_wait_for 'While a turn runs' 5
  tmux_key PPage
  tmux_assert_contains '/plan'
  tmux_assert_contains '/session'
  tmux_kill
}

test_help_fits_80x24() {
  setup_home; trap teardown_home EXIT
  tmux_spawn
  tmux_resize 80 24
  tmux_wait_for '›' 8
  tmux_send '/help'
  tmux_wait_for 'Ctrl-C twice' 8
  tmux_assert_contains 'help all'
  tmux_assert_contains 'Ctrl-C twice'
  tmux_kill
}

test_session_command() {
  setup_home; trap teardown_home EXIT
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '/session'
  tmux_wait_for 'Messages:' 5
  tmux_assert_contains 'Agent:'
  tmux_assert_contains 'Session:'
  tmux_assert_contains 'Turns:'
  tmux_assert_contains 'Messages:'
  tmux_kill
}

test_session_delete_tui() {
  setup_home; trap teardown_home EXIT
  write_dummy_config
  par_cli session list >/dev/null 2>&1 || true
  local db="$HOME/.par/par.db"
  local sid="b1b2c3d4-e5f6-7890-abcd-ef1234567890"
  local scope
  scope="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
  sqlite3 "$db" "INSERT OR IGNORE INTO conversations
    (session_id, messages_json, metadata_json, updated_at, turn_count, scope)
    VALUES ('$sid', '[]', '{}', 1.0, 0, '$scope')"
  tmux_spawn "--continue $sid"
  tmux_wait_for '›' 8
  tmux_send '/session delete'
  tmux_wait_for 'Delete which session' 8
  tmux_key Enter
  tmux_wait_for 'Delete saved session' 8
  tmux_key y
  tmux_wait_for '\[session\] deleted' 8
  tmux_assert_contains 'deleted the current conversation'
  local remaining
  remaining="$(sqlite3 "$db" "SELECT count(*) FROM conversations WHERE session_id='$sid'")"
  [ "$remaining" = "0" ] || fail "TUI delete left conversation row"
  tmux_kill
}

test_connect_starts_local_first() {
  setup_home; trap teardown_home EXIT
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '/connect'
  tmux_wait_for 'Local model' 8
  tmux_assert_contains 'Cloud provider'
  tmux_assert_contains 'More options'
  tmux_key Escape
  tmux_kill
}

test_connect_chinese_prompts() {
  setup_home; trap teardown_home EXIT
  unset LC_ALL
  export LANG=zh_CN.UTF-8
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '/connect'
  tmux_wait_for '选择连接方式' 8
  tmux_assert_contains '本地模型'
  tmux_key Enter
  tmux_wait_for '重试|选择本地模型服务' 8
  tmux_assert_contains '本地模型'
  tmux_key Escape
  tmux_kill
}

test_cost_command() {
  setup_home; trap teardown_home EXIT
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '/cost'
  tmux_wait_for 'LLM calls|tokens|Token' 5
  tmux_assert_contains 'LLM calls|tokens|Token'
  tmux_kill
}

test_quit_command() {
  setup_home; trap teardown_home EXIT
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '/quit'
  local deadline=$((SECONDS + 8))
  while tmux has-session -t "$SESSION_ID" 2>/dev/null; do
    if (( SECONDS >= deadline )); then
      fail "tmux session still alive 8s after /quit"
    fi
    sleep 0.2
  done
  SESSION_ID=""
}

# Regression: v0.7.1 — Ctrl+D (EOF) at prompt must terminate the process.
test_ctrl_d_exits_cleanly() {
  setup_home; trap teardown_home EXIT
  tmux_spawn
  tmux_wait_for '›' 8
  tmux send-keys -t "$SESSION_ID" C-d
  sleep 1
  if tmux has-session -t "$SESSION_ID" 2>/dev/null; then
    fail "tmux session still alive 1s after Ctrl+D (process did not exit)"
  fi
  SESSION_ID=""
}

# Regression: v0.7.1 — Ctrl+C at the prompt must terminate the process.
# The framed REPL follows Claude Code: the first press announces, the second
# within two seconds exits.
test_ctrl_c_at_prompt_exits_cleanly() {
  setup_home; trap teardown_home EXIT
  tmux_spawn
  tmux_wait_for '›' 8
  tmux send-keys -t "$SESSION_ID" C-c
  sleep 0.3
  tmux send-keys -t "$SESSION_ID" C-c
  local deadline=$((SECONDS + 8))
  while tmux has-session -t "$SESSION_ID" 2>/dev/null; do
    if (( SECONDS >= deadline )); then
      fail "tmux session still alive 8s after two Ctrl+C presses at the prompt"
    fi
    sleep 0.2
  done
  SESSION_ID=""
}

test_case "startup banner"                   test_startup_banner
test_case "/help lists commands"             test_help_command
test_case "/help fits 80x24"                 test_help_fits_80x24
test_case "/session shows info"              test_session_command
test_case "/session delete removes saved"    test_session_delete_tui
test_case "/connect starts local first"      test_connect_starts_local_first
test_case "/connect Chinese prompts"         test_connect_chinese_prompts
test_case "/cost shows token usage"          test_cost_command
test_case "/quit exits cleanly"              test_quit_command
test_case "Ctrl+D exits cleanly"             test_ctrl_d_exits_cleanly
test_case "Ctrl+C at prompt exits cleanly"   test_ctrl_c_at_prompt_exits_cleanly
run_tests "$@"
