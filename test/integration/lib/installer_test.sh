#!/usr/bin/env bash
# Installer e2e without a network: source install.sh's function section and
# exercise the same staging/rollback/checksum code the published script runs.
set -euo pipefail
source "$(dirname "$0")/../lib/config.sh"
source "$(dirname "$0")/../lib/harness.sh"

INSTALLER="$PROJECT_ROOT/scripts/install.sh"

# shellcheck disable=SC1090
eval "$(sed -n '1,/^# CLI flags/p' "$INSTALLER")"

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
  echo "vec" > "$src/vec0.dylib"
  ( cd "$HOME/src" && python3 -m zipfile -c "$HOME/pkg.zip" "par-9.9.9-darwin-arm64" )
  (
    PREFIX="$prefix"
    PLATFORM="darwin-arm64"
    _asset="$HOME/pkg.zip"
    install_binary "$_asset"
  ) >/dev/null
  [ "$("$prefix/bin/par" --version)" = "par 9.9.9" ] || fail "nested zip did not install"
  [ -f "$prefix/bin/libsqlite3.0.dylib" ] || fail "nested dylib missing"
  [ -f "$prefix/bin/vec0.dylib" ] || fail "nested vec0 dylib missing"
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

test_source_archive_preferred() {
  setup_home; trap teardown_home EXIT
  local asset="$HOME/source.tar.gz" payload="$HOME/payload"
  printf 'source-payload' > "$payload"
  local hash
  hash="$(sha256_file "$payload")"
  (
    _mirror="example.invalid"
    curl() {
      local out="" url=""
      while [ $# -gt 0 ]; do
        case "$1" in
          -o) out="$2"; shift 2 ;;
          --retry|--retry-delay) shift 2 ;;
          -*) shift ;;
          *) url="$1"; shift ;;
        esac
      done
      case "$url" in
        *.sha256) printf '%s  %s\n' "$hash" "par-v9.9.9-source.tar.gz" > "$out" ;;
        *par-v9.9.9-source.tar.gz) cp "$payload" "$out" ;;
        *) return 22 ;;
      esac
    }
    download_source_archive "v9.9.9" "$asset"
  ) > "$HOME/source-install.log" 2>&1 || fail "source archive was not accepted"
  cmp -s "$payload" "$asset" || fail "source archive payload changed"
  grep -q "checksum verified" "$HOME/source-install.log" \
    || fail "source archive was not checksum-verified"
}

test_source_archive_install_path() {
  setup_home; trap teardown_home EXIT
  mkdir -p "$HOME/pkg/par-code-0.0.1"
  printf '(lang dune 3.17)\n(par (>= 0.0.0))\n' \
    > "$HOME/pkg/par-code-0.0.1/dune-project"
  tar -czf "$HOME/source.tar.gz" -C "$HOME/pkg" par-code-0.0.1
  local hash
  hash="$(sha256_file "$HOME/source.tar.gz")"
  (
    TAG="v0.0.1"
    _mirror="example.invalid"
    PREFIX="$HOME/prefix"
    mkdir -p "$HOME/prefix/bin"
    git() { printf 'GIT_CALLED\n' >> "$HOME/git-calls.log"; }
    curl() {
      local out="" url=""
      while [ $# -gt 0 ]; do
        case "$1" in
          -o) out="$2"; shift 2 ;;
          --retry|--retry-delay) shift 2 ;;
          -*) shift ;;
          *) url="$1"; shift ;;
        esac
      done
      case "$url" in
        *.sha256) printf '%s  %s\n' "$hash" "par-v0.0.1-source.tar.gz" > "$out" ;;
        *par-v0.0.1-source.tar.gz) cp "$HOME/source.tar.gz" "$out" ;;
        *) return 22 ;;
      esac
    }
    ensure_opam() { :; }
    ensure_system_libs() { :; }
    opam() { return 0; }
    dune() {
      mkdir -p _build/default/bin
      printf '#!/bin/sh\necho par 0.0.1\n' > _build/default/bin/main.exe
      chmod +x _build/default/bin/main.exe
      printf 'vec' > _build/default/bin/vec0.so
      printf 'vec' > _build/default/bin/vec0.dylib
    }
    sqlite3() { return 1; }
    install_from_source
  ) > "$HOME/archive-install.log" 2>&1 || fail "verified source archive path failed"
  [ ! -e "$HOME/git-calls.log" ] \
    || fail "verified source archive path still invoked git clone"
  [ -x "$HOME/prefix/bin/par" ] \
    || fail "verified source archive path did not install a binary"
  [ -f "$HOME/prefix/bin/vec0.so" ] \
    || fail "verified source archive path did not install vec0 extension"
  [ "$("$HOME/prefix/bin/par" --version)" = "par 0.0.1" ] \
    || fail "verified source archive installed the wrong binary"
  ! grep -q "source not checksum-verified" "$HOME/archive-install.log" \
    || fail "verified source archive path emitted the fallback warning"
  grep -q "extracting verified source archive" "$HOME/archive-install.log" \
    || fail "verified source archive was not extracted"
}

