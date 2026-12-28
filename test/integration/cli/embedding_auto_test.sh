#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../lib/config.sh"
source "$(dirname "$0")/../lib/harness.sh"

# Zero-config local embedding discovery: no embedding_model in config, the
# runtime probes the active local chat base / OLLAMA_HOST and only accepts a
# model after a real /v1/embeddings probe returns a vector.

MOCK_PIDS=()
MOCK_PORT=""
MOCK_LOG=""

cleanup_mocks() {
  if [ "${#MOCK_PIDS[@]}" -gt 0 ]; then
    for pid in "${MOCK_PIDS[@]}"; do
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    done
  fi
  MOCK_PIDS=()
}

start_mock() {
  local name="$1"; shift
  local port_file="$HOME/${name}.port" log_file="$HOME/${name}.log"
  rm -f "$port_file" "$log_file"
  env "$@" python3 "$PROJECT_ROOT/test/integration/lib/openai_mock.py" \
    "$port_file" "$log_file" >>"$HOME/${name}.out" 2>&1 &
  MOCK_PIDS+=("$!")
  local deadline=$((SECONDS + 10))
  while [ ! -s "$port_file" ]; do
    if (( SECONDS >= deadline )); then fail "openai mock ($name) did not start"; fi
    sleep 0.05
  done
  MOCK_PORT="$(cat "$port_file")"
  MOCK_LOG="$log_file"
}

write_local_config() {
  python3 - "$HOME/.par/config.json" "$1" "${2:-}" <<'PY'
import json, sys
path, port, embed_base = sys.argv[1], sys.argv[2], sys.argv[3]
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
if embed_base:
    cfg["embedding_base_url"] = embed_base
open(path, "w").write(json.dumps(cfg))
PY
}

