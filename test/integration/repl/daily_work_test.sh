#!/usr/bin/env bash
# Recovery, failed writes and per-file review with an isolated local provider.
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
  "snapshot_enabled": True,
  "bash_approval": "always",
  "goal_verify_command": "echo checked >> verified",
  "goal_auto_chain": False,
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

start_daily() {
  command -v tmux >/dev/null || { echo 'SKIP: tmux missing'; exit 0; }
  command -v python3 >/dev/null || { echo 'SKIP: python3 missing'; exit 0; }
  setup_home
  trap 'cleanup_mock; tmux_kill; teardown_home' EXIT
  printf '#!/bin/bash\nexport TMPDIR="$HOME"\nexec %q "$@"\n' "$PAR_BIN" >"$HOME/isolated"
  chmod +x "$HOME/isolated"
  PAR_BIN="$HOME/isolated"
  start_mock MOCK_M1=1
  write_mock_config
  mkdir "$HOME/project"
  cd "$HOME/project"
  git init -q
  db="$HOME/.par/par.db"
}

sql() {
  python3 - "$db" "$1" <<'PY'
import sqlite3, sys
with sqlite3.connect(sys.argv[1]) as db:
    for row in db.execute(sys.argv[2]):
        print(*row)
PY
}

block_save() {
  sql "CREATE TRIGGER block_save BEFORE INSERT ON conversations BEGIN SELECT RAISE(ABORT, 'M1 disk full'); END"
}

requests() {
  grep -c '/chat/completions' "$MOCK_LOG" || true
}

test_recovery() {
  start_daily
  par_cli ask M1_seed >"$HOME/seed"
  block_save
  if par_cli ask M1_cli >"$HOME/answer" 2>"$HOME/error"; then
    fail 'one-shot ignored a failed conversation write'
  fi
  grep -q 'DONE_M1_cli' "$HOME/answer"
  grep -qi 'not saved' "$HOME/error"
  sql "DROP TRIGGER block_save"
  # Interrupt B at a model boundary. Continue it while A is selected.
  a="$(sql 'SELECT session_id FROM conversations LIMIT 1')"
  a_before="$(sql "SELECT seq, message_json FROM conversation_messages WHERE session_id='$a' ORDER BY seq")"
  tmux_spawn
  tmux_wait_for '›'
  tmux_send M1_B
  tmux_wait_for 'DONE_M1_B'
  tmux_wait_for '\[turn\]'
  b="$(sql "SELECT session_id FROM conversations WHERE session_id!='$a' LIMIT 1")"
  [ -n "$b" ] || fail "missing B"
  tmux_send M1_hold
  deadline=$((SECONDS + 10))
  until grep -q M1_hold "$MOCK_LOG"; do
    (( SECONDS < deadline )) || fail 'missing pending request'
    sleep "$POLL_INTERVAL"
  done
  id="$(sql 'SELECT invoke_id FROM invoke_checkpoints LIMIT 1')"
  [ -n "$id" ] || fail "missing checkpoint"
  tmux_kill
  mkdir "$HOME/other"
  cd "$HOME/other"
  git init -q
  tmux_spawn "--continue $a"
  tmux_wait_for 'No session matches'
  tmux_send "/resume $id"
  tmux_wait_for 'nothing to resume'
  tmux_kill
  cd "$HOME/project"
  touch "$MOCK_LOG.go"
  tmux_spawn "--continue $a"
  tmux_wait_for '›'
  tmux_send "/resume $id"
  tmux_wait_for 'continued'
  [ "$a_before" = "$(sql "SELECT seq, message_json FROM conversation_messages WHERE session_id='$a' ORDER BY seq")" ] || fail 'A overwritten'
  [ "$(sql "SELECT count(*) FROM conversation_messages WHERE session_id='$b' AND text LIKE '%DONE_M1_hold%'")" = 1 ] || fail 'B was not continued exactly once'
  tmux_kill
  tmux_spawn "--continue $b"
  tmux_wait_for '›'
  tmux_send '/session'
  tmux_wait_for 'Turns: +2'
  tmux_kill
}

