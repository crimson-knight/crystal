#!/usr/bin/env bash
#
# Test for scripts/choose_macos_compiler_slices.sh. It builds a fixture git
# history, makes one pull request branch per case, and checks the decision the
# script prints for it, with the compiler path list read from fork-ci.yml:
#
#   run    one compiler file changed; a file renamed into src/compiler; a file
#          renamed out of src/compiler; a compiler file deleted; the workflow
#          changed; src/prelude.cr changed; the edges just inside the list
#          (spec/compiler_spec.cr, a top-level src/*.cr, a deep src/crystal
#          file, lib/, scripts/test/); a push, a workflow_dispatch, a
#          pull_request_target, a schedule, an empty event name
#   skip   a standard library change outside the list (src/xml and its
#          specs); a docs-only change; an empty change; the edges just
#          outside the list (spec/compiler-cli, spec/supportx, another
#          workflow file, fork-ci.yml under another name); a docs-only pull
#          request whose base branch changed the compiler after the branch
#          point (the diff starts at the merge base)
#   error  a pull request without a base or head commit, a head commit the
#          history lacks, an empty path list, a pattern the script cannot read
#
# Run it from anywhere: scripts/test/choose_macos_compiler_slices_test.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly SCRIPT_DIR REPO_ROOT
readonly CHOOSE="${REPO_ROOT}/scripts/choose_macos_compiler_slices.sh"
readonly WORKFLOW="${REPO_ROOT}/.github/workflows/fork-ci.yml"

# The COMPILER_PATHS block of the workflow's env: the lines after its key that
# are blank or indented deeper than the key.
workflow_compiler_paths="$(awk '
  /^  COMPILER_PATHS: >-$/ { reading = 1; next }
  reading && /^ {0,2}[^ ]/ { exit }
  reading { print }
' "${WORKFLOW}")"
readonly workflow_compiler_paths
pattern_count="$(wc -w <<<"${workflow_compiler_paths}" | tr -d ' ')"
if [[ "${pattern_count}" -lt 40 ]]; then
  echo "FAIL reading COMPILER_PATHS from ${WORKFLOW}: ${pattern_count} patterns"
  exit 1
fi
echo "COMPILER_PATHS from fork-ci.yml: ${pattern_count} patterns"

fixture_directory="$(mktemp -d "${TMPDIR:-/tmp}/choose-macos-compiler-slices-test.XXXXXX")"
readonly fixture_directory
trap 'rm -rf "${fixture_directory}"' EXIT
readonly repository="${fixture_directory}/repository"

fixture_git() {
  git -C "${repository}" -c user.name=fixture -c user.email=fixture@example.invalid \
    -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}

# write_file PATH: creates or changes a file of the fixture repository.
write_file() {
  mkdir -p "$(dirname "${repository}/$1")"
  echo "change $RANDOM $1" >>"${repository}/$1"
}

git -c core.hooksPath=/dev/null init -q -b main "${repository}"
for path in src/prelude.cr src/pointer.cr src/compiler/crystal/program.cr \
  src/compiler/crystal/semantic.cr src/xml/node.cr spec/std/xml/node_spec.cr \
  doc/guide.md README.md tools/helper.cr .github/workflows/fork-ci.yml \
  .github/workflows/linux.yml; do
  write_file "${path}"
done
fixture_git add -A
fixture_git commit -q -m base
base_sha="$(fixture_git rev-parse HEAD)"

failure_count=0
case_count=0

# expect_decision EXPECTED DESCRIPTION EVENT_NAME BASE_SHA HEAD_SHA [COMPILER_PATHS]
#
# EXPECTED is run, skip, or error (exit status 2 and nothing on stdout).
expect_decision() {
  local expected="$1" description="$2" output status=0
  local paths="${workflow_compiler_paths}"
  if [[ "$#" -ge 6 ]]; then paths="$6"; fi
  case_count=$((case_count + 1))
  output="$(cd "${repository}" && EVENT_NAME="$3" BASE_SHA="$4" HEAD_SHA="$5" \
    COMPILER_PATHS="${paths}" "${CHOOSE}" 2>/dev/null)" || status=$?
  if [[ "${expected}" == error ]]; then
    if [[ "${status}" == 2 && -z "${output}" ]]; then
      echo "ok   ${description}: refused"
    else
      echo "FAIL ${description}: exit ${status}, printed '${output}', expected a refusal"
      failure_count=$((failure_count + 1))
    fi
  elif [[ "${status}" != 0 ]]; then
    echo "FAIL ${description}: exit ${status}"
    failure_count=$((failure_count + 1))
  elif [[ "${output}" != "${expected}" ]]; then
    echo "FAIL ${description}: decided ${output}, expected ${expected}"
    failure_count=$((failure_count + 1))
  else
    echo "ok   ${description}: ${output}"
  fi
}

