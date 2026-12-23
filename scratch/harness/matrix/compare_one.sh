#!/bin/bash
# Builds, runs and documents one matrix program with both compilers.
# Usage: compare_one.sh BASE_COMPILER PIECE_COMPILER BASE_TREE PROGRAMS OUT NAME
# With PIECE_TREE set, the piece uses the standard library of that tree, and
# its paths are written as the base tree's before the texts are compared.
here="$(cd "$(dirname "$0")" && pwd)"; tree="$3"; name="$6"; work="$5/run/$name"; mkdir -p "$work"
one() { # LABEL COMPILER
  local tree="$tree"; [ "$1" = piece ] && tree="${PIECE_TREE:-$tree}"; export CRYSTAL_PATH="$tree/lib:$tree/src"
  local out="$work/$1"
  # Both compilers build to the same file name, so no message names one of them.
  (cd "$4" && CRYSTAL_CACHE_DIR="$work/cache" perl -e 'alarm shift; exec @ARGV or exit 127' 300 "$2" build --no-debug --no-color -o "$work/program" "$name.cr" > "$out.build" 2>&1) 2>/dev/null
  local code=$?; echo "build $code" > "$out.exit"
  : > "$out.run"
  if [ $code = 0 ]; then perl -e 'alarm shift; exec @ARGV or exit 127' 30 "$work/program" > "$out.run" 2>&1; echo "run $?" >> "$out.exit"; fi
  (cd "$4" && CRYSTAL_CACHE_DIR="$work/cache" "$2" docs --no-color --project-name=M --project-version=1 --format=json "$name.cr" > "$out.docs" 2>&1); echo "docs $?" >> "$out.exit"
  C="$2" T="$tree" B="$3" perl -pi -e 's/\Q$ENV{C}\E/COMPILER/g; s/\Q$ENV{T}\E\//$ENV{B}\//g' "$out.build" "$out.docs" "$out.run"
  rm -rf "$work/cache" "$work/program"
}
one base "$1" "$3" "$4"; one piece "$2" "$3" "$4"
verdict=same
for part in exit run build docs; do
  cmp -s "$work/base.$part" "$work/piece.$part" && continue
  if [ $part = build ] || [ $part = docs ]; then perl "$here/../base/addresses.pl" "$work/base.$part" "$work/piece.$part" > /dev/null && continue; fi
  verdict="DIFFERENT($part)"; break
done
printf '%s\t%s\t%s\t%s\t%s\n' "$verdict" "$name" "$(tr '\n' ' ' < "$work/base.exit")" "$(tr '\n' ' ' < "$work/piece.exit")" "$(grep -m1 Error: "$work/piece.build" | cut -c1-200)"
[ "$verdict" = same ] && rm -rf "$work"
exit 0