test_selection() {
  start_daily
  # Keep a dirty workspace. Permission changes must leave all nine edits pending.
  for i in {1..9}; do echo "before-$i"; done >work.txt
  cp work.txt "$HOME/original"
  tmux_spawn
  tmux_wait_for '›'
  tmux_resize 80 24
  block_save
  tmux_send M1_edit
  tmux_wait_for '1/9 · 9 selected'
  tmux send-keys -t "$SESSION_ID" Down Down Down Space Down Down Down Down Down
  tmux_wait_for '9/9 · 8 selected'
  tmux_key s
  tmux_wait_for 'Future edits'
  tmux_key Escape
  tmux_wait_for '9/9 · 8 selected'
  tmux_resize 140 36
  tmux_key s
  tmux_wait_for 'Future edits'
  tmux_key y
  tmux_wait_for '9/9 · 8 selected'
  cmp work.txt "$HOME/original" || fail 's applied edits'
  tmux_key y
  deadline=$((SECONDS + 10))
  until grep -q 'call_M1_edit' "$MOCK_LOG"; do
    (( SECONDS < deadline )) || { tmux_capture; fail 'missing tool result'; }
    sleep "$POLL_INTERVAL"
  done
  [ "$(grep -c '^after-' work.txt)" = 8 ] || { cat work.txt; fail 'wrong selection'; }
  grep -q '^before-4$' work.txt
  tmux_send M1_queued
  tmux_wait_for 'M1_queued'
  touch "$MOCK_LOG.go"
  tmux_wait_for 'automation paused'
  count="$(requests)"
  tmux_key r
  tmux_wait_for 'save attempt 2'
  tmux_key v
  tmux_wait_for 'Changes on disk'
  tmux_wait_for 'work.txt'
  tmux_key b
  tmux_key e
  tmux_wait_for 'Exported to'
  grep -q 'DONE_M1_edit' "$HOME"/par-unsaved-*.md || fail 'export lacks in-memory reply'
  [ "$(requests)" = "$count" ] || fail 'retried model before persistence'
  sql "DROP TRIGGER block_save"
  tmux_key r
  tmux_wait_for 'DONE_M1_queued'
  [ "$(requests)" = "$((count+1))" ] || fail 'duplicate queued turn'
  tmux_send M1_edit_again
  tmux_wait_for '1/1 · 1 selected'
  tmux_key s
  tmux_wait_for 'Protected files \(1\)'
  tmux_key p
  tmux_wait_for 'select to change'
  tmux_key Enter
  tmux_wait_for 'Remove this file'
  tmux_key n
  tmux_wait_for '1/1 · 1 selected'
  tmux_key y
  tmux_wait_for 'DONE_M1_edit_again'
  [ "$(sql 'SELECT COUNT(*) FROM par_code_review_paths')" = 1 ] || fail 'single approval removed protection'
  tmux_kill

  # Reopening a session restores exclusions without restoring elevation.
  sid="$(sql 'SELECT session_id FROM par_code_review_paths')"
  cp "$HOME/original" work.txt
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
cfg["edit_approval"] = "always"
open(sys.argv[1], "w").write(json.dumps(cfg))
PY
  tmux_spawn "--continue $sid"
  tmux_wait_for '›'
  tmux_send M1_edit_long
  tmux_wait_for '1/9 · 9 selected'
  tmux_resize 80 24
  tmux send-keys -t "$SESSION_ID" Down Down Down Down Down Down Down Down
  tmux_wait_for '9/9 · 9 selected'
  tmux_key NPage
  tmux_wait_for '[2-9][0-9]*-[0-9]+/|1[0-9]-[0-9]+/'
  position="$(tmux_capture | grep 'future edits')"
  tmux_key s
  tmux_key p
  tmux_wait_for 'select to change'
  tmux_key Enter
  tmux_wait_for 'Remove this file'
  tmux_key y
  tmux_wait_for '9/9 · 9 selected'
  [ "$(tmux_capture | grep 'future edits')" = "$position" ] || fail 'lost scroll position'
  [ "$(sql 'SELECT COUNT(*) FROM par_code_review_paths')" = 0 ] || fail 'protection not removed'
  tmux_key N
  tmux_key y
  tmux_wait_for '0 selected'
  cmp work.txt "$HOME/original"
  tmux_key Enter
  tmux_wait_for 'DONE_M1_edit_long'
  cmp work.txt "$HOME/original"
  tmux_kill
  par_cli session delete "$sid" --yes
  [ "$(sql 'SELECT COUNT(*) FROM par_code_review_paths')" = 0 ] || fail 'deleted review paths remain'
}

