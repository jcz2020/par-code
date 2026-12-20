#!/usr/bin/env bash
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
    if (( SECONDS >= deadline )); then
      fail "openai mock did not start"
    fi
    sleep 0.05
  done
  MOCK_PORT="$(cat "$port_file")"
  MOCK_LOG="$log_file"
}

write_mock_config() {
  local memory_off="${1:-0}"
  python3 - "$HOME/.par/config.json" "$MOCK_PORT" "$memory_off" <<'PY'
import json, sys
path, port, memory_off = sys.argv[1], sys.argv[2], sys.argv[3]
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
if memory_off == "1":
    cfg["memory_provider_consents"] = [{
        "provider": "local",
        "base": base,
        "allow": False,
    }]
open(path, "w").write(json.dumps(cfg))
PY
}

safe_project() {
  mkdir -p "$HOME/project"
  git -C "$HOME/project" init -q
  cd "$HOME/project"
}

latest_session_id() {
  python3 - "$HOME/.par/par.db" <<'PY'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
row = db.execute(
    "select session_id from conversations order by updated_at desc limit 1"
).fetchone()
assert row is not None, "no persisted conversation"
print(row[0])
PY
}

test_workspace_is_required_and_safe() {
  setup_home; trap teardown_home EXIT
  safe_project
  local rc=0
  par_cli ask --workspace / "hello" >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "filesystem root must be rejected as a workspace"
  local output
  output="$(par_cli ask --workspace / "hello" 2>&1)" || rc=$?
  printf '%s\n' "$output" | assert_contains 'refusing unsafe workspace'
  rc=0
  output="$(par_cli ask --workspace /etc "hello" 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || fail "/etc must be rejected as a workspace"
  printf '%s\n' "$output" | assert_contains 'refusing unsafe workspace'
}

test_piped_stdin_is_single_shot() {
  command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed" >&2; exit 0; }
  setup_home; trap 'cleanup_mock; teardown_home' EXIT
  start_mock
  write_mock_config
  safe_project
  local out
  out="$(printf 'piped question\n' | par_cli --workspace "$HOME/project")" \
    || fail "piped startup failed: $out"
  printf '%s\n' "$out" | assert_contains 'MOCK_OK'
  printf '%s\n' "$out" | assert_not_contains 'Bye!'
}

test_invalid_image_is_rejected() {
  setup_home; trap teardown_home EXIT
  safe_project
  printf 'not-an-image' > "$HOME/project/notes.txt"
  local output rc=0
  output="$(par_cli ask --image notes.txt "describe this" 2>&1)" || rc=$?
  [ "$rc" -ne 0 ] || fail "non-image attachment must fail"
  printf '%s\n' "$output" | assert_contains '\[image\]'
  printf '%s\n' "$output" | assert_contains 'unsupported image'
}

test_image_history_export_and_cost() {
  command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed" >&2; exit 0; }
  command -v tmux >/dev/null 2>&1 || { echo "SKIP: tmux not installed" >&2; exit 0; }
  setup_home; trap 'cleanup_mock; tmux_kill; teardown_home' EXIT
  start_mock
  write_mock_config
  safe_project
  printf '\211PNG\r\n\032\n\000\000\000\rIHDR' > "$HOME/project/frame.png"
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '/image frame.png'
  tmux_wait_for 'queued.*frame.png' 8
  tmux_send 'describe the screenshot'
  tmux_wait_for 'MOCK_OK' 15
  tmux_wait_for '\[turn\]' 15
  tmux_kill
  local history
  history="$(python3 - "$HOME/.par/par.db" <<'PY'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
print(db.execute(
    "select group_concat(message_json, '') from conversation_messages"
).fetchone()[0] or "")
PY
)"
  printf '%s\n' "$history" | assert_contains '\[image frame.png\]'
  printf '%s\n' "$history" | assert_not_contains 'iVBORw0KGgo'
  local sid
  sid="$(latest_session_id)"
  par_cli session export "$sid" -o "$HOME/session.md" --full >/dev/null
  grep -q 'describe the screenshot' "$HOME/session.md" \
    || fail "exported markdown lost the user message"
  grep -q '\[image frame.png\]' "$HOME/session.md" \
    || fail "exported markdown lost the image placeholder"
  local cost
  cost="$(python3 - "$HOME/.par/par.db" <<'PY'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
