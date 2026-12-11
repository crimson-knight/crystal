#!/usr/bin/env bash
#
# A reference report of upstream Crystal since the separation point: each
# commit upstream `master` gained after it (scripts/upstream_separation.sh),
# with its pull request number and the decision recorded for it under
# doc/upstream-decisions/ (adopt, decline, or none yet).
#
# It reads upstream and changes nothing. Use it to find upstream changes that
# still need a decision record (see SEPARATION.md).
#
# Usage:
#
#   scripts/upstream_reference_report.sh [--fetch] [UPSTREAM_REF]
#
#   --fetch       fetch upstream master into refs/upstream/heads/master first
#   UPSTREAM_REF  upstream master in this checkout
#                 (default refs/upstream/heads/master, where the
#                 no-upstream-merge job fetches it)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
readonly SCRIPT_DIR REPO_ROOT
readonly DECISIONS_DIRECTORY="${REPO_ROOT}/doc/upstream-decisions"
# shellcheck source=scripts/upstream_separation.sh
source "${SCRIPT_DIR}/upstream_separation.sh"

fail_with_usage_error() {
  echo "error: $*" >&2
  exit 2
}

# Prints the decision recorded in a record file: adopt or decline.
decision_in_record() {
  sed -n -E 's/^- \*\*Decision:\*\* (adopt|decline)([^a-z].*)?$/\1/p' "$1" | head -n 1
}

# Prints the record file for a pull request number or a commit id, if any.
record_for() {
  local pull_request_number="$1" commit_id="$2"
  local list_of_matches=()
  shopt -s nullglob
  if [[ -n "${pull_request_number}" ]]; then
    list_of_matches=("${DECISIONS_DIRECTORY}/${pull_request_number}"-*.md)
  fi
  if [[ "${#list_of_matches[@]}" == 0 ]]; then
    list_of_matches=("${DECISIONS_DIRECTORY}/commit-${commit_id:0:12}"-*.md)
  fi
  shopt -u nullglob
  if [[ "${#list_of_matches[@]}" -gt 0 ]]; then
    echo "${list_of_matches[0]}"
  fi
}

main() {
  local should_fetch=0
  if [[ "${1:-}" == "--fetch" ]]; then
    should_fetch=1
    shift
  fi
  [[ $# -le 1 ]] || fail_with_usage_error "usage: scripts/upstream_reference_report.sh [--fetch] [UPSTREAM_REF]"
  local upstream_ref="${1:-refs/upstream/heads/master}"

  cd "${REPO_ROOT}"
  if ((should_fetch)); then
    git fetch --no-tags "${UPSTREAM_REPOSITORY_URL}" "+refs/heads/master:refs/upstream/heads/master"
  fi
  git rev-parse --verify --quiet "${upstream_ref}^{commit}" >/dev/null ||
    fail_with_usage_error "missing ${upstream_ref}; run with --fetch"

  local adopt_count=0 decline_count=0 open_count=0
  local commit_id commit_date subject pull_request_number record decision

  printf '%-10s  %-10s  %-8s  %-8s  %s\n' "commit" "date" "PR" "decision" "subject"
  while IFS=$'\t' read -r commit_id commit_date subject; do
    pull_request_number=""
    if [[ "${subject}" =~ \(#([0-9]+)\)$ ]]; then
      pull_request_number="${BASH_REMATCH[1]}"
    fi
    record="$(record_for "${pull_request_number}" "${commit_id}")"
    decision="none"
    if [[ -n "${record}" ]]; then
      decision="$(decision_in_record "${record}")"
      decision="${decision:-unclear}"
    fi
    case "${decision}" in
      adopt) adopt_count=$((adopt_count + 1)) ;;
      decline) decline_count=$((decline_count + 1)) ;;
      *) open_count=$((open_count + 1)) ;;
    esac
    printf '%-10s  %-10s  %-8s  %-8s  %s\n' "${commit_id:0:10}" "${commit_date}" \
      "${pull_request_number:+#${pull_request_number}}" "${decision}" "${subject}"
  done < <(git log --no-merges --format='%H%x09%cs%x09%s' "${UPSTREAM_SEPARATION_POINT}..${upstream_ref}")

  echo
  echo "Upstream ${upstream_ref} ($(git rev-parse --short "${upstream_ref}")) since ${UPSTREAM_SEPARATION_POINT:0:10}:"
  echo "  ${adopt_count} adopt, ${decline_count} decline, ${open_count} without a decision record"
}

main "$@"
