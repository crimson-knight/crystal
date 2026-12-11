#!/bin/bash
# D1: compiler specs for the touched area, built by the official 1.20.0 bootstrap (the bottle recipe's, sha256-checked).
set -uo pipefail
BOOT_URL="https://github.com/crystal-lang/crystal/releases/download/1.20.0/crystal-1.20.0-1-darwin-universal.tar.gz"
BOOT_SHA256="d852706dc1c58bd9abc68756f6eceb88f5ac10b01f2bd0d9a3b93e1f26b5036c"
downloads="$HOME/.cache/compiler_benchmark_bottle_recipe"; mkdir -p "$downloads" out .boot
path="$downloads/$(basename "$BOOT_URL")"
[ -f "$path" ] || curl -fsSL --retry 3 -o "$path" "$BOOT_URL"
[ "$(shasum -a 256 "$path" | cut -d' ' -f1)" = "$BOOT_SHA256" ] || { echo "bootstrap sha256 mismatch" >&2; exit 1; }
tar -xzf "$path" -C .boot --strip-components 1
export PATH="$PWD/.boot/bin:$PWD/.boot/embedded/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin"
export LLVM_CONFIG=/opt/homebrew/opt/llvm@21/bin/llvm-config
make llvm_ext > out/llvm_ext.log 2>&1 || { tail out/llvm_ext.log; exit 1; }
flags="${D1_SPEC_FLAGS:--D strict_multi_assign -D preview_overload_order -Dwithout_libxml2 -Dwithout_openssl -Dwithout_zlib}"
for spec in "$@"; do
  name=$(basename "$spec" .cr)-${D1_SPEC_TAG:-a}
  ( time ./bin/crystal spec $flags "$spec" --no-color ) > "out/$name.log" 2>&1
  echo "$spec exit=$?" | tee -a "out/$name.log"
  grep -E "examples|Error" "out/$name.log" | tail -3
done
