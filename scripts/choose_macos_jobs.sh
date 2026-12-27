#!/usr/bin/env bash
#
# Decides whether fork-ci.yml's macOS jobs (macos-build, the macos parts std,
# release-0of2, release-1of2 and incremental, and the macos-compiler slices
# compiler-0of4 to compiler-3of4) run for this event, and prints the decision:
#
#   run    a push (to incremental-compilation or a release tag), a
#          workflow_dispatch, any event other than a pull request, and a pull
#          request that changes a macOS-specific path
#   skip   a pull request that changes no macOS-specific path (an empty change
#          included)
#
# macOS-specific paths are the native bindings: the code that differs by
# platform or talks to C or the operating system, where macOS can break while
# Linux passes, and the build, CI and samples that exercise it. A changed file
# counts when any of these holds:
#
#   - it matches a pattern of NATIVE_BINDING_PATHS, the workflow's documented
#     list;
#   - it is a Crystal spec file under spec/ whose code, at the merge base or
#     at the head, branches on an operating system (as below; a `skip_file`
#     that leaves out macOS still leaves the revision out). Its C library
#     declarations do not count: they are fixtures, and the compiler specs
#     hold `lib` and `fun` inside the source strings they compile; or
#   - it is a Crystal file under src/ that macOS arm64 compiles, and, at the
#     merge base or at the head, its code (comments left out, trailing ones
#     included) either:
#       - declares a C library or a C-ABI entry point: a `lib Name` or
#         `lib {{...}}` line (a one-line lib included), an `@[Link` or
#         `@[CallConvention` annotation, a `fun` definition, or inline
#         `asm(`; or
#       - branches on an operating system: `flag?` or `has_flag?` naming
#         darwin, macos, apple, ios, bsd, unix, linux, win32, windows, wasi,
#         wasm32, gnu, musl, android, freebsd, openbsd, netbsd, dragonfly or
#         solaris, with or without parentheses and across lines, or a
#         target's `.macos?`, `.apple?` or `.darwin?`. A branch on any
#         operating system counts, because macOS runs the `else` of
#         `flag?(:linux)` and the body of `unless flag?(:win32)`.
#     The whole file counts, not only the changed lines, because an edit
#     inside a platform branch rarely touches the line that opens it. This
#     catches the binding files the list does not name, a new one included.
#
#     macOS arm64 does not compile the Windows and WASI system code, a file
#     named for an x86 architecture (`x86_64*`, `i386*`, such as Beryl's
#     x86-64 assembly), or a revision whose first line of code is a
#     `skip_file` that leaves out macOS. The condition must be a plain list
#     of `flag?(:name)` and `!flag?(:name)` terms: `skip_file unless` with
#     terms joined by `&&` alone and one plain term naming a flag macOS arm64
#     lacks (`flag?(:linux)`), or `skip_file if` with terms joined by `||`
#     alone and one plain term naming a flag it has (`flag?(:darwin)`). Any
#     other condition counts as compiled on macOS. Those revisions do not
#     count.
#
# The workflow also supplies LINUX_ARCHES_OUTPUT for the two Linux matrices.
# Both run x86_64. A platform match also selects aarch64. A Linux-only file
# can require ARM tests even when its skip_file excludes macOS. The existing
# stdout contract remains one line, run or skip, for the macOS consumers.
# The separate prose check can replace the Linux matrix with a docs build
# only on a pull request where this decision says skip. The whole-file
# platform rules below apply to every change.
#
# The changed files are the files that differ between the merge base of the
# pull request's base and head commits and its head commit, with renames
# listed as a deletion and an addition, so a file moved into or out of a
# native path counts on both sides. The checkout needs the history of both
# commits (fetch-depth: 0).
#
# Inputs, from the workflow:
#   LINUX_ARM_PATHS       additional Linux ARM roles, using the same glob syntax
#   LINUX_ARCHES_OUTPUT   output path for the Linux matrix. When supplied
#                         on a pull request, LINUX_ARM_PATHS is required.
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

# Read file contents as bytes: in a UTF-8 locale, grep, tr and awk can fail
# or match nothing on a byte that is not valid UTF-8, which would read as
# "no native code".
export LC_ALL=C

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

