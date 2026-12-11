#!/bin/sh
# Frame-construction benchmark: 100 / 1,000 / 10,000 transcript entries.
set -eu
cd "$(dirname "$0")/.."
dune build bench/bench_frame.exe
exec dune exec -- bench/bench_frame.exe
