#!/usr/bin/env bash
#
# Test for scripts/choose_macos_runner.sh. Each case gives the script the
# workflow context of one event and checks the runner it prints:
#
#   the Studio runner   a push, a workflow_dispatch, a pull request from a
#                       branch of crimson-knight/crystal
#   GitHub's runner     a pull request from an outside fork, from a fork whose
#                       name differs by one character or by case, from a
#                       deleted head repository; a pull_request_target, a
#                       schedule or an unknown event; the workflow running in
#                       another repository, including names one character
#                       longer, shorter or in another case than
#                       crimson-knight/crystal; any event while
#                       FORK_CI_MACOS_RUNNER is `hosted` (in any case, with
#                       leading or trailing spaces) or any value other than
#                       `studio`, including values one step from it, and with
#                       a warning for an unknown value
#
# Run it from anywhere: scripts/test/choose_macos_runner_test.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly SCRIPT_DIR REPO_ROOT
readonly CHOOSE="${REPO_ROOT}/scripts/choose_macos_runner.sh"

readonly studio='["self-hosted","macOS","ARM64","crimson-studio-macos"]'
readonly hosted='"macos-26"'
readonly own="crimson-knight/crystal"

failure_count=0
case_count=0

# expect_runner EXPECTED DESCRIPTION REPOSITORY EVENT_NAME HEAD_REPOSITORY RUNNER_SETTING
expect_runner() {
  local expected="$1" description="$2"
  local output status=0
  case_count=$((case_count + 1))
  output="$(REPOSITORY="$3" EVENT_NAME="$4" HEAD_REPOSITORY="$5" RUNNER_SETTING="$6" "${CHOOSE}" 2>/dev/null)" || status=$?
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

expect_runner "${studio}" "a push to ${own}" "${own}" push "" ""
expect_runner "${studio}" "a workflow_dispatch on ${own}" "${own}" workflow_dispatch "" ""
expect_runner "${studio}" "a pull request from a branch of ${own}" "${own}" pull_request "${own}" ""
expect_runner "${studio}" "FORK_CI_MACOS_RUNNER studio keeps the Studio" "${own}" push "" "studio"
expect_runner "${studio}" "FORK_CI_MACOS_RUNNER Studio with spaces keeps the Studio" "${own}" push "" " Studio "

expect_runner "${hosted}" "a pull request from an outside fork" "${own}" pull_request "someone/crystal" ""
expect_runner "${hosted}" "a pull request from a fork named one character longer" "${own}" pull_request "${own}x" ""
expect_runner "${hosted}" "a pull request from a fork named one character shorter" "${own}" pull_request "${own%?}" ""
expect_runner "${hosted}" "a pull request from a fork whose name differs in case" "${own}" pull_request "Crimson-Knight/crystal" ""
expect_runner "${hosted}" "a pull request from crystal-lang/crystal" "${own}" pull_request "crystal-lang/crystal" ""
expect_runner "${hosted}" "a pull request whose head repository was deleted" "${own}" pull_request "" ""
expect_runner "${hosted}" "a pull_request_target, even naming ${own} as head" "${own}" pull_request_target "${own}" ""
expect_runner "${hosted}" "a schedule" "${own}" schedule "" ""
expect_runner "${hosted}" "an empty event name" "${own}" "" "" ""
expect_runner "${hosted}" "a push to another repository (a fork running this workflow)" "someone/crystal" push "" ""
expect_runner "${hosted}" "a pull request inside another repository" "someone/crystal" pull_request "someone/crystal" ""
expect_runner "${hosted}" "a push while FORK_CI_MACOS_RUNNER is hosted" "${own}" push "" "hosted"
expect_runner "${hosted}" "an own-branch pull request while FORK_CI_MACOS_RUNNER is hosted" "${own}" pull_request "${own}" "hosted"
expect_runner "${hosted}" "a push while FORK_CI_MACOS_RUNNER is Hosted" "${own}" push "" "Hosted"
expect_runner "${hosted}" "a push while FORK_CI_MACOS_RUNNER is 'hosted '" "${own}" push "" "hosted "
expect_runner "${hosted}" "a push while FORK_CI_MACOS_RUNNER is an unknown value" "${own}" push "" "github"
expect_runner "${hosted}" "a push while FORK_CI_MACOS_RUNNER is one character past studio" "${own}" push "" "studiox"
expect_runner "${hosted}" "a push while FORK_CI_MACOS_RUNNER is a prefix of studio" "${own}" push "" "stud"
expect_runner "${hosted}" "a push while FORK_CI_MACOS_RUNNER is studio with a space inside" "${own}" push "" "stu dio"
expect_runner "${hosted}" "a push while FORK_CI_MACOS_RUNNER is hosted with a space inside" "${own}" push "" "ho sted"

# An unknown value also leaves a warning in the job log.
case_count=$((case_count + 1))
warning_output="$(REPOSITORY="${own}" EVENT_NAME=push HEAD_REPOSITORY="" RUNNER_SETTING="studiox" "${CHOOSE}" 2>&1 >/dev/null)"
if [[ "${warning_output}" == *"::warning::FORK_CI_MACOS_RUNNER is 'studiox'"* ]]; then
  echo "ok   an unknown FORK_CI_MACOS_RUNNER value prints a warning"
else
  echo "FAIL an unknown FORK_CI_MACOS_RUNNER value prints a warning: stderr was '${warning_output}'"
  failure_count=$((failure_count + 1))
fi

for event_name in push workflow_dispatch; do
  expect_runner "${hosted}" "a ${event_name} on a repository named one character longer" "${own}x" "${event_name}" "" ""
  expect_runner "${hosted}" "a ${event_name} on a repository named one character shorter" "${own%?}" "${event_name}" "" ""
  expect_runner "${hosted}" "a ${event_name} on a repository whose name differs in case" "Crimson-Knight/crystal" "${event_name}" "" ""
done
expect_runner "${hosted}" "a pull request from a ${own} head, inside another repository" "someone/crystal" pull_request "${own}" ""

echo "${case_count} cases, ${failure_count} failed"
if [[ "${failure_count}" != 0 ]]; then
  exit 1
fi
