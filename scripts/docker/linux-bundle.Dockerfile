# linux-bundle.Dockerfile — build par-code on a glibc 2.28 manylinux image.
#
# Produces a portable Linux x86_64 tarball:
#   par-v<VERSION>-linux-x64.tar.gz
#     par                — the binary (RPATH=$ORIGIN)
#     libsqlite3.so.0    — bundled sqlite3 (sqlite3-ocaml linkage)
#     libgmp.so.10       — bundled gmp (mirage-crypto-rng linkage)
#     vec0.so            — sqlite-vec loadable extension (semantic memory)
#
# PAR 0.22 / Eio 1.7 requires uring >= 2.15.1. Pinning the old uring 2.7.0
# would force the solver back to Eio 1.3 and no longer compiles par-code.
# manylinux_2_28 keeps the same glibc 2.28 user baseline while supplying a
# modern compiler and kernel headers for liburing. CI pins each architecture
# by image digest through BUILDER_IMAGE.
#
# Usage:
#   docker build --build-arg VERSION=v0.2.1 \
#     -f scripts/docker/linux-bundle.Dockerfile \
#     --output type=local,dest=artifacts/ .
#
# Or in CI: docker cp the /tmp/par-v*.tar.gz* out of the container.

# ---------------------------------------------------------------------------
# Stage 1: full build environment
# ---------------------------------------------------------------------------
ARG BUILDER_IMAGE=quay.io/pypa/manylinux_2_28_x86_64@sha256:a68affc83eb85ea2d53c3ae9a72166148da53633b0a0e78b09b4ada08d958f5e
FROM ${BUILDER_IMAGE} AS builder

# sqlite3 is NOT installed from OS packages; we build from amalgamation below.
RUN dnf install -y \
      gcc gcc-c++ make patch m4 perl git curl tar gzip unzip bzip2 diffutils \
      gmp-devel \
      zlib-devel \
      kernel-headers \
      liburing-devel \
      patchelf \
    && dnf clean all

# Build sqlite3 from amalgamation with FTS5 + JSON1 enabled.
# The OS-package sqlite3 (sqlite-devel) may or may not include FTS5
# depending on the distro; building from amalgamation guarantees it.
COPY scripts/sqlite-amalgamation.version /tmp/sqlite-amalgamation.version
RUN SQLITE_VERSION=$(grep -E '^[0-9]+' /tmp/sqlite-amalgamation.version 2>/dev/null | head -1 | tr -d '[:space:]' || echo "3460000") && \
    curl -fsSL "https://www.sqlite.org/2024/sqlite-amalgamation-${SQLITE_VERSION}.zip" -o /tmp/sqlite3.zip && \
    unzip -q /tmp/sqlite3.zip -d /tmp/sqlite3-src && \
    cd /tmp/sqlite3-src/sqlite-amalgamation-* && \
    gcc -O2 -fPIC -shared \
      -Wl,-soname,libsqlite3.so.0 \
      -DSQLITE_ENABLE_FTS5 \
      -DSQLITE_DEFAULT_FILE_PERMISSIONS=0600 \
      -DSQLITE_ENABLE_JSON1 \
      -DSQLITE_THREADSAFE=1 \
      -DSQLITE_DEFAULT_MEMSTATUS=0 \
      -DSQLITE_USE_ALLOCA \
      sqlite3.c -o /usr/local/lib/libsqlite3.so.0 -lpthread -ldl && \
    ln -sf /usr/local/lib/libsqlite3.so.0 /usr/local/lib/libsqlite3.so && \
    cp sqlite3.h sqlite3ext.h /usr/local/include/ && \
    mkdir -p /usr/local/lib/pkgconfig && \
    printf 'prefix=/usr/local\nexec_prefix=${prefix}\nlibdir=${exec_prefix}/lib\nincludedir=${prefix}/include\n\nName: SQLite\nDescription: SQL database engine library\nVersion: 3.46.0\nLibs: -L${libdir} -lsqlite3\nCflags: -I${includedir}\n' \
      > /usr/local/lib/pkgconfig/sqlite3.pc && \
    ldconfig && \
    rm -rf /tmp/sqlite3.zip /tmp/sqlite3-src /tmp/sqlite-amalgamation.version

