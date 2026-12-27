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
#   slices checked out at different roots, same suite pass
#   different roots, a different file inside          fail
#   a file outside the checkout root                  kept absolute
#   a description quoting the root, different roots   pass
#   the same, naming a different file after the root  fail
#   a slice with no checkout-root, or a bad one       report error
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
#   release, decision run, macOS missing one or both slices           fail
#   release, decision skip, no macOS lists                            pass
#   MACOS_JOBS=cancelled, decision run, no macOS lists                pass (compiler and release)
#   MACOS_JOBS=finished, decision run, no macOS lists                 fail
#   MACOS_JOBS=cancelled, 3 of 4 macOS slices left lists              pass
#   MACOS_JOBS=cancelled, one Linux slice missing                     fail
#   MACOS_JOBS empty, or `Cancelled` (one character off in case)      fail
#
# Run it from anywhere: scripts/test/check_spec_shard_coverage_test.sh

set -euo pipefail

# Each case sets MACOS_JOBS itself; one from the caller's environment would
# change the cases that leave it unset.
unset MACOS_JOBS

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

# A canceled pull request can release an unfinished Linux run. After Linux
# passes its lists are required, even when the Mac moves to follow-up.
gate="$(sed -n '/^  spec-slice-coverage:$/,/^  [a-z][-a-z0-9]*:$/p' "$REPO_ROOT/.github/workflows/fork-ci.yml")"
case_count=$((case_count + 1))
if grep -Fqx "      always() && (github.event_name != 'pull_request' || !cancelled() ||" <<<"$gate" &&
   grep -Fqx "      (needs.linux.result == 'success' && needs.wasm32-simd.result == 'success' && needs.llvm15-simd.result == 'success')) &&" <<<"$gate"; then
  echo "ok   retain Linux coverage for a canceled Mac follow-up"
else
  echo "FAIL coverage must check live failures and completed Linux runs"
  failure_count=$((failure_count + 1))
fi

