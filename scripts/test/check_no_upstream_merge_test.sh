#!/usr/bin/env bash
#
# Fixture test for scripts/check_no_upstream_merge.sh. It builds a small
# repository with an upstream line and a crystal-alpha line that split at a
# separation point, then runs the check on ranges with known answers:
#
#   our own commits                              pass
#   a merge of upstream master                   fail, naming the upstream commits
#   an upstream change ported as a new commit    pass
#   upstream history up to the separation point  pass
#   a separation point upstream master lacks     usage error
#
# It also checks that SEPARATION.md records the separation point the check
# uses. Run it from anywhere: scripts/test/check_no_upstream_merge_test.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly SCRIPT_DIR REPO_ROOT
readonly CHECK="${REPO_ROOT}/scripts/check_no_upstream_merge.sh"

# The fixture repository uses only its own settings.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME="Fixture Author" GIT_AUTHOR_EMAIL="fixture@example.invalid"
export GIT_COMMITTER_NAME="Fixture Committer" GIT_COMMITTER_EMAIL="fixture@example.invalid"

fixture_directory="$(mktemp -d "${TMPDIR:-/tmp}/no-upstream-merge-test.XXXXXX")"
readonly fixture_directory
trap 'rm -rf "${fixture_directory}"' EXIT

failure_count=0
case_count=0

commit_file() {
  local file_name="$1" message="$2" timestamp="$3"
  echo "${message}" >"${file_name}"
  git add "${file_name}"
  GIT_AUTHOR_DATE="${timestamp}" GIT_COMMITTER_DATE="${timestamp}" git commit --quiet -m "${message}"
}

# expect_check EXPECTED_STATUS DESCRIPTION EXPECTED_OUTPUT_TEXT RANGE
expect_check() {
  local expected_status="$1" description="$2" expected_text="$3" range="$4"
  local output status=0
  case_count=$((case_count + 1))
  output="$(NO_UPSTREAM_MERGE_SEPARATION_POINT="${separation_point}" "${CHECK}" "${range}" upstream-master 2>&1)" || status=$?
  if [[ "${status}" != "${expected_status}" ]]; then
    echo "FAIL ${description}: exit ${status}, expected ${expected_status}"
    printf '    %s\n' "${output}"
    failure_count=$((failure_count + 1))
  elif [[ -n "${expected_text}" && "${output}" != *"${expected_text}"* ]]; then
    echo "FAIL ${description}: output lacks '${expected_text}'"
    printf '    %s\n' "${output}"
    failure_count=$((failure_count + 1))
  else
    echo "ok   ${description} (exit ${status})"
  fi
}

cd "${fixture_directory}"
git init --quiet --initial-branch=upstream-master

# Upstream history up to the separation point.
commit_file shared.txt "Upstream work before the split" "2026-10-01T12:00:00Z"
commit_file shared.txt "Upstream release at the separation point" "2026-10-29T12:00:00Z"
separation_point="$(git rev-parse HEAD)"

# Upstream master after the separation point.
commit_file upstream.txt "Upstream fix after the split" "2026-11-20T12:00:00Z"
upstream_fix="$(git rev-parse HEAD)"
commit_file upstream.txt "Upstream feature after the split" "2026-11-22T12:00:00Z"

# crystal-alpha history from the separation point.
git checkout --quiet -b ours "${separation_point}"
commit_file ours.txt "Our compiler work" "2026-11-01T12:00:00Z"
our_base="$(git rev-parse HEAD)"

git checkout --quiet -b own-change "${our_base}"
commit_file ours.txt "Our stability fix" "2026-12-01T12:00:00Z"

git checkout --quiet -b upstream-merge "${our_base}"
GIT_COMMITTER_DATE="2026-12-02T12:00:00Z" git merge --quiet --no-edit upstream-master >/dev/null

git checkout --quiet -b ported-change "${our_base}"
GIT_COMMITTER_DATE="2026-12-03T12:00:00Z" git cherry-pick "${upstream_fix}" >/dev/null

expect_check 0 "our own commits pass" "none of the 1 commits" "${our_base}..own-change"
expect_check 1 "a merge of upstream master fails" "Upstream fix after the split" "${our_base}..upstream-merge"
expect_check 1 "the failure names every upstream commit" "2 of the 3 commits" "${our_base}..upstream-merge"
expect_check 0 "a ported upstream change, as a new commit, passes" "none of the 1 commits" "${our_base}..ported-change"
expect_check 0 "upstream history up to the separation point passes" "none of the 4 commits" "own-change"

separation_point="0123456789abcdef0123456789abcdef01234567"
expect_check 2 "a separation point missing from the checkout is an error" "is not in this checkout" "${our_base}..own-change"
separation_point="$(git rev-parse ours)"
expect_check 2 "a separation point off upstream master is an error" "is not an ancestor" "${our_base}..own-change"

# SEPARATION.md and the check use the same separation point.
case_count=$((case_count + 1))
# shellcheck source=scripts/upstream_separation.sh
source "${REPO_ROOT}/scripts/upstream_separation.sh"
recorded_separation_point="${UPSTREAM_SEPARATION_POINT}"
if grep -q "${recorded_separation_point}" "${REPO_ROOT}/SEPARATION.md"; then
  echo "ok   SEPARATION.md records the separation point ${recorded_separation_point}"
else
  echo "FAIL SEPARATION.md does not record the separation point ${recorded_separation_point}"
  failure_count=$((failure_count + 1))
fi

echo "${case_count} cases, ${failure_count} failures"
[[ "${failure_count}" == 0 ]]
