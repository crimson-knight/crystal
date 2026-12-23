#!/bin/bash
# Part 2d: runs `crystal docs --format=json` on the part 2b programs and
# holds each Bounds text to the rule the generator drew.
#
# Usage: run_docs.sh COMPILER OUTPUT_DIRECTORY FIRST_SEED COUNT
set -euo pipefail
compiler="$1"
out="$2"
bin="$(cd "$(dirname "$out")" && pwd)/bin"
rm -rf "$out"
mkdir -p "$out/programs" "$out/rows" "$out/json" "$out/errors"
"$bin/spec_case_generator" "$out/programs" "$3" "$4"
one() {
  cd "$2/programs"
  perl -e 'alarm shift; exec @ARGV or exit 127' 180 "$1" docs --format=json --no-color --project-name=P --project-version=1 "prog_$3.cr" \
    > "$2/json/$3.json" 2> "$2/errors/$3.txt"
  code=$?
  printf '%s\t%s\n' "$code" "$(grep -E 'Error|error:|found a bug' "$2/errors/$3.txt" | tail -1 | tr '\t' ' ' | cut -c1-400)" > "$2/rows/row_$3.tsv"
}
export -f one
seq 0 $(($4 - 1)) | xargs -P "${HARNESS_JOBS:-8}" -I{} bash -c 'one "$@" || true' _ "$compiler" "$out" {}
"$bin/harness_report" docs "$out/programs/manifest.tsv" "$out"
