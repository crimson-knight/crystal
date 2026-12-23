#!/bin/bash
# Part 3: applies each mutant in mutants.tsv to a copy of the source tree,
# one at a time, and runs the bounds spec group against it.
#
# Stage 1, every mutant: the compiler specs for Bounds
#   (spec/compiler/semantic/bounds_annotation_spec.cr,
#    spec/compiler/semantic/annotation_spec.cr,
#    spec/compiler/crystal/tools/bounds_specs_spec.cr,
#    spec/compiler/infer_reuse/annotation_checks_spec.cr).
# Stage 2, mutants stage 1 did not kill: the compiler is rebuilt with the
#   mutant and the bounds-specs CLI spec
#   (spec/compiler-cli/crystal-tool-bounds-specs_spec.cr) runs against it,
#   then the warm-build examples of
#   spec/compiler-cli/crystal-build-infer-reuse_spec.cr that name @[Bounds].
# A mutant is killed when an example fails that passes on the unmutated
# tree. A mutant that does not compile counts as killed ("stillborn").
#
# Usage: run_mutation.sh SOURCE_TREE OUTPUT_DIRECTORY ALPHA
# HARNESS_MUTANT_IDS (space-separated) limits the run to those mutants.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tree="$1"
out="$2"
alpha="$3"
bin="$(cd "$(dirname "$out")" && pwd)/bin"
mutants="$here/mutants.tsv"
workers="${HARNESS_MUTANT_JOBS:-4}"
flags=(-Dstrict_multi_assign -Dpreview_overload_order -Dwithout_openssl -Dwithout_zlib --no-color --no-debug)
stage1=(spec/compiler/semantic/bounds_annotation_spec.cr spec/compiler/semantic/annotation_spec.cr spec/compiler/crystal/tools/bounds_specs_spec.cr spec/compiler/infer_reuse/annotation_checks_spec.cr)
cli=spec/compiler-cli/crystal-tool-bounds-specs_spec.cr
warm=spec/compiler-cli/crystal-build-infer-reuse_spec.cr
warm_example="@[Bounds]"
rm -rf "$out"
mkdir -p "$out/rows" "$out/logs"
# A piece may lack the later pieces' files: run the spec files it has.
present=()
for file in "${stage1[@]}" spec/compiler/crystal/tools/doc/bounds_spec.cr; do [ -f "$tree/$file" ] && present+=("$file"); done
stage1=("${present[@]}")
[ -f "$tree/$cli" ] || cli=""
echo "stage 1 files: ${stage1[*]}; CLI spec: ${cli:-none in this tree}"

limited() { perl -e 'alarm shift; exec @ARGV or exit 127' "$@"; }

# Copies of the tree (APFS clones where the volume allows), one per worker.
make_copy() {
  local copy="$1"
  mkdir -p "$copy"
  for part in src spec lib; do cp -cR "$tree/$part" "$copy/$part" 2>/dev/null || cp -R "$tree/$part" "$copy/$part"; done
}

# A skipped example also has a closing tag. Count only failures and errors,
# sorted the same way as the baseline that comm reads.
failed_names() {
  /usr/bin/perl -0777 -ne 'while (m{<testcase\b([^>]*?)(?:/>|>(.*?)</testcase>)}sg) {
      my ($attributes, $inside) = ($1, $2 // "");
      next unless $inside =~ /<(?:failure|error)\b/;
      print "$1\n" if $attributes =~ /\bname="([^"]*)"/;
    }' "$1" | sort -u
}

run_stage1() { # COPY TAG
  local copy="$1" tag="$2"
  (cd "$copy" && CRYSTAL_PATH="$copy/lib:$copy/src" CRYSTAL_CACHE_DIR="$copy/.cache" \
    limited 1800 "$alpha" spec "${stage1[@]}" "${flags[@]}" -- --junit_output "$out/logs/$tag.stage1.xml" \
    > "$out/logs/$tag.stage1.txt" 2>&1)
}

run_stage2() { # COPY TAG
  local copy="$1" tag="$2"
  mkdir -p "$copy/.build"
  (cd "$copy" && export CRYSTAL_PATH="$copy/lib:$copy/src" CRYSTAL_CACHE_DIR="$copy/.cache" CRYSTAL_CONFIG_PATH="$copy/lib:$copy/src" &&
    limited 1800 "$alpha" build src/compiler/crystal.cr "${flags[@]}" -o "$copy/.build/crystal" > "$out/logs/$tag.stage2.build.txt" 2>&1 &&
    { [ -z "$cli" ] || limited 1800 "$alpha" build "$cli" "${flags[@]}" -o "$copy/.build/cli" >> "$out/logs/$tag.stage2.build.txt" 2>&1; } &&
    limited 1800 "$alpha" build "$warm" "${flags[@]}" -o "$copy/.build/warm" >> "$out/logs/$tag.stage2.build.txt" 2>&1 &&
    { if [ -n "$cli" ]; then CRYSTAL_SPEC_COMPILER_BIN="$copy/.build/crystal" limited 2400 "$copy/.build/cli" --no-color --junit_output "$out/logs/$tag.stage2.xml" \
      > "$out/logs/$tag.stage2.txt" 2>&1; else echo "<testsuite/>" > "$out/logs/$tag.stage2.xml"; : > "$out/logs/$tag.stage2.txt"; fi;
      CRYSTAL_SPEC_COMPILER_BIN="$copy/.build/crystal" limited 1200 "$copy/.build/warm" --no-color -e "$warm_example" --junit_output "$out/logs/$tag.stage2warm.xml" \
      > "$out/logs/$tag.stage2warm.txt" 2>&1; })
}

