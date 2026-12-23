#!/bin/bash
# Usage: run_matrix.sh BASE_COMPILER PIECE_COMPILER BASE_TREE OUT JOBS [FOLDER]
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; mkdir -p "$4"; out="$(cd "$4" && pwd)"
# The build image has no Python: programs/ holds what make_matrix.py wrote.
cp -R "$here/programs" "$out/programs"
# Programs a review wrote, none using @[Bounds]; FOLDER is optional.
[ -d "${6:-}" ] && cp "$6"/*.cr "$out/programs/"
(cd "$out/programs" && ls *.cr | sed 's/\.cr$//') > "$out/list.txt"
xargs -P "$5" -n 1 bash "$here/compare_one.sh" "$1" "$2" "$3" "$out/programs" "$out" < "$out/list.txt" > "$out/rows.tsv"
echo "MATRIX programs=$(wc -l < "$out/list.txt" | tr -d ' ') rows=$(wc -l < "$out/rows.tsv" | tr -d ' ')"
cut -f1 "$out/rows.tsv" | sort | uniq -c | sort -rn | sed 's/^ */MATRIX /'
echo "MATRIX same, built and ran: $(awk -F'\t' '$1=="same"&&$3~/^build 0 run 0/' "$out/rows.tsv" | wc -l | tr -d ' ')"
# A program is right on the base when it builds and documents there. The ones
# whose text writes @[Bounds] are counted apart.
{ echo -; cd "$out/programs" && grep -lE '@\[ *(:: *)?(Crystal::Method)?Bounds' *.cr | sed 's/\.cr$//'; } > "$out/bounds.txt"
awk -F'\t' 'FNR==NR {b[$1]=1; next} $1!="same" && $3 ~ /^build 0 / && $3 ~ /docs 0/ {if ($2 in b) {m++; print "WITH-BOUNDS " $2} else {n++; print "WRONG " $2}} END {print "GATE right on the base and wrong with the change, among programs without @[Bounds]: " n+0; print "GATE the same among programs that write @[Bounds]: " m+0}' "$out/bounds.txt" "$out/rows.tsv"
grep -v '^same' "$out/rows.tsv" | sort | cut -c1-260
# The rule of piece 1: a program that never writes @[Bounds] answers as on the
# base in every respect, right or wrong there. Any other count fails the run.
awk -F'\t' 'FNR==NR {b[$1]=1; next} $1!="same" && !($2 in b) {n++; print "DIFFERS-WITHOUT-BOUNDS " $2} END {print "GATE any difference from the base, among programs without @[Bounds]: " n+0; exit n>0}' "$out/bounds.txt" "$out/rows.tsv"
