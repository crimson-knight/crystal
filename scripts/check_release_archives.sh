#!/usr/bin/env bash
set -euo pipefail
if [[ $# != 1 || -z ${1:-} ]]; then
  echo 'usage: check_release_archives.sh DIRECTORY' >&2
  exit 64
fi
refuse() { echo "$1" >&2; exit 1; }
archives=(crystal-alpha-darwin-arm64.tar.gz crystal-alpha-linux-x86_64.tar.gz crystal-alpha-linux-arm64.tar.gz)
files=("${archives[@]}" SHA256SUMS)
cd -- "$1" 2>/dev/null || refuse "invalid directory $1"
for file in "${archives[@]}"; do
  [[ -f $file && ! -L $file && -s $file ]] || refuse "missing or empty $file"
done
shopt -s dotglob nullglob
for file in *; do
  for expected in "${files[@]}"; do
    [[ $file != "$expected" ]] || continue 2
  done
  refuse "unexpected file $file"
done

# Compare whole lines in any order. Never ask a checksum tool to open a
# path supplied by a manifest.
check_sums() {
  local sums=$1
  shift
  [[ -f $sums && ! -L $sums && -s $sums ]] || refuse "missing or empty $sums"
  shasum -a 256 "$@" | LC_ALL=C awk '
    NR == FNR { names[++n] = $2; expected[$2] = $0; next }
    !($2 in expected) {
      print "unexpected checksum " (NF > 1 ? $2 : NF ? $0 : "<empty>")
      bad = 1
      exit 1
    }
    { count[$2]++; actual[$2] = $0 }
    END {
      if (bad) exit 1
      for (i = 1; i <= n; i++) {
        file = names[i]
        if (count[file] != 1 || actual[file] != expected[file]) {
          print "checksum mismatch " file
          exit 1
        }
      }
    }
  ' - "$sums" >&2
}
check_sums SHA256SUMS "${archives[@]}"
