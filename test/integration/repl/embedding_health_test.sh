#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../lib/config.sh"
source "$(dirname "$0")/../lib/harness.sh"

# TUI evidence for zero-config local embeddings: /health shows the detected
# source; with sqlite-vec available, startup backfills memory vectors and
# /memory search recalls a Chinese concept against the English memory.

MOCK_PID=""
MOCK_PORT=""
MOCK_LOG=""

cleanup_mock() {
  if [ -n "$MOCK_PID" ]; then
    kill "$MOCK_PID" 2>/dev/null || true
    wait "$MOCK_PID" 2>/dev/null || true
    MOCK_PID=""
  fi
}

start_mock() {
  local name="${1:-embed}"
  shift || true
  local port_file="$HOME/${name}.port" log_file="$HOME/${name}.log"
  rm -f "$port_file" "$log_file"
  env "$@" python3 "$PROJECT_ROOT/test/integration/lib/openai_mock.py" \
    "$port_file" "$log_file" >>"$HOME/${name}.out" 2>&1 &
  MOCK_PID=$!
  local deadline=$((SECONDS + 10))
  while [ ! -s "$port_file" ]; do
    if (( SECONDS >= deadline )); then fail "openai mock did not start"; fi
    sleep 0.05
  done
  MOCK_PORT="$(cat "$port_file")"
  MOCK_LOG="$log_file"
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
  # The macOS OCaml sqlite3 binding used by this project is built without
  # loadable-extension support, even when vec0.dylib exists on disk. Linux
  # remains the vector-index integration gate; unit tests still exercise the
  # macOS file/capability split.
  if [ "$(uname -s)" = "Darwin" ] && [ "${PAR_FORCE_VEC_TEST:-0}" != "1" ]; then
    return 1
  fi
  if [ -n "${PAR_VEC_EXTENSION_PATH:-}" ] && [ -f "$PAR_VEC_EXTENSION_PATH" ]; then
    return 0
  fi
  local dir
  dir="$(dirname "$PAR_BIN")"
  [ -f "$dir/vec0.so" ] || [ -f "$dir/vec0.dylib" ]
}

embedding_state() {
  python3 - "$HOME/.par/par.db" <<'PY'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
row = db.execute("""
select
  (select value from memory_store_meta where key='embedding_model'),
  (select value from memory_store_meta where key='embedding_dimension')
""").fetchone()
print("%s %s" % row if row and row[0] and row[1] else "NO_STATE")
PY
}

vec_extension_path() {
  if [ -n "${PAR_VEC_EXTENSION_PATH:-}" ] && [ -f "$PAR_VEC_EXTENSION_PATH" ]; then
    printf '%s\n' "$PAR_VEC_EXTENSION_PATH"
    return 0
  fi
  local dir
  dir="$(dirname "$PAR_BIN")"
  for p in "$dir/vec0.so" "$dir/vec0.dylib"; do
    if [ -f "$p" ]; then
      printf '%s\n' "$p"
      return 0
    fi
  done
  return 1
}

vec_count() {
  python3 - "$HOME/.par/par.db" "$(vec_extension_path)" <<'PY'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.enable_load_extension(True)
db.load_extension(sys.argv[2])
db.enable_load_extension(False)
print(db.execute("select count(*) from memory_entries_vec").fetchone()[0])
PY
}

vec_schema() {
  python3 - "$HOME/.par/par.db" <<'PY'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
row = db.execute("select sql from sqlite_master where type='table' and name='memory_entries_vec'").fetchone()
print(row[0] if row else "NO_VEC_TABLE")
PY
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
  tmux_assert_contains "@ http://127\\.0\\.0\\.1:${MOCK_PORT}/v1"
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
  embedding_state | assert_contains 'mock-embed 8'
  vec_count | assert_contains '^1$'
  vec_schema | assert_contains 'float\[8\]'
  cat "$MOCK_LOG" | assert_contains '"path": "/v1/embeddings"'
  cat "$MOCK_LOG" | assert_contains 'auth module has a race condition'
  tmux_kill
}

