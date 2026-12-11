#!/usr/bin/env bash
# Builds the LLVM-free Crystal front-end compiler (`crystal-frontend.wasm` and
# `crystal-frontend-reactor.wasm`) for `wasm32-wasi` using the pinned toolchain
# fetched and SHA-256-verified by `scripts/wasm32-tools.sh`, then verifies the
# module under `wasmtime`.
#
# Usage:
#   scripts/build_wasm_frontend.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

mkdir -p .build
export CRYSTAL_CACHE_DIR="${CRYSTAL_CACHE_DIR:-$ROOT/.build/crystal-cache}"
mkdir -p "$CRYSTAL_CACHE_DIR"

export WASM32_TOOLS_DIR="${WASM32_TOOLS_DIR:-$ROOT/.wasm32-tools}"
scripts/wasm32-tools.sh
eval "$(scripts/wasm32-tools.sh --env)"

sha256_of() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | cut -d' ' -f1
  else
    sha256sum "$1" | cut -d' ' -f1
  fi
}

realpath_py() {
  python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$1"
}

WASM_LD_REAL="$(realpath_py "$(command -v wasm-ld)")"
WASM_OPT_REAL="$(realpath_py "$(command -v wasm-opt)")"
WASMTIME_REAL="$(realpath_py "$(command -v wasmtime)")"

export CRYSTAL_WASM_LD_SHA256="$(sha256_of "$WASM_LD_REAL")"
export CRYSTAL_WASM_OPT_SHA256="$(sha256_of "$WASM_OPT_REAL")"
WASMTIME_SHA256="$(sha256_of "$WASMTIME_REAL")"

if [ -z "${LLVM_CONFIG:-}" ]; then
  for candidate in /opt/homebrew/opt/llvm@21/bin/llvm-config /opt/homebrew/opt/llvm/bin/llvm-config; do
    if [ -x "$candidate" ]; then
      export LLVM_CONFIG="$candidate"
      break
    fi
  done
fi

