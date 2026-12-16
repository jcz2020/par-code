#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../lib/config.sh"
source "$(dirname "$0")/../lib/harness.sh"

# #79: project and user instruction files (AGENTS.md / CLAUDE.md) must reach
# the model, including when par is launched from a subdirectory of the repo.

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
  python3 "$PROJECT_ROOT/test/integration/lib/openai_mock.py" "$port_file" "$log_file" &
  MOCK_PID=$!
  local deadline=$((SECONDS + 10))
  while [ ! -s "$port_file" ]; do
    if (( SECONDS >= deadline )); then
      fail "openai mock did not start"
    fi
    sleep 0.05
  done
  MOCK_PORT="$(cat "$port_file")"
  MOCK_LOG="$log_file"
}

write_keyless_config() {
  python3 - "$HOME/.par/config.json" "$MOCK_PORT" <<'PY'
import json, sys
path, port = sys.argv[1], sys.argv[2]
cfg = {
    "provider": "local",
    "model": "mock-chat",
    "api_base": "http://127.0.0.1:%s/v1" % port,
    "api_key": "",
    "auto_extract": False,
    "checkpoint_enabled": False,
    "snapshot_enabled": False,
    "providers": [{
        "name": "local",
        "api": "openai",
        "api_base": "http://127.0.0.1:%s/v1" % port,
        "api_key": "",
        "models": ["mock-chat"],
        "model": "mock-chat",
    }],
}
open(path, "w").write(json.dumps(cfg))
PY
}

test_instruction_files_reach_the_model() {
  command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed" >&2; exit 0; }
  setup_home; trap 'cleanup_mock; teardown_home' EXIT
  start_mock
  write_keyless_config
  printf 'GLOBAL_RULE_SENTINEL: global preference\n' > "$HOME/.par/AGENTS.md"
  mkdir -p "$HOME/proj/sub"
  cd "$HOME/proj"
  git init -q
  printf 'PROJECT_RULE_SENTINEL: project convention\n' > AGENTS.md
  printf 'CLAUDE_RULE_SENTINEL: extra project note\n' > CLAUDE.md
  cd sub
  local out
  out="$(par_cli ask "hello instructions" 2>&1)" || fail "par ask failed: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  cat "$MOCK_LOG" | assert_contains 'GLOBAL_RULE_SENTINEL'
  cat "$MOCK_LOG" | assert_contains 'PROJECT_RULE_SENTINEL'
  cat "$MOCK_LOG" | assert_contains 'CLAUDE_RULE_SENTINEL'
}

test_case "AGENTS.md/CLAUDE.md reach the model" test_instruction_files_reach_the_model
run_tests "$@"