test_goal() {
  start_daily
  mkdir -p .par
  echo '{"rules":[{"tool":"bash","action":"allow"}]}' >.par/permissions.json
  par_cli ask M1_shell >"$HOME/shell.out"
  [ ! -e should-not-exist ] || fail 'one-shot write bypass'
  printf 'M1_shell\n' | par_cli >"$HOME/pipe.out"
  [ ! -e should-not-exist ] || fail 'pipe write bypass'
  tmux_spawn
  tmux_wait_for '›'
  tmux_send '/goal run verification'
  tmux_wait_for 'goal_done tool'
  block_save
  tmux_send M1_goal
  tmux_wait_for 'automation paused'
  count="$(requests)"
  tmux_key r
  tmux_wait_for 'save attempt 2'
  [ ! -e verified ] || fail 'verification ran too early'
  [ "$(requests)" = "$count" ] || fail 'unexpected request'
  sql "DROP TRIGGER block_save"
  tmux_key r
  tmux_wait_for 'goal verified by command'
  [ "$(cat verified)" = checked ] || fail 'expected exactly one verification'
  tmux_send '/goal second verification'
  block_save
  tmux_send M1_goal
  tmux_wait_for 'automation paused'
  tmux_key c
  tmux_wait_for 'automation stopped'
  sql "DROP TRIGGER block_save"
  tmux_key r
  tmux_wait_for 'Automation stopped'
  tmux_kill
  [ "$(cat verified)" = checked ] || fail 'cancelled verification ran'
}

test_cancel_restore() {
  start_daily
  par_cli ask M1_A >"$HOME/a"
  a="$(sql 'SELECT session_id FROM conversations LIMIT 1')"
  tmux_spawn
  tmux_wait_for '›'
  tmux_send M1_hold_restore
  deadline=$((SECONDS + 10))
  until grep -q M1_hold_restore "$MOCK_LOG"; do
    (( SECONDS < deadline )) || fail 'interrupted request did not start'
    sleep "$POLL_INTERVAL"
  done
  id="$(sql 'SELECT invoke_id FROM invoke_checkpoints LIMIT 1')"
  [ -n "$id" ] || fail 'no checkpoint'
  tmux_kill
  tmux_spawn "--continue $a"
  tmux_wait_for '›'
  count="$(requests)"
  tmux_send "/resume $id"
  deadline=$((SECONDS + 10))
  until [ "$(requests)" -gt "$count" ]; do
    (( SECONDS < deadline )) || { tmux_capture; fail 'recovery did not start'; }
    sleep "$POLL_INTERVAL"
  done
  tmux_send M1_for_B
  tmux_wait_for 'queued.*M1_for_B'
  tmux_key Escape
  tmux_wait_for 'checkpoint kept for retry'
  tmux_wait_for 'Queued input was not sent'
  tmux_wait_for 'DONE_M1_A'
  [ "$(sql "SELECT COUNT(*) FROM invoke_checkpoints WHERE invoke_id='$id'")" = 1 ] || fail 'B checkpoint lost'
  tmux_send M1_still_A
  tmux_wait_for 'DONE_M1_still_A'
  tmux_wait_for '\[turn\]'
  [ "$(sql "SELECT count(*) FROM conversation_messages WHERE session_id='$a' AND text LIKE '%DONE_M1_still_A%'")" = 1 ] || fail 'wrong destination after cancellation'
  [ "$(requests)" = "$((count+2))" ] || fail 'unexpected request after rollback'
  [ "$(sql "SELECT count(*) FROM conversation_messages WHERE session_id='$a' AND text LIKE '%M1_for_B%'")" = 0 ] || fail 'B input delivered to A'
  count="$(requests)"
  tmux_send "/resume restore $id"
  tmux_wait_for 'interrupted task ended'
  [ "$(requests)" = "$count" ] || fail 'restore invoked model'
  [ "$(sql "SELECT count(*) FROM conversation_messages WHERE session_id!='$a' AND text LIKE '%M1_hold_restore%'")" = 1 ] || fail 'restore missing after restart'
  tmux_kill
}

test_deleted() {
  start_daily
  par_cli ask M1_before >"$HOME/answer"
  sid="$(sql 'SELECT session_id FROM conversations LIMIT 1')"
  tmux_spawn "--continue $sid"
  tmux_wait_for '›'
  block_save
  tmux_send M1_latest
  tmux_wait_for 'automation paused'
  sql 'DROP TRIGGER block_save'
  par_cli session delete "$sid" --yes
  tmux_key r
  tmux_wait_for 'save attempt 2'
  tmux_wait_for 'deleted'
  tmux_key q
  tmux_wait_for 'Discard unsaved messages'
  tmux_key n
  tmux_wait_for 'automation paused'
  tmux_key e
  tmux_wait_for 'Exported to'
  grep -q 'DONE_M1_latest' "$HOME"/par-unsaved-*.md
  [ "$(sql 'SELECT COUNT(*) FROM conversations')" = 0 ] || fail 'deleted session resurrected'
  tmux_key q
  tmux_key y
}

