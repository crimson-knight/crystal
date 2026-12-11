#!/usr/bin/env bash
#
# Decides whether fork-ci.yml's macOS compiler slices (compiler-0of4 to
# compiler-3of4) run for this event, and prints the decision:
#
#   run    a push, a workflow_dispatch, any event other than a pull request,
#          and a pull request that changes native bindings
#   skip   a pull request that changes no native binding (an empty change
#          included)
#
# Native bindings are the code that differs by platform or talks to C or the
# operating system, where macOS can break while Linux passes. A changed file
# counts when either:
#
#   - it matches a pattern of NATIVE_BINDING_PATHS, the workflow's documented
#     list; or
#   - it is a Crystal file under src/ (outside the Windows and WASI system
#     code) that, at the merge base or at the head, either:
#       - has a line, outside a comment, that declares a C library or a
#         C-ABI entry point: a `lib Name` or `lib {{...}}` line (a one-line
#         lib included), an `@[Link` or `@[CallConvention` annotation, a
#         `fun` definition, or inline `asm(`; or
#       - has a line, outside a comment, that branches on a platform macOS
#         shares: `flag?(:darwin)`, `flag?(:macos)`, `flag?(:apple)`,
#         `flag?(:bsd)` or `flag?(:unix)` in a macro, the compiler's
#         `has_flag?("darwin")` and the like, or a target's `.macos?`,
#         `.apple?` or `.darwin?`.
#     The whole file counts, not only the changed lines, because an edit
#     inside a platform branch rarely touches the line that opens it. This
#     catches the binding files the list does not name, a new one included.
#
# Only the macOS compiler slices follow this decision. Every Linux job, the
# Linux compiler slices included, runs on every event, and every merged change
# runs the macOS slices on its push.
#
# The changed files are the files that differ between the merge base of the
# pull request's base and head commits and its head commit, with renames
# listed as a deletion and an addition, so a file moved into or out of a
# native path counts on both sides. The checkout needs the history of both
# commits (fetch-depth: 0).
#
# Inputs, from the workflow:
#   EVENT_NAME            github.event_name
#   BASE_SHA              github.event.pull_request.base.sha (pull requests)
#   HEAD_SHA              github.event.pull_request.head.sha (pull requests)
#   NATIVE_BINDING_PATHS  the workflow's list of path patterns, separated by
#                         spaces or newlines. A pattern is a path from the
#                         repository root; `*` stands for any characters
#                         within one path segment, and a pattern ending in
#                         `/**` covers everything under that directory.
#
# The reason for the decision, and the changed files that count, go to stderr
# for the job log. Exit status 2 when an input is missing or git cannot
# compare the commits, so a broken decision fails its job instead of skipping.

set -euo pipefail

event_name="${EVENT_NAME:-}"
base_sha="${BASE_SHA:-}"
head_sha="${HEAD_SHA:-}"
native_binding_paths="${NATIVE_BINDING_PATHS:-}"

# A line that declares a C library or a C-ABI entry point: `lib LibName` or
# `lib {{name}}` (a one-line lib included), an @[Link] or @[CallConvention]
# annotation anywhere on the line, a `fun` definition, or inline assembly.
# Comment lines are left out before matching, and `"asm(` inside a string
# literal (the compiler printing code) is not inline assembly.
readonly declaration_regex='^[[:space:]]*(private[[:space:]]+)?lib[[:space:]]+(\{\{|[A-Z])|@\[(Link|CallConvention)([^A-Za-z0-9_]|$)|^[[:space:]]*fun[[:space:]]|(^|[^A-Za-z0-9_"])asm[[:space:]]*\('

# A line that branches on a platform macOS shares: a macro's
# flag?(:darwin) (or :macos, :apple, :bsd, :unix, as a symbol or a string),
# the compiler's has_flag?("darwin") and the like, or a target's .macos?,
# .apple? or .darwin?.
readonly platform_branch_regex='flag\?\([[:space:]]*(:|")(darwin|macos|apple|bsd|unix)"?[[:space:]]*\)|\.(macos|apple|darwin)\?'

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

