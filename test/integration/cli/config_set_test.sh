#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../lib/config.sh"
source "$(dirname "$0")/../lib/harness.sh"

# Columns: field value expected_regex_in_config_show
declare -a FIELDS=(
  "provider anthropic anthropic"
  "api_key sk-test-1234 \\*\\*\\*\\*"
  "model claude-3-haiku claude-3-haiku"
  "persistence memory memory"
  "api_base https://api.test.com https://api.test.com"
  "db_uri /tmp/test.db /tmp/test.db"
  "embedding_base_url https://embed.test.com https://embed.test.com"
  "embedding_model text-embed-001 text-embed-001"
  "embedding_api_key embed-secret \\*\\*\\*\\*"
  "embedding_headers {\"X-Test\":\"value\"} embedding_headers"
  "temperature 0.5 0\\.50"
  "event_retention_days 60 60\\.0"
  "top_p 0.9 0\\.9000"
  "max_iterations 25 25"
  "embedding_dimension 512 512"
  "checkpoint_interval 5 5"
  "context_budget_tokens 50000 50000"
  "context_window_tokens 64000 64000"
  "max_tokens 2048 2048"
  "max_tokens_per_turn 4096 4096"
  "max_total_tokens 50000 50000"
  "parallel_tool_execution true parallel_tool_execution.*true"
  "auto_extract false auto_extract.*false"
  "checkpoint_enabled true checkpoint_enabled.*true"
  "default_mode plan plan"
  "bash_approval auto_project auto_project"
  "verbosity high verbosity.*high"
  "mouse_drag scroll mouse_drag.*scroll"
  "goal_auto_chain false goal_auto_chain.*false"
)

test_all_24_fields_set_and_show() {
  setup_home; trap teardown_home EXIT
  for entry in "${FIELDS[@]}"; do
    local field value pattern
    read -r field value pattern <<< "$entry"
    par_cli config set "$field" "$value" >/dev/null 2>&1 || fail "config set $field $value exited non-zero"
    par_cli config show --all 2>&1 | assert_contains "$pattern" || fail "config show missing $field=$value (pattern: $pattern)"
  done
}

test_set_provider() {
  setup_home; trap teardown_home EXIT
  par_cli config set provider anthropic 2>&1
  par_cli config show --all 2>&1 | assert_contains 'anthropic'
}

test_set_api_key() {
  setup_home; trap teardown_home EXIT
  par_cli config set api_key sk-test-1234 2>&1
  par_cli config show --all 2>&1 | assert_contains '\*\*\*\*'
}

test_set_api_base() {
  setup_home; trap teardown_home EXIT
  par_cli config set api_base https://api.test.com 2>&1
  par_cli config show --all 2>&1 | assert_contains 'api.test.com'
}

test_set_model() {
  setup_home; trap teardown_home EXIT
  par_cli config set model claude-3-haiku 2>&1
  par_cli config show --all 2>&1 | assert_contains 'claude-3-haiku'
}

test_set_persistence() {
  setup_home; trap teardown_home EXIT
  par_cli config set persistence memory 2>&1
  par_cli config show --all 2>&1 | assert_contains 'memory'
}

test_set_db_uri() {
  setup_home; trap teardown_home EXIT
  par_cli config set db_uri /tmp/test.db 2>&1
  par_cli config show --all 2>&1 | assert_contains '/tmp/test.db'
}

test_set_embedding_base_url() {
  setup_home; trap teardown_home EXIT
  par_cli config set embedding_base_url https://embed.test.com 2>&1
  par_cli config show --all 2>&1 | assert_contains 'embed.test.com'
}

test_set_embedding_model() {
  setup_home; trap teardown_home EXIT
  par_cli config set embedding_model text-embed-001 2>&1
  par_cli config show --all 2>&1 | assert_contains 'text-embed-001'
}

