#!/usr/bin/env bash
#
# Proves, for each platform of fork-ci.yml, that the chosen suite's slices
# together ran every example exactly once
# (scripts/check_spec_shard_coverage.sh does the proof for one platform).
#
# The slices leave their example lists as directories named
# spec-coverage-PLATFORM-SUITE-NofM under COVERAGE_DIRECTORY. The
# platforms checked are:
#
#   linux-x86_64                  always
#   linux-aarch64                 except an explicitly reduced, portable PR
#   macos-arm64                   when the macOS decision is `run`, Linux
#                                 passed, and MACOS_JOBS is not `cancelled`
#   any other platform            whose slices left lists, so a platform added
#                                 to the matrix is checked as soon as its
#                                 slices upload them (macos-arm64 included,
#                                 when it is not required but left lists,
#                                 unless MACOS_JOBS is `cancelled`)
#
# A checked platform whose slices left no lists, or that is missing one slice
# from 0 to M-1, fails the check. MACOS_DECISION is the output of
# scripts/choose_macos_jobs.sh and must be `run` or `skip` (empty means the
# decision job failed); LINUX_JOBS must be `passed` or `failed`. Any other
# value fails the check.
#
# The environment variable MACOS_JOBS is `finished` (the default when it is
# unset) or `cancelled`: fork-ci.yml sets `cancelled` only on a pull request
# whose macOS jobs were cancelled (no runner, or a timeout) and none failed.
# agent-merge --macos-follow-up lets such a pull request merge and reruns the
# cancelled jobs after the merge. Any other value fails the check.
#
# Usage:
#
#   [MACOS_JOBS=finished|cancelled] scripts/check_spec_shard_platforms.sh COVERAGE_DIRECTORY MACOS_DECISION LINUX_JOBS [compiler|release]
#
# Exit status: 0 when every checked platform's slices ran every example
# exactly once, 1 otherwise.

set -euo pipefail

if [ "$#" != 3 ] && [ "$#" != 4 ]; then
  echo "usage: [MACOS_JOBS=finished|cancelled] $0 COVERAGE_DIRECTORY MACOS_DECISION LINUX_JOBS [compiler|release]" >&2
  exit 1
fi

readonly coverage_directory="$1"
readonly macos_decision="$2"
readonly linux_jobs="$3"
readonly suite="${4-compiler}"
readonly macos_jobs="${MACOS_JOBS-finished}"
# Require the complete matrix even if all reporters agree on a shorter one.
case "$suite" in
  compiler) slice_total=4 ;;
  release) slice_total=2 ;;
  *) echo "::error::unknown suite '$suite'"; exit 1 ;;
esac
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR

case "${macos_decision}" in
  run | skip) ;;
  *)
    echo "::error::the macOS decision is '${macos_decision}', not run or skip; the decision job did not finish"
    exit 1
    ;;
esac
case "${macos_jobs}" in
  finished | cancelled) ;;
  *)
    echo "::error::MACOS_JOBS is '${macos_jobs}', not finished or cancelled"
    exit 1
    ;;
esac
case "${linux_jobs}" in
  passed | failed) ;;
  *)
    echo "::error::the Linux jobs' result is '${linux_jobs}', not passed or failed"
    exit 1
    ;;
esac

# Older callers require both. An empty output from the workflow is a failure.
list_of_platforms=(linux-x86_64)
readonly all_linux='["x86_64","aarch64"]'
case "${LINUX_ARCHES-$all_linux}" in
  "$all_linux") list_of_platforms+=(linux-aarch64) ;;
  '["x86_64"]')
    if [[ "${GITHUB_EVENT_NAME:-}" != pull_request || "$macos_decision" != skip ]]; then
      echo "::error::invalid Linux architecture selection"
      exit 1
    fi
    echo "linux-aarch64: $suite slices skipped on a portable pull request"
    ;;
  *) echo "::error::invalid Linux architecture selection"; exit 1 ;;
esac
if [ "${macos_decision}" = skip ]; then
  echo "macos-arm64: ${suite} slices skipped on purpose (no macOS-specific path changed); not required"
elif [ "${linux_jobs}" = failed ]; then
  echo "macos-arm64: not required, because the Linux jobs it waits on did not pass (the run fails on Linux)"
elif [ "${macos_jobs}" = cancelled ]; then
  echo "::warning::macos-arm64: ${suite} slices not required, because a macOS job of this pull request was cancelled (no runner, or a timeout); agent-merge --macos-follow-up reruns it after the merge"
else
  list_of_platforms+=(macos-arm64)
fi

check_status=0
shopt -s nullglob
for slice_directory in "${coverage_directory}"/spec-coverage-*-"$suite"-*; do
  platform="${slice_directory#"${coverage_directory}"/spec-coverage-}"
  platform="${platform%-"$suite"-*}"
  case " ${list_of_platforms[*]} " in
    *" ${platform} "*) ;;
    *)
      # A cancelled macOS job leaves some slices' lists and not others;
      # the rerun after the merge checks the whole platform.
      if [ "${platform}" = macos-arm64 ] && [ "${macos_jobs}" = cancelled ]; then
        echo "::notice::slices reported from macos-arm64 before a macOS job was cancelled; the rerun after the merge checks them"
        continue
      fi
      echo "::notice::slices reported from ${platform}, which is not in the required list; checking it too"
      list_of_platforms+=("${platform}")
      ;;
  esac
done
shopt -u nullglob

for platform in "${list_of_platforms[@]}"; do
  prefix="${coverage_directory}/spec-coverage-${platform}-${suite}-"
  shopt -s nullglob
  list_of_slice_directories=("${prefix}"*)
  shopt -u nullglob
  if [ "${#list_of_slice_directories[@]}" = 0 ]; then
    echo "::error::${suite} specs, ${platform}: no slice left its example lists"
    check_status=1
    continue
  fi
  list_of_expected_directories=()
  for ((slice_index = 0; slice_index < slice_total; slice_index++)); do
    list_of_expected_directories+=("${prefix}${slice_index}of${slice_total}")
  done
  for directory in "${list_of_slice_directories[@]}"; do
    case " ${list_of_expected_directories[*]} " in
      *" $directory "*) ;;
      *) echo "::error::unexpected slice $directory"; check_status=1 ;;
    esac
  done
  "${SCRIPT_DIR}/check_spec_shard_coverage.sh" "${suite} specs, ${platform}" "${list_of_expected_directories[@]}" || check_status=1
done
exit "${check_status}"
