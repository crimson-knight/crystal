#!/usr/bin/env bash
#
# Test for scripts/check_release_macos_gate.sh, the gate release.yml passes
# before it publishes a release. Each case hands the script a Fork CI run, its
# jobs and the tag through a stub `gh`, and checks that it accepts or refuses:
#
#   accepts   a completed, successful push run of fork-ci.yml in this
#             repository on a release tag that points at the run's commit,
#             whose nine macOS jobs all succeeded (the job list of the real
#             green run 50336496184), on the smallest and larger tag numbers,
#             a -dev tag, a rerun attempt, and jobs split over two API pages
#   refuses   a failed macOS job (the job list of the real run 50417298992,
#             where `macOS arm64 (std)` failed), a macOS job that was
#             cancelled, skipped, timed out or is unfinished, one or all
#             macOS jobs missing, an extra macOS job that failed; a run that
#             is queued or in progress, or concluded failure, cancelled or
#             nothing; a pull request or workflow_dispatch run (a pull request
#             branch named like a tag included); a run from another
#             repository, one differing only in case; a run of another
#             workflow; a tag that does not exist or points at another
#             commit; head branches that are not release tags (one step
#             outside the pattern at each part); a commit SHA one character
#             short; a missing or malformed RUN_ID or REPOSITORY; an API error
#
# It also checks that the nine macOS job names in the script are the ones
# .github/workflows/fork-ci.yml defines (macos-build, the macos parts and the
# macos-compiler slices), so a renamed or added macOS job fails here first.
#
# Needs bash, jq and ruby. Run it from anywhere:
# scripts/test/check_release_macos_gate_test.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly SCRIPT_DIR REPO_ROOT
readonly GATE="${REPO_ROOT}/scripts/check_release_macos_gate.sh"
readonly FIXTURES="${SCRIPT_DIR}/fixtures/release_macos_gate"
readonly own="crimson-knight/crystal"
readonly sha="4dfa742dbdb623b89a1d8f8cd7da0c5df4be90ae"
readonly other_sha="30adc19ebf25d7a14e9e1da2be63cde37c112a7a"
readonly tag="v1.22.3-incremental-12"
readonly run_id="50600000001"

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# The stub gh serves the files of the case directory in STUB_DIR:
#   run.json   for `api repos/OWNER/NAME/actions/runs/ID`
#   jobs.json  for `api --paginate repos/.../actions/runs/ID/jobs?...` (one
#              JSON document per page, written one after another)
#   tags/NAME  the commit SHA for `api repos/.../commits/refs/tags/NAME --jq .sha`
#   fail       when present, every call fails (an API error)
cat >"${work}/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ -e "${STUB_DIR}/fail" ]] && { echo "HTTP 502" >&2; exit 1; }
[[ "$1" == api ]] || exit 2
shift
[[ "$1" == --paginate ]] && shift
case "$1" in
  repos/*/actions/runs/*/jobs\?*) cat "${STUB_DIR}/jobs.json" ;;
  repos/*/actions/runs/*) cat "${STUB_DIR}/run.json" ;;
  repos/*/commits/refs/tags/*)
    name="${1#repos/*/commits/refs/tags/}"
    if [[ -f "${STUB_DIR}/tags/${name}" ]]; then
      cat "${STUB_DIR}/tags/${name}"
    else
      echo "No commit found for SHA: refs/tags/${name} (HTTP 422)" >&2
      exit 1
    fi
    ;;
  *) exit 2 ;;
esac
STUB
chmod +x "${work}/gh"

failure_count=0
case_count=0
case_dir=""

