#!/usr/bin/env bash
#
# The gate release.yml passes before it publishes a release: macOS CI is a
# pre-release step, so a v*-incremental-* tag is published only after the
# tag's own Fork CI run finished green on every platform, every macOS job
# included.
#
# release.yml runs on `workflow_run` when a Fork CI run completes, with the
# run's id. This script reads that run and its jobs again from the API (it
# does not trust the event payload) and accepts it only when all of these
# hold:
#
#   - the run is of .github/workflows/fork-ci.yml in REPOSITORY, started by
#     a `push` from REPOSITORY itself (a pull request whose branch is named
#     like a tag is refused);
#   - its head branch is a release tag name:
#     v<major>.<minor>.<patch>[-dev]-incremental-<n>, all numbers in decimal
#     digits;
#   - the run is completed, and its conclusion is success;
#   - the tag exists in REPOSITORY and points at the run's commit (a tag
#     moved after the run is refused);
#   - every macOS job of the run's latest attempt succeeded, and the jobs
#     named in MACOS_JOBS below are all there: a skipped, cancelled, failed,
#     unfinished or missing macOS job refuses.
#
# On acceptance it prints two lines for the job's GITHUB_OUTPUT:
#
#   tag=<the tag name>
#   sha=<the commit the tag and the run share>
#
# and exits 0. On refusal it prints `refused: <reason>` to stderr, prints
# nothing to stdout and exits 1. A missing input or a failed API call also
# exits 1.
#
# To publish after a refusal, fix the cause and rerun Fork CI's failed jobs
# on the tag (`gh run rerun RUN --failed -R crimson-knight/crystal`): its
# completion starts release.yml again. release.yml's header lists the other
# recovery cases (a failed release job, a Fork CI run that never started).
#
# Inputs:
#   REPOSITORY  github.repository, owner/name
#   RUN_ID      github.event.workflow_run.id, the Fork CI run, decimal digits
#   GH          the GitHub CLI to call (default `gh`; the test passes a stub)
#
# The reasons go to stderr, for the job log.

set -euo pipefail

readonly fork_ci_path=".github/workflows/fork-ci.yml"
readonly tag_pattern='^v[0-9]+\.[0-9]+\.[0-9]+(-dev)?-incremental-[0-9]+$'
# The macOS jobs of fork-ci.yml, by the names GitHub gives them: macos-build,
# the four macos parts and the four macos-compiler slices.
# scripts/test/check_release_macos_gate_test.sh checks that fork-ci.yml still
# defines exactly these parts.
readonly macos_job_prefix="macOS arm64"
readonly -a MACOS_JOBS=(
  "macOS arm64 (build)"
  "macOS arm64 (std)"
  "macOS arm64 (release-0of2)"
  "macOS arm64 (release-1of2)"
  "macOS arm64 (incremental)"
  "macOS arm64 compiler slices (compiler-0of4)"
  "macOS arm64 compiler slices (compiler-1of4)"
  "macOS arm64 compiler slices (compiler-2of4)"
  "macOS arm64 compiler slices (compiler-3of4)"
)

repository="${REPOSITORY:-}"
run_id="${RUN_ID:-}"
gh_command="${GH:-gh}"

refuse() {
  echo "refused: $1" >&2
  exit 1
}

[[ "${repository}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || refuse "REPOSITORY '${repository}' is not owner/name"
[[ "${run_id}" =~ ^[1-9][0-9]*$ ]] || refuse "RUN_ID '${run_id}' is not a run id"

run_json="$("${gh_command}" api "repos/${repository}/actions/runs/${run_id}")" ||
  refuse "could not read run ${run_id} of ${repository}"

field() {
  jq -r "$1 // \"\"" <<<"${run_json}"
}

path="$(field .path)"
event="$(field .event)"
head_repository="$(field .head_repository.full_name)"
tag="$(field .head_branch)"
sha="$(field .head_sha)"
status="$(field .status)"
conclusion="$(field .conclusion)"
attempt="$(field .run_attempt)"

echo "run ${run_id} attempt ${attempt}: ${path} ${event} from ${head_repository}, ${tag} at ${sha}, ${status}/${conclusion}" >&2

[[ "${path}" == "${fork_ci_path}" ]] || refuse "run ${run_id} is of '${path}', not ${fork_ci_path}"
[[ "${event}" == "push" ]] || refuse "run ${run_id} was started by '${event}', not a push"
[[ "${head_repository}" == "${repository}" ]] || refuse "run ${run_id} ran code from '${head_repository}', not ${repository}"
[[ "${tag}" =~ ${tag_pattern} ]] || refuse "'${tag}' is not a release tag name (v<major>.<minor>.<patch>[-dev]-incremental-<n>)"
[[ "${sha}" =~ ^[0-9a-f]{40}$ ]] || refuse "run ${run_id} has no commit SHA ('${sha}')"
[[ "${status}" == "completed" ]] || refuse "run ${run_id} is ${status}, not completed"
[[ "${conclusion}" == "success" ]] || refuse "run ${run_id} concluded '${conclusion}', not success"

tag_sha="$("${gh_command}" api "repos/${repository}/commits/refs/tags/${tag}" --jq .sha 2>/dev/null)" ||
  refuse "tag ${tag} does not exist in ${repository}"
[[ "${tag_sha}" == "${sha}" ]] || refuse "tag ${tag} points at ${tag_sha}, not at the run's commit ${sha}"

# The latest attempt of each job: a rerun of failed jobs replaces their
# earlier results. One "name<TAB>conclusion" line per macOS job.
jobs_json="$("${gh_command}" api --paginate "repos/${repository}/actions/runs/${run_id}/jobs?filter=latest&per_page=100")" ||
  refuse "could not read the jobs of run ${run_id}"
macos_jobs="$(jq -r -s --arg prefix "${macos_job_prefix}" \
  '[.[].jobs[]] | .[] | select(.name | startswith($prefix)) | [.name, (.status + "/" + (.conclusion // "none"))] | @tsv' \
  <<<"${jobs_json}")"

problems=()
for name in "${MACOS_JOBS[@]}"; do
  if ! grep -qxF -- "${name}" <<<"$(cut -f1 <<<"${macos_jobs}")"; then
    problems+=("${name}: missing")
  fi
done
while IFS=$'\t' read -r name result; do
  [[ -z "${name}" ]] && continue
  echo "  ${name}: ${result}" >&2
  [[ "${result}" == "completed/success" ]] || problems+=("${name}: ${result}")
done <<<"${macos_jobs}"

if ((${#problems[@]} > 0)); then
  for problem in "${problems[@]}"; do
    echo "  not green: ${problem}" >&2
  done
  refuse "run ${run_id} has ${#problems[@]} macOS job(s) that did not succeed"
fi

echo "accepted: ${tag} at ${sha}, Fork CI run ${run_id} attempt ${attempt} green with all ${#MACOS_JOBS[@]} macOS jobs" >&2
echo "tag=${tag}"
echo "sha=${sha}"