test_set_temperature() {
  setup_home; trap teardown_home EXIT
  par_cli config set temperature 0.5 2>&1
  par_cli config show --all 2>&1 | assert_contains '0\.50'
}

test_set_event_retention_days() {
  setup_home; trap teardown_home EXIT
  par_cli config set event_retention_days 60 2>&1
  par_cli config show --all 2>&1 | assert_contains '60\.0'
}

test_set_top_p() {
  setup_home; trap teardown_home EXIT
  par_cli config set top_p 0.9 2>&1
  par_cli config show --all 2>&1 | assert_contains '0\.9000'
}

test_set_max_iterations() {
  setup_home; trap teardown_home EXIT
  par_cli config set max_iterations 25 2>&1
  par_cli config show --all 2>&1 | assert_contains '25'
}

test_set_max_tokens() {
  setup_home; trap teardown_home EXIT
  par_cli config set max_tokens 2048 2>&1
  par_cli config show --all 2>&1 | assert_contains '2048'
}

test_set_embedding_dimension() {
  setup_home; trap teardown_home EXIT
  par_cli config set embedding_dimension 512 2>&1
  par_cli config show --all 2>&1 | assert_contains '512'
}

test_set_checkpoint_interval() {
  setup_home; trap teardown_home EXIT
  par_cli config set checkpoint_interval 5 2>&1
  par_cli config show --all 2>&1 | assert_contains '5'
}

test_set_context_budget_tokens() {
  setup_home; trap teardown_home EXIT
  par_cli config set context_budget_tokens 50000 2>&1
  par_cli config show --all 2>&1 | assert_contains '50000'
}

test_set_parallel_tool_execution() {
  setup_home; trap teardown_home EXIT
  par_cli config set parallel_tool_execution true 2>&1
  par_cli config show --all 2>&1 | assert_contains 'true'
}

test_set_auto_extract() {
  setup_home; trap teardown_home EXIT
  par_cli config set auto_extract false 2>&1
  par_cli config show --all 2>&1 | assert_contains 'false'
}

test_set_checkpoint_enabled() {
  setup_home; trap teardown_home EXIT
  par_cli config set checkpoint_enabled true 2>&1
  par_cli config show --all 2>&1 | assert_contains 'true'
}

test_set_default_mode() {
  setup_home; trap teardown_home EXIT
  par_cli config set default_mode plan 2>&1
  par_cli config show --all 2>&1 | assert_contains 'plan'
}

test_set_bash_approval() {
  setup_home; trap teardown_home EXIT
  par_cli config set bash_approval auto_project 2>&1
  par_cli config show --all 2>&1 | assert_contains 'auto_project'
}

test_set_goal_auto_chain() {
  setup_home; trap teardown_home EXIT
  par_cli config set goal_auto_chain false 2>&1
  par_cli config show --all 2>&1 | assert_contains 'goal_auto_chain.*false'
}