# new_case [JOBS_FIXTURE]: a fresh case directory with a green run of
# fork-ci.yml for ${tag} at ${sha}, the tag at ${sha}, and the jobs of
# JOBS_FIXTURE (default jobs_green.json).
new_case() {
  case_count=$((case_count + 1))
  case_dir="${work}/case-${case_count}"
  mkdir -p "${case_dir}/tags"
  jq -n --arg tag "${tag}" --arg sha "${sha}" --arg repo "${own}" --argjson id "${run_id}" '{
    id: $id, path: ".github/workflows/fork-ci.yml", event: "push",
    head_repository: {full_name: $repo}, head_branch: $tag, head_sha: $sha,
    status: "completed", conclusion: "success", run_attempt: 1
  }' >"${case_dir}/run.json"
  cp "${FIXTURES}/${1:-jobs_green.json}" "${case_dir}/jobs.json"
  echo "${sha}" >"${case_dir}/tags/${tag}"
}

# set_run JQ_ASSIGNMENT: change the case's run, e.g. '.event = "pull_request"'.
set_run() {
  jq "$1" "${case_dir}/run.json" >"${case_dir}/run.tmp" && mv "${case_dir}/run.tmp" "${case_dir}/run.json"
}

# set_jobs JQ_FILTER: change the case's jobs list, e.g. 'del(.jobs[0])'.
set_jobs() {
  jq "$1" "${case_dir}/jobs.json" >"${case_dir}/jobs.tmp" && mv "${case_dir}/jobs.tmp" "${case_dir}/jobs.json"
}

# set_macos_job NAME STATUS CONCLUSION (CONCLUSION `null` for none)
set_macos_job() {
  set_jobs "(.jobs[] | select(.name == \"$1\")) |= (.status = \"$2\" | .conclusion = $3)"
}

# run_gate [REPOSITORY] [RUN_ID]: runs the gate on the case; sets output,
# errors and status.
run_gate() {
  status=0
  output="$(STUB_DIR="${case_dir}" GH="${work}/gh" REPOSITORY="${1-${own}}" RUN_ID="${2-${run_id}}" \
    "${GATE}" 2>"${case_dir}/stderr")" || status=$?
  errors="$(cat "${case_dir}/stderr")"
}

fail() {
  echo "FAIL $1"
  sed 's/^/       /' "${case_dir}/stderr"
  failure_count=$((failure_count + 1))
}

# expect_accept DESCRIPTION EXPECTED_TAG [REPOSITORY] [RUN_ID]
expect_accept() {
  local description="$1" expected_tag="$2"
  shift 2
  run_gate "$@"
  local expected
  expected="$(printf 'tag=%s\nsha=%s' "${expected_tag}" "${sha}")"
  if [[ "${status}" != 0 ]]; then
    fail "${description}: exit ${status}, expected acceptance"
  elif [[ "${output}" != "${expected}" ]]; then
    fail "${description}: printed '${output}', expected '${expected}'"
  else
    echo "ok   accepts ${description}"
  fi
}

# expect_refuse DESCRIPTION REASON_FRAGMENT [REPOSITORY] [RUN_ID]
expect_refuse() {
  local description="$1" reason="$2"
  shift 2
  run_gate "$@"
  if [[ "${status}" != 1 ]]; then
    fail "${description}: exit ${status}, expected 1 (refused)"
  elif [[ -n "${output}" ]]; then
    fail "${description}: refused but printed '${output}' for GITHUB_OUTPUT"
  elif ! grep -qF -- "refused: " <<<"${errors}" || ! grep -qF -- "${reason}" <<<"${errors}"; then
    fail "${description}: refused without '${reason}'"
  else
    echo "ok   refuses ${description}: $(grep -F 'refused: ' <<<"${errors}")"
  fi
}

# --- accepted -----------------------------------------------------------

new_case
expect_accept "the real green run 50336496184's jobs on a release tag" "${tag}"

new_case
set_run '.head_branch = "v0.0.0-incremental-0"'
echo "${sha}" >"${case_dir}/tags/v0.0.0-incremental-0"
expect_accept "the smallest release tag v0.0.0-incremental-0" "v0.0.0-incremental-0"

new_case
set_run '.head_branch = "v10.123.4567-incremental-890"'
echo "${sha}" >"${case_dir}/tags/v10.123.4567-incremental-890"
expect_accept "a release tag with several digits in every part" "v10.123.4567-incremental-890"

