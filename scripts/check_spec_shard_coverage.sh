#!/usr/bin/env bash
#
# Proves that the slices of a sharded spec run (SPEC_SPLIT=R%Q, one slice per
# CI job) together ran every example of the suite exactly once.
#
# Each slice's job leaves a directory with two JUnit reports written by the
# same spec binary:
#
#   all-examples.xml   the whole suite, listed with --dry-run and no SPEC_SPLIT
#   examples-run.xml   the examples the slice really ran (--junit_output)
#   checkout-root      one line: the absolute path of the checkout as the
#                      spec binary saw it (/mnt in the Linux build image, the
#                      job's working folder on macOS)
#
# An example is named by its file, line, class name and description. The file
# is made relative to the slice's checkout root first, so slices checked out
# at different paths (each Mac Studio runner slot has its own folder) compare
# equal when they ran the same suite; a file outside the checkout root keeps
# its absolute path. The checkout root is also replaced wherever else it
# appears in the line, with or without its leading slash (a description that
# quotes the spec file's own path, for instance), by {checkout-root}. The
# check fails when the slices' whole-suite lists differ from one another, when
# an example of the suite ran in no slice, when an example ran more times
# than the suite holds it (in two slices, for instance), or when the suite
# lists no examples at all.
#
# Usage:
#
#   scripts/check_spec_shard_coverage.sh LABEL SLICE_DIRECTORY...
#
#   LABEL            names the suite and platform in the output, for example
#                    "compiler specs, Linux x86_64"
#   SLICE_DIRECTORY  one directory per slice, holding the two reports above
#
# Exit status: 0 when every example ran exactly once, 1 when one or more did
# not (each is listed), 2 when a report is missing or unreadable.

set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "usage: $0 LABEL SLICE_DIRECTORY..." >&2
  exit 2
fi

readonly label="$1"
shift
readonly list_of_slice_directories=("$@")

work_directory="$(mktemp -d "${TMPDIR:-/tmp}/spec-shard-coverage.XXXXXX")"
readonly work_directory
trap 'rm -rf "${work_directory}"' EXIT

# require_report REPORT
#
# Stops with a report error when REPORT is missing or empty.
require_report() {
  if [ ! -s "$1" ]; then
    echo "::error::${label}: report $1 is missing or empty; its slice did not finish" >&2
    exit 2
  fi
}

# extract_examples REPORT CHECKOUT_ROOT OUTPUT
#
# Writes one line per <testcase> of REPORT to OUTPUT, sorted, as
# "file:line classname description", with file relative to CHECKOUT_ROOT and
# every other appearance of CHECKOUT_ROOT/ (with or without its leading
# slash) replaced by {checkout-root}/. The JUnit formatter writes each testcase
# on one line and escapes control characters in descriptions, so a line count
# that differs from the testcase count means the report is malformed.
extract_examples() {
  local report="$1" checkout_root="$2" output="$3"
  require_report "${report}"
  sed -n 's/^ *<testcase file="\([^"]*\)" classname="\([^"]*\)" name="\([^"]*\)" line="\([0-9]*\)".*/\1:\4 \2 \3/p' \
    "${report}" |
    awk -v prefix="${checkout_root%/}/" '
      BEGIN { inner = substr(prefix, 2) }
      {
        line = $0
        if (index(line, prefix) == 1) line = substr(line, length(prefix) + 1)
        # Literal replacement of every later appearance (no regex), so the
        # root never acts as a pattern.
        rest = line; line = ""
        while ((at = index(rest, inner)) > 0) {
          line = line substr(rest, 1, at - 1) "{checkout-root}/"
          rest = substr(rest, at + length(inner))
        }
        print line rest
      }
    ' | LC_ALL=C sort >"${output}"
  local testcase_count line_count
  testcase_count="$(grep -c '<testcase ' "${report}" || true)"
  line_count="$(wc -l <"${output}" | tr -d ' ')"
  if [ "${testcase_count}" != "${line_count}" ]; then
    echo "::error::${label}: ${report} has ${testcase_count} testcases but ${line_count} could be read" >&2
    exit 2
  fi
}