vec_extension_ready() {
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

test_auto_detects_active_local_base() {
  setup_home; trap 'cleanup_mocks; teardown_home' EXIT
  export PAR_EMBEDDING_AUTO_DETECT=1
  start_mock embed "MOCK_EMBED_DIM=8"
  write_local_config "$MOCK_PORT"
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
p = sys.argv[1]
c = json.load(open(p))
c["embedding_api_key"] = "must-not-leak-to-auto-discovered-endpoint"
c["embedding_headers"] = {"X-Embed-Test": "must-not-leak"}
open(p, "w").write(json.dumps(c))
PY
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  par_cli memory add --kind gotcha --summary "auth race" \
    --content "auth module has a race condition" >/dev/null 2>&1 \
    || fail "seeding memory failed"
  local out
  out="$(par_cli ask "hello auto embed" 2>&1)" || fail "par ask failed: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  cat "$MOCK_LOG" | assert_contains '"path": "/v1/embeddings"'
  cat "$MOCK_LOG" | assert_contains '"model": "mock-embed"'
  cat "$MOCK_LOG" | assert_contains 'par embedding probe'
  cat "$MOCK_LOG" | assert_not_contains 'must-not-leak-to-auto-discovered-endpoint'
  cat "$MOCK_LOG" | assert_not_contains 'must-not-leak'
  if vec_extension_ready; then
    cat "$MOCK_LOG" | assert_contains 'auth module has a race condition'
    embedding_state | assert_contains 'mock-embed 8'
  else
    printf '%s\n' "$out" | assert_contains 'sqlite-vec is unavailable'
    cat "$MOCK_LOG" | assert_not_contains 'auth module has a race condition'
  fi
}

test_embedding_model_and_dimension_switch() {
  if ! vec_extension_ready; then
    echo "SKIP: PAR_VEC_EXTENSION_PATH is not a usable sqlite-vec extension"
    return 0
  fi
  setup_home; trap 'cleanup_mocks; teardown_home' EXIT
  export PAR_EMBEDDING_AUTO_DETECT=1
  start_mock first "MOCK_EMBED_DIM=8" "MOCK_EMBED_MODEL=mock-embed"
  write_local_config "$MOCK_PORT"
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  par_cli memory add --kind gotcha --summary "auth race" \
    --content "auth module has a race condition" >/dev/null 2>&1 \
    || fail "seeding memory failed"
  local out
  out="$(par_cli ask "first model" 2>&1)" || fail "first ask failed: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  embedding_state | assert_contains 'mock-embed 8'
  cleanup_mocks
  start_mock second "MOCK_EMBED_DIM=12" "MOCK_EMBED_MODEL=mock-embed-v2"
  write_local_config "$MOCK_PORT"
  out="$(par_cli ask "second model" 2>&1)" || fail "second ask failed: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  cat "$MOCK_LOG" | assert_contains '"model": "mock-embed-v2"'
  cat "$MOCK_LOG" | assert_contains 'auth module has a race condition'
  embedding_state | assert_contains 'mock-embed-v2 12'
  python3 - "$HOME/.par/par.db" <<'PY' | assert_contains 'float\[12\]'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
row = db.execute("select sql from sqlite_master where type='table' and name='memory_entries_vec'").fetchone()
print(row[0] if row else "NO_VEC_TABLE")
PY
}

test_auto_detect_can_be_disabled() {
  setup_home; trap 'cleanup_mocks; teardown_home' EXIT
  export PAR_EMBEDDING_AUTO_DETECT=0
  start_mock embed "MOCK_EMBED_DIM=8"
  write_local_config "$MOCK_PORT"
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  local out
  out="$(par_cli ask "hello no auto" 2>&1)" || fail "par ask failed: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  cat "$MOCK_LOG" | assert_not_contains '/v1/embeddings'
}

test_ollama_host_finds_embedding_source() {
  setup_home; trap 'cleanup_mocks; teardown_home' EXIT
  export PAR_EMBEDDING_AUTO_DETECT=1
  start_mock chatonly "MOCK_CHAT_ONLY=1"
  local chat_port="$MOCK_PORT" chat_log="$MOCK_LOG"
  start_mock ollama "MOCK_EMBED_DIM=8"
  local embed_port="$MOCK_PORT" embed_log="$MOCK_LOG"
  export OLLAMA_HOST="127.0.0.1:${embed_port}"
  write_local_config "$chat_port"
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  local out
  out="$(par_cli ask "hello ollama host" 2>&1)" || fail "par ask failed: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  cat "$chat_log" | assert_not_contains '"model": "mock-embed"'
  cat "$embed_log" | assert_contains '"path": "/v1/embeddings"'
  cat "$embed_log" | assert_contains '"model": "mock-embed"'
  cat "$embed_log" | assert_contains 'par embedding probe'
}

test_embedding_base_url_discovery() {
  setup_home; trap 'cleanup_mocks; teardown_home' EXIT
  export PAR_EMBEDDING_AUTO_DETECT=1
  start_mock chatonly "MOCK_CHAT_ONLY=1"
  local chat_port="$MOCK_PORT" chat_log="$MOCK_LOG"
  start_mock embed "MOCK_EMBED_DIM=8" "MOCK_EMBED_MODEL=mock-embed"
  local embed_port="$MOCK_PORT" embed_log="$MOCK_LOG"
  write_local_config "$chat_port" "http://127.0.0.1:${embed_port}/v1"
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  par_cli memory add --kind gotcha --summary "auth race" \
    --content "auth module has a race condition" >/dev/null 2>&1 \
    || fail "seeding memory failed"
  local out
  out="$(par_cli ask "hello explicit embedding base" 2>&1)" \
    || fail "par ask failed: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  cat "$embed_log" | assert_contains '"path": "/v1/embeddings"'
  cat "$embed_log" | assert_contains '"model": "mock-embed"'
  cat "$embed_log" | assert_contains 'par embedding probe'
  cat "$chat_log" | assert_not_contains '/v1/embeddings'
  if vec_extension_ready; then
    cat "$embed_log" | assert_contains 'auth module has a race condition'
    embedding_state | assert_contains 'mock-embed 8'
  else
    printf '%s\n' "$out" | assert_contains 'sqlite-vec is unavailable'
  fi
}

test_no_local_source_falls_back_to_fts() {
  setup_home; trap 'cleanup_mocks; teardown_home' EXIT
  export PAR_EMBEDDING_AUTO_DETECT=1
  unset OLLAMA_HOST || true
  start_mock chatonly "MOCK_CHAT_ONLY=1"
  write_local_config "$MOCK_PORT"
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  par_cli memory add --kind gotcha --summary "auth race" \
    --content "auth module has a race condition" >/dev/null 2>&1 \
    || fail "seeding memory failed"
  local out
  out="$(par_cli ask "hello no local embedding" 2>&1)" \
    || fail "par ask failed without local embedding: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  printf '%s\n' "$out" | assert_not_contains 'Warning:'
  cat "$MOCK_LOG" | assert_contains 'par embedding probe'
  cat "$MOCK_LOG" | assert_not_contains 'auth module has a race condition'
  par_cli memory search auth 2>&1 | assert_contains 'auth race'
}

test_explicit_embedding_credentials() {
  if ! vec_extension_ready; then
    echo "SKIP: sqlite-vec extension unavailable"
    return 0
  fi
  setup_home; trap 'cleanup_mocks; teardown_home' EXIT
  start_mock chatonly "MOCK_CHAT_ONLY=1"
  local chat_port="$MOCK_PORT"
  start_mock embed "MOCK_EMBED_DIM=8" "MOCK_EMBED_MODEL=private-embed"
  local embed_port="$MOCK_PORT" embed_log="$MOCK_LOG"
  write_local_config "$chat_port" "http://127.0.0.1:${embed_port}/v1"
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
p = sys.argv[1]
c = json.load(open(p))
c["embedding_model"] = "private-embed"
c["embedding_dimension"] = 8
c["embedding_api_key"] = "embed-secret"
c["embedding_headers"] = {"X-Embed-Test": "yes"}
open(p, "w").write(json.dumps(c))
PY
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  par_cli memory add --kind gotcha --summary "auth race" \
    --content "auth module has a race condition" >/dev/null 2>&1
  par_cli ask "force explicit embedding" >/dev/null 2>&1
  cat "$embed_log" | assert_contains '"path": "/v1/embeddings"'
  cat "$embed_log" | assert_contains '"Authorization": "Bearer embed-secret"'
  cat "$embed_log" | assert_contains '"X-Embed-Test": "yes"'
  embedding_state | assert_contains 'private-embed 8'
}

test_memory_reindex_rebuilds_vectors() {
  setup_home; trap 'cleanup_mocks; teardown_home' EXIT
  export PAR_EMBEDDING_AUTO_DETECT=1
  unset OLLAMA_HOST || true
  start_mock embed "MOCK_EMBED_DIM=8" "MOCK_EMBED_MODEL=reindex-embed"
  local port="$MOCK_PORT" log="$MOCK_LOG"
  : > "$log"
  write_local_config "$port"
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  # Seed rows while the embedding source is unknown: they stay keyword-only.
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
p = sys.argv[1]
c = json.load(open(p))
c["embedding_model"] = None
open(p, "w").write(json.dumps(c))
PY
  par_cli memory add --kind gotcha --summary "auth race" \
    --content "auth module has a race condition" >/dev/null 2>&1 \
    || fail "seeding memory failed"
  cat "$log" | assert_not_contains 'auth module has a race condition'
  local out rc=0
  out="$(PAR_EMBEDDING_AUTO_DETECT=0 par_cli memory reindex 2>&1)" || fail "history-only reindex failed: $out"
  printf '%s\n' "$out" | assert_contains 'auto-detection disabled'
  # An explicit reindex embeds the stored memories through the endpoint.
  out="$(par_cli memory reindex 2>&1)" || rc=$?
  if [ "$rc" = 1 ] && ! vec_extension_ready; then
    printf '%s\n' "$out" | assert_contains 'sqlite-vec unavailable'
    printf '%s\n' "$out" | assert_contains 'Memory vector rebuild failed'
    par_cli ask "keyword fallback" >/dev/null 2>&1 || fail 'chat must remain available'
    return
  fi
  [ "$rc" = 0 ] || fail "par memory reindex failed: $out"
  printf '%s\n' "$out" | assert_contains 'Memory vector index'
  cat "$log" | assert_contains '"path": "/v1/embeddings"'
  cat "$log" | assert_contains 'auth module has a race condition'
  if vec_extension_ready; then
    embedding_state | assert_contains 'reindex-embed 8'
  fi

  # A complete index still needs an explicit refresh at a replacement endpoint.
  mv "$HOME/.par/par.db" "$HOME/.par/custom.db"
  start_mock replacement "MOCK_EMBED_DIM=8" "MOCK_EMBED_MODEL=reindex-embed"
  python3 - "$HOME/.par/config.json" "$MOCK_PORT" "$HOME/.par/custom.db" <<'PY'
import json, sys
p, port, db = sys.argv[1:]
c = json.load(open(p))
c.update(db_uri=db, embedding_model="reindex-embed", embedding_dimension=8,
         embedding_base_url="http://127.0.0.1:%s/v1" % port)
open(p, "w").write(json.dumps(c))
PY
  out="$(par_cli memory reindex 2>&1)" || fail "refresh failed: $out"
  [ "$(grep -c 'auth module has a race condition' "$MOCK_LOG")" = 1 ] || fail 'expected one full refresh'
  par_cli memory search-history missing >/dev/null
  [ ! -e "$HOME/.par/par.db" ] || fail 'opened a second database'

  start_mock broken "MOCK_CHAT_ONLY=1"
  par_cli config set embedding_base_url "http://127.0.0.1:$MOCK_PORT/v1" >/dev/null
  out="$(par_cli memory reindex 2>&1)" || rc=$?
  [ "$rc" = 1 ] || fail "expected failure exit code: $out"
  printf '%s\n' "$out" | assert_contains 'Memory vector rebuild failed'
  [ ! -e "$HOME/.par/par.db" ] || fail 'fallback created a second database'
  par_cli ask "keyword fallback" >/dev/null 2>&1 || fail 'chat must remain available'
}

test_explicit_base_probe_credentials() {
  setup_home; trap 'cleanup_mocks; teardown_home' EXIT
  export PAR_EMBEDDING_AUTO_DETECT=1
  unset OLLAMA_HOST || true
  start_mock chatonly "MOCK_CHAT_ONLY=1"
  local chat_port="$MOCK_PORT" chat_log="$MOCK_LOG"
  start_mock auth_embed "MOCK_EMBED_DIM=8" "MOCK_EMBED_MODEL=probe-embed" \
    "MOCK_REQUIRE_AUTH=Bearer good-key" "MOCK_REQUIRE_HEADER=X-Embed-Test: yes"
  local embed_port="$MOCK_PORT" embed_log="$MOCK_LOG"
  write_local_config "$chat_port" "http://127.0.0.1:${embed_port}/v1"
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
p = sys.argv[1]
c = json.load(open(p))
c["embedding_api_key"] = "good-key"
c["embedding_headers"] = {"X-Embed-Test": "yes"}
open(p, "w").write(json.dumps(c))
PY
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  par_cli memory add --kind gotcha --summary "auth race" \
    --content "auth module has a race condition" >/dev/null 2>&1 \
    || fail "seeding memory failed"
  local out
  out="$(par_cli ask "explicit base probe credentials" 2>&1)" \
    || fail "par ask failed: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  cat "$embed_log" | assert_contains 'par embedding probe'
  cat "$embed_log" | assert_contains 'Bearer good-key'
  cat "$embed_log" | assert_contains 'X-Embed-Test'
  cat "$embed_log" | assert_contains 'yes'
  cat "$chat_log" | assert_not_contains 'good-key'
  cat "$chat_log" | assert_not_contains 'X-Embed-Test'
  if vec_extension_ready; then
    embedding_state | assert_contains 'probe-embed 8'
    python3 - "$embed_log" <<'PY'
import json, sys
found = False
for line in open(sys.argv[1], encoding="utf-8"):
    r = json.loads(line)
    if r.get("method") != "POST" or not r.get("path", "").endswith("/embeddings"):
        continue
    body = json.dumps(r.get("body"))
    if "auth module has a race condition" not in body:
        continue
    headers = r.get("headers", {})
    assert headers.get("authorization") == "Bearer good-key", headers
    assert headers.get("x-embed-test") == "yes", headers
    found = True
assert found, "memory embedding request with configured auth headers not found"
PY
  fi
}

test_embedding_headers_crlf_never_reaches_the_wire() {
  setup_home; trap 'cleanup_mocks; teardown_home' EXIT
  export PAR_EMBEDDING_AUTO_DETECT=1
  start_mock embed "MOCK_EMBED_DIM=8"
  local port="$MOCK_PORT" log="$MOCK_LOG"
  write_local_config "$port"
  python3 - "$HOME/.par/config.json" "$port" <<'PY'
import json, sys
path, port = sys.argv[1], sys.argv[2]
c = json.load(open(path))
c["embedding_base_url"] = "http://127.0.0.1:%s/v1" % port
c["embedding_api_key"] = "explicit-key"
# Hand-edited config: the value carries CRLF and would split the request.
c["embedding_headers"] = {"X-Test": "value\r\nX-Injected: injected-value"}
open(path, "w").write(json.dumps(c))
PY
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  local out
  out="$(par_cli ask "header injection check" 2>&1)" || fail "par ask failed: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  # The unsafe pair is dropped as a whole: neither the injected header nor the
  # header carrying the CRLF may reach the wire.
  cat "$log" | assert_not_contains 'x-injected'
  cat "$log" | assert_not_contains '"x-test"'
  cat "$log" | assert_contains '"authorization": "Bearer explicit-key"'
}

test_explicit_base_bad_key_falls_back() {
  setup_home; trap 'cleanup_mocks; teardown_home' EXIT
  export PAR_EMBEDDING_AUTO_DETECT=1
  unset OLLAMA_HOST || true
  start_mock chatonly "MOCK_CHAT_ONLY=1"
  local chat_port="$MOCK_PORT" chat_log="$MOCK_LOG"
  start_mock auth_embed "MOCK_EMBED_DIM=8" "MOCK_EMBED_MODEL=probe-embed" \
    "MOCK_REQUIRE_AUTH=Bearer good-key" "MOCK_REQUIRE_HEADER=X-Embed-Test: yes"
  local embed_port="$MOCK_PORT" embed_log="$MOCK_LOG"
  write_local_config "$chat_port" "http://127.0.0.1:${embed_port}/v1"
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
p = sys.argv[1]
c = json.load(open(p))
c["embedding_api_key"] = "wrong-key"
c["embedding_headers"] = {"X-Embed-Test": "yes"}
open(p, "w").write(json.dumps(c))
PY
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  par_cli memory add --kind gotcha --summary "auth race" \
    --content "auth module has a race condition" >/dev/null 2>&1 \
    || fail "seeding memory failed"
  local out
  out="$(par_cli ask "explicit bad key" 2>&1)" \
    || fail "par ask failed with rejected explicit probe: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  cat "$embed_log" | assert_contains 'par embedding probe'
  cat "$embed_log" | assert_contains 'Bearer wrong-key'
  cat "$chat_log" | assert_not_contains 'wrong-key'
  cat "$chat_log" | assert_not_contains 'X-Embed-Test'
  par_cli memory search auth 2>&1 | assert_contains 'auth race'
  embedding_state | assert_contains 'NO_STATE'
}

test_explicit_model_without_dimension_infers() {
  if ! vec_extension_ready; then
    echo "SKIP: sqlite-vec extension unavailable"
    return 0
  fi
  setup_home; trap 'cleanup_mocks; teardown_home' EXIT
  start_mock chatonly "MOCK_CHAT_ONLY=1"
  local chat_port="$MOCK_PORT"
  start_mock embed "MOCK_EMBED_DIM=8" "MOCK_EMBED_MODEL=mock-embed"
  local embed_port="$MOCK_PORT" embed_log="$MOCK_LOG"
  write_local_config "$chat_port" "http://127.0.0.1:${embed_port}/v1"
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
p = sys.argv[1]
c = json.load(open(p))
c["embedding_model"] = "mock-embed"
# intentionally omit embedding_dimension: PAR must infer it from the first vector
open(p, "w").write(json.dumps(c))
PY
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  par_cli memory add --kind gotcha --summary "auth race" \
    --content "auth module has a race condition" >/dev/null 2>&1 \
    || fail "seeding memory failed"
  local out
  out="$(par_cli ask "infer embedding dimension" 2>&1)" \
    || fail "par ask failed: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  cat "$embed_log" | assert_contains '"path": "/v1/embeddings"'
  cat "$embed_log" | assert_contains '"model": "mock-embed"'
  embedding_state | assert_contains 'mock-embed 8'
  par_cli config show --all 2>&1 | assert_contains '<auto>'
  local extension="${PAR_VEC_EXTENSION_PATH:-}"
  if [ ! -f "$extension" ]; then
    case "$(uname -s)" in
      Darwin) extension="$(dirname "$PAR_BIN")/vec0.dylib" ;;
      *) extension="$(dirname "$PAR_BIN")/vec0.so" ;;
    esac
  fi
  python3 - "$HOME/.par/par.db" "$extension" <<'PY' | assert_contains '1'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.enable_load_extension(True)
