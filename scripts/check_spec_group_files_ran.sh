#!/usr/bin/env bash
#
# Fails when a spec group's run left out a spec file the group built.
#
# Fork CI builds each compiler spec group (release, incremental) as one
# program from many spec files and runs it. A run that stops registering
# examples part way through still prints a summary and exits 0, and the spec
# binary's own `--dry-run` lists the same short set, so neither the exit
# status nor the binary's example count shows the gap. This check reads the
# JUnit report of the run (`--junit_output`) and requires at least one example
# from every spec file of the group, except the files that skip this platform
# on purpose (`{% skip_file %}`), which must run none.
#
# Usage:
#
#   SPEC_FILES_SKIPPED_HERE="..." \
#     scripts/check_spec_group_files_ran.sh JUNIT_REPORT SPEC_FILE...
#
#   JUNIT_REPORT             the report the spec run wrote with --junit_output
#   SPEC_FILE                each spec file the group was built from, as the
#                            build was given it (relative to the checkout)
#   SPEC_FILES_SKIPPED_HERE  the spec files of the group that skip this
#                            platform, separated by spaces (may be empty)
#
# Exit status: 0 when every spec file ran as expected, 1 when a file ran no
# example (or a skipped file ran some), 2 when the report is missing or holds
# no example at all.

set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "usage: $0 JUNIT_REPORT SPEC_FILE..." >&2
  exit 2
fi

readonly junit_report="$1"
shift
readonly list_of_skipped_files=" ${SPEC_FILES_SKIPPED_HERE:-} "

if [ ! -f "${junit_report}" ]; then
  echo "::error::the spec run wrote no JUnit report at ${junit_report}" >&2
  exit 2
fi

# The file of every example in the report, one per line. The spec runner
# writes each example's file as an absolute path.
list_of_example_files="$(grep -o '<testcase file="[^"]*"' "${junit_report}" | sed -e 's/^<testcase file="//' -e 's/"$//' || true)"
readonly list_of_example_files
if [ -z "${list_of_example_files}" ]; then
  echo "::error::the JUnit report ${junit_report} holds no example" >&2
  exit 2
fi

# count_examples_of SPEC_FILE prints how many examples of the report come
# from SPEC_FILE: their path is SPEC_FILE or ends in /SPEC_FILE.
count_examples_of() {
  awk -v spec_file="$1" '
    $0 == spec_file || substr($0, length($0) - length(spec_file)) == "/" spec_file { count++ }
    END { print count + 0 }
  ' <<<"${list_of_example_files}"
}

failure_count=0
for spec_file in "$@"; do
  example_count="$(count_examples_of "${spec_file}")"
  case "${list_of_skipped_files}" in
    *" ${spec_file} "*)
      if [ "${example_count}" != 0 ]; then
        echo "::error::${spec_file} is listed as skipping this platform but ran ${example_count} examples: take it off the list"
        failure_count=$((failure_count + 1))
      else
        echo "${spec_file}: skips this platform"
      fi
      ;;
    *)
      if [ "${example_count}" = 0 ]; then
        echo "::error::${spec_file} was built into the spec group but ran no example"
        failure_count=$((failure_count + 1))
      else
        echo "${spec_file}: ${example_count} examples"
      fi
      ;;
  esac
done

if [ "${failure_count}" != 0 ]; then
  echo "::error::${failure_count} spec files of the group did not run as expected"
  exit 1
fi
echo "every spec file of the group ran"
