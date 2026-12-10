#!/usr/bin/env bash
#
# Fails when a spec group's run left out a spec file the group built, or ran
# fewer examples of a file than the spec binary lists for it.
#
# Fork CI builds each compiler spec group (release, incremental) as one
# program from many spec files and runs it. A run that stops registering
# examples part way through still prints a summary and exits 0, and the spec
# binary's own `--dry-run` lists the same short set, so neither the exit
# status nor the binary's example count shows the gap. This check reads two
# JUnit reports of the same binary, the `--dry-run` list and the run, and
# requires, for every spec file the group was built from:
#
# - at least one example in the list, and the same number run, pending
#   examples not counted as run unless their file is allowed to have them;
# - none at all for a file that skips this platform on purpose
#   (`{% skip_file %}`), and every such file to be one of the group's files.
#
# Usage:
#
#   SPEC_FILES_SKIPPED_HERE="..." SPEC_FILES_ALLOWED_PENDING="..." \
#     scripts/check_spec_group_files_ran.sh LISTED_REPORT RUN_REPORT SPEC_FILE...
#
#   LISTED_REPORT              the report of `--dry-run --junit_output`
#   RUN_REPORT                 the report of the run (`--junit_output`)
#   SPEC_FILE                  each spec file the group was built from, as the
#                              build was given it (relative to the checkout)
#   SPEC_FILES_SKIPPED_HERE    the group's spec files that skip this platform,
#                              separated by spaces (may be empty)
#   SPEC_FILES_ALLOWED_PENDING the group's spec files whose pending examples
#                              count as run, separated by spaces (may be
#                              empty)
#
# Exit status: 0 when every spec file ran as expected, 1 when one did not (or
# a list names a file outside the group), 2 when a report is missing or holds
# no example at all.

set -euo pipefail

if [ "$#" -lt 3 ]; then
  echo "usage: $0 LISTED_REPORT RUN_REPORT SPEC_FILE..." >&2
  exit 2
fi

readonly listed_report="$1" run_report="$2"
shift 2
readonly list_of_group_files=("$@")
readonly list_of_skipped_files=" ${SPEC_FILES_SKIPPED_HERE:-} "
readonly list_of_files_allowed_pending=" ${SPEC_FILES_ALLOWED_PENDING:-} "

# examples_of REPORT prints one line per example of REPORT: its file, a tab,
# and "pending" or "ran". The JUnit formatter writes each <testcase> on one
# line, and a pending one's <skipped/> on the line after it.
examples_of() {
  local report="$1"
  if [ ! -f "${report}" ]; then
    echo "::error::the spec run wrote no JUnit report at ${report}" >&2
    exit 2
  fi
  local list_of_examples
  list_of_examples="$(awk '
    function flush() { if (file != "") print file "\t" state; file = "" }
    /<testcase file="/ {
      flush()
      file = $0
      sub(/.*<testcase file="/, "", file)
      sub(/".*/, "", file)
      state = "ran"
      next
    }
    /<skipped\/>/ { if (file != "") state = "pending"; next }
    END { flush() }
  ' "${report}")"
  if [ -z "${list_of_examples}" ]; then
    echo "::error::the JUnit report ${report} holds no example" >&2
    exit 2
  fi
  echo "${list_of_examples}"
}

listed_examples="$(examples_of "${listed_report}")"
readonly listed_examples
run_examples="$(examples_of "${run_report}")"
readonly run_examples

# count_examples_of SPEC_FILE EXAMPLES [STATE] prints how many of EXAMPLES come
# from SPEC_FILE (their path is SPEC_FILE or ends in /SPEC_FILE), only those
# in STATE when it is given.
count_examples_of() {
  awk -F '\t' -v spec_file="$1" -v state="${3:-}" '
    ($1 == spec_file || substr($1, length($1) - length(spec_file)) == "/" spec_file) && (state == "" || $2 == state) { count++ }
    END { print count + 0 }
  ' <<<"$2"
}

failure_count=0

for skipped_file in ${SPEC_FILES_SKIPPED_HERE:-}; do
  case " ${list_of_group_files[*]} " in
    *" ${skipped_file} "*) ;;
    *)
      echo "::error::${skipped_file} is listed as skipping this platform but is not one of the group's spec files: take it off the list"
      failure_count=$((failure_count + 1))
      ;;
  esac
done

for spec_file in "${list_of_group_files[@]}"; do
  listed_count="$(count_examples_of "${spec_file}" "${listed_examples}")"
  ran_count="$(count_examples_of "${spec_file}" "${run_examples}" ran)"
  pending_count="$(count_examples_of "${spec_file}" "${run_examples}" pending)"
  case "${list_of_files_allowed_pending}" in
    *" ${spec_file} "*) ran_count=$((ran_count + pending_count)) ;;
  esac
  case "${list_of_skipped_files}" in
    *" ${spec_file} "*)
      if [ "${listed_count}" != 0 ] || [ "${ran_count}" != 0 ] || [ "${pending_count}" != 0 ]; then
        echo "::error::${spec_file} is listed as skipping this platform but has examples here (${listed_count} listed, ${ran_count} ran, ${pending_count} pending): take it off the list"
        failure_count=$((failure_count + 1))
      else
        echo "${spec_file}: skips this platform"
      fi
      ;;
    *)
      if [ "${listed_count}" = 0 ]; then
        echo "::error::${spec_file} was built into the spec group but the spec binary lists no example of it"
        failure_count=$((failure_count + 1))
      elif [ "${ran_count}" -lt "${listed_count}" ]; then
        echo "::error::${spec_file}: ${ran_count} of its ${listed_count} examples ran (${pending_count} pending)"
        failure_count=$((failure_count + 1))
      else
        echo "${spec_file}: ${ran_count} of ${listed_count} examples ran"
      fi
      ;;
  esac
done

if [ "${failure_count}" != 0 ]; then
  echo "::error::${failure_count} problems with the spec files of the group"
  exit 1
fi
echo "every spec file of the group ran all its examples"
