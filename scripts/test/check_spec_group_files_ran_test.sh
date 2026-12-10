#!/usr/bin/env bash
#
# Fixture test for scripts/check_spec_group_files_ran.sh. It writes JUnit
# reports with known answers and runs the check on each:
#
#   every spec file ran                                  pass
#   the report names a file by the path it was given     pass
#   a file ran no example (a run that ended early)       fail, naming the file
#   the only examples are of a file with a longer name   fail
#   a file that skips this platform ran none             pass
#   a file that skips this platform ran one              fail, naming the file
#   no report                                            report error
#   a report with no example                             report error
#
# Run it from anywhere: scripts/test/check_spec_group_files_ran_test.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly SCRIPT_DIR REPO_ROOT
readonly CHECK="${REPO_ROOT}/scripts/check_spec_group_files_ran.sh"

fixture_directory="$(mktemp -d "${TMPDIR:-/tmp}/spec-group-files-test.XXXXXX")"
readonly fixture_directory
trap 'rm -rf "${fixture_directory}"' EXIT

failure_count=0
case_count=0

# write_report NAME FILE... writes a JUnit report with one example of each
# FILE, as the spec runner writes them, and prints its path.
write_report() {
  local report="${fixture_directory}/$1.xml"
  shift
  {
    echo '<?xml version="1.0"?>'
    echo '<testsuite tests="0" skipped="0" errors="0" failures="0" time="0" timestamp="2026-12-10T00:00:00" hostname="fixture">'
    local example_file
    for example_file in "$@"; do
      echo "  <testcase file=\"${example_file}\" classname=\"fixture\" name=\"an example\" line=\"1\" time=\"0.1\"/>"
    done
    echo '</testsuite>'
  } >"${report}"
  echo "${report}"
}

# expect_check EXPECTED_STATUS DESCRIPTION EXPECTED_OUTPUT_TEXT SKIPPED_FILES REPORT SPEC_FILE...
expect_check() {
  local expected_status="$1" description="$2" expected_text="$3" skipped_files="$4"
  shift 4
  case_count=$((case_count + 1))
  local output status=0
  output="$(SPEC_FILES_SKIPPED_HERE="${skipped_files}" "${CHECK}" "$@" 2>&1)" || status=$?
  if [ "${status}" != "${expected_status}" ]; then
    echo "FAIL: ${description}: exit status ${status}, expected ${expected_status}"
    echo "${output}" | sed 's/^/    /'
    failure_count=$((failure_count + 1))
  elif ! grep -qF -- "${expected_text}" <<<"${output}"; then
    echo "FAIL: ${description}: output lacks '${expected_text}'"
    echo "${output}" | sed 's/^/    /'
    failure_count=$((failure_count + 1))
  else
    echo "ok: ${description}"
  fi
}

readonly root=/runner/work/crystal

report="$(write_report all "${root}/spec/a_spec.cr" "${root}/spec/a_spec.cr" "${root}/spec/sub/b_spec.cr")"
expect_check 0 "every spec file ran" "every spec file of the group ran" "" \
  "${report}" spec/a_spec.cr spec/sub/b_spec.cr

report="$(write_report relative spec/a_spec.cr)"
expect_check 0 "the report names a file by the path it was given" "spec/a_spec.cr: 1 examples" "" \
  "${report}" spec/a_spec.cr

report="$(write_report ended-early "${root}/spec/a_spec.cr")"
expect_check 1 "a file ran no example" "spec/sub/b_spec.cr was built into the spec group but ran no example" "" \
  "${report}" spec/a_spec.cr spec/sub/b_spec.cr

report="$(write_report longer-name "${root}/spec/xa_spec.cr")"
expect_check 1 "the only examples are of a file with a longer name" "spec/a_spec.cr was built into the spec group but ran no example" "" \
  "${report}" spec/a_spec.cr

report="$(write_report skipped "${root}/spec/a_spec.cr")"
expect_check 0 "a file that skips this platform ran none" "spec/linux_only_spec.cr: skips this platform" "spec/linux_only_spec.cr" \
  "${report}" spec/a_spec.cr spec/linux_only_spec.cr

report="$(write_report skipped-ran "${root}/spec/a_spec.cr" "${root}/spec/linux_only_spec.cr")"
expect_check 1 "a file that skips this platform ran one" "spec/linux_only_spec.cr is listed as skipping this platform but ran 1 examples" "spec/linux_only_spec.cr" \
  "${report}" spec/a_spec.cr spec/linux_only_spec.cr

expect_check 2 "no report" "wrote no JUnit report" "" \
  "${fixture_directory}/missing.xml" spec/a_spec.cr

report="$(write_report empty)"
expect_check 2 "a report with no example" "holds no example" "" \
  "${report}" spec/a_spec.cr

echo "${case_count} cases, ${failure_count} failures"
[ "${failure_count}" = 0 ]
