#!/usr/bin/env bash
#
# Proves, for each platform of fork-ci.yml, that the compiler-NofM slices
# together ran every example of the compiler spec suite exactly once
# (scripts/check_spec_shard_coverage.sh does the proof for one platform).
#
# The slices leave their example lists as directories named
# spec-coverage-PLATFORM-compiler-NofM under COVERAGE_DIRECTORY. The
# platforms checked are:
#
#   linux-x86_64, linux-aarch64   always
#   macos-arm64                   when MACOS_COMPILER_SLICES is `run` and
#                                 LINUX_JOBS is `passed`. It is not required
#                                 when the decision is `skip` (a pull request
#                                 that changes no native binding), nor when
#                                 the Linux jobs failed: the macOS jobs wait
#                                 for Linux, so they were skipped, and the run
#                                 is already red from the Linux failure
#   any other platform            whose slices left lists, so a platform added
#                                 to the matrix is checked as soon as its
#                                 slices upload them
#
# A checked platform whose slices left no lists, or that is missing one slice
# from 0 to M-1, fails the check. MACOS_COMPILER_SLICES is the output of
# scripts/choose_macos_compiler_slices.sh and must be `run` or `skip` (empty
# means the decision job failed); LINUX_JOBS must be `passed` or `failed`.
# Any other value fails the check.
#
# Usage:
#
#   scripts/check_spec_shard_platforms.sh COVERAGE_DIRECTORY MACOS_COMPILER_SLICES LINUX_JOBS
#
# Exit status: 0 when every checked platform's slices ran every example
# exactly once, 1 otherwise.

set -euo pipefail

if [ "$#" != 3 ]; then
  echo "usage: $0 COVERAGE_DIRECTORY MACOS_COMPILER_SLICES LINUX_JOBS" >&2
  exit 1
fi

readonly coverage_directory="$1"
readonly macos_compiler_slices="$2"
readonly linux_jobs="$3"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR

case "${macos_compiler_slices}" in
  run | skip) ;;
  *)
    echo "::error::the macOS compiler slice decision is '${macos_compiler_slices}', not run or skip; the decision job did not finish"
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

list_of_platforms=(linux-x86_64 linux-aarch64)
if [ "${macos_compiler_slices}" = skip ]; then
  echo "macos-arm64: compiler slices skipped on purpose (no native binding changed); not required"
elif [ "${linux_jobs}" = failed ]; then
  echo "macos-arm64: not required, because the Linux jobs it waits on did not pass (the run fails on Linux)"
else
  list_of_platforms+=(macos-arm64)
fi

check_status=0
shopt -s nullglob
for slice_directory in "${coverage_directory}"/spec-coverage-*-compiler-*of*; do
  platform="${slice_directory#"${coverage_directory}"/spec-coverage-}"
  platform="${platform%-compiler-*}"
  case " ${list_of_platforms[*]} " in
    *" ${platform} "*) ;;
    *)
      echo "::notice::slices reported from ${platform}, which is not in the required list; checking it too"
      list_of_platforms+=("${platform}")
      ;;
  esac
done
shopt -u nullglob

for platform in "${list_of_platforms[@]}"; do
  # The slice count comes from the matrix part names (compiler-NofM); every
  # slice 0 to M-1 must have left its lists.
  shopt -s nullglob
  list_of_slice_directories=("${coverage_directory}"/spec-coverage-"${platform}"-compiler-*of*)
  shopt -u nullglob
  if [ "${#list_of_slice_directories[@]}" = 0 ]; then
    echo "::error::compiler specs, ${platform}: no slice left its example lists"
    check_status=1
    continue
  fi
  slice_total="${list_of_slice_directories[0]##*of}"
  list_of_expected_directories=()
  for ((slice_index = 0; slice_index < slice_total; slice_index++)); do
    list_of_expected_directories+=("${coverage_directory}/spec-coverage-${platform}-compiler-${slice_index}of${slice_total}")
  done
  "${SCRIPT_DIR}/check_spec_shard_coverage.sh" "compiler specs, ${platform}" "${list_of_expected_directories[@]}" || check_status=1
done
exit "${check_status}"
