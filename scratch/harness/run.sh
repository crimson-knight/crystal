#!/bin/bash
# Reruns the #442 evidence harness against one compiler and ends with one
# result line per part.
#
# Usage: harness/run.sh COMPILER [SOURCE_TREE]
#
#   COMPILER     the crystal binary under test (a fork build, e.g. .build/crystal)
#   SOURCE_TREE  the checkout it was built from (default: the folder above
#                the compiler's folder); part 1 reads its float_limit.cr and
#                part 3 mutates its sources
#
# Environment (all optional):
#   HARNESS_OUT              results folder (default ./harness-out)
#   HARNESS_PARTS            parts to run (default "1 2a 2b 3")
#   HARNESS_JOBS             parallel jobs (default 8)
#   HARNESS_PLACEMENT_COUNT  programs for part 2a (default 2000)
#   HARNESS_SPEC_COUNT       programs for part 2b (default 2000)
#   HARNESS_MUTANT_JOBS      parallel mutant workers for part 3 (default 4)
#   HARNESS_Z3               Z3 5.4.1 binary (default harness/bin/z3), checked by SHA-256
#   HARNESS_ALPHA            crystal-alpha binary that builds the harness tools and
#                            the mutated spec binaries, checked by SHA-256
#   HARNESS_ALPHA_SHA256     its expected SHA-256 (default: the Mac Studio pin)
#
# Seeds are fixed: part 2a program N uses Random.new(44200000 + N), part 2b
# program N uses Random.new(44300000 + N). Run it on the Mac Studio through
# cluster-pool (harness/studio/dispatch.sh); the laptop only edits.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
[ $# -ge 1 ] || { echo "usage: harness/run.sh COMPILER [SOURCE_TREE]" >&2; exit 2; }
compiler="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
tree="$(cd "${2:-$(dirname "$compiler")/..}" && pwd)"
out="${HARNESS_OUT:-$PWD/harness-out}"
parts="${HARNESS_PARTS:-1 2a 2b 3}"
export HARNESS_JOBS="${HARNESS_JOBS:-8}"
placement_count="${HARNESS_PLACEMENT_COUNT:-2000}"
spec_count="${HARNESS_SPEC_COUNT:-2000}"
alpha="${HARNESS_ALPHA:-/opt/homebrew/opt/agent-crystal/libexec/agent-crystal-bin}"
alpha_sha256="${HARNESS_ALPHA_SHA256:-d2d0cfc22aedb20dce04a281652ddb027c5f790642ac84afbf16fd8ad582bafd}"
z3="${HARNESS_Z3:-$here/bin/z3}"
# Z3 5.4.1, from z3_solver-5.4.1.0-py3-none-macosx_13_0_arm64.whl
# (wheel SHA-256 9518a4cb03f49a38d4b1895b80910a12e0b0d144300472b95562426657396e01).
z3_sha256=1485ac407f26fcd71712c6f050da178b3b00f7dbabafb95a7059d2a2add10e22
placement_first_seed=44200000
spec_first_seed=44300000

verify() { echo "$1  $2" | shasum -a 256 -c - >/dev/null || { echo "PIN MISMATCH: $2" >&2; exit 3; }; }
verify "$alpha_sha256" "$alpha"
verify "$z3_sha256" "$z3"
[ -x "$compiler" ] || { echo "no compiler at $compiler" >&2; exit 2; }

mkdir -p "$out/bin"
out="$(cd "$out" && pwd)"
export CRYSTAL_PATH="$tree/lib:$tree/src"
export CRYSTAL_LIBRARY_PATH="${CRYSTAL_LIBRARY_PATH:-$("$alpha" env CRYSTAL_LIBRARY_PATH)}"
export CRYSTAL_CACHE_DIR="$out/cache"
export CRYSTAL_SPEC_COMPILER_BIN="$compiler"
{
  echo "compiler: $compiler"
  echo "compiler sha256: $(shasum -a 256 "$compiler" | cut -d' ' -f1)"
  echo "compiler version: $("$compiler" --version | head -1)"
  echo "tree: $tree ($(cat "$tree/.harness-commit" 2>/dev/null || git -C "$tree" rev-parse HEAD 2>/dev/null || echo unknown))"
  echo "harness tools built with: $alpha ($alpha_sha256)"
  echo "z3: $z3 ($z3_sha256)"
  echo "parts: $parts; jobs: $HARNESS_JOBS; placement programs: $placement_count; spec programs: $spec_count"
} | tee "$out/run-info.txt"

build_tool() {
  [ -x "$out/bin/$1" ] || "$alpha" build --no-debug --no-color "$here/$2" -o "$out/bin/$1"
}
build_tool prove_digits proof/prove_digits.cr
build_tool placement_generator placement/placement_generator.cr
build_tool spec_case_generator specs/spec_case_generator.cr
build_tool harness_report lib/harness_report.cr
build_tool prove_bounds proof/poc/prove_bounds.cr

declare -a result_lines=()
for part in $parts; do
  case "$part" in
    1)
      mkdir -p "$out/part1"
      "$out/bin/prove_digits" "$z3" "$tree/src/compiler/crystal/semantic/bounds_annotation/float_limit.cr" \
        "$out/part1/smt" "$compiler" > "$out/part1/verdicts.txt" 2>&1 || true
      cat "$out/part1/verdicts.txt"
      line="$(grep '^RESULT' "$out/part1/verdicts.txt" | sed 's/^RESULT //' || echo 'no result (see part1/verdicts.txt)')"
      # The proof of concept itself, on a hand translation of the same math.
      float_limit="$tree/src/compiler/crystal/semantic/bounds_annotation/float_limit.cr"
      hand=""
      grep -q 'clamp(Int64::MIN // 4, Int64::MAX // 4)' "$float_limit" && hand="$here/proof/poc/hand_head.cr"
      grep -q 'Int64::MIN // 2 : Int64::MAX // 2' "$float_limit" && hand="$here/proof/poc/hand_d703.cr"
      if [ -n "$hand" ]; then
        "$out/bin/prove_bounds" "$z3" "$hand" > "$out/part1/poc_hand.txt" 2>&1 || true
        cat "$out/part1/poc_hand.txt"
        hand_line="POC on $(basename "$hand") (no overflow for any input in its bounds): proved=$(grep -c 'PROVED   accepts every input inside' "$out/part1/poc_hand.txt" || true) broken=$(grep -c 'BROKEN   accepts every input inside' "$out/part1/poc_hand.txt" || true) unsupported=$(grep -c UNSUPPORTED "$out/part1/poc_hand.txt" || true)"
      else
        hand_line="POC: no hand translation matches this float_limit.cr"
      fi
      result_lines+=("PART 1 proof (Digits integer math): $line; $hand_line")
      ;;
    2a)
      bash "$here/placement/run_placement.sh" "$compiler" "$out/part2a" "$placement_first_seed" "$placement_count" || true
      result_lines+=("PART 2a placement: $(cat "$out/part2a/result.txt" 2>/dev/null || echo 'did not finish (see the log)')")
      ;;
    2b)
      bash "$here/specs/run_specs.sh" "$compiler" "$out/part2b" "$spec_first_seed" "$spec_count" || true
      result_lines+=("PART 2b generated specs: $(cat "$out/part2b/result.txt" 2>/dev/null || echo 'did not finish (see the log)')")
      ;;
    2d)
      bash "$here/specs/run_docs.sh" "$compiler" "$out/part2d" "$spec_first_seed" "$spec_count" || true
      result_lines+=("PART 2d docs texts: $(cat "$out/part2d/result.txt" 2>/dev/null || echo 'did not finish (see the log)')")
      ;;
    2c)
      bash "$here/specs/run_breaks.sh" "$tree" "$out/part2c" "$alpha" "$spec_first_seed" "${HARNESS_BREAK_COUNT:-800}" || true
      result_lines+=("PART 2c needless refusals: $(cat "$out/part2c/result.txt" 2>/dev/null || echo 'did not finish (see the log)')")
      ;;
    3)
      bash "$here/mutation/run_mutation.sh" "$tree" "$out/part3" "$alpha" || true
      result_lines+=("PART 3 mutation: $(cat "$out/part3/result.txt" 2>/dev/null || echo 'did not finish (see the log)')")
      ;;
    *) echo "unknown part $part" >&2; exit 2 ;;
  esac
done

printf '%s\n' "${result_lines[@]}" | tee "$out/results.txt"
