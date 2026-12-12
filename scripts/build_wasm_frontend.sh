#!/usr/bin/env bash
# Builds the LLVM-free Crystal front-end compiler (`crystal-frontend.wasm` and
# `crystal-frontend-reactor.wasm`) for `wasm32-wasi` using the pinned toolchain
# fetched and SHA-256-verified by `scripts/wasm32-tools.sh`, verifies the host
# bootstrap compiler (`agent-crystal` / `crystal-alpha`) by version and SHA-256,
# proves `.build/crystal` matches the current `src/` tree before reuse, and
# verifies both WASI modules and compressed artifacts.
#
# Usage:
#   scripts/build_wasm_frontend.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

mkdir -p .build
export CRYSTAL_CACHE_DIR="${CRYSTAL_CACHE_DIR:-$ROOT/.build/crystal-cache}"
mkdir -p "$CRYSTAL_CACHE_DIR"

# shellcheck source=wasm_frontend_host.sh
source "$ROOT/scripts/wasm_frontend_host.sh"
HOST_CRYSTAL="${HOST_CRYSTAL:-/opt/homebrew/opt/agent-crystal/libexec/agent-crystal-bin}"
export LLVM_CONFIG="${LLVM_CONFIG:-/opt/homebrew/opt/llvm@21/bin/llvm-config}"
ACTUAL_BOOTSTRAP_SHA256="$(verified_frontend_pin agent-crystal "$HOST_CRYSTAL")"
LLVM_CONFIG_SHA256="$(verified_frontend_pin llvm-config "$LLVM_CONFIG")"
BOOTSTRAP_VERSION_LINE="$("$HOST_CRYSTAL" --version | head -n 1)"
LLVM_VER="$("$LLVM_CONFIG" --version)"
[[ "$BOOTSTRAP_VERSION_LINE" == "Crystal 1.22.3 "* && "$LLVM_VER" == "21.1.8" ]] || {
  echo "Unexpected bootstrap or LLVM version" >&2
  exit 1
}
HOST_TRIPLE="$("$LLVM_CONFIG" --host-target)"
NATIVE_LIB_PATH="${CRYSTAL_LIBRARY_PATH:-/opt/homebrew/lib}"
STAGE="$(mktemp -d "$ROOT/.build/frontend.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

# Share only the approved archives. The executables and libraries always
# come from a fresh extraction, even when a legacy cache has .sha256 markers.
export WASM32_ARCHIVE_CACHE="${WASM32_TOOLS_DIR:-$ROOT/.wasm32-tools}/archives"
export WASM32_TOOLS_DIR="$STAGE/tools"
scripts/wasm32-tools.sh
tools="$WASM32_TOOLS_DIR"
export CRYSTAL_SPEC_WASM32_LIBS="$tools/wasm-libs"
export PATH="$tools/binaryen/bin:$tools/wasmtime:$tools/wasm-ld:$tools/node/bin:$(dirname "$LLVM_CONFIG"):$PATH"
CRYSTAL_WASM_LD_SHA256="$(verified_frontend_pin wasm-ld "$(command -v wasm-ld)")"
CRYSTAL_WASM_OPT_SHA256="$(verified_frontend_pin wasm-opt "$(command -v wasm-opt)")"
WASMTIME_SHA256="$(verified_frontend_pin wasmtime "$(command -v wasmtime)")"
NODE_SHA256="$(verified_frontend_pin node "$(command -v node)")"
export CRYSTAL_WASM_LD_SHA256 CRYSTAL_WASM_OPT_SHA256

# Bound the LLVM and Binaryen worker counts to two each. The reference
# application and other compiler invocations keep their own defaults.
export CRYSTAL_MEMORY_BUDGET=1600M BINARYEN_CORES=2 GC_FORCE_UNMAP_ON_GCOLLECT=1
prepare_frontend_host "$STAGE"

echo "→ Building native LLVM-free frontend (.build/crystal-frontend) for $HOST_TRIPLE"
CRYSTAL_PATH="$ROOT/src" \
LLVM_CONFIG="$LLVM_CONFIG" \
CRYSTAL_LIBRARY_PATH="$NATIVE_LIB_PATH" \
CRYSTAL_CONFIG_TARGET="$HOST_TRIPLE" \
CRYSTAL_CONFIG_LLVM_VERSION="$LLVM_VER" \
CRYSTAL_CONFIG_PATH="$ROOT/src" \
  ./.build/crystal build src/compiler/frontend_main.cr \
  -o .build/crystal-frontend \
  -Dwithout_llvm --release --no-debug --threads 2 --release-partition-workers 2 --error-on-warnings

