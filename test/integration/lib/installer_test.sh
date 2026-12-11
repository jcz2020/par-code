#!/usr/bin/env bash
# Installer e2e without a network: source install.sh's function section and
# exercise the same staging/rollback/checksum code the published script runs.
set -euo pipefail
source "$(dirname "$0")/../lib/config.sh"
source "$(dirname "$0")/../lib/harness.sh"

INSTALLER="$PROJECT_ROOT/scripts/install.sh"

# shellcheck disable=SC1090
source <(sed -n '1,/^# CLI flags/p' "$INSTALLER")

fake_par() {
  local path="$1" version="$2" status="${3:-0}"
  cat > "$path" <<EOF
#!/bin/sh
echo "par $version"
exit $status
EOF
  chmod +x "$path"
}

test_darwin_nested_zip() {
  setup_home; trap teardown_home EXIT
  local prefix="$HOME/prefix"
  mkdir -p "$prefix/bin"
  fake_par "$prefix/bin/par" "0.0.1"
  local src="$HOME/src/par-9.9.9-darwin-arm64"
  mkdir -p "$src"
  fake_par "$src/par" "9.9.9"
  echo "dylib" > "$src/libsqlite3.0.dylib"
  ( cd "$HOME/src" && python3 -m zipfile -c "$HOME/pkg.zip" "par-9.9.9-darwin-arm64" )
  (
    PREFIX="$prefix"
    PLATFORM="darwin-arm64"
    _asset="$HOME/pkg.zip"
    install_binary "$_asset"
  ) >/dev/null
  [ "$("$prefix/bin/par" --version)" = "par 9.9.9" ] || fail "nested zip did not install"
  [ -f "$prefix/bin/libsqlite3.0.dylib" ] || fail "nested dylib missing"
}

test_smoke_failure_keeps_old_binary() {
  setup_home; trap teardown_home EXIT
  local prefix="$HOME/prefix"
  mkdir -p "$prefix/bin"
  fake_par "$prefix/bin/par" "0.0.1"
  local src="$HOME/bad"
  mkdir -p "$src"
  fake_par "$src/par" "9.9.9" 1
  tar -czf "$HOME/bad.tar.gz" -C "$src" par
  if (
    PREFIX="$prefix"
    PLATFORM="linux-x64"
    _asset="$HOME/bad.tar.gz"
    install_binary "$_asset"
  ) >/dev/null 2>&1; then
    fail "a binary that fails --version must not install"
  fi
  [ "$("$prefix/bin/par" --version)" = "par 0.0.1" ] || fail "old binary was not restored"
}

test_missing_checksum_refuses() {
  setup_home; trap teardown_home EXIT
  local asset="$HOME/asset.tar.gz"
  printf 'payload' > "$asset"
  if (
    curl() { return 22; }
    verify_sha256 "https://example.invalid/par.tar.gz" "$asset"
  ) >/dev/null 2>&1; then
    fail "missing checksum must refuse to install"
  fi
  [ ! -f "$asset" ] || fail "unverified asset was left behind"
}

test_bare_checksums_fallback() {
  setup_home; trap teardown_home EXIT
  local asset="$HOME/asset.tar.gz"
  printf 'payload' > "$asset"
  local hash
  hash="$(sha256_file "$asset")"
  (
    curl() {
      local out="" url=""
      while [ $# -gt 0 ]; do
        case "$1" in
          -o) out="$2"; shift 2 ;;
          -*) shift ;;
          *) url="$1"; shift ;;
        esac
      done
      case "$url" in
        *.sha256) return 22 ;;
        *checksums.txt) printf '%s\n' "$hash" > "$out"; return 0 ;;
        *) return 22 ;;
      esac
    }
    verify_sha256 "https://example.invalid/par.tar.gz" "$asset"
  ) >/dev/null
  [ -f "$asset" ] || fail "verified asset disappeared"
}

test_206_resume_accepted() {
  setup_home; trap teardown_home EXIT
  local dest="$HOME/asset.bin"
  (
    curl() {
      local out=""
      while [ $# -gt 0 ]; do
        case "$1" in
          -o) out="$2"; shift 2 ;;
          -w|--retry-delay) shift 2 ;;
          -*) shift ;;
          *) shift ;;
        esac
      done
      printf 'payload' > "$out"
      printf '206'
    }
    download_asset "https://example.invalid/par" "$dest"
  ) >/dev/null
  [ "$(cat "$dest")" = "payload" ] || fail "206 download did not land"
}

test_checksums_sh_adds_filenames() {
  setup_home; trap teardown_home EXIT
  mkdir -p "$HOME/scripts"
  cp "$PROJECT_ROOT/scripts/checksums.sh" "$HOME/scripts/checksums.sh"
  printf '%s\n' "1111111111111111111111111111111111111111111111111111111111111111" \
    > "$HOME/checksum-linux-x64.txt"
  printf '%s  %s\n' "2222222222222222222222222222222222222222222222222222222222222222" \
    "par-v1-darwin-arm64.zip" > "$HOME/checksum-darwin-arm64.txt"
  ( cd "$HOME" && bash scripts/checksums.sh ) >/dev/null
  grep -q "par-v1-darwin-arm64.zip" "$HOME/checksums.txt" \
    || fail "checksums.txt lost the asset filename"
}

test_case "darwin nested zip"        test_darwin_nested_zip
test_case "smoke failure rolls back" test_smoke_failure_keeps_old_binary
test_case "missing checksum refuses" test_missing_checksum_refuses
test_case "bare checksum fallback"   test_bare_checksums_fallback
test_case "206 resume accepted"     test_206_resume_accepted
test_case "checksums.sh filenames"   test_checksums_sh_adds_filenames
run_tests "$@"
