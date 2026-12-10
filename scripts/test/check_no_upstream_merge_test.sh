#!/usr/bin/env bash
#
# Fixture test for scripts/check_no_upstream_merge.sh. It builds an upstream
# repository (master, a release branch and a release tag) and a crystal-alpha
# repository that fetches upstream's refs under refs/upstream/, the way the
# no-upstream-merge job does, then runs the check on pull requests with known
# answers:
#
#   our own commits                              pass
#   a merge of upstream master                   fail, naming the upstream commits
#   a merge of an upstream release branch        fail
#   a merge of an upstream release tag           fail
#   an upstream change ported as a new commit    pass
#   no upstream refs (a failed fetch)            history error
#   a base that is not in the checkout           history error
#   a head that is not in the checkout           history error
#   a shallow checkout                           history error
#
# It also checks that SEPARATION.md records the separation point of
# scripts/upstream_separation.sh. Run it from anywhere:
# scripts/test/check_no_upstream_merge_test.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly SCRIPT_DIR REPO_ROOT
readonly CHECK="${REPO_ROOT}/scripts/check_no_upstream_merge.sh"

# The fixture repositories use only their own settings.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME="Fixture Author" GIT_AUTHOR_EMAIL="fixture@example.invalid"
export GIT_COMMITTER_NAME="Fixture Committer" GIT_COMMITTER_EMAIL="fixture@example.invalid"

fixture_directory="$(mktemp -d "${TMPDIR:-/tmp}/no-upstream-merge-test.XXXXXX")"
readonly fixture_directory
trap 'rm -rf "${fixture_directory}"' EXIT
readonly upstream_repository="${fixture_directory}/upstream"
readonly our_repository="${fixture_directory}/ours"
readonly shallow_repository="${fixture_directory}/shallow"

failure_count=0
case_count=0

commit_file() {
  local file_name="$1" message="$2" timestamp="$3"
  echo "${message}" >"${file_name}"
  git add "${file_name}"
  GIT_AUTHOR_DATE="${timestamp}" GIT_COMMITTER_DATE="${timestamp}" git commit --quiet -m "${message}"
}

fetch_upstream() {
  git fetch --quiet --no-tags "$@" "${upstream_repository}" \
    '+refs/heads/*:refs/upstream/heads/*' '+refs/tags/*:refs/upstream/tags/*'
}

# expect_check REPOSITORY EXPECTED_STATUS DESCRIPTION EXPECTED_OUTPUT_TEXT BASE HEAD [NAMESPACE]
expect_check() {
  local repository="$1" expected_status="$2" description="$3" expected_text="$4"
  shift 4
  local output status=0
  case_count=$((case_count + 1))
  output="$(cd "${repository}" && "${CHECK}" "$@" 2>&1)" || status=$?
  if [[ "${status}" != "${expected_status}" ]]; then
    echo "FAIL ${description}: exit ${status}, expected ${expected_status}"
    printf '    %s\n' "${output}"
    failure_count=$((failure_count + 1))
  elif [[ "${output}" != *"${expected_text}"* ]]; then
    echo "FAIL ${description}: output lacks '${expected_text}'"
    printf '    %s\n' "${output}"
    failure_count=$((failure_count + 1))
  else
    echo "ok   ${description} (exit ${status})"
  fi
}

# Upstream: history up to the separation point, then master moves on, and a
# release branch carries a fix whose commit id never reaches master.
mkdir "${upstream_repository}"
cd "${upstream_repository}"
git init --quiet --initial-branch=master
commit_file shared.txt "Upstream work before the split" "2026-10-01T12:00:00Z"
commit_file shared.txt "Upstream release at the separation point" "2026-10-29T12:00:00Z"
separation_point="$(git rev-parse HEAD)"
commit_file upstream.txt "Upstream fix after the split" "2026-11-20T12:00:00Z"
upstream_fix="$(git rev-parse HEAD)"
commit_file upstream.txt "Upstream feature after the split" "2026-11-22T12:00:00Z"
git checkout --quiet -b release/1.0 "${separation_point}"
commit_file release.txt "Upstream patch release fix" "2026-11-12T12:00:00Z"
GIT_COMMITTER_DATE="2026-11-13T12:00:00Z" git tag -a 1.0.1 -m "1.0.1"
commit_file release.txt "Upstream fix for the next patch release" "2026-11-25T12:00:00Z"
git checkout --quiet master

