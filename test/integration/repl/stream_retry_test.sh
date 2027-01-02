#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../lib/config.sh"
source "$(dirname "$0")/../lib/harness.sh"

start_provider() {
  mkdir "$HOME/project"
  cd "$HOME/project"
  git init -q
  echo PROBE_VALUE > file.txt
  python3 "$INTEGRATION_ROOT/lib/stream_retry_provider.py" "$HOME/port" "$HOME/log" &
  provider_pid=$!
  trap 'kill "$provider_pid" 2>/dev/null || true; wait "$provider_pid" 2>/dev/null || true; teardown_home' EXIT
  local deadline=$((SECONDS + 10))
  while [[ ! -s "$HOME/port" ]]; do
    if (( SECONDS >= deadline )); then fail "stream provider did not start"; fi
    sleep 0.05
  done
  cat > "$HOME/.par/config.json" <<JSON
{"language":"en","provider":"openai","api_key":"test-key-fake-not-real",
 "api_base":"http://127.0.0.1:$(cat "$HOME/port")/v1","model":"mock",
 "checkpoint_enabled":false,"auto_extract":false,"judge_enabled":false,"snapshot_enabled":false}
JSON
}

test_cli() {
  setup_home; trap teardown_home EXIT
  start_provider
  par_cli ask once >out 2>err
  assert_contains 'OK_once' <out
  assert_not_contains 'Retrying' <out
  assert_contains 'Retrying current request \(1/2\)' <err

  local case
  for case in partial reasoning incomplete-tool unauthorized limited unavailable always; do
    if par_cli ask "$case" >out 2>err; then fail "$case unexpectedly succeeded"; fi
    cat out err >combined
    if [[ "$case" == always ]]; then
      assert_contains 'Retrying current request \(2/2\)' <combined
      assert_contains 'output=none' <combined
    else
      assert_not_contains 'Retrying current request' <combined
      case "$case" in
        partial|reasoning|incomplete-tool) assert_contains 'output=partial' <combined ;;
      esac
    fi
  done
  diff -u - "$HOME/log" <<'LOG'
once 0 False False
once 0 False True
partial 0 False False
reasoning 0 False False
incomplete-tool 0 False False
unauthorized 0 False False
limited 0 False False
unavailable 0 False False
always 0 False False
always 0 False True
always 0 False True
LOG
}

test_tool() {
  setup_home; trap teardown_home EXIT
  start_provider
  tmux_spawn
  tmux_wait_for 'Ask anything'
  tmux_send 'tool-once'
  tmux_wait_for 'OK_tool-once' 12
  tmux_assert_contains 'Retrying current request'
  [[ "$(tmux_capture | grep -c 'read · file.txt')" == 1 ]] || fail "expected one read"
  diff -u - "$HOME/log" <<'LOG'
tool-once 0 False False
tool-once 1 True False
tool-once 1 True True
LOG
}

test_cancel() {
  setup_home; trap teardown_home EXIT
  start_provider
  tmux_spawn
  tmux_wait_for 'Ask anything'
  tmux_send 'cancel'
  tmux_wait_for 'Retrying current request'
  tmux_key Escape
  tmux_wait_for 'cancelled by user'
  tmux_wait_for 'Ask anything'
  tmux_send '/plan'
  tmux_wait_for 'plan │'
  tmux_send 'plan-once'
  tmux_wait_for 'OK_plan-once' 12
  # The auxiliary synthesis call is deliberately dropped. It gets no retries.
  tmux_wait_for 'plan synthesis failed'
  tmux_send 'partial'
  tmux_wait_for 'output=partial'
  tmux_wait_for 'failed'
  diff -u - "$HOME/log" <<'LOG'
cancel 0 False False
plan-once 0 False False
plan-once 0 False True
synthesize 0 False False
partial 0 False False
LOG
}

test_goal() {
  setup_home; trap teardown_home EXIT
  start_provider
  tmux_spawn '--goal partial'
  tmux_wait_for 'output=partial'
  tmux_wait_for 'Goal paused'
  diff -u - "$HOME/log" <<'LOG'
partial 0 False False
LOG
}

test_recovery() {
  setup_home; trap teardown_home EXIT
  start_provider
  tmux_spawn
  tmux_wait_for 'Ask anything'
  tmux_send 'recover'
  tmux_wait_for 'Retrying current request'
  tmux_kill
  tmux_spawn
  tmux_wait_for 'Ask anything'
  tmux_send '/resume'
  tmux_wait_for 'Retrying current request \(1/2\)'
  tmux_wait_for 'OK_recover' 12
  tmux_wait_for 'continued'
  diff -u - "$HOME/log" <<'LOG'
recover 0 False False
recover 0 False True
recover 0 False True
LOG
}

test_case 'ask retries only empty interruptions and bounds attempts' test_cli
test_case 'Build reuses the same tool result after disconnect' test_tool
test_case 'Esc stops the pending retry and Plan starts a fresh request' test_cancel
test_case 'a partial stream pauses the autonomous goal' test_goal
test_case '/resume retries the interrupted model step after restart' test_recovery
run_tests "$@"