test_source_archive_fallback() {
  setup_home; trap teardown_home EXIT
  local asset="$HOME/missing.tar.gz"
  if (
    _mirror="example.invalid"
    curl() { return 22; }
    download_source_archive "v0.0.1" "$asset"
  ) >/dev/null 2>&1; then
    fail "a missing source archive must return to the fallback"
  fi
  [ ! -f "$asset" ] || fail "a missing source archive left a file behind"
}

test_source_clone_fallback_warns() {
  setup_home; trap teardown_home EXIT
  local log="$HOME/fallback.log"
  (
    TAG="v0.0.1"
    _mirror="example.invalid"
    PREFIX="$HOME/prefix"
    download_source_archive() { return 1; }
    ensure_opam() { :; }
    ensure_system_libs() { :; }
    git() {
      local last
      for last; do :; done
      printf '%s\n' "$*" >> "$HOME/git-calls.log"
      mkdir -p "$last"
      printf '(lang dune 3.17)\n(par (>= 0.0.0))\n' > "$last/dune-project"
    }
    opam() { return 0; }
    dune() {
      mkdir -p _build/default/bin
      printf '#!/bin/sh\necho par 0.0.1\n' > _build/default/bin/main.exe
      chmod +x _build/default/bin/main.exe
      printf 'vec' > _build/default/bin/vec0.so
      printf 'vec' > _build/default/bin/vec0.dylib
    }
    sqlite3() { return 1; }
    install_from_source
  ) > "$log" 2>&1
  grep -q "source not checksum-verified" "$log" \
    || fail "git fallback did not warn that the source is unverified"
  grep -q -- "--branch v0.0.1" "$HOME/git-calls.log" \
    || fail "git fallback did not clone the requested tag"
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

test_checksums_source_verifies() {
  setup_home; trap teardown_home EXIT
  mkdir -p "$HOME/scripts"
  cp "$PROJECT_ROOT/scripts/checksums.sh" "$HOME/scripts/checksums.sh"
  printf 'source-payload' > "$HOME/par-v1-source.tar.gz"
  local hash
  hash="$(sha256_file "$HOME/par-v1-source.tar.gz")"
  printf '%s  %s\n' "$hash" "par-v1-source.tar.gz" \
    > "$HOME/checksum-source.tar.gz.txt"
  ( cd "$HOME" && bash scripts/checksums.sh ) >/dev/null
  ( cd "$HOME" && sha256sum -c checksums.txt ) >/dev/null \
    || fail "combined checksums are not machine-verifiable"
  awk 'NF < 2 { exit 1 }' "$HOME/checksums.txt" \
    || fail "checksums.txt contains an entry without a filename"
}

test_case "darwin nested zip"        test_darwin_nested_zip
test_case "smoke failure rolls back" test_smoke_failure_keeps_old_binary
test_case "missing checksum refuses" test_missing_checksum_refuses
test_case "bare checksum fallback"   test_bare_checksums_fallback
test_case "source archive preferred"  test_source_archive_preferred
test_case "source archive install path" test_source_archive_install_path
test_case "source archive fallback"   test_source_archive_fallback
test_case "source clone fallback warns" test_source_clone_fallback_warns
test_case "206 resume accepted"     test_206_resume_accepted
test_case "checksums.sh filenames"   test_checksums_sh_adds_filenames
test_case "checksums source verifies" test_checksums_source_verifies
run_tests "$@"
