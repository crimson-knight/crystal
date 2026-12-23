#!/bin/bash
# Part 2c: shows that part 2b sees a needless refusal. Builds the compiler
# three times, each with one line added that refuses something the tool
# supports, runs the part 2b programs through each, and reports whether
# every must-write program of that kind, and no other, shows as refused.
#
# Usage: run_breaks.sh TREE OUTPUT_DIRECTORY ALPHA FIRST_SEED COUNT
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tree="$1"
out="$2"
alpha="$3"
first_seed="$4"
count="$5"
bin="$(cd "$(dirname "$out")" && pwd)/bin"
rm -rf "$out"
mkdir -p "$out"
flags=(-Dstrict_multi_assign -Dpreview_overload_order -Dwithout_openssl -Dwithout_zlib --no-color --no-debug)
anchor='      result = bounds.delete("returns")'

run_break() { # NAME KIND CONDITION
  local name="$1" kind="$2" condition="$3" work="$out/$1"
  mkdir -p "$work/tree" "$work/programs" "$work/rows" "$work/gen" "$work/openapi" "$work/ng/programs" "$work/ng/gen" "$work/wk/programs" "$work/wk/gen"
  cp -R "$tree/src" "$tree/lib" "$work/tree/"
  local file="$work/tree/src/compiler/crystal/tools/bounds_specs/generator.cr"
  [ "$(grep -cF "$anchor" "$file")" = 1 ] || { echo "$kind: the break's line has no place to go"; return; }
  ANCHOR="$anchor" LINE="      raise Error.new(\"harness break\") if $condition" \
    /usr/bin/perl -i -pe 'if (index($_, $ENV{ANCHOR}) == 0) { $_ .= "$ENV{LINE}\n" }' "$file"
  cp "$tree/shard.lock" "$tree/VERSION" "$work/tree/" 2>/dev/null || true
  (cd "$work/tree" && CRYSTAL_PATH="$PWD/lib:$PWD/src" "$alpha" build src/compiler/crystal.cr "${flags[@]}" -o "$work/crystal.bin") > "$work/build.txt" 2>&1 \
    || { echo "$kind: the broken compiler does not build (see $name/build.txt)"; return; }
  "$bin/spec_case_generator" "$work/programs" "$first_seed" "$count"
  seq 0 $((count - 1)) | xargs -P "${HARNESS_JOBS:-8}" -n 1 bash "$here/run_spec_case.sh" "$work/crystal.bin" "$work"
  "$bin/harness_report" breaks "$work/programs/manifest.tsv" "$work" "$kind"
  rm -rf "$work/tree" "$work/crystal.bin" "$work/gen" "$work/ng" "$work/wk" "$work/openapi"
}

{
  run_break bytes bytes-size 'bounds.any? { |_, bound| bound.bytes? }'
  run_break struct owner:struct-instance 'method.owner.struct? && !method.owner.metaclass?'
  run_break second second-bounded-parameter 'bounds.size > 1'
} | tee "$out/lines.txt"
echo "$(grep -c ': caught ' "$out/lines.txt" || true) of 3 needless refusals caught; $(paste -sd';' "$out/lines.txt")" > "$out/result.txt"