# Code that branches on an operating system: a macro's flag?(:linux) (any
# operating system's flag, as a symbol or a string, with or without
# parentheses), the compiler's has_flag?("darwin") and the like, or a
# target's .macos?, .apple? or .darwin?. It is matched against the code with
# its lines joined, so a call split across lines counts.
readonly operating_system_flags='darwin|macos|apple|ios|bsd|unix|linux|win32|windows|wasi|wasm32|gnu|musl|android|freebsd|openbsd|netbsd|dragonfly|solaris'
readonly platform_branch_regex="flag\\?[[:space:]]*\\(?[[:space:]]*(:|\")(${operating_system_flags})\"?([^A-Za-z0-9_]|\$)|\\.(macos|apple|darwin)\\?"

# A first line of code that leaves macOS arm64 out of the file:
# `{% skip_file unless CONDITION %}` or `{% skip_file if CONDITION %}`, where
# CONDITION is a list of terms (see skips_macos_arm64).
readonly skip_file_unless_regex='^\{%-?[[:space:]]*skip_file[[:space:]]+unless[[:space:]]+(.*[^-])-?%\}'
readonly skip_file_if_regex='^\{%-?[[:space:]]*skip_file[[:space:]]+if[[:space:]]+(.*[^-])-?%\}'
# One term of such a list: `flag?(:name)`, `flag? :name` or `!flag?(:name)`,
# with nothing else around it. BASH_REMATCH[1] is the `!`, [2] or [3] the name.
readonly skip_file_term_regex='^[[:space:]]*(!?)flag\?(\([[:space:]]*:([a-z0-9_]+)[[:space:]]*\)|[[:space:]]+:([a-z0-9_]+))[[:space:]]*$'
readonly flags_macos_arm64_lacks='linux|win32|windows|wasi|wasm32|gnu|musl|android|freebsd|openbsd|netbsd|dragonfly|solaris|x86_64|i386|arm|armhf'
readonly flags_macos_arm64_has='darwin|macos|apple|unix|aarch64'

# The existing OS branch check handles shared code. Check CPU flags too and
# retain Linux code before applying the macOS-only skip_file exclusion.
readonly linux_arm_branch='flag\?[[:space:]]*\(?[[:space:]]*(:|")(aarch64|arm64|x86_64|linux|gnu|musl)"?([^A-Za-z0-9_]|$)|\.(aarch64|arm64|x86_64|linux)\?'
# Also catch unlisted code that spells an architecture as a triple, a
# quoted name or a regex, and shared operations sensitive to CPU ordering.
readonly arm_words='(^|[^[:alnum:]_])(aarch64|arm64|Atomic|Float32x4|Int32x4|:acquire|:release|:relaxed|:acq_rel|:seq_cst)([^[:alnum:]_]|$)'
linux_only_reason=""

decide() {
  local decision="$1" reason="$2"
  local arches='["x86_64","aarch64"]'
  if [[ -n "${LINUX_ARCHES_OUTPUT:-}" ]]; then
    if [[ "$decision" == run ]]; then
      echo "Linux aarch64: run ($reason)" >&2
    elif [[ -n "$linux_only_reason" ]]; then
      echo "Linux aarch64: run ($linux_only_reason)" >&2
    else
      arches='["x86_64"]'
      echo "Linux aarch64: skip (portable pull request)" >&2
    fi
    printf 'linux_arches=%s\n' "$arches" >>"$LINUX_ARCHES_OUTPUT" ||
      refuse "cannot write the Linux architecture selection"
  fi
  echo "macOS jobs: ${decision} (${reason})" >&2
  echo "${decision}"
  exit 0
}

refuse() {
  echo "::error::choose_macos_jobs: $1" >&2
  exit 2
}

if [[ "${event_name}" != "pull_request" ]]; then
  decide run "a ${event_name:-event with no name} runs every macOS job"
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

if [[ -n "${LINUX_ARCHES_OUTPUT:-}" ]]; then
  read -r -d "" -a linux_patterns <<<"${LINUX_ARM_PATHS:-}" || true
  [[ "${#linux_patterns[@]}" != 0 ]] || refuse "LINUX_ARM_PATHS is empty"
  linux_regexes=()
  for pattern in "${linux_patterns[@]}"; do
    regex="$(pattern_regex "$pattern")" || refuse "invalid LINUX_ARM_PATHS pattern '$pattern'"
    linux_regexes+=("$regex")
  done
