#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../lib/config.sh"
source "$(dirname "$0")/../lib/harness.sh"

# #71: a local OpenAI-compatible endpoint may have no API key, and a configured
# embedding endpoint being unavailable must not prevent chat from starting.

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
  local embedding_model="${1:-}"
  python3 - "$HOME/.par/config.json" "$MOCK_PORT" "$embedding_model" <<'PY'
import json, sys
path, port, embedding_model = sys.argv[1], sys.argv[2], sys.argv[3]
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
if embedding_model:
    cfg["embedding_model"] = embedding_model
    cfg["embedding_base_url"] = "http://127.0.0.1:9/v1"
    cfg["embedding_dimension"] = 16
open(path, "w").write(json.dumps(cfg))
PY
}

test_keyless_openai_chat_without_api_key() {
  command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed" >&2; exit 0; }
  setup_home; trap 'cleanup_mock; teardown_home' EXIT
  start_mock
  write_keyless_config
  mkdir -p "$HOME/proj"
  cd "$HOME/proj"
  local out
  out="$(par_cli ask "hello keyless" 2>&1)" || fail "par ask failed: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  if grep -qi '"authorization"' "$MOCK_LOG"; then
    fail "keyless request sent an Authorization header"
  fi
}

test_unavailable_embedding_does_not_block_keyless_chat() {
  command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed" >&2; exit 0; }
  setup_home; trap 'cleanup_mock; teardown_home' EXIT
  start_mock
  write_keyless_config "mock-embed"
  mkdir -p "$HOME/proj"
  cd "$HOME/proj"
  local out
  out="$(par_cli ask "hello fallback" 2>&1)" || fail "par ask failed with dead embedding endpoint: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  printf '%s\n' "$out" | assert_not_contains 'Error creating embedding provider'
}

test_case "keyless OpenAI-compatible chat works without key" test_keyless_openai_chat_without_api_key
test_case "unavailable embedding does not block chat" test_unavailable_embedding_does_not_block_keyless_chat
run_tests "$@"