seed_history() {
  par_cli ask M1_first >"$HOME/seed"
  sid="$(sql 'SELECT session_id FROM conversations LIMIT 1')"
  python3 - "$db" "$sid" "$1" <<'PY'
import json, sqlite3, sys
with sqlite3.connect(sys.argv[1]) as db:
    sid, total = sys.argv[2], int(sys.argv[3])
    for i in range(3, total):
        role = "System" if i == 3 else ("User" if i % 2 == 0 else "Assistant")
        text = "ROW_%02d" % i
        if i == 3:
            text = "HIDDEN_SYSTEM"
        if i == total - 1:
            text += "\n```ocaml\n  let marker = 42\n```\nLAST_LINE"
        msg = dict(role=[role], content_blocks=[["Text_block", dict(text=text, cache_control=None)]],
                   tool_calls=None, tool_call_id=None, name=None)
        if i == 75:
            msg["tool_calls"] = [dict(id="saved_call", name="bash",
                                      arguments=dict(command="touch history-was-executed"))]
        if i == 76:
            msg.update(role=["Tool"], tool_call_id="saved_call", name="bash")
        if i == 78:
            data = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/aZkAAAAASUVORK5CYII="
            msg["content_blocks"].append(["Image_block", dict(
                source=["Base64", data], media_type="image/png", data=data, detail=None, cache_control=None)])
        db.execute("INSERT INTO conversation_messages(session_id,seq,text,message_json) VALUES(?,?,?,?)",
                   (sid, i, text, json.dumps(msg)))
    db.execute("UPDATE conversations SET turn_count=? WHERE session_id=?", (total, sid))
PY
}

quit_history() {
  tmux_send '/quit'
  local deadline=$((SECONDS + 8))
  while tmux has-session -t "$SESSION_ID" 2>/dev/null; do
    (( SECONDS < deadline )) || fail 'history view did not exit'
    sleep "$POLL_INTERVAL"
  done
  SESSION_ID=""
}

test_long_history() {
  start_daily
  seed_history 3000
  count="$(requests)"
  tmux_spawn '-c'
  tmux_wait_for 'LAST_LINE' 3
  tmux_assert_contains 'History .*3000 messages.*PgUp'
  tmux_assert_contains 'You .*ROW_2998'
  tmux_assert_contains 'par .*ROW_2999'
  tmux_key PPage
  tmux_wait_for 'ROW_294[0-9]'
  tmux_key C-Home
  tmux_wait_for 'DONE_M1_first'
  tmux_key C-End
  tmux_wait_for 'LAST_LINE'
  quit_history
  [ "$(requests)" = "$count" ] || fail 'replaying long history invoked model'
  [ "$(sql 'SELECT COUNT(*) FROM conversation_messages')" = 3000 ] || fail 'history changed on quit'
}

test_history() {
  start_daily
  tmux_spawn '-c'
  tmux_wait_for 'No prior session'
  tmux_kill
  seed_history 82
  count="$(requests)"
  before="$(sql 'SELECT updated_at, turn_count FROM conversations')"
  tmux_spawn '-c'
  tmux_wait_for 'LAST_LINE' 3
  # The seed system prompt, a second system message, a tool call and its result.
  tmux_assert_contains 'History .*82 messages.*4 tool/system omitted'
  tmux_assert_contains 'You .*ROW_78.*\[image image/png\]'
  tmux_assert_not_contains 'iVBORw0KGgo'
  tmux_assert_not_contains 'history-was-executed|ROW_76'
  tmux_assert_contains 'You .*ROW_80'
  tmux_assert_contains 'par .*ROW_81'
  tmux_assert_contains '```ocaml'
  tmux_assert_contains '  let marker = 42'
  tmux_assert_not_contains 'HIDDEN_SYSTEM'
  tmux_assert_not_contains 'M1_first'
  tmux_resize 80 24
  tmux_key PPage
  tmux_wait_for 'ROW_6[0-9]'
  tmux send-keys -t "$SESSION_ID" PPage PPage PPage PPage PPage PPage
  tmux_wait_for 'DONE_M1_first'
  tmux_assert_not_contains 'HIDDEN_SYSTEM'
  quit_history
  tmux_spawn "--continue $sid"
  tmux_wait_for 'LAST_LINE' 3
  [ "$(requests)" = "$count" ] || fail 'history requested a model'
  [ ! -e history-was-executed ] || fail 'history replayed a saved tool call'
  [ "$(sql 'SELECT updated_at, turn_count FROM conversations')" = "$before" ] || fail 'history rewrote the archive'
  tmux_send M2_follow
  tmux_wait_for 'DONE_M2_follow'
  tmux_wait_for '\[turn\]'
  [ "$(requests)" = "$((count + 1))" ] || fail 'extra model request'
  [ "$(sql 'SELECT COUNT(*) FROM conversation_messages')" = 84 ] || fail 'duplicate rows after resume'
  python3 - "$MOCK_LOG" <<'PY'
import json, sys
rows = [json.loads(x) for x in open(sys.argv[1])]
messages = [x["body"]["messages"] for x in rows if "/chat/completions" in x["path"]][-1]
for marker in ("ROW_80", "ROW_81", "M2_follow"):
    assert json.dumps(messages).count(marker) == 1, marker
PY
  tmux_send '/reset'
  tmux_wait_for 'conversation reset'
  tmux_assert_not_contains 'LAST_LINE'
  tmux_send '/sessions'
  tmux_wait_for 'Sessions \('
  tmux_key Enter
  tmux_wait_for 'DONE_M2_follow'
  [ "$(requests)" = "$((count + 1))" ] || fail 'switching sessions invoked model'
  [ ! -e history-was-executed ] || fail 'switching sessions executed a tool'
}

