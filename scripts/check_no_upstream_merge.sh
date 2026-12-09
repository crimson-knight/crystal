#!/usr/bin/env bash
#
# Fails when a range of commits holds a commit of upstream Crystal's `master`
# made after the separation point (scripts/upstream_separation.sh).
#
# crystal-alpha takes no commit from upstream as it is. An upstream change we
# want arrives as a new commit of ours, with a decision record under
# doc/upstream-decisions/, so its commit id differs from upstream's and the
# check passes. A merge of upstream (or a cherry-pick that keeps the commit
# id, such as a fast-forward) brings upstream's own commit ids and fails.
#
# Usage:
#
#   scripts/check_no_upstream_merge.sh RANGE UPSTREAM_REF
#
#   RANGE         the commits to check, as `git rev-list` takes them, for
#                 example BASE_SHA..HEAD_SHA of a pull request
#   UPSTREAM_REF  upstream `master` as fetched into this checkout, for example
#                 refs/remotes/upstream/master
#
# NO_UPSTREAM_MERGE_SEPARATION_POINT in the environment replaces the recorded
# separation point; the fixture test uses it.
#
# Exit status: 0 when the range holds no upstream commit, 1 when it holds one
# or more (each is listed), 2 on a usage or history error.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
# shellcheck source=scripts/upstream_separation.sh
source "${SCRIPT_DIR}/upstream_separation.sh"
readonly SEPARATION_POINT="${NO_UPSTREAM_MERGE_SEPARATION_POINT:-${UPSTREAM_SEPARATION_POINT}}"

fail_with_usage_error() {
  echo "::error::$*" >&2
  exit 2
}

main() {
  if [[ $# -ne 2 ]]; then
    fail_with_usage_error "usage: scripts/check_no_upstream_merge.sh RANGE UPSTREAM_REF"
  fi

  local range="$1"
  local upstream_ref="$2"

  git rev-parse --verify --quiet "${upstream_ref}^{commit}" >/dev/null ||
    fail_with_usage_error "upstream ref ${upstream_ref} is not in this checkout; fetch upstream master first"
  git rev-parse --verify --quiet "${SEPARATION_POINT}^{commit}" >/dev/null ||
    fail_with_usage_error "separation point ${SEPARATION_POINT} is not in this checkout"
  git merge-base --is-ancestor "${SEPARATION_POINT}" "${upstream_ref}" ||
    fail_with_usage_error "separation point ${SEPARATION_POINT} is not an ancestor of ${upstream_ref}"

  local list_of_upstream_commits list_of_range_commits
  list_of_upstream_commits="$(git rev-list "${SEPARATION_POINT}..${upstream_ref}" | sort)"
  list_of_range_commits="$(git rev-list "${range}" | sort)" ||
    fail_with_usage_error "cannot list the commits of range ${range}"

  local list_of_upstream_commits_in_range
  list_of_upstream_commits_in_range="$(comm -12 \
    <(echo "${list_of_upstream_commits}") \
    <(echo "${list_of_range_commits}") | sed '/^$/d')"

  local range_count upstream_count
  range_count="$(echo "${list_of_range_commits}" | sed '/^$/d' | wc -l | tr -d ' ')"
  upstream_count="$(echo "${list_of_upstream_commits}" | sed '/^$/d' | wc -l | tr -d ' ')"

  if [[ -z "${list_of_upstream_commits_in_range}" ]]; then
    echo "no-upstream-merge: none of the ${range_count} commits in ${range} is among the ${upstream_count} upstream master commits after ${SEPARATION_POINT}"
    return 0
  fi

  local commit_id
  while read -r commit_id; do
    echo "::error::${commit_id} is an upstream Crystal commit: $(git log -1 --format='%s (%an, %cs)' "${commit_id}")"
  done <<<"${list_of_upstream_commits_in_range}"
  echo "no-upstream-merge: $(echo "${list_of_upstream_commits_in_range}" | wc -l | tr -d ' ') of the ${range_count} commits in ${range} come from upstream master after ${SEPARATION_POINT}."
  echo "Port an upstream change as a new commit of ours with a record under doc/upstream-decisions/ (see SEPARATION.md)."
  return 1
}

main "$@"
