#!/bin/sh
# Concatenate per-target checksum files into a single checksums.txt for the release.
# Used by release.yml's coordinator job after all platform builds upload their
# per-target checksum files as workflow artifacts.
set -eu
cd "$(dirname "$0")/.."
{
  for f in checksum-*.txt; do
    [ -f "$f" ] || continue
    # New per-asset files carry "<hash>  <filename>"; older ones carry a bare
    # hash. Keep a filename (basename only) when present so install.sh can bind
    # the checksum to the asset it downloaded.
    awk 'NF >= 2 { n=$2; sub(/^\*/, "", n); sub(/^.*\//, "", n); print $1 "  " n; next }
         NF == 1 { print $1 }' "$f"
  done
} | sort -u > checksums.txt
echo "Wrote checksums.txt ($(wc -l < checksums.txt) entries)"