interrupt_run() {
  local task="$1" deadline
  tmux_send "$task"
  deadline=$((SECONDS + 10))
  until grep -q "$task" "$MOCK_LOG"; do
    (( SECONDS < deadline )) || { tmux_capture; fail 'no pending request'; }
    sleep "$POLL_INTERVAL"
  done
  tmux_kill
}

test_multiple_runs() {
  start_daily
  par_cli ask M2_anchor >"$HOME/seed"
  sid="$(sql 'SELECT session_id FROM conversations LIMIT 1')"
  tmux_spawn '-c'
  tmux_wait_for 'DONE_M2_anchor'
  interrupt_run M1_hold_A
  first="$(sql 'SELECT invoke_id FROM invoke_checkpoints LIMIT 1')"
  [ -n "$first" ] || fail 'missing first checkpoint'
  count="$(requests)"
  tmux_spawn '-c'
  tmux_resize 80 24
  tmux_wait_for 'DONE_M2_anchor'
  tmux_wait_for "History ${sid:0:8}"
  tmux_wait_for "run ${first:0:8}.*session ${sid:0:8}"
  tmux_wait_for '/resume restore'
  tmux_wait_for '/resume hide'
  [ "$(requests)" = "$count" ] || fail 'replay continued a run'
  tmux_send '/resume hide'
  tmux_wait_for 'hidden. Use /resume list'
  tmux_assert_not_contains 'Recovery'
  tmux_send '/resume list'
  tmux_wait_for 'Pending runs in this workspace'
  tmux_wait_for 'without running it'
  tmux_kill
  tmux_spawn
  tmux_wait_for '›'
  interrupt_run M1_hold_B
  second="$(sql "SELECT invoke_id FROM invoke_checkpoints WHERE invoke_id!='$first' LIMIT 1")"
  [ -n "$second" ] || fail 'missing second checkpoint'
  count="$(requests)"
  tmux_spawn '-c'
  tmux_wait_for '2 runs'
  tmux_resize 44 18
  tmux_wait_for '/resume restore'
  tmux_wait_for '/resume hide'
  tmux_resize 80 24
  tmux_send '/resume'
  tmux_wait_for 'Continue interrupted run'
  tmux_wait_for "session ${sid:0:8}"
  tmux_wait_for 'continue/restore'
  tmux_key Escape
  tmux_send '/resume discard'
  tmux_wait_for 'All 2 pending runs'
  tmux_wait_for 'Workspace changes will not be undone'
  tmux_wait_for "${first:0:8}"
  tmux_wait_for "${second:0:8}"
  tmux_key n
  tmux_wait_for 'discard cancelled'
  [ "$(sql 'SELECT COUNT(*) FROM invoke_checkpoints')" = 2 ] || fail 'discard ran without approval'
  tmux_send "/resume restore ${second:0:8}"
  tmux_wait_for 'interrupted task ended'
  tmux_wait_for 'M1_hold_B'
  tmux_send '/resume discard'
  tmux_wait_for 'Discard interrupted recovery'
  tmux_key y
  tmux_wait_for 'dropped 1 run'
  [ "$(sql 'SELECT COUNT(*) FROM invoke_checkpoints')" = 0 ] || fail 'orphan not discarded'
  [ "$(requests)" = "$count" ] || fail 'list, restore or discard invoked model'
}

