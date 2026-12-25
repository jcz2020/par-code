#!/usr/bin/env bash
# Async /flow runs and Human_approval: approve, role checks, resume hint, events.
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

write_approve_flow() {
  mkdir -p .par/flows
  cat > .par/flows/approve.json <<'JSON'
{
  "id": "approve",
  "name": "Approval test flow",
  "version": 1,
  "steps": ["Sequential", [
    ["Human_approval", {
      "prompt_template": "Approve this flow?",
      "timeout": 60,
      "allowed_roles": ["user"]
    }],
    ["Agent_call", {
      "agent_id": "explore",
      "prompt_template": "Reply with MOCK_OK",
      "response_schema": null
    }]
  ]],
  "variables": [],
  "failure_policy": ["Continue_on_failure"],
  "parallel_limit": 1,
  "timeout": 120
}
JSON
}

latest_run_id() {
  tmux_capture | sed -nE 's/.*\[flow\] ([^ :]+): running.*/\1/p' | tail -1
}

test_flow_approval() {
  command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not installed" >&2; exit 0; }
  command -v tmux >/dev/null 2>&1 || { echo "SKIP: tmux not installed" >&2; exit 0; }
  setup_home; trap 'cleanup_mock; tmux_kill; teardown_home' EXIT
  start_mock "MOCK_CHAT_DELAY=0.2"
  write_mock_config
  mkdir -p "$HOME/project"
  git -C "$HOME/project" init -q
  cd "$HOME/project"
  write_approve_flow
  tmux_spawn
  tmux_wait_for '›' 8

  # /flow run returns a run id immediately; the next command is accepted
  # while the workflow is still waiting for approval.
  tmux_send '/flow run approve'
  tmux_wait_for '\[flow\] [^ :]+: running' 8
  local id
  id="$(latest_run_id)"
  [ -n "$id" ] || fail "could not read run id from /flow run output"
  tmux_assert_not_contains 'blocks the REPL'

  # Wait for the run to actually suspend (the event carries the state), then
  # query the status: querying right after /flow run can legitimately observe
  # `running` before the workflow fiber is scheduled.
  tmux_wait_for "approval requested for $id" 8
  tmux_wait_for 'suspended \(waiting for approval\)' 8
  tmux_wait_for 'run /flow approve' 8
  tmux_send "/flow status $id"
  tmux_wait_for "\[flow\] $id: suspended \(waiting for approval\)" 8

  # Wrong role is rejected without approving or changing the run state.
  tmux_send "/flow approve $id wrong-role"
  tmux_wait_for "not allowed for $id|approver 'wrong-role' not allowed" 8
  tmux_wait_for 'allowed roles: user' 8
  tmux_wait_for 'usage: /flow approve' 8
  tmux_assert_not_contains "approving $id"

  # /flow resume is crash recovery only and must point at approve.
  tmux_send "/flow resume $id"
  tmux_wait_for "use /flow approve $id" 8
  tmux_assert_not_contains 'resumed \(still suspended\)'

  tmux_send "/flow approve $id user"
  tmux_wait_for "approving $id as user" 8
  tmux_wait_for "\[flow\] approved $id: completed \(success" 12
  tmux_wait_for "\[event\] workflow $id completed" 8
  tmux_send "/flow status $id"
  tmux_wait_for "\[flow\] $id: completed \(success" 8
  # Approving a run that is not waiting for approval must be refused.
  tmux_send "/flow approve $id user"
  tmux_wait_for "is not waiting for approval" 8
  local capture="$HOME/frame-approved.txt"
  tmux_capture > "$capture"
  tmux_kill

  python3 - "$capture" "$id" <<'PY'
import sys
text = open(sys.argv[1], errors="replace").read()
rid = sys.argv[2]
assert "\x1b" not in text, "raw escape bytes reached the frame"
assert "[flow] %s: running" % rid in text, text
assert "suspended (waiting for approval)" in text, text
assert "[event] workflow %s completed" % rid in text, text
assert text.count("[event] workflow %s completed" % rid) == 1, text
assert text.count("[event] approval requested for %s" % rid) == 1, text
assert "approver 'wrong-role' not allowed" in text, text
assert "approving %s" % rid in text, text
assert text.count("approving %s as user" % rid) == 1, text
assert "is not waiting for approval" in text, text
assert "[flow] approved %s: completed (success" % rid in text, text
assert "blocks the REPL" not in text, text
assert "resumed (still suspended)" not in text, text
assert text.count("[flow] %s: completed (success" % rid) >= 1, text
PY

  # A second suspended run: resume must not call recover_workflow or claim it
  # resumed; cancel cleans it up.
  tmux_spawn
  tmux_wait_for '›' 8
  tmux_send '/flow run approve'
  tmux_wait_for '\[flow\] [^ :]+: running' 8
  local id2
  id2="$(latest_run_id)"
  [ -n "$id2" ] || fail "could not read second run id"
  tmux_wait_for "approval requested for $id2" 8
  tmux_send "/flow resume $id2"
  tmux_wait_for "\[flow\] $id2 is suspended \(waiting for approval\); use /flow approve $id2" 8
  tmux_assert_not_contains 'resumed \(still suspended\)'
  # A role is not a run id. A second request must not borrow the first id.
  tmux_send '/flow run approve'
  tmux_wait_for 'one of several workflows' 8
  local id3
  id3="$(latest_run_id)"
  [ -n "$id3" ] && [ "$id2" != "$id3" ] || fail 'missing concurrent flow'
  [ "$(tmux_capture | grep -c "approval requested for $id2")" = 1 ] ||
    fail 'approval attached to the wrong workflow'
  tmux_send "/flow cancel $id3"
  tmux_wait_for "\[flow\] $id3 cancelled" 8
  tmux_send "/flow cancel $id2"
  tmux_wait_for "\[flow\] $id2 cancelled" 8
  tmux_kill

  # Exact role matching includes the spaces inside the role name.
  sed -e 's/"user"/"release manager"/' -e 's/"approve"/"release"/' \
    .par/flows/approve.json > .par/flows/release.json
  tmux_spawn
  tmux_wait_for '›'
  tmux_send '/flow run release'
  tmux_wait_for 'suspended \(waiting for approval\)'
  id="$(latest_run_id)"
  [ -n "$id" ] || fail 'missing multi-word role run'
  tmux_send "/flow approve $id release"
  tmux_wait_for "approver 'release' not allowed"
  tmux_send "/flow approve $id release manager"
  tmux_wait_for "approving $id as release manager"
  tmux_wait_for "\[flow\] approved $id: completed \(success" 12
  tmux_kill
}

test_case "async flow approval, role checks, resume hint and events" test_flow_approval
run_tests "$@"
