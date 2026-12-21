#!/usr/bin/env bash
# Core harness primitives for par-code integration tests.
# Provides: isolation, one-shot CLI exec, tmux REPL control, assertions.

source "$(dirname "${BASH_SOURCE[0]}")/config.sh"

# ── Isolation ──────────────────────────────────────────────────────────

TEST_HOME=""
SESSION_ID=""

setup_home() {
  # macOS $TMPDIR lives under /private/var, which is intentionally a
  # workspace-sensitive prefix. Keep integration projects in /tmp instead.
  TEST_HOME="$(mktemp -d /tmp/par-test-home.XXXXXX)"
  export HOME="$TEST_HOME"
  export PAR_NO_UPDATE_CHECK=1
  export PAR_NO_MODEL_REFRESH=1
  export PAR_NO_AUTO_EXTRACT=1
  export PAR_NO_CHECKPOINT=1
  export PAR_EMBEDDING_AUTO_DETECT=0
  write_dummy_config
}

teardown_home() {
  [ -n "$SESSION_ID" ] && tmux kill-session -t "$SESSION_ID" 2>/dev/null || true
  [ -n "$TEST_HOME" ] && rm -rf "$TEST_HOME" 2>/dev/null || true
}

# ── One-shot CLI exec (no tmux) ────────────────────────────────────────

par_cli() {
  "$PAR_BIN" "$@"
}

# ── tmux REPL primitives ───────────────────────────────────────────────

tmux_spawn() {
  command -v tmux >/dev/null 2>&1 || { echo "SKIP: tmux not installed" >&2; exit 0; }
  local extra_args="${1:-}"
  SESSION_ID="par-$$-$RANDOM"
  tmux kill-session -t "$SESSION_ID" 2>/dev/null || true
  # v0.18.11: quote both paths. A checkout under "Mobile Documents" made every
  # REPL test time out because the unquoted command split at the first space.
  local vec_env="PAR_VEC_EXTENSION_PATH=$(printf '%q' "${PAR_VEC_EXTENSION_PATH:-}")"
  tmux new-session -d -s "$SESSION_ID" -x 200 -y 50 \
    "env TERM=screen-256color HOME=$(printf '%q' "$HOME") PAR_NO_UPDATE_CHECK=1 PAR_NO_MODEL_REFRESH=1 PAR_NO_AUTO_EXTRACT=${PAR_NO_AUTO_EXTRACT:-1} PAR_NO_CHECKPOINT=${PAR_NO_CHECKPOINT:-1} PAR_EMBEDDING_AUTO_DETECT=${PAR_EMBEDDING_AUTO_DETECT:-1} $vec_env $(printf '%q' "$PAR_BIN") $extra_args"
}

tmux_wait_for() {
  local pattern="$1" timeout="${2:-$PROMPT_TIMEOUT}"
  local deadline=$((SECONDS + timeout))
  until tmux capture-pane -t "$SESSION_ID" -p 2>/dev/null | grep -qE "$pattern"; do
    if (( SECONDS >= deadline )); then
      echo "FAIL: timeout waiting for: $pattern" >&2
      tmux capture-pane -t "$SESSION_ID" -p >&2 2>/dev/null || true
      # #58: `return 1` was invisible to a test function called from an
      # `if` condition (errexit is suppressed there), so a timed-out wait let
      # the rest of the test run and the runner counted it PASS. `fail` exits
      # the subshell, which the runner now also checks by exit status.
      fail "timeout waiting for: $pattern"
    fi
    sleep "$POLL_INTERVAL"
  done
}

tmux_send() {
  tmux send-keys -t "$SESSION_ID" "$1" Enter
}

# A bare key (no Enter): PPage, End, C-o, ... — used when a test has to move
# through output that no longer fits one pane.
tmux_key() {
  tmux send-keys -t "$SESSION_ID" "$1"
  sleep 0.3
}

tmux_capture() {
  tmux capture-pane -t "$SESSION_ID" -p 2>/dev/null
}

tmux_resize() {
  local cols="$1" rows="$2"
  tmux resize-window -t "$SESSION_ID" -x "$cols" -y "$rows"
  sleep 0.3
}