row = db.execute("select coalesce(sum(total_tokens),0) from par_code_session_cost").fetchone()
print(row[0])
PY
)"
  [ "$cost" -ge 5 ] || fail "cost ledger did not record mock usage: $cost"
}

test_noninteractive_edits_fail_closed() {
  command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed" >&2; exit 0; }
  setup_home; trap 'cleanup_mock; teardown_home' EXIT
  start_mock "MOCK_TOOL_PATH=generated.txt" \
    "MOCK_TOOL_CONTENT=approved-by-flag"
  write_mock_config
  safe_project
  par_cli ask --workspace "$HOME/project" "write generated" >/dev/null 2>&1 \
    || fail "blocked write ask should still complete with a tool-error follow-up"
  [ ! -e generated.txt ] || fail "par ask edited a file without --allow-edits"
  par_cli ask --allow-edits --workspace "$HOME/project" \
    "write generated" >/dev/null 2>&1 || fail "par ask --allow-edits failed"
  grep -q 'approved-by-flag' generated.txt \
    || fail "par ask --allow-edits did not apply the write"
  [ -d .par/snapshot.git ] || fail "--allow-edits did not create a pre-turn snapshot"
}

test_reset_clears_session_cost() {
  command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed" >&2; exit 0; }
  command -v tmux >/dev/null 2>&1 || { echo "SKIP: tmux not installed" >&2; exit 0; }
  setup_home; trap 'cleanup_mock; tmux_kill; teardown_home' EXIT
  start_mock
  write_mock_config
  safe_project
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send 'hello first turn'
  tmux_wait_for 'MOCK_OK' 15
  tmux_wait_for '\[turn\]' 15
  tmux_send '/reset'
  tmux_wait_for 'conversation reset' 8
  tmux_send '/cost'
  tmux_wait_for 'Turns completed +0' 8
  tmux capture-pane -t "$SESSION_ID" -p > "$HOME/cost-after-reset.txt"
  tmux_kill
  python3 - "$HOME/cost-after-reset.txt" <<'PY'
import re, sys
text = open(sys.argv[1], errors="replace").read()
idx = text.rfind('› /cost')
assert idx >= 0, "no /cost output after reset"
block = text[idx:]
for label in ("LLM requests", "Total tokens", "Foreground turn tokens", "Turns completed"):
    m = re.search(label + r"\s+(\d+)", block)
    assert m is not None, (label, block)
    assert m.group(1) == "0", (label, m.group(1), block)
PY
}

test_message_order_with_reasoning_and_tools() {
  command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed" >&2; exit 0; }
  command -v tmux >/dev/null 2>&1 || { echo "SKIP: tmux not installed" >&2; exit 0; }
  local round
  for round in 1 2; do
    setup_home; trap 'cleanup_mock; tmux_kill; teardown_home' EXIT
    start_mock "MOCK_ORDER_SEQUENCE=1"
    write_mock_config
    safe_project
    printf 'alpha\n' > a.txt
    printf 'bravo\n' > b.txt
    printf 'charlie\n' > c.txt
    tmux_spawn
    tmux_wait_for '›' 8
    tmux_send 'check order'
    tmux_wait_for 'ORDER_DONE' 15
    tmux_wait_for '\[turn\]' 15
    tmux capture-pane -t "$SESSION_ID" -p > "$HOME/order-$round.txt"
    tmux_kill
    python3 - "$HOME/order-$round.txt" <<'PY'
import sys
text = open(sys.argv[1], errors="replace").read()
needles = [
    "ORDER_START",
    "read · a.txt",
    "ORDER_THINK_1",
    "read · b.txt",
    "ORDER_THINK_2",
    "read · c.txt",
    "ORDER_DONE",
]
positions = [text.find(n) for n in needles]
assert all(p >= 0 for p in positions), (needles, positions, text)
assert positions == sorted(positions), (needles, positions, text)
PY
    cleanup_mock
    teardown_home
  done
}