# read_checkout_root SLICE_DIRECTORY
#
# Prints the slice's checkout root: one absolute path, the only line of its
# checkout-root file.
read_checkout_root() {
  local root_file="$1/checkout-root" checkout_root
  if [ ! -s "${root_file}" ]; then
    echo "::error::${label}: ${root_file} is missing or empty; its slice did not record where it was checked out" >&2
    exit 2
  fi
  checkout_root="$(cat "${root_file}")"
  if [ "$(wc -l <"${root_file}" | tr -d ' ')" -gt 1 ] || [[ "${checkout_root}" != /* ]] || [ "${checkout_root}" = / ]; then
    echo "::error::${label}: ${root_file} holds '${checkout_root}', not one absolute path below /" >&2
    exit 2
  fi
  echo "${checkout_root}"
}

readonly all_examples="${work_directory}/all-examples"
readonly examples_run="${work_directory}/examples-run"
: >"${examples_run}.unsorted"

slice_number=0
for slice_directory in "${list_of_slice_directories[@]}"; do
  slice_number=$((slice_number + 1))
  slice_all_examples="${work_directory}/slice-${slice_number}-all-examples"
  slice_examples_run="${work_directory}/slice-${slice_number}-examples-run"
  require_report "${slice_directory}/all-examples.xml"
  require_report "${slice_directory}/examples-run.xml"
  slice_checkout_root="$(read_checkout_root "${slice_directory}")"
  extract_examples "${slice_directory}/all-examples.xml" "${slice_checkout_root}" "${slice_all_examples}"
  extract_examples "${slice_directory}/examples-run.xml" "${slice_checkout_root}" "${slice_examples_run}"
  echo "${label}: ${slice_directory} ran $(wc -l <"${slice_examples_run}" | tr -d ' ') examples"

  if [ "${slice_number}" = 1 ]; then
    cp "${slice_all_examples}" "${all_examples}"
  elif ! cmp -s "${all_examples}" "${slice_all_examples}"; then
    echo "::error::${label}: ${slice_directory} lists a different suite from ${list_of_slice_directories[0]}; the slices did not run the same spec binary" >&2
    diff "${all_examples}" "${slice_all_examples}" | head -n 40 >&2 || true
    exit 1
  fi
  cat "${slice_examples_run}" >>"${examples_run}.unsorted"
done

LC_ALL=C sort "${examples_run}.unsorted" >"${examples_run}"

# comm on sorted lists compares them as multisets: a line the suite holds
# once and the slices ran twice shows up once in the second column.
readonly list_of_missing="${work_directory}/missing"
readonly list_of_extra="${work_directory}/extra"
LC_ALL=C comm -23 "${all_examples}" "${examples_run}" >"${list_of_missing}"
LC_ALL=C comm -13 "${all_examples}" "${examples_run}" >"${list_of_extra}"

suite_count="$(wc -l <"${all_examples}" | tr -d ' ')"
run_count="$(wc -l <"${examples_run}" | tr -d ' ')"
missing_count="$(wc -l <"${list_of_missing}" | tr -d ' ')"
extra_count="$(wc -l <"${list_of_extra}" | tr -d ' ')"

# Examples that share file, line, class name and description (made in a loop,
# for instance) are told apart only by their count, so for them the check
# proves the total number of runs, not which copy ran.
shared_key_count="$(uniq -d "${all_examples}" | wc -l | tr -d ' ')"
shared_example_count="$(uniq -D "${all_examples}" | wc -l | tr -d ' ')"

echo "${label}: ${#list_of_slice_directories[@]} slices, ${suite_count} examples in the suite, ${run_count} runs, ${missing_count} examples run in no slice, ${extra_count} extra runs"
echo "${label}: shared names: ${shared_key_count}, covering ${shared_example_count} examples (same file, line and description; checked by count only)"

if [ "${suite_count}" = 0 ]; then
  echo "::error::${label}: the suite lists no examples, so the slices proved nothing; the spec binary registered no examples"
  exit 1
fi

if [ "${missing_count}" != 0 ]; then
  echo "::error::${label}: ${missing_count} examples ran in no slice"
  sed 's/^/  not run: /' "${list_of_missing}"
fi
if [ "${extra_count}" != 0 ]; then
  echo "::error::${label}: ${extra_count} extra runs (an example ran in more than one slice, or one the suite does not list)"
  sed 's/^/  extra run: /' "${list_of_extra}"
fi
if [ "${missing_count}" != 0 ] || [ "${extra_count}" != 0 ]; then
  exit 1
fi
echo "${label}: every example ran exactly once"
