#!/usr/bin/env bash
#
# Test for scripts/choose_linux_runner.sh. Each case gives the script one
# architecture, the workflow context of one event and the repository
# variable FORK_CI_LINUX_RUNNER, and checks the runner it prints:
#
#   the Studio runner   aarch64 (and x86_64 while the variable is `studio`):
#                       a push, a workflow_dispatch, a pull request from a
#                       branch of crimson-knight/crystal
#   GitHub's runner     x86_64 while the variable is unset, empty, `hosted` or
#                       anything but `studio`; and for both architectures a
#                       pull request from an outside fork, from a fork whose
#                       name differs by one character or by case, from a
#                       deleted head repository; a pull_request_target, a
#                       schedule or an unknown event; the workflow running in
#                       another repository; any event while the variable is
#                       `hosted`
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

# The own-code cases, for aarch64 with the variable unset and for both
# architectures with the variable `studio`.
for case_setting in "aarch64:" "aarch64:studio" "x86_64:studio"; do
  arch="${case_setting%%:*}" setting="${case_setting#*:}"
  if [[ "${arch}" == aarch64 ]]; then studio="${studio_arm}" hosted="${hosted_arm}"; else studio="${studio_x64}" hosted="${hosted_x64}"; fi
  label="${arch}, setting '${setting}'"

  expect_runner "${studio}" "${label}: a push to ${own}" "${arch}" "${own}" push "" "${setting}"
  expect_runner "${studio}" "${label}: a workflow_dispatch on ${own}" "${arch}" "${own}" workflow_dispatch "" "${setting}"
  expect_runner "${studio}" "${label}: a pull request from a branch of ${own}" "${arch}" "${own}" pull_request "${own}" "${setting}"

  expect_runner "${hosted}" "${label}: a pull request from an outside fork" "${arch}" "${own}" pull_request "someone/crystal" "${setting}"
  expect_runner "${hosted}" "${label}: a pull request from a fork named one character longer" "${arch}" "${own}" pull_request "${own}x" "${setting}"
  expect_runner "${hosted}" "${label}: a pull request from a fork named one character shorter" "${arch}" "${own}" pull_request "${own%?}" "${setting}"
  expect_runner "${hosted}" "${label}: a pull request from a fork whose name differs in case" "${arch}" "${own}" pull_request "Crimson-Knight/crystal" "${setting}"
  expect_runner "${hosted}" "${label}: a pull request from crystal-lang/crystal" "${arch}" "${own}" pull_request "crystal-lang/crystal" "${setting}"
  expect_runner "${hosted}" "${label}: a pull request whose head repository was deleted" "${arch}" "${own}" pull_request "" "${setting}"
  expect_runner "${hosted}" "${label}: a pull_request_target, even naming ${own} as head" "${arch}" "${own}" pull_request_target "${own}" "${setting}"
  expect_runner "${hosted}" "${label}: a schedule" "${arch}" "${own}" schedule "" "${setting}"
  expect_runner "${hosted}" "${label}: an empty event name" "${arch}" "${own}" "" "" "${setting}"
  expect_runner "${hosted}" "${label}: a push to another repository (a fork running this workflow)" "${arch}" "someone/crystal" push "" "${setting}"
  expect_runner "${hosted}" "${label}: a pull request inside another repository" "${arch}" "someone/crystal" pull_request "someone/crystal" "${setting}"
done

# aarch64: a setting other than hosted or studio changes nothing.
expect_runner "${studio_arm}" "aarch64: setting 'other' changes nothing" aarch64 "${own}" push "" "other"

# x86_64 stays on GitHub's runner for own code unless the setting is exactly studio.
for setting in "" "hosted" "other" "Studio" "studio " "studios"; do
  expect_runner "${hosted_x64}" "x86_64, setting '${setting}': a push to ${own}" x86_64 "${own}" push "" "${setting}"
  expect_runner "${hosted_x64}" "x86_64, setting '${setting}': a pull request from a branch of ${own}" x86_64 "${own}" pull_request "${own}" "${setting}"
done

# hosted sends aarch64 back to GitHub's runner too.
expect_runner "${hosted_arm}" "aarch64: a push while FORK_CI_LINUX_RUNNER is hosted" aarch64 "${own}" push "" "hosted"
expect_runner "${hosted_arm}" "aarch64: an own-branch pull request while FORK_CI_LINUX_RUNNER is hosted" aarch64 "${own}" pull_request "${own}" "hosted"
expect_runner "${hosted_arm}" "aarch64: a workflow_dispatch while FORK_CI_LINUX_RUNNER is hosted" aarch64 "${own}" workflow_dispatch "" "hosted"

expect_refused "an empty architecture" ""
expect_refused "arm64 (the macOS spelling)" arm64
expect_refused "x86_64 with a trailing space" "x86_64 "
expect_refused "AARCH64 in capitals" AARCH64

echo "${case_count} cases, ${failure_count} failed"
if [[ "${failure_count}" != 0 ]]; then
  exit 1
fi
