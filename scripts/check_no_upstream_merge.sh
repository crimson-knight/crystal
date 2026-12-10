#!/usr/bin/env bash
#
# Fails when the commits a pull request adds include any commit of upstream
# Crystal: a commit reachable from an upstream branch or tag (fetched under
# refs/upstream/) and not already reachable from the pull request's base.
#
# crystal-alpha takes no commit from upstream as it is. An upstream change we
# want arrives as a new commit of ours, with a decision record under
# doc/upstream-decisions/, so its commit id differs from upstream's and the
# check passes. A merge of upstream master, of an upstream release branch or
# of an upstream release tag brings upstream's own commit ids and fails.
#
# The check sees commit ids only. A squashed or rebased upstream change is a
# new commit of ours to it; review against its decision record is the guard
# for that case (see SEPARATION.md).
#
# Usage:
#
#   scripts/check_no_upstream_merge.sh BASE HEAD [UPSTREAM_NAMESPACE]
#
#   BASE                the pull request's base commit
#   HEAD                the pull request's head commit
#   UPSTREAM_NAMESPACE  where upstream's refs were fetched (default
#                       refs/upstream), for example with
#                         git fetch --no-tags https://github.com/crystal-lang/crystal.git \
#                           '+refs/heads/*:refs/upstream/heads/*' \
#                           '+refs/tags/*:refs/upstream/tags/*'
#
# Exit status: 0 when the pull request adds no upstream commit, 1 when it adds
# one or more (each is listed), 2 when the history needed to decide is missing:
# a shallow checkout, no upstream refs, or a base or head that cannot be read.

set -euo pipefail

fail_with_history_error() {
  echo "::error::$*" >&2
  exit 2
}

count_lines() {
  sed '/^$/d' <<<"$1" | wc -l | tr -d ' '
}

main() {
  if [[ $# -lt 2 || $# -gt 3 ]]; then
    fail_with_history_error "usage: scripts/check_no_upstream_merge.sh BASE HEAD [UPSTREAM_NAMESPACE]"
  fi

  local base="$1"
  local head="$2"
  local upstream_namespace="${3:-refs/upstream}"
  upstream_namespace="${upstream_namespace%/}"

  # In a shallow checkout a merge commit can stand without its parents, so the
  # upstream commits it brings would be invisible.
  [[ "$(git rev-parse --is-shallow-repository)" == false ]] ||
    fail_with_history_error "this checkout is shallow; fetch the full history (fetch-depth: 0)"

  local upstream_ref_count
  upstream_ref_count="$(git for-each-ref --format='%(refname)' "${upstream_namespace}/" | wc -l | tr -d ' ')"
  [[ "${upstream_ref_count}" -gt 0 ]] ||
    fail_with_history_error "no upstream refs under ${upstream_namespace}/ in this checkout; fetch upstream's branches and tags first"

  git rev-parse --verify --quiet "${base}^{commit}" >/dev/null ||
    fail_with_history_error "cannot list the commits of range ${base}..${head}: base ${base} is not in this checkout"
  git rev-parse --verify --quiet "${head}^{commit}" >/dev/null ||
    fail_with_history_error "cannot list the commits of range ${base}..${head}: head ${head} is not in this checkout"

  local list_of_range_commits list_of_upstream_commits
  list_of_range_commits="$(git rev-list "${head}" "^${base}" | sort)" ||
    fail_with_history_error "cannot list the commits of range ${base}..${head}"
  list_of_upstream_commits="$(git rev-list --glob="${upstream_namespace}/*" "^${base}" | sort)" ||
    fail_with_history_error "cannot list the upstream commits under ${upstream_namespace}/"

  local list_of_upstream_commits_in_range
  list_of_upstream_commits_in_range="$(comm -12 \
    <(echo "${list_of_range_commits}") \
    <(echo "${list_of_upstream_commits}") | sed '/^$/d')"

  local range_count
  range_count="$(count_lines "${list_of_range_commits}")"

  if [[ -z "${list_of_upstream_commits_in_range}" ]]; then
    echo "no-upstream-merge: none of the ${range_count} commits in ${base}..${head} is on an upstream branch or tag (${upstream_ref_count} upstream refs)"
    return 0
  fi

  local commit_id
  while read -r commit_id; do
    echo "::error::${commit_id} is an upstream Crystal commit: $(git log -1 --format='%s (%an, %cs)' "${commit_id}")"
  done <<<"${list_of_upstream_commits_in_range}"
  echo "no-upstream-merge: $(count_lines "${list_of_upstream_commits_in_range}") of the ${range_count} commits in ${base}..${head} are on an upstream branch or tag."
  echo "Port an upstream change as a new commit of ours with a record under doc/upstream-decisions/ (see SEPARATION.md)."
  return 1
}

main "$@"
