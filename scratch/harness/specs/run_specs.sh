#!/bin/bash
# Part 2b: generates bounded methods, asks the tool for specs, and checks
# each spec against the method (every example passes), against the same
# method with its guards removed (every refusal example fails) and, when
# the guard has a weak form, against the method with its guard written that
# way (some refusal example fails). The case-book shapes among the programs
# are also held to the outcome the final rules give them.
#
# Usage: run_specs.sh COMPILER OUTPUT_DIRECTORY FIRST_SEED COUNT
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
compiler="$1"
out="$2"
first_seed="$3"
count="$4"
bin="$(cd "$(dirname "$out")" && pwd)/bin"
jobs="${HARNESS_JOBS:-8}"
batch_size="${HARNESS_SPEC_BATCH:-20}"
rm -rf "$out"
mkdir -p "$out/programs" "$out/rows" "$out/gen" "$out/openapi" "$out/ng/programs" "$out/ng/gen" "$out/wk/programs" "$out/wk/gen" "$out/batches"

"$bin/spec_case_generator" "$out/programs" "$first_seed" "$count"

started=$(date +%s)
seq 0 $((count - 1)) | xargs -P "$jobs" -n 1 bash "$here/run_spec_case.sh" "$compiler" "$out"
echo "tool runs took $(( $(date +%s) - started )) s"

# Specs the tool wrote, in batches; the unguarded copies beside them.
written=()
for id in $(seq 0 $((count - 1))); do
  [ -f "$out/gen/$id/spec_$id.cr" ] && written+=("$id")
done
echo "${#written[@]} of $count programs got a spec"
printf '%s\n' ${written[@]+"${written[@]}"} > "$out/written.txt"

# A program whose expectation says "alone" ends the process from its
# source's top-level code (case OTH03), so its spec gets a batch of its own:
# in a shared binary it would end the run before the specs after it are
# listed.
alone=" $(/usr/bin/awk -F'\t' 'NR > 1 && $5 ~ /(^|;;)alone(;;|$)/ { printf "%s ", $1 }' "$out/programs/manifest.tsv")"
together=()
single=()
for id in ${written[@]+"${written[@]}"}; do
  if [[ "$alone" == *" $id "* ]]; then single+=("$id"); else together+=("$id"); fi
done

batch=0
: > "$out/batches/list.txt"
for ((start = 0; start < ${#together[@]}; start += batch_size)); do
  echo "$batch ${together[*]:start:batch_size}" >> "$out/batches/list.txt"
  batch=$((batch + 1))
done
for id in ${single[@]+"${single[@]}"}; do
  echo "$batch $id" >> "$out/batches/list.txt"
  batch=$((batch + 1))
done

started=$(date +%s)
# Two compiles of a batch at once per four jobs: each holds about 2 GB.
batch_jobs=$(( jobs / 2 > 0 ? jobs / 2 : 1 ))
cut -d' ' -f1 "$out/batches/list.txt" | xargs -P "$batch_jobs" -n 1 bash "$here/run_batch.sh" "$compiler" "$out" guarded
cut -d' ' -f1 "$out/batches/list.txt" | xargs -P "$batch_jobs" -n 1 bash "$here/run_batch.sh" "$compiler" "$out" unguarded
cut -d' ' -f1 "$out/batches/list.txt" | xargs -P "$batch_jobs" -n 1 bash "$here/run_batch.sh" "$compiler" "$out" weak
echo "spec runs took $(( $(date +%s) - started )) s"

"$bin/harness_report" specs "$out/programs/manifest.tsv" "$out" "$out" "$compiler"
