#!/bin/bash
# Builds one ordinary program with the base compiler and with the piece's,
# from the same path, with the same standard library and an empty cache, and
# writes one line. "same" means the exit status, every line the compiler
# prints (standard output and errors), the generated LLVM code, and the exit
# status and text of the JSON docs are equal. When only the code differs, two more builds
# name the cause: the base compiler again ("varies" when it differs from
# itself), and the base compiler with one more annotation type declared
# (DECLARED), whose code equals the piece's when that declaration is the
# whole cause.
# Usage: compare_one.sh BASE_COMPILER PIECE_COMPILER BASE_TREE WORK PROGRAM
here="$(cd "$(dirname "$0")" && pwd)"
base="$1"; piece="$2"; tree="$3"; work="$4"; program="$5"
id="$(echo "$program" | tr '/.' '__')"
build() { # NAME COMPILER
  local dir="$work/run/$id" prelude=()
  mkdir -p "$dir/cache" "$work/$1"
  case "$program" in fixtures/*) prelude=(--prelude=empty) ;; esac
  (cd "$work/programs" && CRYSTAL_CACHE_DIR="$dir/cache" CRYSTAL_PATH="$tree/lib:$tree/src" \
    perl -e 'alarm shift; exec @ARGV or exit 127' 300 "$2" build "${prelude[@]}" --cross-compile \
    --emit llvm-ir --no-debug --no-color -o "$dir/out" "$program" > "$dir/text" 2>&1) 2>/dev/null
  echo $? > "$dir/exit"
  # A crash trace names the compiler's own file.
  : > "$dir/docs"
  case "$1" in base|piece)
    (cd "$work/programs" && CRYSTAL_CACHE_DIR="$dir/cache" CRYSTAL_PATH="$tree/lib:$tree/src" \
      perl -e 'alarm shift; exec @ARGV or exit 127' 300 "$2" docs "${prelude[@]}" --no-color --format=json \
      --project-name=M --project-version=1 "$program" > "$dir/docs" 2>&1) 2>/dev/null
    echo "docs exit $?" >> "$dir/docs" ;;
  esac
  C="$2" perl -pi -e 's/\Q$ENV{C}\E/COMPILER/g' "$dir/text" "$dir/docs"
  rm -rf "$dir/cache"
  if ls "$dir"/*.ll >/dev/null 2>&1; then cat "$dir"/*.ll > "$dir/code"; rm -f "$dir"/*.ll "$dir"/*.o; else echo none > "$dir/code"; fi
  mv "$dir" "$work/$1/$id"
}
mkdir -p "$work/run"
build base "$base"; build piece "$piece"
b="$work/base/$id"; p="$work/piece/$id"; verdict=same
for f in exit text code; do cmp -s "$b/$f" "$p/$f" || { verdict="DIFFERENT($f)"; break; }; done
cause=-
docs=same
if ! cmp -s "$b/docs" "$p/docs"; then
  perl "$here/addresses.pl" "$b/docs" "$p/docs" > /dev/null && docs=addresses || docs="DIFFERENT"
fi
if [ "$verdict" = "DIFFERENT(text)" ] && cmp -s "$b/code" "$p/code"; then
  cause="$(perl "$here/addresses.pl" "$b/text" "$p/text")" && verdict="same-but-for-addresses"
fi
if [ "$verdict" = "DIFFERENT(code)" ]; then
  build again "$base"; build declared "$DECLARED"
  cause="$(perl "$here/renumbered.pl" "$b/code" "$p/code" | head -1 | cut -c1-160)"; renumbered=${PIPESTATUS[0]}
  case "$cause" in renumbered:*) renumbered=0 ;; *) renumbered=1 ;; esac
  if ! cmp -s "$b/code" "$work/again/$id/code"; then
    verdict="varies"
  elif cmp -s "$work/declared/$id/code" "$p/code"; then
    # The base with one more annotation type declared writes the piece's code
    # byte for byte, so the declaration is the whole cause.
    [ $renumbered = 0 ] && verdict="declared-type+renumbered" || verdict="declared-type+other-text"
  elif [ $renumbered = 0 ]; then
    verdict="DIFFERENT(code: renumbered, not by the declaration)"
  fi
fi
# The docs decide on their own: no cause named for the code excuses them.
[ "$docs" = DIFFERENT ] && { cause="$verdict"; verdict="DIFFERENT(docs)"; }
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$verdict" "$program" "$(cat "$b/exit")" "$(cat "$p/exit")" "$(grep -m1 Error: "$p/text" | cut -c1-200)" "$cause" "docs $docs $(tail -1 "$b/docs" | tr -dc 0-9)"
if [ "$verdict" != same ]; then
  mkdir -p "$work/kept/$id"; cp "$b/text" "$work/kept/$id/base.txt"; cp "$p/text" "$work/kept/$id/piece.txt"; [ "$docs" = same ] || { cp "$b/docs" "$work/kept/$id/base.docs"; cp "$p/docs" "$work/kept/$id/piece.docs"; }
  diff "$b/code" "$p/code" > "$work/kept/$id/code.diff"; gzip -f "$work/kept/$id/code.diff"
fi
rm -rf "$b" "$p" "$work/again/$id" "$work/declared/$id"
exit 0