tmux_kill() {
  [ -n "$SESSION_ID" ] && tmux kill-session -t "$SESSION_ID" 2>/dev/null || true
  SESSION_ID=""
}

# ── Assertions ─────────────────────────────────────────────────────────

assert_contains() {
  local pattern="$1"
  # Drain stdin into a file, then match against the file. The previous form
  # (`input="$(cat)"` inside a pipeline, then `echo | grep -q`) nested two
  # pipes and intermittently lost part of the child's output — which showed
  # up as config_set_test flakes. The product was proven correct: the same
  # command captured through a plain command substitution always produced the
  # full output.
  local tmp
  tmp="$(mktemp)"
  cat > "$tmp"
  if ! grep -qiE "$pattern" "$tmp"; then
    rm -f "$tmp"
    fail "expected pattern not found: $pattern"
  fi
  rm -f "$tmp"
}

assert_not_contains() {
  local pattern="$1"
  local tmp
  tmp="$(mktemp)"
  cat > "$tmp"
  if grep -qiE "$pattern" "$tmp"; then
    rm -f "$tmp"
    fail "unexpected pattern found: $pattern"
  fi
  rm -f "$tmp"
}

assert_exit_zero() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    fail "expected exit 0, got $rc"
  fi
}

tmux_assert_contains() {
  local pattern="$1"
  if ! tmux_capture | grep -qiE "$pattern"; then
    echo "FAIL: expected in pane: $pattern" >&2
    tmux_capture >&2
    fail "pattern not found in tmux pane: $pattern"
  fi
}

tmux_assert_not_contains() {
  local pattern="$1"
  if tmux_capture | grep -qiE "$pattern"; then
    echo "FAIL: unexpected in pane: $pattern" >&2
    tmux_capture >&2
    fail "unexpected pattern in tmux pane: $pattern"
  fi
}

# ── Pass/Fail ──────────────────────────────────────────────────────────

_TESTS_RUN=0
_TESTS_PASSED=0
_TESTS_FAILED=0

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

pass() {
  : # individual test functions call exit 0 on success
}

# ── Test registration & runner ─────────────────────────────────────────

declare -a _TEST_NAMES=()
declare -a _TEST_FUNCS=()

test_case() {
  _TEST_NAMES+=("$1")
  _TEST_FUNCS+=("$2")
}

run_tests() {
  local filter="${1:-}"
  local total=0 passed=0 failed=0
  for i in "${!_TEST_NAMES[@]}"; do
    local name="${_TEST_NAMES[$i]}"
    local func="${_TEST_FUNCS[$i]}"
    if [ -n "$filter" ] && ! echo "$name" | grep -qE "$filter"; then
      continue
    fi
    total=$((total + 1))
    printf "  %-50s " "$name"
    # #58: run the case with its output captured and judge the EXIT STATUS.
    # The old `if ( "$func" )` form suppressed errexit inside the function, so
    # a helper that only did `return 1` (tmux_wait_for) let the rest of the
    # case run and a later success made the runner print PASS after a FAIL:
    # line. A FAIL: marker in the output is treated as failure too.
    local out rc had_e=0
    # Bash propagates an ignored-errexit context (from `if` / `||` /
    # command substitution in a condition) into subshells, which would make
    # `( set -e; ... )` ignore helper failures. Pause errexit only around
    # the capture, keep it on inside the case subshell, restore it after,
    # and judge rc below so failures never abort or get swallowed.
    case "$-" in *e*) had_e=1 ;; esac
    set +e
    out="$( ( set -e; "$func" ) 2>&1 )"
    rc=$?
    [ "$had_e" -eq 1 ] && set -e
    if [ "$rc" -eq 0 ] && ! printf '%s\n' "$out" | grep -q '^FAIL:'; then
      echo "PASS"
      passed=$((passed + 1))
    else
      echo "FAIL"
      failed=$((failed + 1))
      if [ -n "$out" ]; then
        printf '%s\n' "$out" | sed 's/^/    /'
      fi
    fi
  done
  echo ""
  echo "Results: $passed passed, $failed failed, $total total"
  [ "$failed" -eq 0 ]
}
