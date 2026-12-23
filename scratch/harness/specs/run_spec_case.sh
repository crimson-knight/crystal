#!/bin/bash
# Runs one part 2b program: builds the program without its annotation (to
# check the program itself), builds it with the annotation, asks the tool
# for a spec and, apart from that, for the OpenAPI output. Writes
# rows/row_ID.tsv: id, control exit, build exit, tool exit, whether the
# spec was written, other files left behind, the error line of the build
# and of the tool, the --openapi exit, whether its file was written, and
# its error line.
#
# Usage: run_spec_case.sh COMPILER OUTPUT_DIRECTORY ID
compiler="$1"
out="$2"
id="$3"
programs="$out/programs"
work="$out/gen/$id"
api="$out/openapi/$id"
mkdir -p "$work" "$api" "$out/ng/gen/$id" "$out/wk/gen/$id"
cp "$programs/noguard_$id.cr" "$out/ng/programs/prog_$id.cr"
[ -f "$programs/weak_$id.cr" ] && cp "$programs/weak_$id.cr" "$out/wk/programs/prog_$id.cr"

limited() { perl -e 'alarm shift; exec @ARGV or exit 127' 180 "$@"; }
# The error the command stopped at: a crash line when there is one,
# otherwise the last "Error:" line, which is the innermost when the error
# comes from a method the program calls.
error_line() {
  local crash
  crash="$(grep -m1 -E 'found a bug|Arithmetic overflow' "$1")"
  if [ -n "$crash" ]; then
    echo "$crash" | tr '\t' ' ' | cut -c1-400
    return
  fi
  grep -E 'Error|error:' "$1" | tail -1 | tr '\t' ' ' | cut -c1-400
}

limited "$compiler" build --no-codegen --no-color "$programs/ctrl_$id.cr" > "$work/ctrl.txt" 2>&1
control_exit=$?
limited "$compiler" build --no-codegen --no-color "$programs/prog_$id.cr" > "$work/build.txt" 2>&1
build_exit=$?
limited "$compiler" tool bounds-specs "$programs/prog_$id.cr" -o "$work/spec_$id.cr" > "$work/tool.txt" 2>&1
tool_exit=$?
limited "$compiler" tool bounds-specs "$programs/prog_$id.cr" --openapi "$api/openapi_$id.json" > "$api/tool.txt" 2>&1
api_exit=$?
written=0
[ -f "$work/spec_$id.cr" ] && written=1
api_written=0
[ -f "$api/openapi_$id.json" ] && api_written=1
left=$(ls -A "$work" | grep -v -E "^(spec_$id\.cr|ctrl\.txt|build\.txt|tool\.txt)$" | wc -l | tr -d ' ')
if [ "$written" = 1 ]; then
  # The unguarded and weak runs keep only the examples that call the
  # method: the compiler probes do not depend on the method's body.
  /usr/bin/awk '
    /^  it "refuses (the wrong type for|nil for|missing) / { skip = 1 }
    { if (!skip) print }
    skip && /^  end$/ { skip = 0 }
  ' "$work/spec_$id.cr" > "$out/ng/gen/$id/spec_$id.cr"
  [ -f "$programs/weak_$id.cr" ] && cp "$out/ng/gen/$id/spec_$id.cr" "$out/wk/gen/$id/spec_$id.cr"
fi
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$control_exit" "$build_exit" "$tool_exit" "$written" "$left" \
  "$(error_line "$work/build.txt")" "$(error_line "$work/tool.txt")" "$api_exit" "$api_written" "$(error_line "$api/tool.txt")" > "$out/rows/row_$id.tsv"