test_turn_report() {
  start_daily
  printf 'test:\n\t@echo CHECK_OUTPUT\n\t@false\n' > Makefile
  tmux_spawn
  tmux_wait_for '›'
  tmux_send M3_read
  tmux_wait_for 'No explicit verification detected'
  tmux_assert_not_contains 'exit 0.*ls'
  tmux_send M3_check
  tmux_wait_for 'failed .*make test'
  tmux_key C-o
  tmux_wait_for 'CHECK_OUTPUT'
  printf 'test:\n\t@echo REPAIRED\n' > Makefile
  tmux_send M3_check
  tmux_wait_for 'exit 0.*make test'
}

test_review_undo() {
  start_daily
  echo staged > a.txt
  git add a.txt
  cp .git/index "$HOME/alternate-index"
  printf '#!/bin/bash\nexport GIT_INDEX_FILE="$HOME/alternate-index"\nexec %q "$@"\n' "$PAR_BIN" >"$HOME/index-wrapper"
  chmod +x "$HOME/index-wrapper"
  PAR_BIN="$HOME/index-wrapper"
  echo uncommitted > a.txt
  echo removed > b.txt
  tmux_spawn
  tmux_wait_for '›'
  tmux_send M1_first
  tmux_wait_for 'Checks not run'
  echo manual > a.txt
  rm b.txt
  echo added > c.txt
  tmux_send '/undo'
  tmux_wait_for 'Manual edits'
  tmux_assert_contains 'Overwrite.*a.txt.*changed after turn'
  tmux_assert_contains 'Restore.*b.txt'
  tmux_assert_contains 'Remove.*c.txt'
  tmux_key n
  tmux_wait_for 'Undo cancelled'
  [ "$(cat a.txt)" = manual ] && [ ! -f b.txt ] && [ -f c.txt ] || fail 'cancel changed files'
  tmux_send '/undo'
  tmux_wait_for 'Manual edits'
  tmux_key f
  tmux_wait_for 'Restore one file'
  tmux_key Enter
  tmux_wait_for 'Undo to .*1 file'
  tmux_key y
  tmux_wait_for 'restored 1 file'
  [ "$(cat a.txt)" = uncommitted ] && [ ! -f b.txt ] && [ -f c.txt ] || fail 'single file scope'
  tmux_send '/undo 1 file b.txt'
  tmux_wait_for 'Manual edits'
  tmux_key y
  tmux_wait_for 'restored 1 file'
  local deadline=$((SECONDS + 5))
  until [ -f b.txt ]; do
    (( SECONDS < deadline )) || fail 'missing restored file'
    sleep "$POLL_INTERVAL"
  done
  [ "$(cat b.txt)" = removed ] && [ -f c.txt ] || fail 'wrong file scope'
  [ "$(git show :a.txt)" = staged ] || fail 'project index changed'
  [ "$(GIT_INDEX_FILE="$HOME/alternate-index" git show :a.txt)" = staged ] || fail 'inherited index changed'
}

permissions_pick() {
  tmux_send /permissions
  tmux_wait_for 'Permissions ·'
  tmux_key "$1"
  tmux_key Enter
}

