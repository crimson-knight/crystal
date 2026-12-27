#!/usr/bin/env bash
#
# Fixture test for scripts/check_spec_group_files_ran.sh. It writes JUnit
# reports with known answers (the --dry-run list and the run) and runs the
# check on each:
#
#   every listed example of every file ran                    pass
#   the reports name a file by the path it was given          pass
#   a file the binary lists no example of (a skip that ended
#     the group early)                                        fail, naming the file
#   the only examples are of a file with a longer name        fail
#   a file ran one example fewer than listed                  fail, with both counts
#   a file's example is pending                               fail
#   a file's example is pending, and it is allowed            pass
#   a file's example is pending, another one is allowed       fail
#   real reports of an `it` looped inside a macro block (three
#   examples on one line), the mold one pending:
#     its name allowed                                        pass
#     nothing allowed                                         fail
#     all three pending, only the mold one allowed            fail
#   a pending example whose name the report HTML-escapes,
#     allowed by its plain name                               pass
#   a file that skips this platform has none                  pass
#   a file that skips this platform has one                   fail, naming the file
#   the skip list names a file outside the group              fail, naming the file
#   no run report                                             report error
#   a run report with no example                              report error
#
# Run it from anywhere: scripts/test/check_spec_group_files_ran_test.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly SCRIPT_DIR REPO_ROOT
readonly CHECK="${REPO_ROOT}/scripts/check_spec_group_files_ran.sh"

fixture_directory="$(mktemp -d "${TMPDIR:-/tmp}/spec-group-files-test.XXXXXX")"
readonly fixture_directory
trap 'rm -rf "${fixture_directory}"' EXIT

failure_count=0
case_count=0

# write_report NAME EXAMPLE... writes a JUnit report, as the spec runner
# writes one, with one example per EXAMPLE, and prints its path. An EXAMPLE is
# a file path, or "pending:" and a file path for a pending example.
write_report() {
  local report="${fixture_directory}/$1.xml"
  shift
  {
    echo '<?xml version="1.0"?>'
    echo '<testsuite tests="0" skipped="0" errors="0" failures="0" time="0" timestamp="2026-12-10T00:00:00" hostname="fixture">'
    local example
    for example in "$@"; do
      case "${example}" in
        pending:*)
          echo "  <testcase file=\"${example#pending:}\" classname=\"fixture\" name=\"a pending example\" line=\"2\">"
          echo "    <skipped/>"
          echo "  </testcase>"
          ;;
        *)
          echo "  <testcase file=\"${example}\" classname=\"fixture\" name=\"an example\" line=\"1\" time=\"0.1\"/>"
          ;;
      esac
    done
    echo '</testsuite>'
  } >"${report}"
  echo "${report}"
}

# expect_check EXPECTED_STATUS DESCRIPTION EXPECTED_OUTPUT_TEXT SKIPPED_FILES ALLOWED_PENDING LISTED_REPORT RUN_REPORT SPEC_FILE...
expect_check() {
  local expected_status="$1" description="$2" expected_text="$3" skipped_files="$4" allowed_pending="$5"
  shift 5
  case_count=$((case_count + 1))
  local output status=0
  output="$(SPEC_FILES_SKIPPED_HERE="${skipped_files}" SPEC_EXAMPLES_ALLOWED_PENDING="${allowed_pending}" "${CHECK}" "$@" 2>&1)" || status=$?
  if [ "${status}" != "${expected_status}" ]; then
    echo "FAIL: ${description}: exit status ${status}, expected ${expected_status}"
    echo "${output}" | sed 's/^/    /'
    failure_count=$((failure_count + 1))
  elif ! grep -qF -- "${expected_text}" <<<"${output}"; then
    echo "FAIL: ${description}: output lacks '${expected_text}'"
    echo "${output}" | sed 's/^/    /'
    failure_count=$((failure_count + 1))
  else
    echo "ok: ${description}"
  fi
}

