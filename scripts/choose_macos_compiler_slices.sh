#!/usr/bin/env bash
#
# Decides whether fork-ci.yml's macOS compiler slices (compiler-0of4 to
# compiler-3of4) run for this event, and prints the decision:
#
#   run    a push, a workflow_dispatch, any event other than a pull request,
#          and a pull request that changes at least one compiler path
#   skip   a pull request that changes no compiler path (an empty change
#          included)
#
# Only the macOS compiler slices follow this decision. Every other macOS job
# and every Linux job, the Linux compiler slices included, run on every event,
# and every merged change runs the macOS slices on its push.
#
# The changed files are the files that differ between the merge base of the
# pull request's base and head commits and its head commit, with renames
# listed as a deletion and an addition, so a file moved into or out of a
# compiler path counts on both sides. The checkout needs the history of both
# commits (fetch-depth: 0).
#
# Inputs, from the workflow:
#   EVENT_NAME      github.event_name
#   BASE_SHA        github.event.pull_request.base.sha (pull requests only)
#   HEAD_SHA        github.event.pull_request.head.sha (pull requests only)
#   COMPILER_PATHS  the workflow's list of compiler path patterns, separated by
#                   spaces or newlines. A pattern is a path from the repository
#                   root; `*` stands for any characters within one path
#                   segment, and a pattern ending in `/**` covers everything
#                   under that directory.
#
# The reason for the decision, and the changed files that match, go to stderr
# for the job log. Exit status 2 when an input is missing or git cannot
# compare the commits, so a broken decision fails its job instead of skipping.

set -euo pipefail

event_name="${EVENT_NAME:-}"
base_sha="${BASE_SHA:-}"
head_sha="${HEAD_SHA:-}"
compiler_paths="${COMPILER_PATHS:-}"

decide() {
  local decision="$1" reason="$2"
  echo "macOS compiler slices: ${decision} (${reason})" >&2
  echo "${decision}"
  exit 0
}

refuse() {
  echo "::error::choose_macos_compiler_slices: $1" >&2
  exit 2
}

if [[ "${event_name}" != "pull_request" ]]; then
  decide run "a ${event_name:-event with no name} runs every slice"
fi

[[ -n "${base_sha}" ]] || refuse "BASE_SHA is empty for a pull request"
[[ -n "${head_sha}" ]] || refuse "HEAD_SHA is empty for a pull request"

read -r -d "" -a list_of_patterns <<<"${compiler_paths}" || true
[[ "${#list_of_patterns[@]}" != 0 ]] || refuse "COMPILER_PATHS is empty"

# pattern_regex PATTERN: the pattern as an anchored extended regular
# expression. Patterns hold letters, digits, `.`, `_`, `-`, `/`, `*` and a
# closing `/**`; anything else is refused rather than guessed at.
pattern_regex() {
  local pattern="$1" regex="" rest character
  rest="${pattern}"
  while [[ -n "${rest}" ]]; do
    if [[ "${rest}" == '/**' ]]; then
      regex+='/.+'
      break
    fi
    character="${rest:0:1}"
    rest="${rest:1}"
    case "${character}" in
      '*')
        [[ "${rest:0:1}" != '*' ]] || return 1
        regex+='[^/]*'
        ;;
      '.') regex+='\.' ;;
      [A-Za-z0-9_/-]) regex+="${character}" ;;
      *) return 1 ;;
    esac
  done
  echo "^${regex}\$"
}

list_of_regexes=()
for pattern in "${list_of_patterns[@]}"; do
  regex="$(pattern_regex "${pattern}")" ||
    refuse "COMPILER_PATHS pattern '${pattern}' uses a character or a '**' this script does not read"
  list_of_regexes+=("${regex}")
done

merge_base="$(git merge-base "${base_sha}" "${head_sha}")" ||
  refuse "git finds no merge base of ${base_sha} and ${head_sha}; the checkout needs their history"
list_of_changed_files="$(git diff --no-renames --name-only "${merge_base}" "${head_sha}")" ||
  refuse "git cannot compare ${merge_base} and ${head_sha}"

changed_count=0
list_of_matches=()
while IFS= read -r changed_file; do
  [[ -n "${changed_file}" ]] || continue
  changed_count=$((changed_count + 1))
  for regex in "${list_of_regexes[@]}"; do
    if [[ "${changed_file}" =~ ${regex} ]]; then
      list_of_matches+=("${changed_file}")
      break
    fi
  done
done <<<"${list_of_changed_files}"

echo "merge base ${merge_base}, head ${head_sha}: ${changed_count} changed files, ${#list_of_matches[@]} in compiler paths" >&2
if [[ "${#list_of_matches[@]}" != 0 ]]; then
  printf '  compiler path: %s\n' "${list_of_matches[@]}" >&2
  decide run "the pull request changes compiler paths"
fi
decide skip "the pull request changes no compiler path"