COMMON_WASM_FLAGS=(
  --target wasm32-wasi
  -Dwithout_mt
  -Dwithout_llvm
  -Dfrontend_no_fibers
  -Dwithout_iconv
  -Dwithout_openssl
  -Dwithout_zlib
  --no-debug
  --threads 2
  --release-units 16
  --release-partition-workers 2
  --stats
  --error-on-warnings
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

SMOKE_DIR="$STAGE/smoke"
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

echo "→ Verifying WASI command and reactor modules with Node test suite"
node --test --test-concurrency=1 \
  spec/wasm32/build_bundle_spec.mjs \
  spec/wasm32/frontend_build_spec.mjs \
  spec/wasm32/pack_assets_spec.mjs \
  spec/wasm32/crystal_wasi_fs_spec.mjs \
  spec/wasm32/frontend_reactor_spec.mjs

# Remove any previous compressed outputs first so skipped optional compressors
# can never leave stale artifacts behind for the manifest to hash.
rm -f \
  .build/crystal-frontend.wasm.gz \
  .build/crystal-frontend.wasm.br \
  .build/crystal-frontend-reactor.wasm.gz \
  .build/crystal-frontend-reactor.wasm.br

COMMAND_WASM_SHA256="$(sha256_of .build/crystal-frontend.wasm)"
REACTOR_WASM_SHA256="$(sha256_of .build/crystal-frontend-reactor.wasm)"

gzip -9 -c .build/crystal-frontend.wasm > .build/crystal-frontend.wasm.gz
gzip -9 -c .build/crystal-frontend-reactor.wasm > .build/crystal-frontend-reactor.wasm.gz
gzip -d -c .build/crystal-frontend.wasm.gz > "$SMOKE_DIR/command.gunzip.wasm"
gzip -d -c .build/crystal-frontend-reactor.wasm.gz > "$SMOKE_DIR/reactor.gunzip.wasm"
test "$(sha256_of "$SMOKE_DIR/command.gunzip.wasm")" = "$COMMAND_WASM_SHA256"
test "$(sha256_of "$SMOKE_DIR/reactor.gunzip.wasm")" = "$REACTOR_WASM_SHA256"

BROTLI_PRODUCED=0
if command -v brotli >/dev/null 2>&1; then
  brotli -q 11 -f -o .build/crystal-frontend.wasm.br .build/crystal-frontend.wasm
  brotli -q 11 -f -o .build/crystal-frontend-reactor.wasm.br .build/crystal-frontend-reactor.wasm
  brotli -d -c .build/crystal-frontend.wasm.br > "$SMOKE_DIR/command.unbr.wasm"
  brotli -d -c .build/crystal-frontend-reactor.wasm.br > "$SMOKE_DIR/reactor.unbr.wasm"
  test "$(sha256_of "$SMOKE_DIR/command.unbr.wasm")" = "$COMMAND_WASM_SHA256"
  test "$(sha256_of "$SMOKE_DIR/reactor.unbr.wasm")" = "$REACTOR_WASM_SHA256"
  BROTLI_PRODUCED=1
fi

BROTLI_PRODUCED="$BROTLI_PRODUCED" \
SOURCE_TREE_STAMP="$SOURCE_TREE_STAMP" \
OPT_LEVEL="$OPT_LEVEL" \
ACTUAL_BOOTSTRAP_SHA256="$ACTUAL_BOOTSTRAP_SHA256" \
BOOTSTRAP_VERSION_LINE="$BOOTSTRAP_VERSION_LINE" \
BUILT_HOST_BIN_SHA256="$BUILT_HOST_BIN_SHA256" \
LLVM_CONFIG_SHA256="$LLVM_CONFIG_SHA256" \
LLVM_VER="$LLVM_VER" \
CRYSTAL_WASM_LD_SHA256="$CRYSTAL_WASM_LD_SHA256" \
CRYSTAL_WASM_OPT_SHA256="$CRYSTAL_WASM_OPT_SHA256" \
WASMTIME_SHA256="$WASMTIME_SHA256" \
NODE_SHA256="$NODE_SHA256" \
python3 - <<'PY' > .build/wasm-build-manifest.json
import hashlib, json, os, subprocess

def info(path):
    if not os.path.exists(path):
        return None
    with open(path, "rb") as handle:
        data = handle.read()
    return {"bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}

def git_head_or_unknown():
    try:
        resolved = subprocess.check_output(
            ["git", "rev-parse", "HEAD"],
            stderr=subprocess.DEVNULL,
            text=True,
        ).strip()
        if resolved:
            return resolved
    except Exception:
        pass
    return os.environ.get("GIT_HEAD_SHA", "exported-tree")

brotli_produced = os.environ.get("BROTLI_PRODUCED") == "1"

manifest = {
    "git_head": git_head_or_unknown(),
    "source_tree_sha256": os.environ["SOURCE_TREE_STAMP"],
    "opt_level": os.environ["OPT_LEVEL"],
    "tools": {
        "bootstrap_crystal_sha256": os.environ["ACTUAL_BOOTSTRAP_SHA256"],
        "bootstrap_crystal_version": os.environ["BOOTSTRAP_VERSION_LINE"],
        "host_crystal_sha256": os.environ["BUILT_HOST_BIN_SHA256"],
        "llvm_config_sha256": os.environ["LLVM_CONFIG_SHA256"],
        "llvm_version": os.environ["LLVM_VER"],
        "wasm_ld_sha256": os.environ["CRYSTAL_WASM_LD_SHA256"],
        "wasm_opt_sha256": os.environ["CRYSTAL_WASM_OPT_SHA256"],
        "wasmtime_sha256": os.environ["WASMTIME_SHA256"],
        "node_sha256": os.environ["NODE_SHA256"],
        "wasmtime_version": subprocess.check_output(["wasmtime", "--version"], text=True).strip(),
        "wasm_opt_version": subprocess.check_output(["wasm-opt", "--version"], text=True).strip(),
        "node_version": subprocess.check_output(["node", "--version"], text=True).strip(),
    },
    "artifacts": {
        "crystal_frontend_wasm": info(".build/crystal-frontend.wasm"),
        "crystal_frontend_wasm_gz": info(".build/crystal-frontend.wasm.gz"),
        "crystal_frontend_wasm_br": info(".build/crystal-frontend.wasm.br") if brotli_produced else None,
        "crystal_frontend_reactor_wasm": info(".build/crystal-frontend-reactor.wasm"),
        "crystal_frontend_reactor_wasm_gz": info(".build/crystal-frontend-reactor.wasm.gz"),
        "crystal_frontend_reactor_wasm_br": info(".build/crystal-frontend-reactor.wasm.br") if brotli_produced else None,
        "crystal_frontend_native": info(".build/crystal-frontend"),
    },
}
print(json.dumps(manifest, indent=2))
PY

cat .build/wasm-build-manifest.json