test_tui_model_dimension_switch_rebuilds_vectors() {
  if ! vec_extension_ready; then
    echo "SKIP: PAR_VEC_EXTENSION_PATH is not a usable sqlite-vec extension"
    return 0
  fi
  setup_home; trap 'cleanup_mock; tmux_kill; teardown_home' EXIT
  export PAR_EMBEDDING_AUTO_DETECT=1
  start_mock first "MOCK_EMBED_DIM=8" "MOCK_EMBED_MODEL=mock-embed"
  write_local_config
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  par_cli memory add --kind gotcha --summary "auth race" \
    --content "auth module has a race condition" >/dev/null 2>&1 \
    || fail "seeding memory failed"
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '/memory search 认证'
  tmux_wait_for 'auth race' 8
  embedding_state | assert_contains 'mock-embed 8'
  local first_log="$MOCK_LOG"
  cat "$first_log" | assert_contains '"path": "/v1/embeddings"'
  cat "$first_log" | assert_contains 'auth module has a race condition'
  tmux_kill
  cleanup_mock
  start_mock second "MOCK_EMBED_DIM=12" "MOCK_EMBED_MODEL=mock-embed-v2"
  write_local_config
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '/health'
  tmux_wait_for 'mock-embed-v2' 8
  tmux_assert_contains '12 dims'
  tmux_assert_contains 'vector index ready'
  tmux_assert_contains "@ http://127\\.0\\.0\\.1:${MOCK_PORT}/v1"
  tmux_send '/memory search 认证'
  tmux_wait_for 'auth race' 8
  embedding_state | assert_contains 'mock-embed-v2 12'
  vec_count | assert_contains '^1$'
  vec_schema | assert_contains 'float\[12\]'
  cat "$MOCK_LOG" | assert_contains '"model": "mock-embed-v2"'
  cat "$MOCK_LOG" | assert_contains 'auth module has a race condition'
  tmux_kill
}

test_health_without_vec0_keyword_fallback() {
  setup_home; trap 'cleanup_mock; tmux_kill; teardown_home' EXIT
  unset PAR_VEC_EXTENSION_PATH
  local copy="$HOME/par-novec"
  cp "$PAR_BIN" "$copy"
  chmod +x "$copy"
  PAR_BIN="$copy"
  export PAR_EMBEDDING_AUTO_DETECT=1
  start_mock embed "MOCK_EMBED_DIM=8"
  write_local_config
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  par_cli memory add --kind gotcha --summary "auth race" \
    --content "auth module has a race condition" >/dev/null 2>&1 \
    || fail "keyword memory add failed without vec0"
  par_cli memory list 2>&1 | assert_contains 'auth race'
  par_cli memory search auth 2>&1 | assert_contains 'auth race'
  local out
  out="$(par_cli ask "hello without vec0" 2>&1)" \
    || fail "par ask failed without vec0: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '/health'
  tmux_wait_for 'Embedding:' 8
  tmux_assert_contains 'sqlite-vec unavailable'
  tmux_assert_contains 'keyword fallback'
  tmux_kill
}

test_health_shows_auto_for_configured_dimension() {
  if ! vec_extension_ready; then
    echo "SKIP: PAR_VEC_EXTENSION_PATH is not a usable sqlite-vec extension"
    return 0
  fi
  setup_home; trap 'cleanup_mock; tmux_kill; teardown_home' EXIT
  export PAR_EMBEDDING_AUTO_DETECT=1
  start_mock embed "MOCK_EMBED_DIM=8" "MOCK_EMBED_MODEL=mock-embed"
  write_local_config
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  par_cli memory add --kind gotcha --summary "auth race" \
    --content "auth module has a race condition" >/dev/null 2>&1 \
    || fail "seeding memory failed"
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
p = sys.argv[1]
c = json.load(open(p))
c["embedding_model"] = "mock-embed"
# omit embedding_dimension so PAR infers it at first vector write
open(p, "w").write(json.dumps(c))
PY
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '/health'
  tmux_wait_for 'Embedding:' 8
  tmux_assert_contains 'Embedding:.*configured'
  tmux_assert_contains 'mock-embed'
  tmux_assert_contains '\(auto;'
  tmux_assert_contains 'vector index ready'
  tmux_send '/memory search 认证'
  tmux_wait_for 'auth race' 8
  tmux_assert_contains 'auth race'
  embedding_state | assert_contains 'mock-embed 8'
  vec_count | assert_contains '^1$'
  vec_schema | assert_contains 'float\[8\]'
  tmux_kill
}

test_case "/health shows auto embeddings" test_health_shows_auto_embedding
test_case "/memory semantic recall" test_memory_search_uses_vectors
test_case "TUI model/dimension switch rebuilds vectors" test_tui_model_dimension_switch_rebuilds_vectors
test_case "missing vec0 keeps keyword memory" test_health_without_vec0_keyword_fallback
test_case "/health shows auto for omitted dimension" test_health_shows_auto_for_configured_dimension
run_tests "$@"