test_bash_approval_invalid_rejected() {
  setup_home; trap teardown_home EXIT
  local output rc=0
  output=$(par_cli config set bash_approval bogus 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "bash_approval bogus should exit non-zero"
  echo "$output" | assert_contains 'Invalid bash_approval'
}

test_clear_top_p_with_none() {
  setup_home; trap teardown_home EXIT
  par_cli config set top_p 0.9 2>&1
  par_cli config show --all 2>&1 | assert_contains '0\.9000'
  par_cli config set top_p none 2>&1
  par_cli config show --all 2>&1 | assert_contains '<default>'
}

test_clear_max_tokens_with_none() {
  setup_home; trap teardown_home EXIT
  par_cli config set max_tokens 2048 2>&1
  par_cli config show --all 2>&1 | assert_contains '2048'
  par_cli config set max_tokens none 2>&1
  par_cli config show --all 2>&1 | assert_contains '<unlimited>'
}

test_clear_api_base_with_none() {
  setup_home; trap teardown_home EXIT
  par_cli config set api_base https://custom.api.com 2>&1
  par_cli config show --all 2>&1 | assert_contains 'custom.api.com'
  par_cli config set api_base none 2>&1
  par_cli config show --all 2>&1 | assert_contains '<default>'
}

test_system_prompt_rejected() {
  setup_home; trap teardown_home EXIT
  local output
  output=$(par_cli config set system_prompt "hello world" 2>&1) || true
  echo "$output" | assert_contains 'multiline|wizard'
}

test_unknown_field_lists_supported() {
  setup_home; trap teardown_home EXIT
  local output
  output=$(par_cli config set bogus_field value 2>&1) || true
  echo "$output" | assert_contains 'Unknown config field'
  echo "$output" | assert_contains 'Supported fields'
  echo "$output" | assert_contains 'provider'
  echo "$output" | assert_contains 'temperature'
  echo "$output" | assert_contains 'context_budget_tokens'
}

test_max_iterations_zero_rejected() {
  setup_home; trap teardown_home EXIT
  local output rc=0
  output=$(par_cli config set max_iterations 0 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "max_iterations 0 should exit non-zero"
  echo "$output" | assert_contains 'must be > 0'
}

test_checkpoint_interval_zero_rejected() {
  setup_home; trap teardown_home EXIT
  local output rc=0
  output=$(par_cli config set checkpoint_interval 0 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "checkpoint_interval 0 should exit non-zero"
  echo "$output" | assert_contains 'must be >= 1'
}

test_context_budget_tokens_500_rejected() {
  setup_home; trap teardown_home EXIT
  local output rc=0
  output=$(par_cli config set context_budget_tokens 500 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "context_budget_tokens 500 should exit non-zero"
  echo "$output" | assert_contains 'must be >= 1000'
}

test_summary_default_hides_advanced() {
  setup_home; trap teardown_home EXIT
  par_cli config show 2>&1 | assert_contains 'provider:'
  par_cli config show 2>&1 | assert_contains 'model:'
  if par_cli config show 2>&1 | grep -qi 'temperature'; then
    fail "summary should not print heavy fields"
  fi
}

test_advanced_preserves_values() {
  setup_home; trap teardown_home EXIT
  par_cli config set temperature 0.42 >/dev/null 2>&1
  par_cli config set max_tokens_per_turn 4096 >/dev/null 2>&1
  par_cli config set max_total_tokens 50000 >/dev/null 2>&1
  par_cli config set embedding_base_url https://custom.example/v1 >/dev/null 2>&1
  par_cli config set embedding_model custom-embed >/dev/null 2>&1
  par_cli config set embedding_dimension 1024 >/dev/null 2>&1
  par_cli config set embedding_api_key embed-secret-123 >/dev/null 2>&1
  par_cli config set embedding_headers '{"X-Embed-Token":"header-secret"}' >/dev/null 2>&1
  local before="$HOME/before-config.json"
  cp "$HOME/.par/config.json" "$before"
  # Every prompt blank means "keep" (the embedding separator defaults to yes
  # because a custom embedding endpoint is configured). There are 20 prompts:
  # temperature, iterations x2, max_tokens, top_p, quotas x2, booleans x3,
  # checkpoint_interval, context_budget, default_mode, bash_approval, sep_embed,
  # embedding base/model/dimension/key/headers.
  printf '%s\n' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '' \
    | par_cli config advanced >/dev/null 2>&1 || fail "config advanced failed"
  cmp -s "$before" "$HOME/.par/config.json" \
    || fail "config advanced all-Enter changed config bytes"
  local out
  out="$(printf '%s\n' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '' '' \
    '{"X-Test\t":"rejected"}' | par_cli config advanced 2>&1)"
  printf '%s\n' "$out" | assert_contains 'Invalid embedding_headers'
  cmp -s "$before" "$HOME/.par/config.json" || fail "wizard changed invalid headers"
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
assert abs(c["temperature"] - 0.42) < 1e-9, c["temperature"]
assert c["max_tokens_per_turn"] == 4096, c["max_tokens_per_turn"]
assert c["max_total_tokens"] == 50000, c["max_total_tokens"]
assert c["embedding_base_url"] == "https://custom.example/v1", c["embedding_base_url"]
assert c["embedding_model"] == "custom-embed", c["embedding_model"]
assert c["embedding_dimension"] == 1024, c["embedding_dimension"]
assert c["embedding_api_key"] == "embed-secret-123", c["embedding_api_key"]
assert c["embedding_headers"] == {"X-Embed-Token": "header-secret"}, c["embedding_headers"]
PY
}

test_advanced_writes_typed_values() {
  setup_home; trap teardown_home EXIT
  par_cli config set temperature 0.42 >/dev/null 2>&1
  par_cli config set embedding_base_url https://custom.example/v1 >/dev/null 2>&1
  par_cli config set embedding_model custom-embed >/dev/null 2>&1
  # The wizard asks 20 questions: temperature, iterations x2, max_tokens, the
  # two quotas, top_p, booleans x3, checkpoint_interval, context_budget,
  # default_mode, bash_approval, the embedding separator, and the embedding
  # base/model/dimension/key/headers. Blank means "keep".
  printf '%s\n' '' '' '' '' '4096' '50000' '' '' '' '' '' '' '' '' '' '' '' '' \
    'embed-secret-typed' '{"X-Typed":"typed-value"}' \
    | par_cli config advanced >/dev/null 2>&1 || fail "config advanced failed"
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
assert abs(c["temperature"] - 0.42) < 1e-9, c["temperature"]
assert c["max_tokens_per_turn"] == 4096, c.get("max_tokens_per_turn")
assert c["max_total_tokens"] == 50000, c.get("max_total_tokens")
assert c["embedding_base_url"] == "https://custom.example/v1", c["embedding_base_url"]
assert c["embedding_model"] == "custom-embed", c["embedding_model"]
assert c["embedding_api_key"] == "embed-secret-typed", c.get("embedding_api_key")
assert c["embedding_headers"] == {"X-Typed": "typed-value"}, c.get("embedding_headers")
PY
  par_cli config show --all 2>&1 | assert_contains 'max_tokens_per_turn:.*4096'
  par_cli config show --all 2>&1 | assert_contains 'max_total_tokens:.*50000'
  par_cli config show --all 2>&1 | assert_not_contains 'embed-secret-typed'
}

test_quota_fields_set_and_clear() {
  setup_home; trap teardown_home EXIT
  par_cli config set max_tokens_per_turn 4096 >/dev/null 2>&1 \
    || fail "set max_tokens_per_turn failed"
  par_cli config set max_total_tokens 50000 >/dev/null 2>&1 \
    || fail "set max_total_tokens failed"
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
assert c["max_tokens_per_turn"] == 4096, c.get("max_tokens_per_turn")
assert c["max_total_tokens"] == 50000, c.get("max_total_tokens")
PY
  par_cli config show --all 2>&1 | assert_contains 'max_tokens_per_turn:.*4096'
  par_cli config show --all 2>&1 | assert_contains 'max_total_tokens:.*50000'
  par_cli config set max_tokens_per_turn none >/dev/null 2>&1 \
    || fail "clear max_tokens_per_turn failed"
  par_cli config set max_total_tokens none >/dev/null 2>&1 \
    || fail "clear max_total_tokens failed"
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
assert c["max_tokens_per_turn"] is None, c.get("max_tokens_per_turn")
assert c["max_total_tokens"] is None, c.get("max_total_tokens")
PY
  local rc=0
  par_cli config set max_tokens_per_turn 0 >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "max_tokens_per_turn 0 should exit non-zero"
}

test_connect_rejects_blank_model() {
  setup_home; trap teardown_home EXIT
  local output rc=0
  output=$(printf '3\ncustom\nhttp://127.0.0.1:9/v1\nopenai\nsk-fake\n\n' | par_cli connect 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "connect with a blank model should fail"
  echo "$output" | assert_contains 'needs a model'
}

test_connect_custom_requires_base() {
  setup_home; trap teardown_home EXIT
  local output rc=0
  output=$(printf '3\ncustom\n\nopenai\nsk-fake\nm\n' | par_cli connect 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "custom connect with a blank base should fail"
  echo "$output" | assert_contains 'needs an API base'
}

test_connect_custom_preset_asks_protocol() {
  setup_home; trap teardown_home EXIT
  printf '3\ncustom\nhttp://127.0.0.1:9/v1\nanthropic\nsk-fake\nm\nu\n' \
    | par_cli connect >/dev/null 2>&1 || fail "custom connect failed"
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
p = c["providers"][-1]
assert p["name"] == "custom"
assert p["api"] == "anthropic"
assert p["api_base"] == "http://127.0.0.1:9/v1"
PY
}

test_set_embedding_api_key_output_masked() {
  setup_home; trap teardown_home EXIT
  local out
  out="$(par_cli config set embedding_api_key embed-secret-123 2>&1)" \
    || fail "config set embedding_api_key failed"
  printf '%s\n' "$out" | assert_contains 'Set embedding_api_key = \*\*\*\*'
  printf '%s\n' "$out" | assert_not_contains 'embed-secret-123'
  par_cli config show --all 2>&1 | assert_contains 'embedding_api_key.*\*\*\*\*'
  par_cli config show --all 2>&1 | assert_not_contains 'embed-secret-123'
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
assert c["embedding_api_key"] == "embed-secret-123", c.get("embedding_api_key")
PY
}

test_embedding_headers_roundtrip_and_mask() {
  setup_home; trap teardown_home EXIT
  local out
  out="$(par_cli config set embedding_headers '{"X-Secret":"header-secret-1","X-Two":"v2"}' 2>&1)" \
    || fail "config set embedding_headers failed"
  printf '%s\n' "$out" | assert_contains 'Set embedding_headers = <headers>'
  printf '%s\n' "$out" | assert_not_contains 'header-secret-1'
  par_cli config show --all 2>&1 | assert_contains 'embedding_headers:.*X-Secret'
  par_cli config show --all 2>&1 | assert_not_contains 'header-secret-1'
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
assert c["embedding_headers"] == {"X-Secret": "header-secret-1", "X-Two": "v2"}, c.get("embedding_headers")
PY
  par_cli config set embedding_headers none >/dev/null 2>&1 \
    || fail "clearing embedding_headers failed"
  par_cli config show --all 2>&1 | assert_contains 'embedding_headers:.*<none>'
}

test_invalid_embedding_headers_preserves_config() {
  setup_home; trap teardown_home EXIT
  par_cli config set embedding_headers '{"X-Test":"ok"}' >/dev/null 2>&1 \
    || fail "initial headers set failed"
  local before rc=0
  before="$(cat "$HOME/.par/config.json")"
  par_cli config set embedding_headers not-json >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "invalid headers JSON must exit non-zero"
  for bad in '[]' '{"X":1}' '{"":"v"}'; do
    rc=0
    par_cli config set embedding_headers "$bad" >/dev/null 2>&1 || rc=$?
    [ "$rc" -ne 0 ] || fail "invalid embedding_headers $bad must exit non-zero"
  done
  for bad in '{"X-Test\t":"new"}' '{"\rX-Test":"new"}'; do
    if par_cli config set embedding_headers "$bad" >/dev/null 2>&1; then
      fail "control characters in a header name must be rejected before trimming"
    fi
  done
  # A CRLF inside a header value would be written into the request verbatim and
  # split it into extra headers, so it must be refused before it is stored.
  rc=0
  par_cli config set embedding_headers \
    "$(printf '{"X-Test":"value\\r\\nX-Injected: injected"}')" >/dev/null 2>&1 || rc=$?
  [ "$rc" -ne 0 ] || fail "embedding_headers with CRLF must exit non-zero"
  [ "$(cat "$HOME/.par/config.json")" = "$before" ] \
    || fail "invalid embedding_headers modified config bytes"
}

test_clear_embedding_dimension_auto() {
  setup_home; trap teardown_home EXIT
  par_cli config set embedding_dimension 512 >/dev/null 2>&1 \
    || fail "set embedding_dimension failed"
  par_cli config set embedding_dimension none >/dev/null 2>&1 \
    || fail "clear embedding_dimension failed"
  par_cli config show --all 2>&1 | assert_contains 'embedding_dimension:.*<auto>'
  python3 - "$HOME/.par/config.json" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
assert c["embedding_dimension"] is None, c.get("embedding_dimension")
PY
}

test_case "summary hides advanced"              test_summary_default_hides_advanced

test_case "connect rejects blank model"         test_connect_rejects_blank_model

test_case "connect custom needs base"          test_connect_custom_requires_base

test_case "connect custom preset protocol"     test_connect_custom_preset_asks_protocol

test_case "advanced keeps values"               test_advanced_preserves_values

test_case "advanced writes typed values"       test_advanced_writes_typed_values

test_case "quota fields set and clear"         test_quota_fields_set_and_clear

test_case "all 24 fields set+show round-trip"  test_all_24_fields_set_and_show

test_case "set provider"                       test_set_provider
test_case "set api_key"                        test_set_api_key
test_case "set api_base"                       test_set_api_base
test_case "set model"                          test_set_model
test_case "set persistence"                    test_set_persistence
test_case "set db_uri"                         test_set_db_uri
test_case "set embedding_base_url"             test_set_embedding_base_url
test_case "set embedding_model"                test_set_embedding_model
test_case "set temperature"                    test_set_temperature
test_case "set event_retention_days"           test_set_event_retention_days
test_case "set top_p"                          test_set_top_p
test_case "set max_iterations"                 test_set_max_iterations
test_case "set max_tokens"                     test_set_max_tokens
test_case "set embedding_dimension"            test_set_embedding_dimension
test_case "set checkpoint_interval"            test_set_checkpoint_interval
test_case "set context_budget_tokens"          test_set_context_budget_tokens
test_case "set parallel_tool_execution"        test_set_parallel_tool_execution
test_case "set auto_extract"                   test_set_auto_extract
test_case "set checkpoint_enabled"             test_set_checkpoint_enabled
test_case "set default_mode"                   test_set_default_mode
test_case "set bash_approval"                  test_set_bash_approval
test_case "set goal_auto_chain"                test_set_goal_auto_chain
test_case "bash_approval invalid rejected"     test_bash_approval_invalid_rejected

test_case "clear top_p with none"              test_clear_top_p_with_none
test_case "clear max_tokens with none"         test_clear_max_tokens_with_none
test_case "clear api_base with none"           test_clear_api_base_with_none

test_case "system_prompt rejected"             test_system_prompt_rejected
test_case "unknown field lists supported"      test_unknown_field_lists_supported

test_case "max_iterations 0 rejected"          test_max_iterations_zero_rejected
test_case "checkpoint_interval 0 rejected"     test_checkpoint_interval_zero_rejected
test_case "context_budget_tokens 500 rejected" test_context_budget_tokens_500_rejected

test_case "embedding api key output masked"     test_set_embedding_api_key_output_masked
test_case "embedding headers roundtrip+mask"    test_embedding_headers_roundtrip_and_mask
test_case "invalid headers preserve config"     test_invalid_embedding_headers_preserves_config
test_case "clear embedding dimension auto"     test_clear_embedding_dimension_auto

run_tests "$@"
