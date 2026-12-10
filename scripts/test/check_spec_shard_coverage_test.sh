#!/usr/bin/env bash
#
# Fixture test for scripts/check_spec_shard_coverage.sh. It writes JUnit
# reports the way the spec runner does and runs the check on slice sets with
# known answers:
#
#   every example run once across the slices          pass
#   two examples with the same name, each run once    pass
#   an example run in no slice                        fail, naming it
#   an example run in two slices                      fail, naming it
#   slices that list different suites                 fail
#   a suite of zero examples                          fail
#   a slice whose report is missing                   report error
#
# Run it from anywhere: scripts/test/check_spec_shard_coverage_test.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly SCRIPT_DIR REPO_ROOT
readonly CHECK="${REPO_ROOT}/scripts/check_spec_shard_coverage.sh"

fixture_directory="$(mktemp -d "${TMPDIR:-/tmp}/spec-shard-coverage-test.XXXXXX")"
readonly fixture_directory
trap 'rm -rf "${fixture_directory}"' EXIT

failure_count=0
case_count=0

# write_report PATH EXAMPLE...
#
# Each EXAMPLE is "file:line:description"; the report holds one testcase per
# example, in the spec runner's JUnit layout.
write_report() {
  local path="$1"
  shift
  mkdir -p "$(dirname "${path}")"
  {
    echo '<?xml version="1.0"?>'
    echo "<testsuite tests=\"$#\" skipped=\"0\" errors=\"0\" failures=\"0\" time=\"0.1\" timestamp=\"2026-12-10T00:00:00Z\" hostname=\"fixture\">"
    local example file line description
    for example in "$@"; do
      file="${example%%:*}"
      line="${example#*:}"
      line="${line%%:*}"
      description="${example#*:*:}"
      echo "  <testcase file=\"/src/${file}\" classname=\"${file%.cr}\" name=\"${description}\" line=\"${line}\" time=\"0.01\"/>"
    done
    echo '</testsuite>'
  } >"${path}"
}

readonly list_of_suite_examples=(
  "a_spec.cr:3:adds"
  "a_spec.cr:7:subtracts"
  "b_spec.cr:2:parses &quot;quoted&quot; text"
  "b_spec.cr:9:formats"
)

# expect_check DESCRIPTION EXPECTED_STATUS EXPECTED_OUTPUT_TEXT SLICE_DIRECTORY...
expect_check() {
  local description="$1" expected_status="$2" expected_text="$3"
  shift 3
  case_count=$((case_count + 1))
  local output status=0
  output="$("${CHECK}" "fixture suite" "$@" 2>&1)" || status=$?
  if [ "${status}" != "${expected_status}" ]; then
    echo "FAIL ${description}: exit status ${status}, expected ${expected_status}"
    echo "${output}" | sed 's/^/    /'
    failure_count=$((failure_count + 1))
  elif ! grep -qF -- "${expected_text}" <<<"${output}"; then
    echo "FAIL ${description}: output lacks '${expected_text}'"
    echo "${output}" | sed 's/^/    /'
    failure_count=$((failure_count + 1))
  else
    echo "ok   ${description}"
  fi
}

# Every example once across two slices.
write_report "${fixture_directory}/exact/0/all-examples.xml" "${list_of_suite_examples[@]}"
write_report "${fixture_directory}/exact/0/examples-run.xml" "a_spec.cr:7:subtracts" "a_spec.cr:3:adds"
write_report "${fixture_directory}/exact/1/all-examples.xml" "${list_of_suite_examples[@]}"
write_report "${fixture_directory}/exact/1/examples-run.xml" "b_spec.cr:9:formats" "b_spec.cr:2:parses &quot;quoted&quot; text"
expect_check "every example run once across the slices" 0 "every example ran exactly once" \
  "${fixture_directory}/exact/0" "${fixture_directory}/exact/1"