# pull_request NAME COMMAND...: a branch from the base commit, with one
# commit made by COMMAND run in the fixture repository; prints its head.
pull_request() {
  local name="$1"
  shift
  fixture_git checkout -q -b "${name}" "${base_sha}"
  (cd "${repository}" && "$@")
  fixture_git add -A
  fixture_git commit -q --allow-empty -m "${name}"
  fixture_git rev-parse HEAD
}

change() {
  local path
  for path in "$@"; do write_file "${path}"; done
}

expect_pull_request() {
  local expected="$1" description="$2" head_sha
  shift 2
  head_sha="$(pull_request "case-${case_count}" "$@")"
  expect_decision "${expected}" "${description}" pull_request "${base_sha}" "${head_sha}"
}

# Pull requests that change compiler paths.
expect_pull_request run "one compiler file" change src/compiler/crystal/program.cr
expect_pull_request run "a file renamed into src/compiler" git mv tools/helper.cr src/compiler/crystal/helper.cr
expect_pull_request run "a compiler file renamed out of src/compiler" git mv src/compiler/crystal/semantic.cr tools/semantic.cr
expect_pull_request run "a compiler file deleted" git rm -q src/compiler/crystal/semantic.cr
expect_pull_request run "the workflow" change .github/workflows/fork-ci.yml
expect_pull_request run "src/prelude.cr" change src/prelude.cr
expect_pull_request run "a prelude file (src/pointer.cr) with its std spec" change src/pointer.cr spec/std/pointer_spec.cr
expect_pull_request run "a docs change with one compiler file" change doc/guide.md src/compiler/crystal/program.cr
expect_pull_request run "spec/compiler_spec.cr (edge of spec/compiler/**)" change spec/compiler_spec.cr
expect_pull_request run "a new top-level std file, src/xmlish.cr (src/*.cr)" change src/xmlish.cr
expect_pull_request run "a deep file under src/crystal" change src/crystal/system/unix/event_loop/io.cr
expect_pull_request run "a vendored shard under lib/" change lib/markd/src/markd.cr
expect_pull_request run "a script test the workflow runs" change scripts/test/new_test.sh
expect_pull_request run "the Makefile" change Makefile

# Pull requests that change none.
expect_pull_request skip "a std-only change outside the list (src/xml)" change src/xml/node.cr spec/std/xml/node_spec.cr
expect_pull_request skip "a docs-only change" change doc/guide.md README.md
expect_pull_request skip "an empty change" true
expect_pull_request skip "spec/compiler-cli (just outside spec/compiler/**)" change spec/compiler-cli/crystal-build_spec.cr
expect_pull_request skip "spec/supportx (just outside spec/support/**)" change spec/supportx/helper.cr
expect_pull_request skip "another workflow file" change .github/workflows/linux.yml
expect_pull_request skip "fork-ci.yml under another name" change .github/workflows/fork-ci.yml.orig
expect_pull_request skip "a file in a directory named like a pattern's prefix (src/compilers)" change src/compilers/x.cr

# A docs-only pull request whose base branch changed the compiler after the
# branch point: the diff starts at the merge base, so the base's own compiler
# change does not count.
docs_head_sha="$(pull_request late-base change doc/guide.md)"
fixture_git checkout -q -b moved-base "${base_sha}"
write_file src/compiler/crystal/program.cr
fixture_git commit -q -am "base moves on"
moved_base_sha="$(fixture_git rev-parse HEAD)"
expect_decision skip "a docs-only pull request after the base changed the compiler" \
  pull_request "${moved_base_sha}" "${docs_head_sha}"

# Events other than a pull request run every slice, without comparing commits.
expect_decision run "a push" push "" ""
expect_decision run "a workflow_dispatch" workflow_dispatch "" ""
expect_decision run "a pull_request_target" pull_request_target "" ""
expect_decision run "a schedule" schedule "" ""
expect_decision run "an empty event name" "" "" ""

# A decision that cannot be made fails instead of skipping.
expect_decision error "a pull request without a base commit" pull_request "" "${docs_head_sha}"
expect_decision error "a pull request without a head commit" pull_request "${base_sha}" ""
expect_decision error "a head commit the history lacks" pull_request "${base_sha}" 0123456789abcdef0123456789abcdef01234567
expect_decision error "an empty path list" pull_request "${base_sha}" "${docs_head_sha}" ""
expect_decision error "a pattern with a '**' inside it" pull_request "${base_sha}" "${docs_head_sha}" "src/**/x.cr"
expect_decision error "a pattern with a character the script does not read" pull_request "${base_sha}" "${docs_head_sha}" "src/[a]*.cr"

echo "${case_count} cases, ${failure_count} failed"
if [[ "${failure_count}" != 0 ]]; then
  exit 1
fi
