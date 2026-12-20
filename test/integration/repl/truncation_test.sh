#!/usr/bin/env bash
# Integration tests for abnormal finish_reason warnings in the TUI.
set -euo pipefail
source "$(dirname "$0")/../lib/config.sh"
source "$(dirname "$0")/../lib/harness.sh"

MOCK_PID=""
MOCK_PORT=""
MOCK_LOG=""

cleanup_mock() {
  if [ -n "$MOCK_PID" ]; then
    kill "$MOCK_PID" 2>/dev/null || true
    wait "$MOCK_PID" 2>/dev/null || true
  fi
  MOCK_PID=""
}

start_mock() {
  local port_file="$HOME/mock.port" log_file="$HOME/mock.log"
  rm -f "$port_file" "$log_file"
  env "$@" python3 "$PROJECT_ROOT/test/integration/lib/openai_mock.py" \
    "$port_file" "$log_file" &
  MOCK_PID=$!
  local deadline=$((SECONDS + 10))
  while [ ! -s "$port_file" ]; do
    if (( SECONDS >= deadline )); then fail "openai mock did not start"; fi
    sleep 0.05
  done
  MOCK_PORT="$(cat "$port_file")"
  MOCK_LOG="$log_file"
}

write_mock_config() {
  python3 - "$HOME/.par/config.json" "$MOCK_PORT" <<'PY'
import json, sys
path, port = sys.argv[1], sys.argv[2]
base = "http://127.0.0.1:%s/v1" % port
cfg = {
    "language": "en",
    "provider": "local",
    "model": "mock-chat",
    "api_base": base,
    "api_key": "",
    "auto_extract": False,
    "checkpoint_enabled": False,
    "snapshot_enabled": False,
    "embedding_model": None,
    "providers": [{
        "name": "local",
        "api": "openai",
        "api_base": base,
        "api_key": "",
        "models": ["mock-chat"],
        "model": "mock-chat",
    }],
}
open(path, "w").write(json.dumps(cfg))
PY
}

safe_project() {
  mkdir -p "$HOME/project"
  git -C "$HOME/project" init -q
  cd "$HOME/project"
}

test_max_tokens_warns_once_after_text() {
  command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed" >&2; exit 0; }
  command -v tmux >/dev/null 2>&1 || { echo "SKIP: tmux not installed" >&2; exit 0; }
  setup_home; trap 'cleanup_mock; tmux_kill; teardown_home' EXIT
  start_mock "MOCK_REPLY_TEXT=PARTIAL_ANSWER" "MOCK_FINISH_REASON=length"
  write_mock_config
  safe_project
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send 'hello truncated'
  tmux_wait_for 'Response was truncated' 8
  tmux_wait_for '5 tok' 8
  local capture="$HOME/frame.txt"
  tmux_capture > "$capture"
  tmux_kill
  python3 - "$capture" <<'PY'
import sys
text = open(sys.argv[1], errors="replace").read()
warning = "Response was truncated (finish_reason=max_tokens)."
assert text.count(warning) == 1, text
answer = text.find("PARTIAL_ANSWER")
warn_at = text.find(warning)
assert answer >= 0 and warn_at >= 0 and answer < warn_at, (answer, warn_at, text)
PY
}

test_stop_does_not_warn() {
  command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed" >&2; exit 0; }
  command -v tmux >/dev/null 2>&1 || { echo "SKIP: tmux not installed" >&2; exit 0; }
  setup_home; trap 'cleanup_mock; tmux_kill; teardown_home' EXIT
  start_mock
  write_mock_config
  safe_project
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send 'hello normal'
  tmux_wait_for 'MOCK_OK' 8
  tmux_wait_for '5 tok' 8
  tmux_assert_not_contains 'Response was truncated|finish_reason='
  tmux_kill
}

test_case "max_tokens warns once after partial text" test_max_tokens_warns_once_after_text
test_case "Stop does not warn"                        test_stop_does_not_warn
run_tests "$@"
