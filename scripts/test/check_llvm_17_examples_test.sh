#!/usr/bin/env bash
# Tests scripts/check_llvm_17_examples.rb on small reports.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
codegen=spec/compiler/codegen
printf '# list\n%s\t%s\n%s\t%s\n' "${codegen}/release_units_spec.cr" 'units builds "a" & b' "${codegen}/straight_through_spec.cr" "through builds" > "${work}/list"

# report NAME UNITS THROUGH EXTRA: one report with the state of each example.
report() {
  local file name state
  {
    echo '<testsuite>'
    while IFS='|' read -r file name state; do
      if [ "${state}" = absent ]; then continue; fi
      if [ "${state}" = passed ]; then
        echo "  <testcase file=\"/work/crystal/${file}\" classname=\"c\" name=\"${name}\" line=\"1\" time=\"0.1\"/>"
      else
        echo "  <testcase file=\"/work/crystal/${file}\" classname=\"c\" name=\"${name}\" line=\"1\" time=\"0.1\">"
        echo "    <${state}/>"
        echo "  </testcase>"
      fi
    done <<LINES
${codegen}/release_units_spec.cr|units builds &quot;a&quot; &amp; b|$2
${codegen}/straight_through_spec.cr|through builds|$3
${codegen}/release_units_spec.cr|units is on|$4
${codegen}/line_patch_spec.cr|patch|passed
${codegen}/release_partition_records_spec.cr|records|passed
LINES
    echo '</testsuite>'
  } > "${work}/$1.xml"
}

failed=0
list=list # the list file the next calls of expect use
# expect DESCRIPTION EXIT TEXT LLVM_MAJOR REPORT...
expect() {
  local code=0 reports=("${@:5}")
  reports=("${reports[@]/#/${work}/}")
  "${root}/scripts/check_llvm_17_examples.rb" "$4" "${work}/${list}" "${reports[@]/%/.xml}" > "${work}/out" 2>&1 || code=$?
  if [ "${code}" = "$2" ] && grep -qF -- "$3" "${work}/out"; then
    echo "ok: $1"
  else
    echo "FAILED: $1 (exit ${code}, wanted $2 and '$3')"
    cat "${work}/out"
    failed=1
  fi
}

report listed skipped skipped passed
report one_more skipped skipped skipped
report one_less skipped passed passed
report all_ran passed passed passed
report gone absent passed passed
report file_gone passed absent passed
report suite passed passed skipped
report second_call absent absent passed
expect "LLVM 16 skips exactly the list" 0 "2 examples on the list, 2 skipped" 16 listed
expect "LLVM 16 skips one more" 1 "skipped and not on the list: ${codegen}/release_units_spec.cr: units is on" 16 one_more
expect "LLVM 16 runs a listed example" 1 "on the list and not skipped: ${codegen}/straight_through_spec.cr: through builds" 16 one_less
expect "LLVM 17 runs everything" 0 "${codegen}/release_units_spec.cr: 2 ran, 0 failed, 0 skipped" 17 all_ran
expect "LLVM 21 runs everything" 0 "LLVM 21: 2 examples on the list, 0 skipped" 21 all_ran
expect "LLVM 21 skips a listed example" 1 "skipped on LLVM 21: ${codegen}/straight_through_spec.cr: through builds" 21 listed
expect "LLVM 21 has no such example" 1 "did not run: ${codegen}/release_units_spec.cr: units builds \"a\" & b" 21 gone
expect "LLVM 21 runs no example of a file" 1 "no example of ${codegen}/straight_through_spec.cr ran" 21 file_gone
expect "LLVM 21 skips an example in the suite" 1 "skipped on LLVM 21: ${codegen}/release_units_spec.cr: units is on" 21 suite
expect "LLVM 21 runs it in a second call" 0 "${codegen}/release_units_spec.cr: 2 ran, 0 failed, 0 skipped" 21 suite second_call

refusal="the list is empty or a line has no tab"
: > "${work}/empty"
printf '# list\n\n' > "${work}/comments_only"
printf '%s\t%s\n%s %s\n' "${codegen}/release_units_spec.cr" 'units builds "a" & b' "${codegen}/straight_through_spec.cr" "through builds" > "${work}/no_tab"
list=empty
expect "an empty list is refused on LLVM 16" 1 "${refusal}" 16 listed
expect "an empty list is refused on LLVM 21" 1 "${refusal}" 21 all_ran
list=comments_only
expect "a list of comments and blank lines is refused" 1 "${refusal}" 21 all_ran
list=no_tab
expect "a list with a line without a tab is refused" 1 "${refusal}" 21 all_ran
exit "${failed}"