new_case
set_run '.head_branch = "v1.20.0-dev-incremental-3"'
echo "${sha}" >"${case_dir}/tags/v1.20.0-dev-incremental-3"
expect_accept "a -dev release tag (v1.20.0-dev-incremental-3)" "v1.20.0-dev-incremental-3"

new_case
set_run '.run_attempt = 2'
expect_accept "a second attempt (failed jobs rerun) that is green" "${tag}"

new_case
jq '{total_count, jobs: .jobs[0:17]}' "${FIXTURES}/jobs_green.json" >"${case_dir}/jobs.json"
jq '{total_count, jobs: .jobs[17:]}' "${FIXTURES}/jobs_green.json" >>"${case_dir}/jobs.json"
expect_accept "jobs split over two API pages" "${tag}"

# --- refused: macOS jobs ----------------------------------------------------

new_case jobs_macos_std_failed.json
expect_refuse "the real run 50417298992's jobs (macOS arm64 (std) failed)" "macOS arm64 (std): completed/failure"

for conclusion in cancelled skipped timed_out failure action_required neutral; do
  new_case
  set_macos_job "macOS arm64 compiler slices (compiler-3of4)" completed "\"${conclusion}\""
  expect_refuse "a macOS compiler slice that concluded ${conclusion}" "compiler-3of4): completed/${conclusion}"
done

new_case
set_macos_job "macOS arm64 (build)" in_progress null
expect_refuse "a macOS build job still in progress" "macOS arm64 (build): in_progress/none"

new_case
set_macos_job "macOS arm64 (incremental)" queued null
expect_refuse "a macOS job still queued" "macOS arm64 (incremental): queued/none"

new_case
set_jobs 'del(.jobs[] | select(.name == "macOS arm64 (release-1of2)"))'
expect_refuse "one macOS job missing" "macOS arm64 (release-1of2): missing"

new_case
set_jobs 'del(.jobs[] | select(.name | startswith("macOS arm64")))'
expect_refuse "every macOS job missing (Linux jobs only)" "has 9 macOS job(s)"

new_case
set_jobs '.jobs += [{name: "macOS arm64 (extra)", status: "completed", conclusion: "failure"}]'
expect_refuse "an extra macOS job that failed" "macOS arm64 (extra): completed/failure"

new_case
set_jobs '.jobs = []'
expect_refuse "a run with no jobs at all" "has 9 macOS job(s)"

# --- refused: the run -----------------------------------------------------

for state in queued in_progress waiting; do
  new_case
  set_run ".status = \"${state}\" | .conclusion = null"
  expect_refuse "a run that is ${state}" "is ${state}, not completed"
done

for conclusion in failure cancelled timed_out startup_failure; do
  new_case
  set_run ".conclusion = \"${conclusion}\""
  expect_refuse "a run that concluded ${conclusion}" "concluded '${conclusion}'"
done

new_case
set_run '.conclusion = null'
expect_refuse "a completed run with no conclusion" "concluded '', not success"

new_case
set_run '.event = "pull_request"'
expect_refuse "a pull request run whose branch is named like a release tag" "started by 'pull_request'"

new_case
set_run '.event = "pull_request" | .head_repository.full_name = "someone/crystal"'
expect_refuse "an outside fork's pull request named like a release tag" "started by 'pull_request'"

new_case
set_run '.event = "workflow_dispatch"'
expect_refuse "a workflow_dispatch run on a release tag" "started by 'workflow_dispatch'"

new_case
set_run '.head_repository.full_name = "someone/crystal"'
expect_refuse "a push run from another repository" "ran code from 'someone/crystal'"

new_case
set_run '.head_repository.full_name = "Crimson-Knight/crystal"'
expect_refuse "a push run from a repository differing only in case" "ran code from 'Crimson-Knight/crystal'"

new_case
set_run 'del(.head_repository)'
expect_refuse "a run with no head repository" "ran code from ''"

new_case
set_run '.path = ".github/workflows/macos.yml"'
expect_refuse "a run of another workflow" "is of '.github/workflows/macos.yml'"

