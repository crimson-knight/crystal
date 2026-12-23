#!/bin/bash
# Builds one batch of generated specs into one binary and runs it with
# JUnit output. When the batch does not build, each spec is built and run
# alone so the one that does not compile is named.
#
# Usage: run_batch.sh COMPILER OUTPUT_DIRECTORY guarded|unguarded|weak BATCH
compiler="$1"
out="$2"
mode="$3"
batch="$4"
ids=$(grep "^$batch " "$out/batches/list.txt" | cut -d' ' -f2-)
root="$out"
[ "$mode" = unguarded ] && root="$out/ng"
[ "$mode" = weak ] && root="$out/wk"
dir="$out/batches/$mode-$batch"

limited() { perl -e 'alarm shift; exec @ARGV or exit 127' "$1" "${@:2}"; }

# The weak run holds only the programs whose guard has a weak form.
files=()
kept=()
for id in $ids; do
  [ -f "$root/gen/$id/spec_$id.cr" ] || continue
  files+=("$root/gen/$id/spec_$id.cr")
  kept+=("$id")
done
[ ${#files[@]} -gt 0 ] || exit 0
mkdir -p "$dir"

run_one_binary() { # NAME FILES...
  local name="$1"; shift
  if limited 900 "$compiler" build --no-color --no-debug "$@" -o "$dir/$name.bin" > "$dir/$name.build.txt" 2>&1; then
    limited 1800 "$dir/$name.bin" --no-color --junit_output "$dir/$name.xml" > "$dir/$name.run.txt" 2>&1
    echo "ran $?" > "$dir/$name.status"
  else
    echo "build-failed $?" > "$dir/$name.status"
  fi
  rm -f "$dir/$name.bin"
  rm -rf "$dir/$name.bin.dwarf"
}

run_one_binary batch "${files[@]}"
if grep -q build-failed "$dir/batch.status"; then
  for id in "${kept[@]}"; do
    run_one_binary "single-$id" "$root/gen/$id/spec_$id.cr"
  done
fi
