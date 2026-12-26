#!/usr/bin/env bash
# Build in a fresh directory and measure on the same isolated arm64 Mac.
set -euo pipefail
cd "$(dirname "$0")/../../.."
dir=${1:?Usage: bash spec/wasm_gc/bench/build.sh NEW_DIR [GC_COMPILER]}
mkdir "$dir"
src=spec/wasm_gc/bench/render.cr
bench=spec/wasm_gc/bench
eval "$(scripts/wasm32-tools.sh --env)"
export CRYSTAL_CACHE_DIR="$PWD/$dir/cache"
shasum -a 256 "$src" "$bench/handwritten.wat" > "$dir/source.sha256"
crystal-alpha --version
wasm-tools --version
wasm-opt --version
node --version

build() {
  local lane=$1
  shift
  /usr/bin/time -l "$@" 2>&1 | tee "$dir/$lane-build.log"
}

build native crystal-alpha build --release --no-debug -Dwithout_mt "$src" -o "$dir/native"
export CRYSTAL_LIBRARY_PATH="$CRYSTAL_SPEC_WASM32_LIBS"
build wasi crystal-alpha build --release --no-debug --target wasm32-wasi \
  -Dwithout_mt -Dwithout_iconv -Dwithout_openssl -Dwithout_zlib -Dfrontend_no_fibers \
  "$src" -o "$dir/wasi.wasm"
unset CRYSTAL_LIBRARY_PATH
build handwritten wasm-tools parse "$bench/handwritten.wat" -o "$dir/handwritten.wasm"
if [ -n "${2:-}" ]; then
  build compiled "$2" build --target wasm32-gc --prelude wasm_gc/prelude \
    -Dwasm_gc_bench "$src" -o "$dir/compiled.wasm"
  build release "$2" build --release --target wasm32-gc --prelude wasm_gc/prelude \
    -Dwasm_gc_bench "$src" -o "$dir/release.wasm"
  for lane in compiled release; do
    node "$bench/prepare.mjs" "$dir/$lane.wasm" "$dir/$lane-timed.wasm"
  done
fi
for binary in "$dir"/*.wasm; do wasm-tools validate "$binary"; done
shasum -a 256 "$dir/native" "$dir"/*.wasm > "$dir/binaries.sha256"