test_switch() {
  start_daily
  printf 'test:\n\t@echo passed >> checked\n' >Makefile
  mkdir -p .par
  echo '["make test"]' >.par/approvals.json
  echo '{"rules":[{"tool":"bash","match":"forbidden","action":"deny"},{"tool":"bash","match":"force-review","action":"ask"}]}' >.par/permissions.json
  cp .par/approvals.json "$HOME/approvals"
  cp .par/permissions.json "$HOME/rules"
  cp "$HOME/.par/config.json" "$HOME/original"
  tmux_spawn
  tmux_wait_for 'Custom Bash Full · edits Ask'
  tmux_resize 80 24
  tmux_send /permissions
  tmux_wait_for 'Permissions · Custom'
  tmux_assert_contains 'Protected files \(0\)'
  tmux send-keys -t "$SESSION_ID" Up Enter
  tmux_wait_for 'Enable full access'
  tmux_key Escape
  tmux_assert_contains 'Custom Bash Full · edits Ask'
  permissions_pick Project
  tmux_wait_for 'Project │'
  tmux_send 'M4_write src.txt'
  tmux_wait_for 'DONE_M4_write src.txt'
  [ "$(cat src.txt)" = edited ] || fail 'ordinary project creation'
  tmux_send M4_test
  tmux_wait_for 'DONE_M4_test'
  [ "$(cat checked)" = passed ] || fail 'project test did not run'
  tmux_send 'M4_touch ../outside'
  tmux_wait_for 'Allow once'
  tmux_key n
  tmux_wait_for 'DONE_M4_touch ../outside'
  [ ! -f ../outside ] || fail 'outside file written'
  permissions_pick Full
  tmux_wait_for 'Enable full access'
  tmux_key y
  tmux_wait_for 'Full │'
  tmux_send 'M4_touch forbidden'
  tmux_wait_for 'DONE_M4_touch forbidden'
  [ ! -f forbidden ] || fail 'deny ignored'
  tmux_send 'M4_touch force-review'
  tmux_wait_for 'Mandatory review'
  tmux_key n
  tmux_wait_for 'DONE_M4_touch force-review'
  [ ! -f force-review ] || fail 'ask ignored'
  tmux_send 'M4_touch approved'
  tmux_wait_for 'DONE_M4_touch approved'
  [ -f approved ] || fail 'full access did not apply'
  tmux_send M4_wait
  local deadline=$((SECONDS+8))
  until grep -q M4_wait "$MOCK_LOG"; do
    (( SECONDS < deadline )) || fail 'missing delayed turn'
    sleep "$POLL_INTERVAL"
  done
  local count="$(requests)"
  permissions_pick Ask
  tmux_wait_for 'Ask │'
  [ "$(requests)" = "$count" ] || fail 'permission change made a request'
  touch "$MOCK_LOG.go"
  tmux_wait_for 'Allow once'
  tmux_key n
  tmux_wait_for 'DONE_M4_wait'
  [ "$(cat checked)" = passed ] || fail 'downgrade ignored'
  tmux_send '/goal review verification'
  tmux_wait_for 'goal_done tool'
  tmux_send M1_goal
  tmux_wait_for 'Allow once'
  tmux_key n
  tmux_wait_for 'not approved'
  [ ! -f verified ] || fail 'goal bypassed ask'
  cmp .par/approvals.json "$HOME/approvals"
  cmp .par/permissions.json "$HOME/rules"
  cmp "$HOME/.par/config.json" "$HOME/original"
  python3 - "$MOCK_LOG" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    body = json.loads(line).get('body') or {}
    if isinstance(body, str):
        body = json.loads(body) if body.strip() else {}
    for msg in body.get('messages', []):
        if msg.get('role') == 'user':
            assert '/permissions' not in str(msg), msg
PY
}

test_permission_files() {
  start_daily
  tmux_spawn
  tmux_wait_for 'Custom Bash Full · edits Ask'
  permissions_pick Ask
  tmux_wait_for 'Ask │'
  tmux_send 'M4_write review.txt'
  tmux_wait_for 'Review write'
  tmux_key s
  tmux_wait_for 'Future edits'
  tmux_key y
  tmux_wait_for 'Custom Bash Ask · edits Full'
  [ ! -f review.txt ] || fail 's auto-approved pending edit'
  tmux_key n
  tmux_wait_for 'DONE_M4_write review.txt'
  permissions_pick Ask
  tmux_wait_for 'Ask │'
  tmux_send 'M4_write next.txt'
  tmux_wait_for 'Review write'
  tmux_key y
  tmux_wait_for 'DONE_M4_write next.txt'
  permissions_pick Full
  tmux_wait_for 'Enable full access'
  tmux_key y
  tmux_send 'M4_write review.txt'
  tmux_wait_for 'Review write'
  tmux_key y
  tmux_wait_for 'DONE_M4_write review.txt'
  permissions_pick Restore
  tmux_wait_for 'Commands can delete'
  tmux_key y
  tmux_wait_for 'Custom Bash Full · edits Ask'
  permissions_pick Protected
  tmux_wait_for 'select to change'
  tmux_assert_contains 'review.txt'
  tmux_assert_contains 'excluded'
  tmux_key Enter
  tmux_wait_for 'Remove this file'
  tmux_key n
  [ "$(sql 'SELECT COUNT(*) FROM par_code_review_paths')" = 1 ] || fail 'cancel removed file'
  permissions_pick Protected
  tmux_wait_for 'select to change'
  tmux_key Enter
  tmux_wait_for 'Remove this file'
  tmux_key y
  [ "$(sql 'SELECT COUNT(*) FROM par_code_review_paths')" = 0 ] || fail 'still protected'
  permissions_pick Full
  tmux_wait_for 'Enable full access'
  tmux_key y
  tmux_wait_for 'Full │'
  tmux_kill
  tmux_spawn '-c'
  tmux_wait_for 'Custom Bash Full · edits Ask'
  tmux_send 'M4_write restart.txt'
  tmux_wait_for 'Review write'
  [ ! -f restart.txt ] || fail 'reopened session inherited elevation'
}