fi

merge_base="$(git merge-base "${base_sha}" "${head_sha}")" ||
  refuse "git finds no merge base of ${base_sha} and ${head_sha}; the checkout needs their history"
list_of_changed_files="$(git diff --no-renames --name-only "${merge_base}" "${head_sha}")" ||
  refuse "git cannot compare ${merge_base} and ${head_sha}"

# code_of TEXT: TEXT without its comments. Comment lines are dropped, and a
# trailing comment (whitespace, `#`, then whitespace or the line's end) is
# cut off only where the text before it holds an even number of unescaped
# double quotes, so a ` # ` inside a string keeps the whole line. A `#` with
# no space before and after it, as in `#{...}` or `"mov x18, #0"`, stays.
# A failure of awk fails code_of, and its caller refuses.
code_of() {
  { grep -vE '^[[:space:]]*#' <<<"$1" || true; } | awk '
    {
      line = $0
      quotes = 0
      for (i = 1; i <= length(line); i++) {
        character = substr(line, i, 1)
        if (character == "\\") { i++; continue }
        if (character == "\"") { quotes++; continue }
        if (character ~ /[ \t]/ && quotes % 2 == 0) {
          rest = substr(line, i)
          if (match(rest, /^[ \t]+#([ \t]|$)/)) {
            line = substr(line, 1, i - 1)
            break
          }
        }
      }
      print line
    }
  '
}

# skips_macos_arm64 CODE: true when CODE's first line is a skip_file that
# leaves macOS arm64 out of the file. The condition must be a list of
# skip_file_term_regex terms: for `unless`, joined by `&&` alone, with one
# plain (not negated) term naming a flag macOS arm64 lacks; for `if`, joined
# by `||` alone, with one plain term naming a flag it has. Anything else
# (`! flag?`, `!(...)`, `== false`, a ternary, a constant, mixed operators)
# returns false: the file counts as compiled on macOS.
skips_macos_arm64() {
  local first_line condition separator flags_that_exclude rest term name
  local excludes_macos=false
  first_line="$(grep -m 1 -vE '^[[:space:]]*$' <<<"$1" || true)"
  if [[ "${first_line}" =~ ${skip_file_unless_regex} ]]; then
    condition="${BASH_REMATCH[1]}"
    separator='&&'
    flags_that_exclude="${flags_macos_arm64_lacks}"
  elif [[ "${first_line}" =~ ${skip_file_if_regex} ]]; then
    condition="${BASH_REMATCH[1]}"
    separator='||'
    flags_that_exclude="${flags_macos_arm64_has}"
  else
    return 1
  fi
  rest="${condition}"
  while :; do
    term="${rest%%"${separator}"*}"
    [[ "${term}" =~ ${skip_file_term_regex} ]] || return 1
    name="${BASH_REMATCH[3]}${BASH_REMATCH[4]}"
    if [[ -z "${BASH_REMATCH[1]}" && "|${flags_that_exclude}|" == *"|${name}|"* ]]; then
      excludes_macos=true
    fi
    [[ "${rest}" == *"${separator}"* ]] || break
    rest="${rest#*"${separator}"}"
  done
  [[ "${excludes_macos}" == true ]]
}

# native_content FILE KIND: prints why FILE counts and returns 0 when FILE,
# at the merge base or at the head, is code macOS arm64 compiles that
# declares a C library or a C-ABI entry point (KIND `source` only), or that
# branches on an operating system (KIND `source` or `spec`). Returns 3 for a
# Linux or CPU branch that needs ARM testing alone and 1 for portable code.
# A revision without the file is passed over; a file git lists but cannot
# read refuses (exit 2), so the decision fails instead of skipping.
native_content() {
  local changed_file="$1" kind="$2" revision listing contents
  local linux_match=""
  for revision in "${merge_base}" "${head_sha}"; do
    listing="$(git ls-tree -r --name-only "${revision}" -- "${changed_file}")" ||
      refuse "git cannot list ${changed_file} at ${revision}"
    [[ -n "${listing}" ]] || continue
    contents="$(git show "${revision}:${changed_file}")" ||
      refuse "git cannot read ${changed_file} at ${revision}"
    contents="$(code_of "${contents}")" ||
      refuse "cannot read the code of ${changed_file} at ${revision}"
    if [[ "$changed_file" =~ (^|[/_.-])(aarch64|arm64)([/_.-]|$) ||
          "$contents" =~ $linux_arm_branch || "$contents" =~ $arm_words ]]; then
      linux_match="$changed_file selects Linux or an architecture"
    fi
    # A Darwin exclusion can leave assembly and new C bindings live on
    # Linux. Sample and library sources are additional Linux inputs only.
    if [[ "$kind" == linux ]] || skips_macos_arm64 "$contents"; then
      # A lib or fun can follow a require. Match its anchor on every line.
      if grep -qE "$declaration_regex" <<<"$contents" || [[ "$contents" =~ $platform_branch_regex ]]; then
        linux_match="$changed_file contains platform code outside the Mac scan"
      fi
      continue
    fi
    if [[ "${kind}" == source ]] && grep -qE "${declaration_regex}" <<<"${contents}"; then
      echo "declares a C library or a C-ABI entry point"
      return 0
    fi
    if tr '\n' ' ' <<<"${contents}" | grep -qE "${platform_branch_regex}"; then
      echo "branches on an operating system"
      return 0
    fi
  done
  # A Mac match on either revision takes precedence. Return 3 only after
  # checking both revisions so a rename or removal cannot hide a Mac match.
  if [[ -n "$linux_match" ]]; then
    echo "$linux_match"
    return 3
  fi
  return 1
}

# The src/ and spec/ Crystal files the list does not name, whose contents decide. In a
# partial clone (filter: blob:none) one `git diff --patch` fetches both sides'
# blobs in a single batch, instead of one fetch per file below.
list_of_unlisted_crystal_files=()
while IFS= read -r changed_file; do
  case "${changed_file}" in
    src/crystal/system/win32/* | src/crystal/system/wasi/* | src/*/x86_64[-_]*.cr | src/*/i386[-_]*.cr) continue ;;
    src/*.cr | spec/*.cr) ;;
    samples/*.cr | lib/*.cr) [[ -n "${LINUX_ARCHES_OUTPUT:-}" ]] || continue ;;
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
  if [[ -n "${LINUX_ARCHES_OUTPUT:-}" ]]; then
    for regex in "${linux_regexes[@]}"; do
      if [[ "$changed_file" =~ $regex ]]; then
        linux_only_reason="$changed_file matches LINUX_ARM_PATHS"
        break
      fi
    done
    case "$changed_file" in
      \"*|*.c|*.cpp|*.cc|*.h|*.hpp|*.s|*.S) linux_only_reason="$changed_file is a native or quoted path" ;;
    esac
  fi
  for regex in "${list_of_regexes[@]}"; do
    if [[ "${changed_file}" =~ ${regex} ]]; then
      list_of_matches+=("${changed_file} (listed)")
      continue 2
    fi
  done
  case "${changed_file}" in
    src/crystal/system/win32/* | src/crystal/system/wasi/* | src/*/x86_64[-_]*.cr | src/*/i386[-_]*.cr) continue ;;
    src/*.cr | spec/*.cr | samples/*.cr | lib/*.cr)
      case "$changed_file" in
        src/*) kind=source ;;
        spec/*) kind=spec ;;
        *) [[ -n "${LINUX_ARCHES_OUTPUT:-}" ]] || continue; kind=linux ;;
      esac
      # native_content runs in a subshell, so its refusal (exit 2) is
      # passed on here rather than read as "not native".
      content_status=0
      reason="$(native_content "${changed_file}" "$kind")" || content_status=$?
      case "${content_status}" in
        0) list_of_matches+=("${changed_file} (${reason})") ;;
        1) ;;
        3) linux_only_reason="$reason" ;;
        *) exit 2 ;;
      esac
      ;;
  esac
done <<<"${list_of_changed_files}"

echo "merge base ${merge_base}, head ${head_sha}: ${changed_count} changed files, ${#list_of_matches[@]} macOS-specific" >&2
if [[ "${#list_of_matches[@]}" != 0 ]]; then
  printf '  macOS-specific: %s\n' "${list_of_matches[@]}" >&2
  decide run "the pull request changes a macOS-specific path"
fi
decide skip "the pull request changes no macOS-specific path"