readonly root=/runner/work/crystal
readonly a="${root}/spec/a_spec.cr" b="${root}/spec/sub/b_spec.cr" linux_only="${root}/spec/linux_only_spec.cr"

listed="$(write_report listed-ab "${a}" "${a}" "${b}")"
run="$(write_report run-ab "${a}" "${a}" "${b}")"
expect_check 0 "every listed example of every file ran" "every spec file of the group ran all its examples" "" "" \
  "${listed}" "${run}" spec/a_spec.cr spec/sub/b_spec.cr

relative="$(write_report relative spec/a_spec.cr)"
expect_check 0 "the reports name a file by the path it was given" "spec/a_spec.cr: 1 of 1 examples ran" "" "" \
  "${relative}" "${relative}" spec/a_spec.cr

short="$(write_report short "${a}" "${a}")"
SPEC_GROUP_ALL_EXAMPLES="${listed}" expect_check 0 "a file belongs entirely to the other slice" "spec/sub/b_spec.cr: 0 of 0 examples ran" "" "" \
  "${short}" "${short}" spec/a_spec.cr spec/sub/b_spec.cr
SPEC_GROUP_ALL_EXAMPLES="${short}" expect_check 1 "the whole suite omitted a file" "spec/sub/b_spec.cr was built into the spec group" "" "" \
  "${short}" "${short}" spec/a_spec.cr spec/sub/b_spec.cr
SPEC_GROUP_ALL_EXAMPLES="${fixture_directory}/absent.xml" expect_check 2 "missing whole-suite report" "wrote no JUnit report" "" "" \
  "${short}" "${short}" spec/a_spec.cr
SPEC_GROUP_ALL_EXAMPLES="${listed}" expect_check 1 "one fewer run in this slice" "spec/a_spec.cr: 1 of its 2 examples ran" "" "" \
  "${short}" "${relative}" spec/a_spec.cr spec/sub/b_spec.cr

expect_check 1 "a file the binary lists no example of" "spec/sub/b_spec.cr was built into the spec group but the spec binary lists no example of it" "" "" \
  "${short}" "${short}" spec/a_spec.cr spec/sub/b_spec.cr

longer="$(write_report longer-name "${root}/spec/xa_spec.cr")"
expect_check 1 "the only examples are of a file with a longer name" "spec/a_spec.cr was built into the spec group but the spec binary lists no example of it" "" "" \
  "${longer}" "${longer}" spec/a_spec.cr

run_fewer="$(write_report run-fewer "${a}" "${b}")"
expect_check 1 "a file ran one example fewer than listed" "spec/a_spec.cr: 1 of its 2 examples ran (0 pending)" "" "" \
  "${listed}" "${run_fewer}" spec/a_spec.cr spec/sub/b_spec.cr

run_pending="$(write_report run-pending "${a}" "pending:${a}" "${b}")"
expect_check 1 "a file's example is pending" "spec/a_spec.cr: 1 of its 2 examples ran (1 pending)" "" "" \
  "${listed}" "${run_pending}" spec/a_spec.cr spec/sub/b_spec.cr

expect_check 0 "a file's example is pending, and it is allowed" "spec/a_spec.cr: 2 of 2 examples ran" "" "spec/a_spec.cr: a pending example" \
  "${listed}" "${run_pending}" spec/a_spec.cr spec/sub/b_spec.cr

expect_check 1 "a file's example is pending, another one is allowed" "spec/a_spec.cr: 1 of its 2 examples ran (1 pending)" "" "spec/a_spec.cr: an example
spec/sub/b_spec.cr: a pending example" \
  "${listed}" "${run_pending}" spec/a_spec.cr spec/sub/b_spec.cr

expect_check 0 "a file that skips this platform has none" "spec/linux_only_spec.cr: skips this platform" "spec/linux_only_spec.cr" "" \
  "${listed}" "${run}" spec/a_spec.cr spec/sub/b_spec.cr spec/linux_only_spec.cr