# Two examples share file, line and name (examples made in a loop); each runs once.
write_report "${fixture_directory}/twins/0/all-examples.xml" "c_spec.cr:4:works" "c_spec.cr:4:works"
write_report "${fixture_directory}/twins/0/examples-run.xml" "c_spec.cr:4:works"
write_report "${fixture_directory}/twins/1/all-examples.xml" "c_spec.cr:4:works" "c_spec.cr:4:works"
write_report "${fixture_directory}/twins/1/examples-run.xml" "c_spec.cr:4:works"
expect_check "two examples with the same name, each run once" 0 "shared names: 1, covering 2 examples" \
  "${fixture_directory}/twins/0" "${fixture_directory}/twins/1"

# One example runs in no slice.
write_report "${fixture_directory}/missing/0/all-examples.xml" "${list_of_suite_examples[@]}"
write_report "${fixture_directory}/missing/0/examples-run.xml" "a_spec.cr:3:adds"
write_report "${fixture_directory}/missing/1/all-examples.xml" "${list_of_suite_examples[@]}"
write_report "${fixture_directory}/missing/1/examples-run.xml" "b_spec.cr:9:formats" "b_spec.cr:2:parses &quot;quoted&quot; text"
expect_check "an example run in no slice" 1 "not run: /src/a_spec.cr:7 a_spec subtracts" \
  "${fixture_directory}/missing/0" "${fixture_directory}/missing/1"

# One example runs in both slices.
write_report "${fixture_directory}/twice/0/all-examples.xml" "${list_of_suite_examples[@]}"
write_report "${fixture_directory}/twice/0/examples-run.xml" "a_spec.cr:3:adds" "a_spec.cr:7:subtracts" "b_spec.cr:9:formats"
write_report "${fixture_directory}/twice/1/all-examples.xml" "${list_of_suite_examples[@]}"
write_report "${fixture_directory}/twice/1/examples-run.xml" "b_spec.cr:9:formats" "b_spec.cr:2:parses &quot;quoted&quot; text"
expect_check "an example run in two slices" 1 "extra run: /src/b_spec.cr:9 b_spec formats" \
  "${fixture_directory}/twice/0" "${fixture_directory}/twice/1"

# The slices list different suites, as when they built different spec binaries.
write_report "${fixture_directory}/different/0/all-examples.xml" "${list_of_suite_examples[@]}"
write_report "${fixture_directory}/different/0/examples-run.xml" "a_spec.cr:3:adds" "a_spec.cr:7:subtracts"
write_report "${fixture_directory}/different/1/all-examples.xml" "a_spec.cr:3:adds" "a_spec.cr:7:subtracts"
write_report "${fixture_directory}/different/1/examples-run.xml" "b_spec.cr:9:formats"
expect_check "slices that list different suites" 1 "lists a different suite" \
  "${fixture_directory}/different/0" "${fixture_directory}/different/1"

# The spec binary registered no examples: every report is well formed and empty.
write_report "${fixture_directory}/empty/0/all-examples.xml"
write_report "${fixture_directory}/empty/0/examples-run.xml"
write_report "${fixture_directory}/empty/1/all-examples.xml"
write_report "${fixture_directory}/empty/1/examples-run.xml"
expect_check "a suite of zero examples" 1 "the suite lists no examples" \
  "${fixture_directory}/empty/0" "${fixture_directory}/empty/1"

# The second slice left no report of what it ran (it timed out or crashed).
write_report "${fixture_directory}/unfinished/0/all-examples.xml" "${list_of_suite_examples[@]}"
write_report "${fixture_directory}/unfinished/0/examples-run.xml" "a_spec.cr:3:adds" "a_spec.cr:7:subtracts"
write_report "${fixture_directory}/unfinished/1/all-examples.xml" "${list_of_suite_examples[@]}"
expect_check "a slice whose report is missing" 2 "is missing or empty" \
  "${fixture_directory}/unfinished/0" "${fixture_directory}/unfinished/1"

echo "${case_count} cases, ${failure_count} failures"
[ "${failure_count}" = 0 ]
