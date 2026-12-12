#!/usr/bin/env bash
# Read otool -L output for the release compiler. Its heading can itself
# contain the runner prefix, so only inspect dependency records.
set -euo pipefail

awk '
  /^[[:space:]]/ {
    if ($1 ~ /^\/Volumes\/ghr/) {
      print "::error::compiler depends on a runner slot: " $1
      failed = 1
    }
    if ($1 == "@rpath/libLLVM.dylib") found = 1
  }
  END {
    if (!found) {
      print "::error::compiler is missing @rpath/libLLVM.dylib"
      failed = 1
    }
    exit failed
  }
'
