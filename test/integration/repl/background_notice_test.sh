#!/usr/bin/env bash
# Background checkpoint notices must go through the TUI queue and paint once.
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

write_notice_config() {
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
    "checkpoint_enabled": True,
    "checkpoint_interval": 1,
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

test_background_checkpoint_notice_queued() {
  command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed" >&2; exit 0; }
  command -v tmux >/dev/null 2>&1 || { echo "SKIP: tmux not installed" >&2; exit 0; }
  setup_home; trap 'cleanup_mock; tmux_kill; teardown_home' EXIT
  start_mock "MOCK_CHECKPOINT_DELAY=0.7" "MOCK_CHAT_DELAY=1.2"
  write_notice_config
  safe_project
  # setup_home exports PAR_NO_CHECKPOINT=1; explicitly enable the background
  # checkpoint path for this test and disable unrelated auto extraction.
  export PAR_NO_CHECKPOINT=0

  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send 'first turn'
  tmux_wait_for 'MOCK_OK' 8
  tmux_wait_for '5 tok' 8
  tmux_send 'second turn while checkpoint is in flight'
  tmux_wait_for '\[checkpoint stored at turn 1\]' 15
  tmux_wait_for '10 tok' 15
  tmux_send '/model mock-chat'
  tmux_wait_for 'model .*mock-chat' 8
  local capture="$HOME/frame.txt"
  tmux_capture > "$capture"
  tmux_kill

  python3 - "$capture" <<'PY'
import sys
text = open(sys.argv[1], errors="replace").read()
notice = "[checkpoint stored at turn 1]"
assert text.count(notice) == 1, text
assert "MOCK_OK" in text, text
arrow = "model \u2192 mock-chat"
pos_arrow = text.find(arrow)
pos_notice = text.find(notice)
assert pos_notice >= 0 and pos_arrow >= 0 and pos_notice < pos_arrow, (pos_notice, pos_arrow, text)
assert "\x1b" not in text, "raw escape bytes reached the frame"
PY
}

test_case "background checkpoint notice queued and painted once" \
  test_background_checkpoint_notice_queued
run_tests "$@"