# crystal-alpha: starts at the separation point and fetches upstream's refs.
mkdir "${our_repository}"
cd "${our_repository}"
git init --quiet --initial-branch=ours
fetch_upstream
git checkout --quiet -b ours "${separation_point}"
commit_file ours.txt "Our compiler work" "2026-11-01T12:00:00Z"
our_base="$(git rev-parse HEAD)"

git checkout --quiet -b own-change "${our_base}"
commit_file ours.txt "Our stability fix" "2026-12-01T12:00:00Z"

merge_into_branch() {
  local branch="$1" upstream_ref="$2"
  git checkout --quiet -b "${branch}" "${our_base}"
  GIT_COMMITTER_DATE="2026-12-02T12:00:00Z" git merge --quiet --no-edit "${upstream_ref}" >/dev/null
}
merge_into_branch master-merge refs/upstream/heads/master
merge_into_branch release-branch-merge refs/upstream/heads/release/1.0
merge_into_branch tag-merge refs/upstream/tags/1.0.1

git checkout --quiet -b ported-change "${our_base}"
GIT_COMMITTER_DATE="2026-12-03T12:00:00Z" git cherry-pick "${upstream_fix}" >/dev/null

expect_check "${our_repository}" 0 "our own commits pass" "none of the 1 commits" "${our_base}" own-change
expect_check "${our_repository}" 1 "a merge of upstream master fails" "Upstream fix after the split" "${our_base}" master-merge
expect_check "${our_repository}" 1 "the failure counts every upstream commit" "2 of the 3 commits" "${our_base}" master-merge
expect_check "${our_repository}" 1 "a merge of an upstream release branch fails" "Upstream fix for the next patch release" "${our_base}" release-branch-merge
expect_check "${our_repository}" 1 "a merge of an upstream release tag fails" "Upstream patch release fix" "${our_base}" tag-merge
expect_check "${our_repository}" 0 "a ported upstream change, as a new commit, passes" "none of the 1 commits" "${our_base}" ported-change
expect_check "${our_repository}" 2 "no upstream refs (a failed fetch) is an error" "no upstream refs under refs/missing/" "${our_base}" own-change refs/missing
expect_check "${our_repository}" 2 "a base missing from the checkout is an error" "cannot list the commits of range" deadbeefdeadbeefdeadbeefdeadbeefdeadbeef own-change
expect_check "${our_repository}" 2 "a head missing from the checkout is an error" "cannot list the commits of range" "${our_base}" deadbeefdeadbeefdeadbeefdeadbeefdeadbeef

# A shallow checkout of the master merge, as a CI job with a fetch depth would
# make: the merge commit stands without its parents.
git clone --quiet --depth 1 --branch master-merge "file://${our_repository}" "${shallow_repository}"
cd "${shallow_repository}"
git fetch --quiet --depth 1 origin "${our_base}"
fetch_upstream --depth 1
expect_check "${shallow_repository}" 2 "a shallow checkout is an error" "this checkout is shallow" "${our_base}" HEAD

# SEPARATION.md and scripts/upstream_separation.sh record the same point.
case_count=$((case_count + 1))
# shellcheck source=scripts/upstream_separation.sh
source "${REPO_ROOT}/scripts/upstream_separation.sh"
if grep -q "${UPSTREAM_SEPARATION_POINT}" "${REPO_ROOT}/SEPARATION.md"; then
  echo "ok   SEPARATION.md records the separation point ${UPSTREAM_SEPARATION_POINT}"
else
  echo "FAIL SEPARATION.md does not record the separation point ${UPSTREAM_SEPARATION_POINT}"
  failure_count=$((failure_count + 1))
fi

echo "${case_count} cases, ${failure_count} failures"
[[ "${failure_count}" == 0 ]]