new_case
set_run ".head_sha = \"${sha%?}\""
expect_refuse "a commit SHA one character short" "has no commit SHA"

# --- refused: the tag -----------------------------------------------------

new_case
rm "${case_dir}/tags/${tag}"
expect_refuse "a tag that does not exist" "tag ${tag} does not exist"

new_case
echo "${other_sha}" >"${case_dir}/tags/${tag}"
expect_refuse "a tag moved to another commit after the run" "points at ${other_sha}"

for name in \
  "incremental-compilation" \
  "v1.22.3-incremental-" \
  "v1.22.3-incremental-x" \
  "v1.22.3-incremental-1a" \
  "v1.22-incremental-1" \
  "v1.22.3.4-incremental-1" \
  "1.22.3-incremental-1" \
  "V1.22.3-incremental-1" \
  "v1.22.3-rc1-incremental-1" \
  "v1.22.3-dev-dev-incremental-1" \
  "v1.22.3-incremental-1/x" \
  "x/v1.22.3-incremental-1" \
  "v1.22.3-incremental-1 " \
  "v1.22.3-Incremental-1" \
  ""; do
  new_case
  set_run ".head_branch = \"${name}\""
  expect_refuse "head branch '${name}'" "'${name}' is not a release tag name"
done

# --- refused: inputs and the API ------------------------------------------

new_case
expect_refuse "an empty RUN_ID" "RUN_ID '' is not a run id" "${own}" ""
new_case
expect_refuse "RUN_ID 0" "RUN_ID '0' is not a run id" "${own}" "0"
new_case
expect_refuse "RUN_ID with a letter" "RUN_ID '5060a' is not a run id" "${own}" "5060a"
new_case
expect_refuse "an empty REPOSITORY" "REPOSITORY '' is not owner/name" "" "${run_id}"
new_case
expect_refuse "a REPOSITORY with no owner" "REPOSITORY 'crystal' is not owner/name" "crystal" "${run_id}"
new_case
touch "${case_dir}/fail"
expect_refuse "an API error reading the run" "could not read run ${run_id}"

# --- the job names match fork-ci.yml ----------------------------------------

case_count=$((case_count + 1))
case_dir="${work}/names"
mkdir -p "${case_dir}"
: >"${case_dir}/stderr"
script_names="$(sed -n '/^readonly -a MACOS_JOBS=(/,/^)/p' "${GATE}" | sed -n 's/^  "\(.*\)"$/\1/p' | sort)"
# shellcheck disable=SC2016 # Ruby source: its ${{ matrix.part }} is literal text.
workflow_names="$(ruby -ryaml -e '
  # Psych 4 (Ruby 3.1+) refuses anchors in the workflow unless asked;
  # Psych 3 takes no aliases keyword and allows them.
  workflow = begin
    YAML.load_file(ARGV[0], aliases: true)
  rescue ArgumentError
    YAML.load_file(ARGV[0])
  end
  %w[macos-build macos macos-compiler].each do |id|
    job = workflow.fetch("jobs").fetch(id)
    parts = job.dig("strategy", "matrix", "part")
    if parts.nil?
      puts job.fetch("name")
    elsif job.fetch("name").include?("${{ matrix.part }}")
      parts.each { |part| puts job.fetch("name").sub("${{ matrix.part }}", part) }
    else
      parts.each { |part| puts "#{job.fetch("name")} (#{part})" }
    end
  end
' "${REPO_ROOT}/.github/workflows/fork-ci.yml" | sort)" || workflow_names=""
if [[ -z "${script_names}" || "${script_names}" != "${workflow_names}" ]]; then
  echo "${script_names}" >"${case_dir}/stderr"
  fail "the gate's macOS job names differ from fork-ci.yml's: $(diff <(echo "${script_names}") <(echo "${workflow_names}") | tr '\n' ' ')"
else
  echo "ok   the gate's $(wc -l <<<"${script_names}" | tr -d ' ') macOS job names are fork-ci.yml's"
fi

echo
echo "${case_count} cases, ${failure_count} failures"
[[ "${failure_count}" == 0 ]]