# Make the amalgamation-built sqlite3 discoverable by pkg-config for ALL
# subsequent RUN commands (opam pin, opam install, dune build).
# Without this, conf-sqlite3 fails because it can't find sqlite3.pc.
ENV PKG_CONFIG_PATH=/usr/local/lib/pkgconfig:${PKG_CONFIG_PATH}

# opam binary (pinned to 2.1.5 stable). Architecture-aware for x86_64 + aarch64.
RUN OPAM_ARCH=$(uname -m | sed 's/aarch64/arm64/') && \
    curl -fsSL "https://github.com/ocaml/opam/releases/download/2.1.5/opam-2.1.5-${OPAM_ARCH}-linux" \
      -o /usr/local/bin/opam && \
    chmod +x /usr/local/bin/opam

# OCaml switch. --disable-sandboxing: bubblewrap + Docker is unreliable.
# opam 2.1.5 rejects 'switch create NAME VER --packages=X' (can't mix
# positional version + --packages); use --packages with ocaml.VER instead.
RUN opam init --disable-sandboxing -y --bare --no-setup && \
    opam switch create default --packages=ocaml-variants,ocaml.5.4.0 -y && \
    eval $(opam env --switch=default)

# Pin PAR to its release tag rather than a branch tip so repeated builds of one
# par-code tag use the same SDK. Do not pin uring: Eio 1.7 needs >= 2.15.1.
RUN eval $(opam env --switch=default) && \
    opam pin add par https://github.com/jcz2020/par.git#v0.23.0-beta.20261219 -y; \
    rc=$?; \
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 31 ]; then exit "$rc"; fi

# Copy par-code source into the build context.
COPY . /src/par-code
WORKDIR /src/par-code

# Install par-code deps and build.
# PKG_CONFIG_PATH ensures conf-sqlite3 and sqlite3-ocaml's discover.ml
# find the amalgamation-built libsqlite3 at /usr/local/lib/pkgconfig/sqlite3.pc.
RUN eval $(opam env --switch=default) && \
    export PKG_CONFIG_PATH="/usr/local/lib/pkgconfig:${PKG_CONFIG_PATH:-}" && \
    opam install . --deps-only --with-test -y && \
    dune build

# ---------------------------------------------------------------------------
# Stage 2: bundle binary + shared libs, patch RPATH, package tarball.
# ---------------------------------------------------------------------------
ARG VERSION=dev

RUN mkdir -p /out && \
    cp _build/default/bin/main.exe /out/par && \
    cp _build/default/bin/vec0.so /out/ && \
    cp /usr/local/lib/libsqlite3.so.0 /out/ && \
    cp /usr/lib64/libgmp.so.10 /out/ && \
    chmod +x /out/par

RUN patchelf --set-rpath '$ORIGIN' /out/par

RUN readelf -d /out/par | grep -E 'RUNPATH|RPATH' | grep -q '\$ORIGIN' || \
    { echo "ERROR: RPATH patch failed"; exit 1; }

RUN ldd /out/par | grep -E 'libsqlite3|libgmp' && \
    echo "Shared library resolution looks correct."

# Package: strip leading 'v' from VERSION (CI passes 'v0.2.1', filenames
# want 'par-v0.2.1' not 'par-vv0.2.1'). Architecture suffix from uname -m.
RUN VER="${VERSION#v}" && \
    ARCH=$(uname -m) && \
    case "$ARCH" in \
      x86_64) SUFFIX="linux-x64" ;; \
      aarch64) SUFFIX="linux-arm64" ;; \
      *) echo "Unsupported arch: $ARCH"; exit 1 ;; \
    esac && \
    cd /out && \
    tar czf "/tmp/par-v${VER}-${SUFFIX}.tar.gz" par libsqlite3.so.0 libgmp.so.10 vec0.so && \
    ( cd /tmp && sha256sum "par-v${VER}-${SUFFIX}.tar.gz" ) \
      > "/tmp/par-v${VER}-${SUFFIX}.tar.gz.sha256"
