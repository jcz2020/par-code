#!/usr/bin/env bash
# Record the raw mouse/touch events a terminal sends to par.
#
# One command: checks the par version, points PAR_TUI_EVENT_LOG at a fixed
# file, starts par, and after you quit prints the log path, its line count and
# its tail. Nothing is uploaded: send the printed file back when asked.
#
# Usage:
#   bash scripts/gesture-log.sh
#
# Overrides:
#   PAR_BIN=/path/to/par                 run a specific binary
#   PAR_GESTURE_LOG=/path/file.log       write the log somewhere else
#   PAR_GESTURE_SKIP_VERSION=1           do not require 0.18.9 (for testing)
#
# On Termux this re-enters the Ubuntu proot automatically when par is not on
# PATH. On a Mac it uses the installed par (source build) as-is.

set -eu

script_path="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
want_version="0.18.9"
log_path="${PAR_GESTURE_LOG:-$HOME/par-gesture-events.log}"

say() { printf '%s\n' "$*" >&2; }

# ── find par ────────────────────────────────────────────────────────────
find_par() {
  if [ -n "${PAR_BIN:-}" ] && [ -x "${PAR_BIN}" ]; then
    printf '%s' "${PAR_BIN}"
    return 0
  fi
  if command -v par >/dev/null 2>&1; then
    command -v par
    return 0
  fi
  if [ -x "$HOME/.par/bin/par" ]; then
    printf '%s' "$HOME/.par/bin/par"
    return 0
  fi
  local project_bin
  project_bin="$(cd "$(dirname "$script_path")/.." && pwd)/_build/default/bin/main.exe"
  if [ -x "$project_bin" ]; then
    printf '%s' "$project_bin"
    return 0
  fi
  return 1
}

# Termux has no par of its own: hop into the Ubuntu proot once.
if ! find_par >/dev/null 2>&1; then
  if [ "${PAR_GESTURE_IN_PROOT:-}" != "1" ] && command -v proot-distro >/dev/null 2>&1; then
    say "par not found here — entering the Ubuntu proot..."
    export PAR_GESTURE_IN_PROOT=1
    exec proot-distro login ubuntu -- /bin/bash "$script_path" "$@"
  fi
  say "ERROR: par not found."
  say "Install it first (par upgrade / install.sh) or pass PAR_BIN=/path/to/par."
  exit 1
fi

bin="$(find_par)"

# ── version check ───────────────────────────────────────────────────────
version_line="$("$bin" --version 2>/dev/null | head -n 1)"
case "$version_line" in
  *"$want_version"*) : ;;
  *)
    if [ "${PAR_GESTURE_SKIP_VERSION:-}" = "1" ]; then
      say "WARNING: $version_line — continuing because PAR_GESTURE_SKIP_VERSION=1 (the gesture log may not exist)."
    else
      say "par is not $want_version (got: ${version_line:-unknown})."
      say "Trying 'par upgrade'..."
      if ! "$bin" upgrade; then
        say "ERROR: par upgrade failed; the gesture log needs $want_version. Upgrade manually and rerun."
        exit 1
      fi
      bin="$(find_par)"
      version_line="$("$bin" --version 2>/dev/null | head -n 1)"
      case "$version_line" in
        *"$want_version"*) say "Upgraded: $version_line" ;;
        *)
          say "ERROR: still not $want_version after upgrade (got: ${version_line:-unknown})."
          exit 1
          ;;
      esac
    fi
    ;;
esac

# ── run par with the log on ─────────────────────────────────────────────
mkdir -p "$(dirname "$log_path")"
: > "$log_path"
export PAR_TUI_EVENT_LOG="$log_path"
export PAR_NO_UPDATE_CHECK=1

scratch="$(mktemp -d "${TMPDIR:-/tmp}/par-gesture-XXXXXX")"
cleanup() { rm -rf "$scratch"; }
trap cleanup EXIT

say "──────────────────────────────────────────────────────────────"
say "Gesture log: $log_path"
say "Record each gesture twice, in the transcript area:"
say "  1. finger swipe up/down (normal scrolling)"
say "  2. finger long-press (~1s), then drag"
say "  3. finger tap a tool block/message"
say "  4. real mouse: hold left button and drag over text (if available)"
say "  5. mouse wheel up and down (if available)"
say "Then quit par (/quit or Ctrl-D). The log is printed below."
say "──────────────────────────────────────────────────────────────"

(
  cd "$scratch"
  exec "$bin"
)

# ── after exit ──────────────────────────────────────────────────────────
lines="$(wc -l < "$log_path" 2>/dev/null || printf '0')"
say ""
say "──────────────────────────────────────────────────────────────"
say "Done. Log file: $log_path ($lines events)"
if [ "$lines" -gt 0 ]; then
  say "Last lines:"
  tail -n 12 "$log_path" >&2
else
  say "No mouse events were recorded. That is itself a finding: this terminal"
  say "never sent a mouse report. Send this note plus your terminal name."
fi
say "Send this file back to finish the gesture analysis."
say "──────────────────────────────────────────────────────────────"
