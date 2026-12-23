#!/bin/bash
# Compares the piece's compiler with one built from the base commit on
# programs that never use @[Bounds]. DECLARED names a third compiler: the
# base with only the annotation type declared.
# Usage: DECLARED=COMPILER run_base.sh BASE_COMPILER PIECE_COMPILER BASE_TREE PROGRAMS OUT JOBS
set -uo pipefail
export DECLARED="${DECLARED:?}"
here="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$5"; out="$(cd "$5" && pwd)"; mkdir -p "$out/programs"
cp -R "$4/." "$out/programs/"
# The specs add the primitives themselves; one line, so line numbers hold.
for f in "$out"/programs/fixtures/*.cr; do grep -q 'require "prelude"' "$f" || perl -0pi -e 's/\A/require "primitives"; /' "$f"; done
(cd "$out/programs" && find samples fixtures shapes review3 -name '*.cr' 2>/dev/null | sort) > "$out/list.txt"
xargs -P "$6" -n 1 bash "$here/compare_one.sh" "$1" "$2" "$3" "$out" < "$out/list.txt" > "$out/rows.tsv"
echo "BASE programs=$(wc -l < "$out/list.txt" | tr -d ' ') rows=$(wc -l < "$out/rows.tsv" | tr -d ' ')"
cut -f1 "$out/rows.tsv" | sort | uniq -c | sort -rn | sed 's/^ */BASE /'
echo "BASE same and built: $(awk -F'\t' '$1=="same"&&$3==0' "$out/rows.tsv" | wc -l | tr -d ' '); same and refused alike: $(awk -F'\t' '$1=="same"&&$3!=0' "$out/rows.tsv" | wc -l | tr -d ' ')"
echo "BASE renumbering spans: $(awk -F'\t' '$1~/renumbered$/{print $6}' "$out/rows.tsv" | sed 's/: [0-9]* numbers//' | sort | uniq -c | sort -rn | head -5 | tr -s ' ' | tr '\n' ';')"
awk -F'\t' '$1=="same-but-for-addresses"{print $6}' "$out/rows.tsv" | sort | uniq -c | sed 's/^ */BASE addresses: /'
cut -f7 "$out/rows.tsv" | sort | uniq -c | sed 's/^ */BASE /'
grep -vE '^(same|varies|declared-type\+renumbered)' "$out/rows.tsv" | sort | cut -c1-300 | head -100
# An unnamed difference fails the run.
! grep -qE "^DIFFERENT|^declared-type\+other-text" "$out/rows.tsv"