read -r -d "" -a list_of_patterns <<<"${native_binding_paths}" || true
[[ "${#list_of_patterns[@]}" != 0 ]] || refuse "NATIVE_BINDING_PATHS is empty"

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
    refuse "NATIVE_BINDING_PATHS pattern '${pattern}' uses a character or a '**' this script does not read"
  list_of_regexes+=("${regex}")
done

merge_base="$(git merge-base "${base_sha}" "${head_sha}")" ||
  refuse "git finds no merge base of ${base_sha} and ${head_sha}; the checkout needs their history"
list_of_changed_files="$(git diff --no-renames --name-only "${merge_base}" "${head_sha}")" ||
  refuse "git cannot compare ${merge_base} and ${head_sha}"

# native_content FILE: prints why FILE counts and returns true when FILE, at
# the merge base or at the head, has a line outside a comment that declares a
# C library or a C-ABI entry point, or that branches on a platform macOS
# shares.
native_content() {
  local changed_file="$1" revision contents
  for revision in "${merge_base}" "${head_sha}"; do
    git cat-file -e "${revision}:${changed_file}" 2>/dev/null || continue
    contents="$(git show "${revision}:${changed_file}")" ||
      refuse "git cannot read ${changed_file} at ${revision}"
    contents="$(grep -vE '^[[:space:]]*#' <<<"${contents}" || true)"
    if grep -qE "${declaration_regex}" <<<"${contents}"; then
      echo "declares a C library or a C-ABI entry point"
      return 0
    fi
    if grep -qE "${platform_branch_regex}" <<<"${contents}"; then
      echo "branches on a platform macOS shares"
      return 0
    fi
  done
  return 1
}

# The src/ Crystal files the list does not name, whose contents decide. In a
# partial clone (filter: blob:none) one `git diff --patch` fetches both sides'
# blobs in a single batch, instead of one fetch per file below.
list_of_unlisted_crystal_files=()
while IFS= read -r changed_file; do
  case "${changed_file}" in
    src/crystal/system/win32/* | src/crystal/system/wasi/*) continue ;;
    src/*.cr) ;;
    *) continue ;;
  esac
  for regex in "${list_of_regexes[@]}"; do
    [[ "${changed_file}" =~ ${regex} ]] && continue 2
  done
  list_of_unlisted_crystal_files+=("${changed_file}")
done <<<"${list_of_changed_files}"
if [[ "${#list_of_unlisted_crystal_files[@]}" != 0 ]]; then
  git diff --no-renames --patch "${merge_base}" "${head_sha}" -- "${list_of_unlisted_crystal_files[@]}" >/dev/null ||
    refuse "git cannot read the changed files between ${merge_base} and ${head_sha}"
fi

changed_count=0
list_of_matches=()
while IFS= read -r changed_file; do
  [[ -n "${changed_file}" ]] || continue
  changed_count=$((changed_count + 1))
  for regex in "${list_of_regexes[@]}"; do
    if [[ "${changed_file}" =~ ${regex} ]]; then
      list_of_matches+=("${changed_file} (listed)")
      continue 2
    fi
  done
  case "${changed_file}" in
    src/crystal/system/win32/* | src/crystal/system/wasi/*) continue ;;
    src/*.cr)
      # native_content runs in a subshell, so its refusal (exit 2) is
      # passed on here rather than read as "not native".
      content_status=0
      reason="$(native_content "${changed_file}")" || content_status=$?
      case "${content_status}" in
        0) list_of_matches+=("${changed_file} (${reason})") ;;
        1) ;;
        *) exit 2 ;;
      esac
      ;;
  esac
done <<<"${list_of_changed_files}"

echo "merge base ${merge_base}, head ${head_sha}: ${changed_count} changed files, ${#list_of_matches[@]} native bindings" >&2
if [[ "${#list_of_matches[@]}" != 0 ]]; then
  printf '  native binding: %s\n' "${list_of_matches[@]}" >&2
  decide run "the pull request changes native bindings"
fi
decide skip "the pull request changes no native binding"
