#!/bin/bash
# Runs one named check of a #442 piece in the build image, with the compiler
# built from this checkout. Usage: item.sh ITEM. Results: scratch-out/.
set -uo pipefail
item="$1"; root="$PWD"; kit="$root/scratch"; out="$root/scratch-out/$item"; mkdir -p "$out"
. "$kit/config.sh"
export PATH="$kit/bin:$PATH" CRYSTAL_HAS_WRAPPER=1
export CRYSTAL_LIBRARY_PATH="$(crystal env CRYSTAL_LIBRARY_PATH)"
export CRYSTAL_CONFIG_LIBRARY_PATH="$CRYSTAL_LIBRARY_PATH" CRYSTAL_PATH="$root/lib:$root/src" CRYSTAL_CONFIG_PATH="$root/lib:$root/src"
piece="$root/.build/crystal"; jobs="$(nproc)"
flags=(-Dstrict_multi_assign -Dpreview_overload_order -Dwithout_openssl -Dwithout_zlib --no-color --no-debug)
failed=0
tools() { mkdir -p "$1"; "$piece" build --no-debug "$kit/harness/placement/placement_generator.cr" -o "$1/placement_generator" && "$piece" build --no-debug "$kit/harness/lib/harness_report.cr" -o "$1/harness_report" && "$piece" build --no-debug "$kit/harness/specs/spec_case_generator.cr" -o "$1/spec_case_generator"; }
case "$item" in
  specs)
    export CRYSTAL_SPEC_COMPILER_BIN="$piece"
    files=(); for f in spec/compiler/semantic/{bounds_annotation,annotation}_spec.cr spec/compiler/crystal/tools/bounds_specs_spec.cr; do [ -f "$f" ] && files+=("$f"); done
    echo "== format"; "$piece" tool format --check src/annotations.cr src/time.cr src/compiler/crystal/semantic src/compiler/crystal/infer_reuse src/compiler/crystal/program.cr src/compiler/crystal/semantic.cr spec/compiler/semantic spec/compiler/infer_reuse spec/compiler-cli && echo "FORMAT clean" || failed=1
    echo "== bounds, annotation and infer_reuse specs"; "$piece" spec "${files[@]}" spec/compiler/infer_reuse/ "${flags[@]}" || failed=1
    echo "== build-server specs"; "$piece" spec spec/compiler-cli/crystal-build-infer-reuse_spec.cr "${flags[@]}" </dev/null || failed=1
    echo "== every docs spec"; "$piece" spec spec/compiler/crystal/tools/doc/ "${flags[@]}" || failed=1
    echo "== Time specs"; "$piece" spec spec/std/time/time_spec.cr --no-color --no-debug || failed=1
    if [ -f spec/compiler-cli/crystal-tool-bounds-specs_spec.cr ]; then echo "== bounds-specs CLI spec"; "$piece" spec spec/compiler-cli/crystal-tool-bounds-specs_spec.cr "${flags[@]}" </dev/null || failed=1; fi
    echo "== standard library docs"; "$piece" docs src/docs_main.cr -o "$root/.build/docs" --project-name=Crystal --project-version=check || failed=1 ;;
  cases)
    export CRYSTAL_SPEC_COMPILER_BIN="$piece"
    cp -R "$kit/cases" cases; bash "$kit/run-cases-linux.sh" > "$out/cases.txt" 2>&1 || failed=1
    cp results.txt "$out/results.txt"; tail -3 "$out/cases.txt"
    echo "== reviewer probes"
    for d in "$kit"/probes*; do ( cd "$d"; for f in *.cr; do
      t=$(date +%s); timeout 300 "$piece" build --no-color --no-codegen -o /dev/null "$f" > "$out/b" 2>&1; b=$?; t=$(( $(date +%s) - t ))
      "$piece" docs --project-name=P --project-version=1 -o /tmp/docs "$f" > "$out/d" 2>&1; x=$?
      echo "PROBE $(basename "$d")/${f%.cr} build=$b seconds=$t docs=$x | $(grep -m1 Error: "$out/b" | cut -c1-200)"; done ); done | tee "$out/probes.txt" ;;
  base)
    [ -x "$root/base-tree/crystal-declared" ] || { echo "no base compiler"; exit 2; }
    DECLARED="$root/base-tree/crystal-declared" bash "$kit/harness/base/run_base.sh" "$root/base-tree/crystal-base" "$piece" "$root/base-tree" "$kit/base-programs" "$out" "$jobs" || failed=1
    find "$out" -mindepth 1 -maxdepth 1 -type d ! -name kept -exec rm -rf {} + ;;
  matrix)
    [ -x "$root/base-tree/crystal-base" ] || { echo "no base compiler"; exit 2; }
    PIECE_TREE="$root" bash "$kit/harness/matrix/run_matrix.sh" "$root/base-tree/crystal-base" "$piece" "$root/base-tree" "$out" "$jobs" "$kit/matrix-extra" || failed=1 ;;
  placement)
    tools "$out/bin"
    HARNESS_NO_TOOL=$NO_TOOL HARNESS_JOBS=$jobs bash "$kit/harness/placement/run_placement.sh" "$piece" "$out/part2a" 44200000 2000 || failed=1 ;;
  breaks-*of*)
    shard="${item#breaks-}"; index="${shard%of*}"; total="${shard#*of}"
    tools "$out/bin"
    ids="$(grep -v '^#' "$kit/harness/mutation/mutants.tsv" | awk -F'\t' -v i="$index" -v n="$total" -v only=" $BREAK_IDS " 'only=="  " || index(only, " " $1 " ") { if (c++ % n == i) printf "%s ", $1 }')"
    echo "breaks: $ids"
    HARNESS_MUTANT_IDS="${ids% }" HARNESS_MUTANT_JOBS=2 bash "$kit/harness/mutation/run_mutation.sh" "$root" "$out/part3" "$piece" || failed=1 ;;
  part-2b|part-2c|part-2d)
    tools "$out/bin"; export HARNESS_JOBS=$jobs HARNESS_NO_TOOL=$NO_TOOL HARNESS_NO_DEFAULT_CHECK=$NO_DEFAULT CRYSTAL_SPEC_COMPILER_BIN="$piece" CRYSTAL_CACHE_DIR="$root/.ci/cache"
    case "$item" in
      part-2b) bash "$kit/harness/specs/run_specs.sh" "$piece" "$out/part2b" 44300000 2000 ;;
      part-2c) bash "$kit/harness/specs/run_breaks.sh" "$root" "$out/part2c" "$piece" 44300000 800 ;;
      part-2d) bash "$kit/harness/specs/run_docs.sh" "$piece" "$out/part2d" 44300000 2000 ;;
    esac || failed=1 ;;
  *) echo "unknown item $item"; exit 2 ;;
esac
find "$out" -name bin -prune -exec rm -rf {} + 2>/dev/null
find "$out" -type f -size +20M -delete
echo "ITEM $item failed=$failed"; exit $failed
