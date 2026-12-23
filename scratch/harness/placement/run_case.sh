#!/bin/bash
# Runs one placement program through `crystal build --no-codegen`,
# `crystal tool bounds-specs -o` and `crystal docs`, and writes one result
# line: id, build exit, tool exit, files the tool left, the first error
# line of build and tool, then docs exit and its first error line.
#
# Usage: run_case.sh COMPILER PROGRAM_DIRECTORY RESULT_DIRECTORY ID
compiler="$1"
programs="$2"
results="$3"
id="$4"
program="$programs/prog_$id.cr"
work="$results/tool_$id"
mkdir -p "$work"

# Each command gets 180 s; a timeout reports exit 124.
limited() { perl -e 'alarm shift; exec @ARGV or exit 127' 180 "$@"; }

limited "$compiler" build --no-codegen --no-color "$program" > "$results/build_$id.txt" 2>&1
build_exit=$?
if [ "${HARNESS_NO_TOOL:-0}" = 1 ]; then
  # This compiler has no bounds-specs tool; the report leaves the command out.
  : > "$results/tool_$id.txt"; tool_exit=absent
else
  limited "$compiler" tool bounds-specs "$program" -o "$work/out_spec.cr" > "$results/tool_$id.txt" 2>&1
  tool_exit=$?
fi
left=$(ls -A "$work" | wc -l | tr -d ' ')
limited "$compiler" docs --no-color --project-name=Placement --project-version=1 -o "$work/docs" "$program" > "$results/docs_$id.txt" 2>&1
docs_exit=$?
# The error the command stopped at: a crash line when there is one,
# otherwise the last "Error:" line, which is the innermost when the error
# comes from a method the program calls.
first_error() {
  local crash
  crash="$(grep -m1 -E 'found a bug|Arithmetic overflow' "$1")"
  if [ -n "$crash" ]; then
    echo "$crash" | tr '\t' ' ' | cut -c1-300
    return
  fi
  grep -E 'Error|error:' "$1" | tail -1 | tr '\t' ' ' | cut -c1-300
}
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$build_exit" "$tool_exit" "$left" "$(first_error "$results/build_$id.txt")" "$(first_error "$results/tool_$id.txt")" "$docs_exit" "$(first_error "$results/docs_$id.txt")" > "$results/row_$id.tsv"
rm -rf "$work"