db.load_extension(sys.argv[2])
db.enable_load_extension(False)
print(db.execute("select count(*) from memory_entries_vec").fetchone()[0])
PY
}

test_remote_ollama_host_consent_boundary() {
  setup_home; trap 'cleanup_mocks; teardown_home' EXIT
  export PAR_EMBEDDING_AUTO_DETECT=1
  local remote_ip
  remote_ip="$(python3 - <<'PY'
import socket
import subprocess
import sys

# A tunnel can own both the default route and the hostname address. Try
# physical macOS interfaces first without modifying the network setup.
addresses = []
if sys.platform == "darwin":
    for _, name in socket.if_nameindex():
        if name.startswith("en"):
            local = subprocess.run(["/usr/sbin/ipconfig", "getifaddr", name],
                                   capture_output=True, text=True)
            if local.returncode == 0 and local.stdout.strip():
                addresses.append(local.stdout.strip())
try:
    addresses.extend(socket.gethostbyname_ex(socket.gethostname())[2])
except OSError:
    pass
for ip in addresses:
    if ip.startswith("127.") or ip == "0.0.0.0":
        continue
    try:
        with socket.socket() as probe:
            probe.bind((ip, 0))
    except OSError:
        continue
    print(ip)
    break
else:
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as route:
        try:
            route.connect(("1.1.1.1", 80))
            print(route.getsockname()[0])
        except OSError:
            print("")
PY
)"
  if [ -z "$remote_ip" ] || case "$remote_ip" in 127.*) true;; *) false;; esac; then
    echo "SKIP: no non-loopback IPv4 available"
    return 0
  fi
  start_mock chatonly "MOCK_CHAT_ONLY=1"
  local chat_port="$MOCK_PORT"
  start_mock remote_embed "MOCK_BIND=$remote_ip" "MOCK_EMBED_DIM=8" \
    "MOCK_EMBED_MODEL=remote-embed"
  local embed_port="$MOCK_PORT" embed_log="$MOCK_LOG"
  export OLLAMA_HOST="${remote_ip}:${embed_port}"
  write_local_config "$chat_port"
  mkdir -p "$HOME/proj"; cd "$HOME/proj"; git init -q
  par_cli memory add --kind gotcha --summary "auth race" \
    --content "auth module has a race condition" >/dev/null 2>&1 \
    || fail "seeding memory failed"
  local out
  out="$(par_cli ask "remote unconsented" 2>&1)" \
    || fail "par ask failed before consent: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  if [ -s "$embed_log" ]; then
    fail "unconsented remote OLLAMA_HOST was probed: $(cat "$embed_log")"
  fi
  par_cli memory consent embedding 2>&1 | assert_contains "${remote_ip}:${embed_port}"
  par_cli memory consent embedding 2>&1 | assert_contains 'keyword memory only'
  par_cli memory consent embedding on 2>&1 | assert_contains 'restart par-code'
  python3 - "$HOME/.par/config.json" "$remote_ip" "$embed_port" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
