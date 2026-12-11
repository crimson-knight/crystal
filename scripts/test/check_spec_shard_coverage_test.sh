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
# and scripts/check_spec_shard_platforms.sh on coverage directories laid out
# the way the spec-slice-coverage job downloads them:
#
#   macOS slices skipped on purpose (decision skip), Linux complete   pass
#   decision run, Linux passed, every platform complete               pass
#   decision run, Linux passed, macOS left no slices                  fail
#   decision run, macOS left 3 of its 4 slices                        fail
#   decision skip, one Linux slice missing                            fail
#   decision skip, macOS slices present and short of the suite        fail
#   no decision (the decision job failed), Linux complete             fail
#   decision `Skip` (one character off in case)                       fail
#   decision run, Linux failed, macOS skipped after it                pass (the run is red from Linux)
#   decision run, Linux failed, a Linux slice missing                 fail
#   decision skip, Linux failed, Linux complete                       pass
#   Linux result empty, or `Passed` (one character off in case)       fail
#
# Run it from anywhere: scripts/test/check_spec_shard_coverage_test.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly SCRIPT_DIR REPO_ROOT
readonly CHECK="${REPO_ROOT}/scripts/check_spec_shard_coverage.sh"
readonly CHECK_PLATFORMS="${REPO_ROOT}/scripts/check_spec_shard_platforms.sh"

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

# print_indented TEXT: TEXT with each line indented, for a failing case.
print_indented() {
  local line
  while IFS= read -r line; do echo "    ${line}"; done <<<"$1"
}

# expect_platforms DESCRIPTION EXPECTED_STATUS EXPECTED_OUTPUT_TEXT COVERAGE_DIRECTORY DECISION LINUX_JOBS
expect_platforms() {
  local description="$1" expected_status="$2" expected_text="$3"
  case_count=$((case_count + 1))
  local output status=0
  output="$("${CHECK_PLATFORMS}" "$4" "$5" "$6" 2>&1)" || status=$?
  if [ "${status}" != "${expected_status}" ]; then
    echo "FAIL ${description}: exit status ${status}, expected ${expected_status}"
    print_indented "${output}"
    failure_count=$((failure_count + 1))
  elif ! grep -qF -- "${expected_text}" <<<"${output}"; then
    echo "FAIL ${description}: output lacks '${expected_text}'"
    print_indented "${output}"
    failure_count=$((failure_count + 1))
  else
    echo "ok   ${description}"
  fi
}

# write_platform_slices COVERAGE_DIRECTORY PLATFORM SLICE_INDEX...
#
# Writes the lists of four slices (compiler-Nof4) of one platform, for the
# slice indexes given; together the four slices run the suite exactly once.
write_platform_slices() {
  local coverage_directory="$1" platform="$2"
  shift 2
  local slice_index slice_directory
  for slice_index in "$@"; do
    slice_directory="${coverage_directory}/spec-coverage-${platform}-compiler-${slice_index}of4"
    write_report "${slice_directory}/all-examples.xml" "${list_of_suite_examples[@]}"
    write_report "${slice_directory}/examples-run.xml" "${list_of_suite_examples[${slice_index}]}"
  done
}

# write_linux_slices COVERAGE_DIRECTORY: both Linux platforms, every slice.
write_linux_slices() {
  write_platform_slices "$1" linux-x86_64 0 1 2 3
  write_platform_slices "$1" linux-aarch64 0 1 2 3
}

write_linux_slices "${fixture_directory}/platforms-skip"
expect_platforms "macOS slices skipped on purpose, Linux complete" 0 "macos-arm64: compiler slices skipped on purpose" \
  "${fixture_directory}/platforms-skip" skip passed

write_linux_slices "${fixture_directory}/platforms-all"
write_platform_slices "${fixture_directory}/platforms-all" macos-arm64 0 1 2 3
expect_platforms "decision run, every platform complete" 0 "compiler specs, macos-arm64: every example ran exactly once" \
  "${fixture_directory}/platforms-all" run passed

write_linux_slices "${fixture_directory}/platforms-run-no-macos"
expect_platforms "decision run, macOS left no slices" 1 "compiler specs, macos-arm64: no slice left its example lists" \
  "${fixture_directory}/platforms-run-no-macos" run passed

write_linux_slices "${fixture_directory}/platforms-run-macos-short"
write_platform_slices "${fixture_directory}/platforms-run-macos-short" macos-arm64 0 1 3
expect_platforms "decision run, macOS left 3 of its 4 slices" 1 "spec-coverage-macos-arm64-compiler-2of4/all-examples.xml is missing or empty" \
  "${fixture_directory}/platforms-run-macos-short" run passed

write_platform_slices "${fixture_directory}/platforms-skip-linux-short" linux-x86_64 0 1 2 3
write_platform_slices "${fixture_directory}/platforms-skip-linux-short" linux-aarch64 0 1 2
expect_platforms "decision skip, one Linux slice missing" 1 "spec-coverage-linux-aarch64-compiler-3of4/all-examples.xml is missing or empty" \
  "${fixture_directory}/platforms-skip-linux-short" skip passed

write_linux_slices "${fixture_directory}/platforms-skip-macos-present"
write_platform_slices "${fixture_directory}/platforms-skip-macos-present" macos-arm64 0 1
expect_platforms "decision skip, macOS slices present and short of the suite" 1 "slices reported from macos-arm64" \
  "${fixture_directory}/platforms-skip-macos-present" skip passed

write_linux_slices "${fixture_directory}/platforms-no-decision"
expect_platforms "no decision (the decision job failed), Linux complete" 1 "the macOS compiler slice decision is '', not run or skip" \
  "${fixture_directory}/platforms-no-decision" "" passed

write_linux_slices "${fixture_directory}/platforms-skip-case"
expect_platforms "decision Skip, one character off in case" 1 "the macOS compiler slice decision is 'Skip', not run or skip" \
  "${fixture_directory}/platforms-skip-case" Skip passed

# Linux first: the macOS jobs wait for Linux, so a Linux failure skips them.
write_linux_slices "${fixture_directory}/platforms-linux-failed"
expect_platforms "decision run, Linux failed, macOS skipped after it" 0 "macos-arm64: not required, because the Linux jobs it waits on did not pass" \
  "${fixture_directory}/platforms-linux-failed" run failed

write_platform_slices "${fixture_directory}/platforms-linux-failed-short" linux-x86_64 0 1 2 3
write_platform_slices "${fixture_directory}/platforms-linux-failed-short" linux-aarch64 0 2 3
expect_platforms "decision run, Linux failed, a Linux slice missing" 1 "spec-coverage-linux-aarch64-compiler-1of4/all-examples.xml is missing or empty" \
  "${fixture_directory}/platforms-linux-failed-short" run failed

write_linux_slices "${fixture_directory}/platforms-skip-linux-failed"
expect_platforms "decision skip, Linux failed, Linux complete" 0 "compiler slices skipped on purpose" \
  "${fixture_directory}/platforms-skip-linux-failed" skip failed

write_linux_slices "${fixture_directory}/platforms-linux-empty"
expect_platforms "Linux result empty" 1 "the Linux jobs' result is '', not passed or failed" \
  "${fixture_directory}/platforms-linux-empty" run ""

write_linux_slices "${fixture_directory}/platforms-linux-case"
expect_platforms "Linux result Passed, one character off in case" 1 "the Linux jobs' result is 'Passed', not passed or failed" \
  "${fixture_directory}/platforms-linux-case" run Passed

echo "${case_count} cases, ${failure_count} failures"
[ "${failure_count}" = 0 ]