test_memory_consent_toggle() {
  command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed" >&2; exit 0; }
  command -v tmux >/dev/null 2>&1 || { echo "SKIP: tmux not installed" >&2; exit 0; }
  setup_home; trap 'cleanup_mock; tmux_kill; teardown_home' EXIT
  start_mock "MOCK_MEMORY_TOOL=1"
  write_mock_config 1
  safe_project
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send 'remember first'
  tmux_wait_for '/memory consent on' 15
  tmux_wait_for '\[turn\]' 15
  tmux_send '/provider'
  tmux_wait_for 'Provider' 8
  tmux_key Enter
  tmux_wait_for 'model → local/mock-chat' 8
  tmux_assert_not_contains 'Share project memory'
  tmux_send '/memory consent'
  tmux_wait_for 'Project memory: off' 8
  tmux_send '/memory consent on'
  tmux_wait_for 'Project memory enabled for local' 8
  tmux_send 'remember second'
  tmux_wait_for 'MEMORY_SAVED' 15
  tmux_wait_for '\[turn\]' 15
  tmux_kill
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
items = cfg.get("memory_provider_consents", [])
assert any(x.get("allow") is True for x in items), items
PY
  par_cli memory list | assert_contains 'mock memory'
}

test_memory_consent_cli() {
  setup_home; trap teardown_home EXIT
  write_mock_config
  safe_project
  par_cli memory consent | assert_contains 'Project memory: on'
  par_cli memory consent off | assert_contains 'Project memory disabled'
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
assert any(x.get("allow") is False for x in cfg.get("memory_provider_consents", [])), cfg
PY
  par_cli memory consent on | assert_contains 'Project memory enabled'
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
assert any(x.get("allow") is True for x in cfg.get("memory_provider_consents", [])), cfg
PY
  local rc=0
  par_cli memory consent maybe >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "invalid memory consent mode must fail"
  par_cli config set embedding_base_url https://embed.example/v1 >/dev/null 2>&1
  par_cli memory consent embedding | assert_contains 'keyword memory only'
  par_cli memory consent embedding on | assert_contains 'restart par-code'
  par_cli memory consent embedding | assert_contains 'allowed to create memory embeddings'
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
items = cfg.get("memory_embedding_consents", [])
assert any(
    x.get("provider") == "embedding"
    and x.get("base") == "https://embed.example/v1"
    and x.get("allow") is True
    for x in items
), items
PY
}

test_hard_token_quota_enforced() {
  command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed" >&2; exit 0; }
  command -v tmux >/dev/null 2>&1 || { echo "SKIP: tmux not installed" >&2; exit 0; }
  setup_home; trap 'cleanup_mock; tmux_kill; teardown_home' EXIT
  start_mock MOCK_USAGE_TOTAL=5000
  write_mock_config
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
p = sys.argv[1]
c = json.load(open(p))
c["max_total_tokens"] = 5000
open(p, "w").write(json.dumps(c))
PY
  safe_project
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send 'first turn'
  tmux_wait_for 'MOCK_OK' 15
  tmux_wait_for '\[turn\]' 15
  tmux_send 'second turn'
  tmux_wait_for 'Token quota|token 配额' 15
  tmux_send '/cost'
  tmux_wait_for 'Runtime total limit|本次运行总量上限' 8
  tmux_assert_contains 'Last rejection|最后一次拒绝'
  local chat_requests
  chat_requests="$(grep -c '"path": "/v1/chat/completions"' "$MOCK_LOG" || true)"
  [ "$chat_requests" = "1" ] || fail "hard quota allowed $chat_requests provider calls, expected 1"
  tmux_kill
}

