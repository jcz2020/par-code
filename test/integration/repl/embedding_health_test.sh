#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../lib/config.sh"
source "$(dirname "$0")/../lib/harness.sh"

# TUI evidence for zero-config local embeddings: /health shows the detected
# source; with sqlite-vec available, startup backfills memory vectors and
# /memory search recalls a Chinese concept against the English memory.

MOCK_PID=""
MOCK_PORT=""

cleanup_mock() {
  if [ -n "$MOCK_PID" ]; then
    kill "$MOCK_PID" 2>/dev/null || true
    wait "$MOCK_PID" 2>/dev/null || true
    MOCK_PID=""
  fi
}

start_mock() {
  local port_file="$HOME/embed.port" log_file="$HOME/embed.log"
  rm -f "$port_file" "$log_file"
  python3 "$PROJECT_ROOT/test/integration/lib/openai_mock.py" \
    "$port_file" "$log_file" >>"$HOME/embed.out" 2>&1 &
  MOCK_PID=$!
  local deadline=$((SECONDS + 10))
  while [ ! -s "$port_file" ]; do
    if (( SECONDS >= deadline )); then fail "openai mock did not start"; fi
    sleep 0.05
  done
  MOCK_PORT="$(cat "$port_file")"
}

write_local_config() {
  python3 - "$HOME/.par/config.json" "$MOCK_PORT" <<'PY'
import json, sys
path, port = sys.argv[1], sys.argv[2]
base = "http://127.0.0.1:%s/v1" % port
cfg = {
    "provider": "local",
    "model": "mock-chat",
    "api_base": base,
    "api_key": "",
    "auto_extract": False,
    "checkpoint_enabled": False,
    "snapshot_enabled": False,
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

vec_extension_ready() {
  if [ -n "${PAR_VEC_EXTENSION_PATH:-}" ] && [ -f "$PAR_VEC_EXTENSION_PATH" ]; then
    return 0
  fi
  local dir
  dir="$(dirname "$PAR_BIN")"
  [ -f "$dir/vec0.so" ] || [ -f "$dir/vec0.dylib" ]
}

test_health_shows_auto_embedding() {
  setup_home; trap 'cleanup_mock; tmux_kill; teardown_home' EXIT
  export PAR_EMBEDDING_AUTO_DETECT=1
  start_mock
  write_local_config
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '/health'
  tmux_wait_for 'Embedding:' 8
  tmux_assert_contains 'Embedding:.*auto-detected'
  tmux_assert_contains 'mock-embed'
  tmux_assert_contains '[0-9]+ dims'
  if vec_extension_ready; then
    tmux_assert_contains 'vector index ready'
  else
    tmux_assert_contains 'keyword fallback'
  fi
  tmux_kill
}

test_memory_search_uses_vectors() {
  if ! vec_extension_ready; then
    echo "SKIP: PAR_VEC_EXTENSION_PATH is not a usable sqlite-vec extension"
    return 0
  fi
  setup_home; trap 'cleanup_mock; tmux_kill; teardown_home' EXIT
  export PAR_EMBEDDING_AUTO_DETECT=1
  start_mock
  write_local_config
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  par_cli memory add --kind gotcha --summary "auth race" \
    --content "auth module has a race condition" >/dev/null 2>&1 \
    || fail "seeding memory failed"
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '/memory search 认证'
  tmux_wait_for 'Memory search' 8
  tmux_assert_contains 'auth race'
  tmux_kill
}

test_case "/health shows auto embeddings" test_health_shows_auto_embedding
test_case "/memory semantic recall" test_memory_search_uses_vectors
run_tests "$@"
