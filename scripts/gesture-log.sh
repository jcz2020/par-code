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

# Enter the Ubuntu proot once. proot resets HOME to /root and does not keep the
# caller's environment, so the shared Termux home and the overrides are passed
# explicitly.
enter_proot() {
  [ "${PAR_GESTURE_IN_PROOT:-}" = "1" ] && return 1
  command -v proot-distro >/dev/null 2>&1 || return 1
  local shared_home="/data/data/com.termux/files/home"
  [ -d "$shared_home" ] || shared_home="$HOME"
  local env_args=( "HOME=$shared_home" "PAR_GESTURE_IN_PROOT=1" )
  [ -n "${PAR_GESTURE_LOG:-}" ] && env_args+=( "PAR_GESTURE_LOG=$PAR_GESTURE_LOG" )
  [ -n "${PAR_BIN:-}" ] && env_args+=( "PAR_BIN=$PAR_BIN" )
  [ -n "${PAR_GESTURE_SKIP_VERSION:-}" ] && env_args+=( "PAR_GESTURE_SKIP_VERSION=$PAR_GESTURE_SKIP_VERSION" )
  say "entering the Ubuntu proot..."
  exec proot-distro login ubuntu -- /usr/bin/env "${env_args[@]}" /bin/bash "$script_path" "$@"
}

# ── find par ────────────────────────────────────────────────────────────
# Candidates in order; the first one that already reports the wanted version
# wins, so a fresh repo build is preferred over an older installed par (which
# would otherwise drag the user through a long upgrade).
par_candidates() {
  [ -n "${PAR_BIN:-}" ] && [ -x "${PAR_BIN}" ] && printf '%s\n' "${PAR_BIN}"
  command -v par 2>/dev/null || true
  [ -x "$HOME/.par/bin/par" ] && printf '%s\n' "$HOME/.par/bin/par"
  local project_bin
  project_bin="$(cd "$(dirname "$script_path")/.." && pwd)/_build/default/bin/main.exe"
  [ -x "$project_bin" ] && printf '%s\n' "$project_bin"
  return 0
}

runs_here() { "$1" --version >/dev/null 2>&1; }
has_version() {
  "$1" --version 2>/dev/null | head -n 1 | grep -q "$want_version"
}

find_par() {
  local c fallback=""
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    if runs_here "$c"; then
      if has_version "$c"; then
        printf '%s' "$c"
        return 0
      fi
      [ -z "$fallback" ] && fallback="$c"
    fi
  done <<EOF
$(par_candidates)
EOF
  [ -n "$fallback" ] && { printf '%s' "$fallback"; return 0; }
  return 1
}

# Termux has no par of its own: hop into the Ubuntu proot once.
if ! find_par >/dev/null 2>&1; then
  if enter_proot; then :; fi
  say "ERROR: par not found."
  say "Install it first (par upgrade / install.sh) or pass PAR_BIN=/path/to/par."
  exit 1
fi

bin="$(find_par)"

# The build artifact on the shared filesystem is a Linux binary; on Termux the
# host cannot execute it. Probe once and hop into the Ubuntu proot instead of
# misreading the failure as a stale version.
if ! "$bin" --version >/dev/null 2>&1; then
  if enter_proot; then :; fi
  say "ERROR: cannot execute $bin here "
  say "(and no proot-distro fallback). Pass PAR_BIN=/path/to/a working par."
  exit 1
fi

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
