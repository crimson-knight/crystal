#!/bin/bash
# D1: CI slice compiler-2of4 with seed 29992 (verbose, to see the order), as the CI job runs it.
set -uo pipefail
mkdir -p out .boot
BOOT_URL="https://github.com/crystal-lang/crystal/releases/download/1.20.0/crystal-1.20.0-1-darwin-universal.tar.gz"
BOOT_SHA256="d852706dc1c58bd9abc68756f6eceb88f5ac10b01f2bd0d9a3b93e1f26b5036c"
path="$HOME/.cache/compiler_benchmark_bottle_recipe/$(basename "$BOOT_URL")"
[ "$(shasum -a 256 "$path" | cut -d' ' -f1)" = "$BOOT_SHA256" ] || { echo "bootstrap sha256 mismatch" >&2; exit 1; }
tar -xzf "$path" -C .boot --strip-components 1
export PATH="$PWD/.boot/bin:$PWD/.boot/embedded/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin"
export LLVM_CONFIG=/opt/homebrew/opt/llvm@21/bin/llvm-config
FLAGS_CI="-Dwithout_libxml2 -Dwithout_openssl -Dwithout_zlib"
( time make .build/compiler_spec FLAGS="$FLAGS_CI" < /dev/null ) 2>&1 | tee out/compiler_spec-build.log | grep --line-buffered -E "real|rror" 
( time env SPEC_SPLIT='2%4' make compiler_spec order=29992 verbose=1 FLAGS="$FLAGS_CI" < /dev/null ) 2>&1 | tee out/compiler-2of4-seed29992.log | grep --line-buffered -E "examples,|Failures|rror|real|gc_tuning|MemoryBudget lowers"
echo "slice done"
