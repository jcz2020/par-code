#!/usr/bin/env bash
# Upgrade CLI e2e: uninstall must remove the binary it is actually running
# from, not a guessed ~/.par/bin path.
set -euo pipefail
source "$(dirname "$0")/../lib/config.sh"
source "$(dirname "$0")/../lib/harness.sh"

test_uninstall_removes_running_binary() {
  setup_home; trap teardown_home EXIT
  mkdir -p "$HOME/bin"
  cp "$PAR_BIN" "$HOME/bin/par"
  chmod +x "$HOME/bin/par"
  "$HOME/bin/par" upgrade --uninstall >/dev/null 2>&1
  [ ! -e "$HOME/bin/par" ] || fail "uninstall left the running binary in place"
}

test_uninstall_through_symlink() {
  setup_home; trap teardown_home EXIT
  mkdir -p "$HOME/real/bin" "$HOME/links"
  cp "$PAR_BIN" "$HOME/real/bin/par"
  chmod +x "$HOME/real/bin/par"
  ln -s ../real/bin/par "$HOME/links/par"
  "$HOME/links/par" upgrade --uninstall >/dev/null 2>&1
  [ ! -e "$HOME/real/bin/par" ] || fail "uninstall did not remove the real binary"
}

test_case "uninstall removes running binary" test_uninstall_removes_running_binary
test_case "uninstall through symlink"        test_uninstall_through_symlink
run_tests "$@"