# write_report PATH EXAMPLE...
#
# Each EXAMPLE is "file:line:description"; the report holds one testcase per
# example, in the spec runner's JUnit layout, with each file under the
# checkout root ${checkout_root} (a file starting with / is written as it is).
# The report's directory gets a checkout-root file naming that root, as the
# CI slices write it.
checkout_root="/src"
write_report() {
  local path="$1"
  shift
  mkdir -p "$(dirname "${path}")"
  echo "${checkout_root}" >"$(dirname "${path}")/checkout-root"
  {
    echo '<?xml version="1.0"?>'
    echo "<testsuite tests=\"$#\" skipped=\"0\" errors=\"0\" failures=\"0\" time=\"0.1\" timestamp=\"2026-12-10T00:00:00Z\" hostname=\"fixture\">"
    local example file line description
    for example in "$@"; do
      file="${example%%:*}"
      line="${example#*:}"
      line="${line%%:*}"
      description="${example#*:*:}"
      if [[ "${file}" != /* ]]; then file="${checkout_root}/${file}"; fi
      echo "  <testcase file=\"${file}\" classname=\"$(basename "${file%.cr}")\" name=\"${description}\" line=\"${line}\" time=\"0.01\"/>"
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
expect_check "an example run in no slice" 1 "not run: a_spec.cr:7 a_spec subtracts" \
  "${fixture_directory}/missing/0" "${fixture_directory}/missing/1"

# One example runs in both slices.
write_report "${fixture_directory}/twice/0/all-examples.xml" "${list_of_suite_examples[@]}"
write_report "${fixture_directory}/twice/0/examples-run.xml" "a_spec.cr:3:adds" "a_spec.cr:7:subtracts" "b_spec.cr:9:formats"
write_report "${fixture_directory}/twice/1/all-examples.xml" "${list_of_suite_examples[@]}"
write_report "${fixture_directory}/twice/1/examples-run.xml" "b_spec.cr:9:formats" "b_spec.cr:2:parses &quot;quoted&quot; text"
expect_check "an example run in two slices" 1 "extra run: b_spec.cr:9 b_spec formats" \
  "${fixture_directory}/twice/0" "${fixture_directory}/twice/1"

# The slices list different suites, as when they built different spec binaries.
write_report "${fixture_directory}/different/0/all-examples.xml" "${list_of_suite_examples[@]}"
write_report "${fixture_directory}/different/0/examples-run.xml" "a_spec.cr:3:adds" "a_spec.cr:7:subtracts"
write_report "${fixture_directory}/different/1/all-examples.xml" "a_spec.cr:3:adds" "a_spec.cr:7:subtracts"
write_report "${fixture_directory}/different/1/examples-run.xml" "b_spec.cr:9:formats"
expect_check "slices that list different suites" 1 "lists a different suite" \
  "${fixture_directory}/different/0" "${fixture_directory}/different/1"

# The same suite, checked out at a different root by each slice (each Mac
# Studio runner slot has its own folder); one root ends in a slash.
checkout_root="/Volumes/ghw4/runner/_work/crystal/crystal"
write_report "${fixture_directory}/roots/0/all-examples.xml" "${list_of_suite_examples[@]}"
write_report "${fixture_directory}/roots/0/examples-run.xml" "a_spec.cr:7:subtracts" "a_spec.cr:3:adds"
checkout_root="/Volumes/ghw2/runner/_work/crystal/crystal"
write_report "${fixture_directory}/roots/1/all-examples.xml" "${list_of_suite_examples[@]}"
write_report "${fixture_directory}/roots/1/examples-run.xml" "b_spec.cr:9:formats" "b_spec.cr:2:parses &quot;quoted&quot; text"
echo "/Volumes/ghw2/runner/_work/crystal/crystal/" >"${fixture_directory}/roots/1/checkout-root"
expect_check "slices checked out at different roots, same suite" 0 "every example ran exactly once" \
  "${fixture_directory}/roots/0" "${fixture_directory}/roots/1"

# Different roots, and the second slice's suite has one file renamed: still a
# different suite.
checkout_root="/Volumes/ghw4/runner/_work/crystal/crystal"
write_report "${fixture_directory}/roots-differ/0/all-examples.xml" "${list_of_suite_examples[@]}"
write_report "${fixture_directory}/roots-differ/0/examples-run.xml" "a_spec.cr:7:subtracts" "a_spec.cr:3:adds"
checkout_root="/Volumes/ghw2/runner/_work/crystal/crystal"
write_report "${fixture_directory}/roots-differ/1/all-examples.xml" "a_spec.cr:3:adds" "a_spec.cr:7:subtracts" "b_spec.cr:2:parses &quot;quoted&quot; text" "c_spec.cr:9:formats"
write_report "${fixture_directory}/roots-differ/1/examples-run.xml" "c_spec.cr:9:formats" "b_spec.cr:2:parses &quot;quoted&quot; text"
expect_check "different roots, a different file inside" 1 "lists a different suite" \
  "${fixture_directory}/roots-differ/0" "${fixture_directory}/roots-differ/1"

# A file outside the checkout root keeps its absolute path, so the same file
# outside two different roots is still one example, and one step outside a
# root (a sibling folder sharing its name as a prefix) is not stripped.
checkout_root="/Volumes/ghw4/runner/_work/crystal/crystal"
write_report "${fixture_directory}/outside/0/all-examples.xml" "a_spec.cr:3:adds" "/opt/shared/d_spec.cr:5:loads" "/Volumes/ghw4/runner/_work/crystal/crystalx/e_spec.cr:1:runs"
write_report "${fixture_directory}/outside/0/examples-run.xml" "a_spec.cr:3:adds"
checkout_root="/Volumes/ghw2/runner/_work/crystal/crystal"
write_report "${fixture_directory}/outside/1/all-examples.xml" "a_spec.cr:3:adds" "/opt/shared/d_spec.cr:5:loads" "/Volumes/ghw4/runner/_work/crystal/crystalx/e_spec.cr:1:runs"
write_report "${fixture_directory}/outside/1/examples-run.xml" "/opt/shared/d_spec.cr:5:loads"
expect_check "a file outside the checkout root is kept absolute" 1 "not run: /Volumes/ghw4/runner/_work/crystal/crystalx/e_spec.cr:1 e_spec runs" \
  "${fixture_directory}/outside/0" "${fixture_directory}/outside/1"
checkout_root="/src"

# A description quotes the spec file's own path, with and without its leading
# slash (as crystal_path_spec's "doesn't finds" example did): different roots,
# the same suite.
checkout_root="/Volumes/ghw4/runner/_work/crystal/crystal"
write_report "${fixture_directory}/root-in-name/0/all-examples.xml" "a_spec.cr:3:finds /Volumes/ghw4/runner/_work/crystal/crystal/a_spec.cr" "a_spec.cr:7:skips Volumes/ghw4/runner/_work/crystal/crystal/a_spec.cr"
write_report "${fixture_directory}/root-in-name/0/examples-run.xml" "a_spec.cr:3:finds /Volumes/ghw4/runner/_work/crystal/crystal/a_spec.cr"
checkout_root="/Volumes/ghw2/runner/_work/crystal/crystal"
write_report "${fixture_directory}/root-in-name/1/all-examples.xml" "a_spec.cr:3:finds /Volumes/ghw2/runner/_work/crystal/crystal/a_spec.cr" "a_spec.cr:7:skips Volumes/ghw2/runner/_work/crystal/crystal/a_spec.cr"
write_report "${fixture_directory}/root-in-name/1/examples-run.xml" "a_spec.cr:7:skips Volumes/ghw2/runner/_work/crystal/crystal/a_spec.cr"
expect_check "a description that quotes the checkout root, different roots" 0 "every example ran exactly once" \
  "${fixture_directory}/root-in-name/0" "${fixture_directory}/root-in-name/1"

# The same, but one slice's description names another file after the root:
# still a different suite.
checkout_root="/Volumes/ghw4/runner/_work/crystal/crystal"
write_report "${fixture_directory}/root-in-name-differs/0/all-examples.xml" "a_spec.cr:7:skips Volumes/ghw4/runner/_work/crystal/crystal/a_spec.cr"
write_report "${fixture_directory}/root-in-name-differs/0/examples-run.xml" "a_spec.cr:7:skips Volumes/ghw4/runner/_work/crystal/crystal/a_spec.cr"
checkout_root="/Volumes/ghw2/runner/_work/crystal/crystal"
write_report "${fixture_directory}/root-in-name-differs/1/all-examples.xml" "a_spec.cr:7:skips Volumes/ghw2/runner/_work/crystal/crystal/b_spec.cr"
write_report "${fixture_directory}/root-in-name-differs/1/examples-run.xml"
expect_check "a description that quotes the root, then a different file" 1 "lists a different suite" \
  "${fixture_directory}/root-in-name-differs/0" "${fixture_directory}/root-in-name-differs/1"
checkout_root="/src"

# A slice that recorded no checkout root, and one that recorded a relative path.
write_report "${fixture_directory}/no-root/0/all-examples.xml" "${list_of_suite_examples[@]}"
write_report "${fixture_directory}/no-root/0/examples-run.xml" "a_spec.cr:3:adds" "a_spec.cr:7:subtracts"
write_report "${fixture_directory}/no-root/1/all-examples.xml" "${list_of_suite_examples[@]}"
write_report "${fixture_directory}/no-root/1/examples-run.xml" "b_spec.cr:9:formats" "b_spec.cr:2:parses &quot;quoted&quot; text"
rm "${fixture_directory}/no-root/1/checkout-root"
expect_check "a slice with no checkout-root" 2 "did not record where it was checked out" \
  "${fixture_directory}/no-root/0" "${fixture_directory}/no-root/1"
echo "src" >"${fixture_directory}/no-root/1/checkout-root"
expect_check "a slice whose checkout-root is a relative path" 2 "not one absolute path below /" \
  "${fixture_directory}/no-root/0" "${fixture_directory}/no-root/1"
echo "/" >"${fixture_directory}/no-root/1/checkout-root"
expect_check "a slice whose checkout-root is /" 2 "not one absolute path below /" \
  "${fixture_directory}/no-root/0" "${fixture_directory}/no-root/1"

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
  output="$("${CHECK_PLATFORMS}" "${@:4}" 2>&1)" || status=$?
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
expect_platforms "macOS slices skipped on purpose, Linux complete" 0 "macos-arm64: compiler slices skipped on purpose by the Mac job decision" \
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
expect_platforms "no decision (the decision job failed), Linux complete" 1 "the macOS decision is '', not run or skip" \
  "${fixture_directory}/platforms-no-decision" "" passed

write_linux_slices "${fixture_directory}/platforms-skip-case"
expect_platforms "decision Skip, one character off in case" 1 "the macOS decision is 'Skip', not run or skip" \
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

# Release follows the same macOS decision as compiler.
release="${fixture_directory}/release"
for platform in linux-x86_64 linux-aarch64 macos-arm64; do
  for index in 0 1; do
    slice="${release}/spec-coverage-${platform}-release-${index}of2"
    write_report "${slice}/all-examples.xml" "${list_of_suite_examples[@]}"
    write_report "${slice}/examples-run.xml" "${list_of_suite_examples[index]}" "${list_of_suite_examples[index+2]}"
  done
done
# Only an explicit portable PR may omit Linux ARM. Legacy callers require both.
portable="$fixture_directory/portable"
both='["x86_64","aarch64"]'
one='["x86_64"]'
write_platform_slices "$portable" linux-x86_64 0 1 2 3
cp -R "$release/spec-coverage-linux-x86_64-release-0of2" "$portable/"
cp -R "$release/spec-coverage-linux-x86_64-release-1of2" "$portable/"
for suite in compiler release; do
  GITHUB_EVENT_NAME=pull_request LINUX_ARCHES="$one" expect_platforms "portable $suite" 0 \
    "$suite specs, linux-x86_64: every example ran exactly once" "$portable" skip passed "$suite"
  GITHUB_EVENT_NAME=pull_request LINUX_ARCHES="$both" expect_platforms "ARM required on Linux-only $suite" 1 \
    "linux-aarch64: no slice left its example lists" "$portable" skip passed "$suite"
  GITHUB_EVENT_NAME=pull_request LINUX_ARCHES="$both" expect_platforms "ARM required with macOS $suite" 1 \
    "linux-aarch64: no slice left its example lists" "$portable" run passed "$suite"
done
for event in push workflow_dispatch ""; do
  GITHUB_EVENT_NAME="$event" LINUX_ARCHES="$one" expect_platforms "reduced matrix outside PR ($event)" 1 \
    "invalid Linux architecture selection" "$portable" skip passed
done
for selection in "" '[]' '["aarch64"]' '["x86_64","other"]'; do
  GITHUB_EVENT_NAME=pull_request LINUX_ARCHES="$selection" expect_platforms "invalid matrix ($selection)" 1 \
    "invalid Linux architecture selection" "$portable" skip passed
done
GITHUB_EVENT_NAME=pull_request LINUX_ARCHES="$one" expect_platforms "reduced native matrix" 1 \
  "invalid Linux architecture selection" "$portable" run passed
expect_platforms "legacy callers require ARM" 1 "linux-aarch64: no slice left its example lists" "$portable" skip passed
for part in compiler-3of4 release-1of2; do
  dir="spec-coverage-linux-x86_64-$part"
  mv "$portable/$dir" "$fixture_directory/$dir"
  GITHUB_EVENT_NAME=pull_request LINUX_ARCHES="$one" expect_platforms "last x86_64 $part missing" 1 \
    "$dir/all-examples.xml is missing" "$portable" skip passed "${part%-*}"
  mv "$fixture_directory/$dir" "$portable/$dir"
done
write_platform_slices "$portable" linux-aarch64 0
GITHUB_EVENT_NAME=pull_request LINUX_ARCHES="$one" expect_platforms "unexpected partial ARM" 1 \
  "linux-aarch64-compiler-1of4/all-examples.xml is missing" "$portable" skip passed

expect_platforms "release, decision run, every platform complete" 0 "release specs, macos-arm64: every example ran exactly once" \
  "$release" run passed release
expect_platforms "release, decision skip, macOS lists present are still checked" 0 "release specs, macos-arm64: every example ran exactly once" \
  "$release" skip passed release
mac="${release}/spec-coverage-macos-arm64-release"
mv "${mac}-1of2" "${fixture_directory}/held"
expect_platforms "one macOS release slice missing" 1 "release-1of2/all-examples.xml is missing" \
  "$release" run passed release
mv "${mac}-0of2" "${fixture_directory}/held-too"
expect_platforms "all macOS release slices missing" 1 "release specs, macos-arm64: no slice" \
  "$release" run passed release
expect_platforms "release, decision skip, no macOS lists" 0 "macos-arm64: release slices skipped on purpose" \
  "$release" skip passed release
expect_platforms "Linux failed before macOS release" 0 "release specs, linux-x86_64: every example ran exactly once" \
  "$release" run failed release
first="${release}/spec-coverage-linux-x86_64-release-0of2"
cp -R "$first" "${release}/spec-coverage-linux-x86_64-release-2of2"
expect_platforms "release index just outside the matrix" 1 "unexpected slice" "$release" run failed release
mv "${release}/spec-coverage-linux-x86_64-release-2of2" "${fixture_directory}/extra"
write_report "$first/examples-run.xml" "${list_of_suite_examples[0]}" "${list_of_suite_examples[1]}"
expect_platforms "one duplicate hides a missing release example by count" 1 "1 examples run in no slice, 1 extra runs" \
  "$release" run failed release
expect_platforms "unknown suite" 1 "unknown suite" "$release" run failed releases

# MACOS_JOBS=cancelled: a pull request whose macOS jobs were cancelled (no
# runner, or a timeout) does not require macOS lists; any value other than
# finished or cancelled is refused.
write_linux_slices "${fixture_directory}/platforms-macos-cancelled"
MACOS_JOBS=cancelled expect_platforms "decision run, macOS jobs cancelled, no macOS lists" 0 "a macOS job of this pull request was cancelled" \
  "${fixture_directory}/platforms-macos-cancelled" run passed
MACOS_JOBS=finished expect_platforms "decision run, macOS jobs finished, no macOS lists" 1 "compiler specs, macos-arm64: no slice left its example lists" \
  "${fixture_directory}/platforms-macos-cancelled" run passed
release_linux="${fixture_directory}/release-linux-only"
for platform in linux-x86_64 linux-aarch64; do
  for index in 0 1; do
    slice="${release_linux}/spec-coverage-${platform}-release-${index}of2"
    write_report "${slice}/all-examples.xml" "${list_of_suite_examples[@]}"
    write_report "${slice}/examples-run.xml" "${list_of_suite_examples[index]}" "${list_of_suite_examples[index+2]}"
  done
done
MACOS_JOBS=cancelled expect_platforms "release, decision run, macOS jobs cancelled, no macOS lists" 0 "release slices not required" \
  "${release_linux}" run passed release
mv "$release_linux/spec-coverage-linux-x86_64-release-1of2" "$fixture_directory/held-release"
MACOS_JOBS=cancelled expect_platforms "release, canceled Mac still needs every Linux slice" 1 "spec-coverage-linux-x86_64-release-1of2/all-examples.xml is missing or empty" \
  "$release_linux" run passed release
mv "$fixture_directory/held-release" "$release_linux/spec-coverage-linux-x86_64-release-1of2"
write_platform_slices "${fixture_directory}/platforms-macos-cancelled-short" linux-x86_64 0 1 2 3
write_platform_slices "${fixture_directory}/platforms-macos-cancelled-short" linux-aarch64 0 1 2
MACOS_JOBS=cancelled expect_platforms "macOS jobs cancelled, one Linux slice missing" 1 "spec-coverage-linux-aarch64-compiler-3of4/all-examples.xml is missing or empty" \
  "${fixture_directory}/platforms-macos-cancelled-short" run passed
write_linux_slices "${fixture_directory}/platforms-macos-cancelled-partial"
write_platform_slices "${fixture_directory}/platforms-macos-cancelled-partial" macos-arm64 0 1 3
MACOS_JOBS=cancelled expect_platforms "macOS jobs cancelled after 3 of 4 slices left lists" 0 "before a macOS job was cancelled" \
  "${fixture_directory}/platforms-macos-cancelled-partial" run passed
MACOS_JOBS="" expect_platforms "MACOS_JOBS empty" 1 "MACOS_JOBS is '', not finished or cancelled" \
  "${fixture_directory}/platforms-macos-cancelled" run passed
MACOS_JOBS=Cancelled expect_platforms "MACOS_JOBS Cancelled, one character off in case" 1 "MACOS_JOBS is 'Cancelled', not finished or cancelled" \
  "${fixture_directory}/platforms-macos-cancelled" run passed

echo "${case_count} cases, ${failure_count} failures"
[ "${failure_count}" = 0 ]