test_doom_warning_after_tool_rows() {
  command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed" >&2; exit 0; }
  command -v tmux >/dev/null 2>&1 || { echo "SKIP: tmux not installed" >&2; exit 0; }
  setup_home; trap 'cleanup_mock; tmux_kill; teardown_home' EXIT
  start_mock "MOCK_REPEAT_SEQUENCE=1"
  write_mock_config
  safe_project
  printf 'alpha\n' > a.txt
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send 'repeat reads'
  tmux_wait_for 'REPEAT_DONE' 20
  tmux_wait_for '\[turn\]' 15
  tmux capture-pane -t "$SESSION_ID" -p > "$HOME/doom-order.txt"
  tmux_kill
  python3 - "$HOME/doom-order.txt" <<'PY'
import sys
text = open(sys.argv[1], errors="replace").read()
tool = text.rfind("✓ read · a.txt")
warning = text.find("Action streak signal: 4 consecutive read calls")
done = text.find("REPEAT_DONE")
assert tool >= 0 and warning >= 0 and done >= 0, (tool, warning, done, text)
assert tool < warning < done, (tool, warning, done, text)
PY
}

test_distill_respects_memory_consent() {
  command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed" >&2; exit 0; }
  command -v tmux >/dev/null 2>&1 || { echo "SKIP: tmux not installed" >&2; exit 0; }
  setup_home; trap 'cleanup_mock; tmux_kill; teardown_home' EXIT
  start_mock "MOCK_DISTILL=1"
  write_mock_config
  safe_project
  par_cli memory add --kind gotcha --summary "distill consent sentinel" \
    --content "distill memory marker" >/dev/null 2>&1 \
    || fail "seeding memory failed"
  par_cli memory consent off >/dev/null 2>&1 || fail "consent off failed"
  : > "$MOCK_LOG"
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '/distill turn the audit into a skill'
  tmux_wait_for 'Write this skill' 20
  tmux_kill
  python3 - "$MOCK_LOG" <<'PY'
import json, sys
entries = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
reqs = [json.dumps(e.get("body"), ensure_ascii=False) for e in entries
        if e.get("path", "").endswith("/chat/completions")]
targets = [r for r in reqs if "turn the audit" in r or "skill distiller" in r.lower()]
assert targets, [r[:300] for r in reqs]
joined = "\n".join(targets)
pos = joined.find("Project memory index")
assert pos < 0, joined[max(0, pos - 80):pos + 80]
pos = joined.find("distill consent sentinel")
assert pos < 0, joined[max(0, pos - 80):pos + 80]
PY
  par_cli memory consent on >/dev/null 2>&1 || fail "consent on failed"
  : > "$MOCK_LOG"
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '/distill turn the audit into a skill'
  tmux_wait_for 'Write this skill' 20
  tmux_kill
  python3 - "$MOCK_LOG" <<'PY'
import json, sys
entries = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
reqs = [json.dumps(e.get("body"), ensure_ascii=False) for e in entries
        if e.get("path", "").endswith("/chat/completions")]
targets = [r for r in reqs if "turn the audit" in r or "skill distiller" in r.lower()]
assert targets, [r[:300] for r in reqs]
joined = "\n".join(targets)
pos = joined.find("Project memory index")
assert pos >= 0, joined[:200]
pos = joined.find("distill consent sentinel")
assert pos >= 0, joined[max(0, pos - 80):pos + 80]
PY
}

test_case "workspace root is rejected"                  test_workspace_is_required_and_safe
test_case "piped stdin uses single-shot"               test_piped_stdin_is_single_shot
test_case "invalid image is rejected"                  test_invalid_image_is_rejected
test_case "image history/export/cost"                  test_image_history_export_and_cost
test_case "noninteractive edits fail closed"           test_noninteractive_edits_fail_closed
test_case "/reset clears session cost"                  test_reset_clears_session_cost
test_case "message order with reasoning and tools"      test_message_order_with_reasoning_and_tools
test_case "memory consent toggle"                       test_memory_consent_toggle
test_case "memory consent CLI"                          test_memory_consent_cli
test_case "hard token quota is enforced"                test_hard_token_quota_enforced
test_case "doom warning follows tool rows"             test_doom_warning_after_tool_rows
test_case "/distill respects memory consent"           test_distill_respects_memory_consent
run_tests "$@"