# The failed examples of both stage 2 binaries.
stage2_failed() { # TAG
  { failed_names "$out/logs/$1.stage2.xml"; failed_names "$out/logs/$1.stage2warm.xml"; } | sort -u
}

echo "baseline: unmutated tree"
make_copy "$out/work/baseline"
run_stage1 "$out/work/baseline" baseline
failed_names "$out/logs/baseline.stage1.xml" > "$out/logs/baseline.stage1.failed"
echo "baseline stage 1: $(grep -E '[0-9]+ examples' "$out/logs/baseline.stage1.txt" | tail -1)"
run_stage2 "$out/work/baseline" baseline
stage2_failed baseline > "$out/logs/baseline.stage2.failed"
echo "baseline stage 2: $(grep -E '[0-9]+ examples' "$out/logs/baseline.stage2.txt" | tail -1); warm example: $(grep -E '[0-9]+ examples' "$out/logs/baseline.stage2warm.txt" | tail -1)"
rm -rf "$out/work/baseline"

# Writes one mutant's verdict row and prints it, so the job log shows each
# verdict as it lands.
record() { # ID ROW
  printf '%s\n' "$2" > "$out/rows/$1.tsv"
  echo "mutant $1: $(echo "$2" | cut -c1-200)"
}

worker() { # INDEX
  local index="$1" copy="$out/work/w$1" count=0
  make_copy "$copy"
  grep -v '^#' "$mutants" | cut -f1,2 | while IFS=$'\t' read -r id file; do
    if [ -n "${HARNESS_MUTANT_IDS:-}" ] && ! [[ " $HARNESS_MUTANT_IDS " == *" $id "* ]]; then
      continue
    fi
    count=$((count + 1))
    [ $(( (count - 1) % workers )) -eq "$index" ] || continue
    if [ ! -f "$tree/$file" ]; then
      record "$id" "$(printf 'not-applicable\tthe file is not in this tree\n')"
      continue
    fi
    cp "$tree/$file" "$copy/$file"
    applied="$("$bin/harness_report" mutate "$copy" "$mutants" "$id")"
    if [ "$applied" != applied ]; then
      record "$id" "$(printf 'not-applicable\tthe changed text is not in this tree\n')"
      continue
    fi
    (cd "$copy" && git diff --no-index --no-color "$tree/$file" "$copy/$file" > "$out/logs/$id.diff" 2>/dev/null)
    run_stage1 "$copy" "$id"
    if [ ! -s "$out/logs/$id.stage1.xml" ]; then
      if grep -q -E '^Error|Error:' "$out/logs/$id.stage1.txt"; then
        record "$id" "$(printf 'stillborn\t%s\n' "$(grep -m1 'Error' "$out/logs/$id.stage1.txt" | cut -c1-160)")"
      else
        record "$id" "$(printf 'inconclusive\tspec run ended without a report: %s\n' "$(tail -1 "$out/logs/$id.stage1.txt" | cut -c1-120)")"
      fi
      cp "$tree/$file" "$copy/$file"
      continue
    fi
    new_failures="$(failed_names "$out/logs/$id.stage1.xml" | comm -23 - "$out/logs/baseline.stage1.failed")"
    if [ -n "$new_failures" ]; then
      record "$id" "$(printf 'killed-by-compiler-specs\t%s failing, e.g. %s\n' "$(echo "$new_failures" | wc -l | tr -d ' ')" "$(echo "$new_failures" | head -1 | cut -c1-120)")"
    else
      run_stage2 "$copy" "$id"
      new_failures="$(stage2_failed "$id" | comm -23 - "$out/logs/baseline.stage2.failed")"
      if { [ ! -s "$out/logs/$id.stage2.xml" ] || [ ! -s "$out/logs/$id.stage2warm.xml" ]; } && ! grep -q 'Error' "$out/logs/$id.stage2.build.txt"; then
        record "$id" "$(printf 'inconclusive\tstage 2 ended without a report\n')"
      elif [ ! -s "$out/logs/$id.stage2.xml" ] || [ ! -s "$out/logs/$id.stage2warm.xml" ]; then
        record "$id" "$(printf 'stillborn\tthe mutated compiler or CLI spec did not build: %s\n' "$(grep -m1 'Error' "$out/logs/$id.stage2.build.txt" | cut -c1-140)")"
      elif [ -n "$new_failures" ]; then
        record "$id" "$(printf 'killed-by-cli-spec\t%s failing, e.g. %s\n' "$(echo "$new_failures" | wc -l | tr -d ' ')" "$(echo "$new_failures" | head -1 | cut -c1-120)")"
      else
        record "$id" "$(printf 'survived\tno compiler or CLI bounds example noticed\n')"
      fi
      rm -rf "$copy/.build"
    fi
    cp "$tree/$file" "$copy/$file"
  done
  rm -rf "$copy"
}

started=$(date +%s)
for ((index = 0; index < workers; index++)); do
  worker "$index" &
done
wait
echo "mutants took $(( $(date +%s) - started )) s"
rm -rf "$out/work"
"$bin/harness_report" mutation "$out" "$mutants"