listed_linux="$(write_report listed-linux "${a}" "${a}" "${b}" "${linux_only}")"
run_linux="$(write_report run-linux "${a}" "${a}" "${b}" "${linux_only}")"
expect_check 1 "a file that skips this platform has one" "spec/linux_only_spec.cr is listed as skipping this platform but has examples here (1 listed, 1 ran, 0 pending)" "spec/linux_only_spec.cr" "" \
  "${listed_linux}" "${run_linux}" spec/a_spec.cr spec/sub/b_spec.cr spec/linux_only_spec.cr

expect_check 1 "the skip list names a file outside the group" "spec/renamed_spec.cr is listed as skipping this platform but is not one of the group's spec files" "spec/renamed_spec.cr" "" \
  "${listed}" "${run}" spec/a_spec.cr spec/sub/b_spec.cr

# Reports the spec runner wrote for fixtures/spec_group_files_ran/linker_loop_spec.cr.txt
# (built and run as linker_loop_spec.cr: once as is, once with
# LINKERS_MISSING=1, once with --dry-run), with the checkout's path replaced
# by /runner/work/crystal. Every example of the loop reports line 9, where the
# macro block starts.
readonly real_reports="${SCRIPT_DIR}/fixtures/spec_group_files_ran"
readonly mold_allowed="spec/linker_loop_spec.cr: linker order lays out the functions when mold links"

expect_check 0 "real reports, the mold example pending and allowed by name" "spec/linker_loop_spec.cr: 4 of 4 examples ran" "" "${mold_allowed}" \
  "${real_reports}/listed.xml" "${real_reports}/run.xml" spec/linker_loop_spec.cr

expect_check 1 "real reports, the mold example pending and nothing allowed" "spec/linker_loop_spec.cr: 3 of its 4 examples ran (1 pending)" "" "" \
  "${real_reports}/listed.xml" "${real_reports}/run.xml" spec/linker_loop_spec.cr

expect_check 1 "real reports, all three linker examples pending, only mold allowed" "spec/linker_loop_spec.cr: 2 of its 4 examples ran (3 pending)" "" "${mold_allowed}" \
  "${real_reports}/listed.xml" "${real_reports}/run_all_pending.xml" spec/linker_loop_spec.cr

escaped="${fixture_directory}/escaped.xml"
{
  echo '<?xml version="1.0"?>'
  echo '<testsuite tests="1" skipped="1" errors="0" failures="0" time="0" timestamp="2026-12-10T00:00:00" hostname="fixture">'
  echo "  <testcase file=\"${a}\" classname=\"fixture\" name=\"the macro&#39;s &quot;run&quot; &lt;&amp;&gt; example\" line=\"1\">"
  echo '    <skipped/>'
  echo '  </testcase>'
  echo '</testsuite>'
} >"${escaped}"
expect_check 0 "an HTML-escaped name allowed by its plain name" "spec/a_spec.cr: 1 of 1 examples ran" "" "spec/a_spec.cr: the macro's \"run\" <&> example" \
  "${escaped}" "${escaped}" spec/a_spec.cr

sed 's|<skipped/>|<skipped message="waiting"/>|' "${escaped}" >"${fixture_directory}/reason.xml"
expect_check 1 "pending with a reason" "1 pending" "" "" \
  "${escaped}" "${fixture_directory}/reason.xml" spec/a_spec.cr

expect_check 2 "no run report" "wrote no JUnit report" "" "" \
  "${listed}" "${fixture_directory}/missing.xml" spec/a_spec.cr

empty="$(write_report empty)"
expect_check 2 "a run report with no example" "holds no example" "" "" \
  "${listed}" "${empty}" spec/a_spec.cr

echo "${case_count} cases, ${failure_count} failures"
[ "${failure_count}" = 0 ]
