.PHONY: build test clean install dev-deps

# par-code requires the PAR SDK, which is not yet on the public opam repo.
# Install the pinned release first with make dev-deps.

build:
	dune build

test:
	dune runtest

clean:
	dune clean

install: build
	dune install

dev-deps:
	@pin=$$(sed -n 's/.*(par (>= *\([^) ]*\)).*/\1/p' dune-project | head -1); \
	  test -n "$$pin" || { echo "Missing PAR version in dune-project" >&2; exit 1; }; \
	  opam pin add par "https://github.com/jcz2020/par.git#v$$pin" -y
	opam install . --deps-only --with-test