test_undo_link() {
  start_daily
  echo original >a.txt
  tmux_spawn
  tmux_wait_for '›'
  tmux_send M1_first
  tmux_wait_for 'Checks not run'
  echo manual >a.txt
  ln -s a.txt link.txt
  tmux_send '/undo file link.txt'
  tmux_wait_for 'refusing symlink path'
  tmux_send '/undo'
  tmux_wait_for 'Manual edits'
  tmux_assert_contains 'Remove.*link.txt'
  tmux_key y
  tmux_wait_for 'restored 2 file'
  [ ! -L link.txt ] && [ "$(cat a.txt)" = original ] || fail 'wrong link restore'
}

test_decline_without_preview() {
  start_daily
  python3 -c 'open("large.txt","w").write("q"*1000001)'
  cp large.txt "$HOME/original"
  tmux_spawn
  tmux_wait_for 'Custom Bash Full · edits Ask'
  tmux_send 'M4_write large.txt'
  tmux_wait_for 'without a diff preview'
  tmux_key n
  tmux_wait_for 'DONE_M4_write large.txt'
  tmux_wait_for '\[turn\]'
  local sid
  sid="$(sql 'SELECT session_id FROM par_code_review_paths')"
  [ -n "$sid" ] || fail 'no protection after rejecting large write'
  for stage in current reopened; do
    if [ "$stage" = reopened ]; then
      tmux_kill
      tmux_spawn "--continue $sid"
      tmux_wait_for 'Custom Bash Full · edits Ask'
    fi
    permissions_pick Full
    tmux_wait_for 'Enable full access'
    tmux_key y
    tmux_wait_for 'Full │'
    tmux_send 'M4_write2 large.txt'
    tmux_wait_for 'without a diff preview'
    tmux_key n
    tmux_wait_for 'DONE_M4_write2 large.txt'
    cmp large.txt "$HOME/original" || fail 'protected file was modified'
  done
}

stop_then_save() {
  tmux_wait_for 'automation paused'
  local count="$(requests)"
  tmux_key c
  tmux_wait_for 'automation stopped'
  sql "DROP TRIGGER block_save"
  tmux_key r
  tmux_wait_for 'Conversation saved. Automation stopped'
  tmux_send '/session'
  tmux_wait_for 'Turns:'
  [ "$(requests)" = "$count" ] || fail 'automation continued after stop'
}

test_stop_queued() {
  start_daily
  par_cli ask M1_seed >"$HOME/answer"
  tmux_spawn -c
  tmux_wait_for 'DONE_M1_seed'
  block_save
  tmux_send M1_hold_slash
  local deadline=$((SECONDS + 10))
  until grep -q M1_hold_slash "$MOCK_LOG"; do
    (( SECONDS < deadline )) || fail 'missing request'
    sleep "$POLL_INTERVAL"
  done
  tmux_send M1_queued
  tmux_wait_for 'queued.*M1_queued'
  tmux_send '/checkpoint'
  tmux_wait_for '/checkpoint'
  touch "$MOCK_LOG.go"
  stop_then_save
  tmux_assert_not_contains '\[checkpoint\] saving|checkpoint stored|checkpoint failed'
  tmux_send M1_barrier
  tmux_wait_for 'DONE_M1_barrier'
  [ "$(requests)" = 3 ] || fail 'queued prompt ran after stop'
}

test_stop_plan() {
  start_daily
  par_cli ask M1_seed >"$HOME/answer"
  tmux_spawn -c
  tmux_wait_for 'DONE_M1_seed'
  block_save
  tmux_send /plan
  tmux_wait_for 'Switched to PLAN'
  tmux_send M1_plan
  stop_then_save
  [ "$(requests)" = 2 ] || fail 'ran plan completion after stop'
  [ -z "$(find .par -type f -name '*.md')" ] || fail 'plan written after stop'
}

test_case 'undo removes link without selecting its target' test_undo_link
test_case 'stop cancels queued prompts and commands' test_stop_queued
test_case 'stop prevents automatic plan completion' test_stop_plan
test_case 'declined file without preview stays protected' test_decline_without_preview
test_case 'M4 live switching and goal verification' test_switch
test_case 'M4 edit override, protected paths and restart' test_permission_files
test_case 'turn report uses real command exits' test_turn_report
test_case 'undo previews, cancellation and file selection' test_review_undo
test_case 'history and two interrupted runs, keyboard only' test_multiple_runs
test_case 'reopen 3000 messages and jump to either end' test_long_history
test_case 'reopen 82 messages, page up and send once' test_history
test_case 'cancel B, send to A, restore B without invoking' test_cancel_restore
test_case 'a deleted session cannot be recreated by retry' test_deleted
test_case 'scoped recovery and one-shot save failure' test_recovery
test_case 'partial review, save retries, queue and restart' test_selection
test_case 'script write guard and paused goal verification' test_goal
run_tests "$@"
