#!/usr/bin/env bash
#
# Test for scripts/choose_linux_runner.sh. Each case gives the script one
# architecture and the workflow context of one event, and checks the runner
# it prints:
#
#   the Studio runner   a push, a workflow_dispatch, a pull request from a
#                       branch of crimson-knight/crystal; for aarch64 and x86_64
#   GitHub's runner     a pull request from an outside fork, from a fork whose
#                       name differs by one character or by case, from a
#                       deleted head repository; a pull_request_target, a
#                       schedule or an unknown event; the workflow running in
#                       another repository; any event while
#                       FORK_CI_LINUX_RUNNER is `hosted`
#   refused (exit 2)    an architecture other than aarch64 or x86_64
#
# Run it from anywhere: scripts/test/choose_linux_runner_test.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly SCRIPT_DIR REPO_ROOT
readonly CHOOSE="${REPO_ROOT}/scripts/choose_linux_runner.sh"

readonly studio_arm='["self-hosted","Linux","ARM64","crimson-studio-linux"]'
readonly studio_x64='["self-hosted","Linux","X64","crimson-studio-linux"]'
readonly hosted_arm='"ubuntu-24.04-arm"'
readonly hosted_x64='"ubuntu-24.04"'
readonly own="crimson-knight/crystal"

failure_count=0
case_count=0

# expect_runner EXPECTED DESCRIPTION ARCH REPOSITORY EVENT_NAME HEAD_REPOSITORY RUNNER_SETTING
expect_runner() {
  local expected="$1" description="$2"
  local output status=0
  case_count=$((case_count + 1))
  output="$(REPOSITORY="$4" EVENT_NAME="$5" HEAD_REPOSITORY="$6" RUNNER_SETTING="$7" "${CHOOSE}" "$3" 2>/dev/null)" || status=$?
  if [[ "${status}" != 0 ]]; then
    echo "FAIL ${description}: exit ${status}"
    failure_count=$((failure_count + 1))
  elif [[ "${output}" != "${expected}" ]]; then
    echo "FAIL ${description}: chose ${output}, expected ${expected}"
    failure_count=$((failure_count + 1))
  else
    echo "ok   ${description}: ${output}"
  fi
}

# expect_refused DESCRIPTION ARCH
expect_refused() {
  local description="$1" status=0
  case_count=$((case_count + 1))
  REPOSITORY="${own}" EVENT_NAME=push HEAD_REPOSITORY="" RUNNER_SETTING="" "${CHOOSE}" "$2" >/dev/null 2>&1 || status=$?
  if [[ "${status}" == 2 ]]; then
    echo "ok   ${description}: exit 2"
  else
    echo "FAIL ${description}: exit ${status}, expected 2"
    failure_count=$((failure_count + 1))
  fi
}

for arch in aarch64 x86_64; do
  if [[ "${arch}" == aarch64 ]]; then studio="${studio_arm}" hosted="${hosted_arm}"; else studio="${studio_x64}" hosted="${hosted_x64}"; fi

  expect_runner "${studio}" "${arch}: a push to ${own}" "${arch}" "${own}" push "" ""
  expect_runner "${studio}" "${arch}: a workflow_dispatch on ${own}" "${arch}" "${own}" workflow_dispatch "" ""
  expect_runner "${studio}" "${arch}: a pull request from a branch of ${own}" "${arch}" "${own}" pull_request "${own}" ""
  expect_runner "${studio}" "${arch}: a setting other than hosted changes nothing" "${arch}" "${own}" push "" "studio"

  expect_runner "${hosted}" "${arch}: a pull request from an outside fork" "${arch}" "${own}" pull_request "someone/crystal" ""
  expect_runner "${hosted}" "${arch}: a pull request from a fork named one character longer" "${arch}" "${own}" pull_request "${own}x" ""
  expect_runner "${hosted}" "${arch}: a pull request from a fork named one character shorter" "${arch}" "${own}" pull_request "${own%?}" ""
  expect_runner "${hosted}" "${arch}: a pull request from a fork whose name differs in case" "${arch}" "${own}" pull_request "Crimson-Knight/crystal" ""
  expect_runner "${hosted}" "${arch}: a pull request from crystal-lang/crystal" "${arch}" "${own}" pull_request "crystal-lang/crystal" ""
  expect_runner "${hosted}" "${arch}: a pull request whose head repository was deleted" "${arch}" "${own}" pull_request "" ""
  expect_runner "${hosted}" "${arch}: a pull_request_target, even naming ${own} as head" "${arch}" "${own}" pull_request_target "${own}" ""
  expect_runner "${hosted}" "${arch}: a schedule" "${arch}" "${own}" schedule "" ""
  expect_runner "${hosted}" "${arch}: an empty event name" "${arch}" "${own}" "" "" ""
  expect_runner "${hosted}" "${arch}: a push to another repository (a fork running this workflow)" "${arch}" "someone/crystal" push "" ""
  expect_runner "${hosted}" "${arch}: a pull request inside another repository" "${arch}" "someone/crystal" pull_request "someone/crystal" ""
  expect_runner "${hosted}" "${arch}: a push while FORK_CI_LINUX_RUNNER is hosted" "${arch}" "${own}" push "" "hosted"
  expect_runner "${hosted}" "${arch}: an own-branch pull request while FORK_CI_LINUX_RUNNER is hosted" "${arch}" "${own}" pull_request "${own}" "hosted"
done

expect_refused "an empty architecture" ""
expect_refused "arm64 (the macOS spelling)" arm64
expect_refused "x86_64 with a trailing space" "x86_64 "
expect_refused "AARCH64 in capitals" AARCH64

echo "${case_count} cases, ${failure_count} failed"
if [[ "${failure_count}" != 0 ]]; then
  exit 1
fi
