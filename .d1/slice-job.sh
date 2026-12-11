#!/bin/bash
# D1: CI slice compiler-2of4 with seed 29992 (verbose, to see the order), then the two touched spec files.
set -uo pipefail
mkdir -p out
/bin/bash .d1/spec-job.sh spec/compiler/gc_tuning_spec.cr spec/compiler/memory_budget_spec.cr
export PATH="$PWD/.boot/bin:$PWD/.boot/embedded/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin"
export LLVM_CONFIG=/opt/homebrew/opt/llvm@21/bin/llvm-config
( time env SPEC_SPLIT='2%4' make compiler_spec order=29992 verbose=1 ) > out/compiler-2of4-seed29992.log 2>&1
echo "slice exit=$?" | tee -a out/compiler-2of4-seed29992.log
grep -E "examples|Failures|Error" out/compiler-2of4-seed29992.log | tail -5