if [ ! -x "$ROOT/.build/crystal" ]; then
  HOST_CRYSTAL=""
  if [ -x /opt/homebrew/opt/agent-crystal/libexec/agent-crystal-bin ]; then
    HOST_CRYSTAL="/opt/homebrew/opt/agent-crystal/libexec/agent-crystal-bin"
  else
    for bin_candidate in /opt/homebrew/Cellar/agent-crystal/*/libexec/agent-crystal-bin; do
      if [ -x "$bin_candidate" ]; then
        HOST_CRYSTAL="$bin_candidate"
      fi
    done
  fi
  if [ -z "$HOST_CRYSTAL" ]; then
    HOST_CRYSTAL="$(command -v crystal)"
  fi
  echo "→ Building host fork compiler (.build/crystal) using $HOST_CRYSTAL and $LLVM_CONFIG"
  make crystal LLVM_CONFIG="$LLVM_CONFIG" CRYSTAL="$HOST_CRYSTAL" threads=8
fi

HOST_TRIPLE="$("$LLVM_CONFIG" --host-target)"
LLVM_VER="$("$LLVM_CONFIG" --version)"
NATIVE_LIB_PATH="${CRYSTAL_LIBRARY_PATH:-/opt/homebrew/lib}"

echo "→ Building native LLVM-free frontend (.build/crystal-frontend) for $HOST_TRIPLE"
CRYSTAL_PATH="$ROOT/src" \
LLVM_CONFIG="$LLVM_CONFIG" \
CRYSTAL_LIBRARY_PATH="$NATIVE_LIB_PATH" \
CRYSTAL_CONFIG_TARGET="$HOST_TRIPLE" \
CRYSTAL_CONFIG_LLVM_VERSION="$LLVM_VER" \
CRYSTAL_CONFIG_PATH="$ROOT/src" \
  ./.build/crystal build src/compiler/frontend_main.cr \
  -o .build/crystal-frontend \
  -Dwithout_llvm --release --no-debug

COMMON_WASM_FLAGS=(
  --target wasm32-wasi
  -Dwithout_mt
  -Dwithout_llvm
  -Dfrontend_no_fibers
  -Dwithout_iconv
  -Dwithout_openssl
  -Dwithout_zlib
  --no-debug
)

build_wasm_module() {
  local entry="$1"
  local output="$2"
  shift 2
  echo "→ Building $output from $entry ($*)"
  CRYSTAL_PATH="$ROOT/src" \
  LLVM_CONFIG="$LLVM_CONFIG" \
  CRYSTAL_LIBRARY_PATH="$CRYSTAL_SPEC_WASM32_LIBS" \
  CRYSTAL_CONFIG_TARGET="wasm32-unknown-wasi" \
  CRYSTAL_CONFIG_LLVM_VERSION="$LLVM_VER" \
  CRYSTAL_CONFIG_PATH="/stdlib" \
  CRYSTAL_WASM_LD_SHA256="$CRYSTAL_WASM_LD_SHA256" \
  CRYSTAL_WASM_OPT_SHA256="$CRYSTAL_WASM_OPT_SHA256" \
    ./.build/crystal build "$entry" \
    -o "$output" \
    "${COMMON_WASM_FLAGS[@]}" "$@"
}

# Build --release (-O3); fall back to -O1 only if wasmtime Cranelift rejects post-opt output.
OPT_LEVEL="--release"
build_wasm_module src/compiler/frontend_main.cr .build/crystal-frontend.wasm --release

SMOKE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/wasm-frontend-smoke.XXXXXX")"
trap 'rm -rf "$SMOKE_DIR"' EXIT
mkdir -p "$SMOKE_DIR/work" "$SMOKE_DIR/cache"
printf 'def add(a : Int32, b : Int32) : Int32\n  a + b\nend\n\nputs add(1, 2)\n' > "$SMOKE_DIR/work/ok.cr"
printf 'def add(a : Int32, b : Int32) : Int32\n  a + b\nend\n\nputs add(1, "bad")\n' > "$SMOKE_DIR/work/bad.cr"

if ! wasmtime run -W exceptions=y,max-wasm-stack=1048576 \
  --dir "$ROOT/src::/stdlib" --dir "$SMOKE_DIR/work::/work" --dir "$SMOKE_DIR/cache::/cache" \
  --env CRYSTAL_PATH=/stdlib --env CRYSTAL_CACHE_DIR=/cache \
  .build/crystal-frontend.wasm -Duse_pcre2 --error-format json /work/ok.cr > "$SMOKE_DIR/ok.out" 2> "$SMOKE_DIR/ok.err"; then
  echo "! --release module trapped under wasmtime Cranelift; rebuilding with -O1"
  OPT_LEVEL="-O1"
  build_wasm_module src/compiler/frontend_main.cr .build/crystal-frontend.wasm -O1
  wasmtime run -W exceptions=y,max-wasm-stack=1048576 \
    --dir "$ROOT/src::/stdlib" --dir "$SMOKE_DIR/work::/work" --dir "$SMOKE_DIR/cache::/cache" \
    --env CRYSTAL_PATH=/stdlib --env CRYSTAL_CACHE_DIR=/cache \
    .build/crystal-frontend.wasm -Duse_pcre2 --error-format json /work/ok.cr > "$SMOKE_DIR/ok.out" 2> "$SMOKE_DIR/ok.err"
fi

grep -q '"status":"ok"' "$SMOKE_DIR/ok.out"
grep -q '"warnings":0' "$SMOKE_DIR/ok.out"

set +e
wasmtime run -W exceptions=y,max-wasm-stack=1048576 \
  --dir "$ROOT/src::/stdlib" --dir "$SMOKE_DIR/work::/work" --dir "$SMOKE_DIR/cache::/cache" \
  --env CRYSTAL_PATH=/stdlib --env CRYSTAL_CACHE_DIR=/cache \
  .build/crystal-frontend.wasm -Duse_pcre2 --error-format json /work/bad.cr > "$SMOKE_DIR/bad.out" 2> "$SMOKE_DIR/bad.err"
BAD_STATUS=$?
set -e
test "$BAD_STATUS" -eq 1
grep -q '"line":5' "$SMOKE_DIR/bad.err"

build_wasm_module src/compiler/frontend_reactor.cr .build/crystal-frontend-reactor.wasm -Dwithout_main "$OPT_LEVEL"

gzip -9 -c .build/crystal-frontend.wasm > .build/crystal-frontend.wasm.gz
gzip -9 -c .build/crystal-frontend-reactor.wasm > .build/crystal-frontend-reactor.wasm.gz
if command -v brotli >/dev/null 2>&1; then
  brotli -q 11 -f -o .build/crystal-frontend.wasm.br .build/crystal-frontend.wasm
  brotli -q 11 -f -o .build/crystal-frontend-reactor.wasm .build/crystal-frontend-reactor.wasm
fi

python3 - <<PY > .build/wasm-build-manifest.json
import hashlib, json, os, subprocess

def info(path):
    if not os.path.exists(path):
        return None
    data = open(path, "rb").read()
    return {"bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}

def git_head_or_unknown():
    if not os.path.isdir(".git"):
        return os.environ.get("GIT_HEAD_SHA", "exported-tree")
    try:
        return subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    except Exception:
        return "unknown"

manifest = {
    "git_head": git_head_or_unknown(),
    "opt_level": "$OPT_LEVEL",
    "tools": {
        "wasm_ld_sha256": "$CRYSTAL_WASM_LD_SHA256",
        "wasm_opt_sha256": "$CRYSTAL_WASM_OPT_SHA256",
        "wasmtime_sha256": "$WASMTIME_SHA256",
        "wasmtime_version": subprocess.check_output(["wasmtime", "--version"], text=True).strip(),
        "wasm_opt_version": subprocess.check_output(["wasm-opt", "--version"], text=True).strip(),
    },
    "artifacts": {
        "crystal_frontend_wasm": info(".build/crystal-frontend.wasm"),
        "crystal_frontend_wasm_gz": info(".build/crystal-frontend.wasm.gz"),
        "crystal_frontend_wasm_br": info(".build/crystal-frontend.wasm.br"),
        "crystal_frontend_reactor_wasm": info(".build/crystal-frontend-reactor.wasm"),
        "crystal_frontend_reactor_wasm_gz": info(".build/crystal-frontend-reactor.wasm.gz"),
        "crystal_frontend_reactor_wasm_br": info(".build/crystal-frontend-reactor.wasm.br"),
        "crystal_frontend_native": info(".build/crystal-frontend"),
    },
}
print(json.dumps(manifest, indent=2))
PY

cat .build/wasm-build-manifest.json
