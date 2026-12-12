#!/usr/bin/env bash
# Feed the same otool -L records as the macOS producer, including its heading.
set -euo pipefail

check="$(dirname "$0")/../check_macos_compiler_links.sh"
heading='/Volumes/ghr1/work/.build/crystal:'
llvm='    @rpath/libLLVM.dylib (compatibility version 1.0.0, current version 21.1.8)'
system='    /usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1359.40.3)'

expect_refusal() {
  local label="$1" output
  shift
  if output="$(printf '%s\n' "$@" | "$check" 2>&1)" || [[ "$output" != *'::error::'* ]]; then
    echo "FAIL $label: $output"
    exit 1
  fi
  echo "ok   $label"
}

printf '%s\n' "$heading" "$llvm" "$system" | "$check"
echo "ok   relative LLVM and a slot path only in the heading"
expect_refusal "original slot 1 LLVM" "$heading" \
  '    /Volumes/ghr1/opt/llvm@21/lib/libLLVM.dylib (compatibility version 1.0.0, current version 21.1.8)' "$system"
expect_refusal "one additional slot dependency" "$heading" "$llvm" "$system" \
  '    /Volumes/ghr12/opt/zstd/lib/libzstd.1.dylib (compatibility version 1.0.0, current version 1.6.0)'
expect_refusal "missing LLVM" "$heading" "$system"
expect_refusal "missing output" ""
