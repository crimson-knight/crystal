#!/bin/bash
# Part 2a: generates the placement programs, runs `crystal build
# --no-codegen` and `crystal tool bounds-specs` on each, and compares what
# the compiler did with what the generator placed.
#
# Usage: run_placement.sh COMPILER OUTPUT_DIRECTORY FIRST_SEED COUNT
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
compiler="$1"
out="$2"
first_seed="$3"
count="$4"
bin="$(cd "$(dirname "$out")" && pwd)/bin"
rm -rf "$out"
mkdir -p "$out/programs" "$out/results"

"$bin/placement_generator" "$out/programs" "$first_seed" "$count"

started=$(date +%s)
seq 0 $((count - 1)) | xargs -P "${HARNESS_JOBS:-8}" -n 1 bash "$here/run_case.sh" "$compiler" "$out/programs" "$out/results"
echo "placement runs took $(( $(date +%s) - started )) s"

"$bin/harness_report" placement "$out/programs/manifest.tsv" "$out/results" "$out" "$compiler"