want = "http://%s:%s/v1" % (sys.argv[2], sys.argv[3])
items = cfg.get("memory_embedding_consents", [])
assert any(x.get("base") == want and x.get("allow") is True for x in items), (want, items)
PY
  out="$(par_cli ask "remote consented" 2>&1)" \
    || fail "par ask failed after consent: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  cat "$embed_log" | assert_contains '"path": "/v1/embeddings"'
  cat "$embed_log" | assert_contains '"model": "remote-embed"'
  cat "$embed_log" | assert_contains 'auth module has a race condition'
  if vec_extension_ready; then
    embedding_state | assert_contains 'remote-embed 8'
  fi
}

test_case "auto-detect active local base" test_auto_detects_active_local_base
test_case "auto-detect explicit embedding_base_url" test_embedding_base_url_discovery
test_case "auto-detect can be disabled" test_auto_detect_can_be_disabled
test_case "OLLAMA_HOST embedding source" test_ollama_host_finds_embedding_source
test_case "no local source falls back to FTS" test_no_local_source_falls_back_to_fts
test_case "explicit embedding key and headers" test_explicit_embedding_credentials
test_case "explicit base probe credentials" test_explicit_base_probe_credentials
test_case "memory reindex rebuilds vectors" test_memory_reindex_rebuilds_vectors
test_case "explicit base bad key falls back" test_explicit_base_bad_key_falls_back
test_case "header CRLF never reaches the wire" test_embedding_headers_crlf_never_reaches_the_wire
test_case "model/dimension switch rebuilds index" test_embedding_model_and_dimension_switch
test_case "explicit model infers dimension" test_explicit_model_without_dimension_infers
test_case "remote OLLAMA_HOST consent boundary" test_remote_ollama_host_consent_boundary
run_tests "$@"
