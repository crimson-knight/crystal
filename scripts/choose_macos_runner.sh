#!/usr/bin/env bash
#
# Chooses where fork-ci.yml's macOS jobs run, and prints the choice as the
# JSON value of the job's `runs-on`:
#
#   our Mac Studio runner   ["self-hosted","macOS","ARM64","crimson-studio-macos"]
#     for code from crimson-knight/crystal itself: a push or a
#     workflow_dispatch on crimson-knight/crystal, or a pull request whose
#     head repository is crimson-knight/crystal
#   GitHub's runner         "macos-26"
#     for everything else, a pull request from an outside fork included, and
#     for every event while the repository variable FORK_CI_MACOS_RUNNER is
#     set to anything other than `studio` (the switch that sends all macOS
#     jobs back to GitHub's runners without a change to this file; `hosted`
#     is the value to use; its case and leading or trailing spaces do not matter)
#
# When the Studio is down, macOS jobs that already chose it stay queued until
# a Studio slot takes them (GitHub drops a job queued for 24 hours). To move
# them: set the repository variable FORK_CI_MACOS_RUNNER to `hosted`, then
# rerun the run's failed and cancelled jobs, macos-runner included, so the
# choice is made again.
#
# The Studio runner's job-started hook (in the runner's own folder, out of a
# job's reach; kept in the private remote_sync_vault folder at
# scripts/ci_runner/studio_crystal_runner/studio/bin/job-started.sh, installed
# on the Studio with sha256
# f1773c6386380f5661ed5bb77ac5936f3d0366a7272e6f54bd5ac6f5f71a889a as of
# 2026-12-10) makes the same check as the job's first step. The runner runs
# that hook with the condition always(), so its exit status alone would only
# mark the job failed while later always() steps still ran; on a refusal the
# hook therefore kills the job's Runner.Worker (SIGKILL), and no later step
# starts. A pull request that edits this script or the workflow still cannot
# run code there.
#
# Inputs, from the workflow's github and vars contexts:
#   REPOSITORY       github.repository
#   EVENT_NAME       github.event_name
#   HEAD_REPOSITORY  github.event.pull_request.head.repo.full_name (empty
#                    outside pull requests, and for a deleted head repository)
#   RUNNER_SETTING   vars.FORK_CI_MACOS_RUNNER (empty when unset; empty or
#                    `studio` keeps the choice below, any other value sends
#                    the jobs to GitHub's runner)
#
# The reason for the choice goes to stderr, for the job log.

set -euo pipefail

readonly own_repository="crimson-knight/crystal"
readonly studio_runner='["self-hosted","macOS","ARM64","crimson-studio-macos"]'
readonly hosted_runner='"macos-26"'

repository="${REPOSITORY:-}"
event_name="${EVENT_NAME:-}"
head_repository="${HEAD_REPOSITORY:-}"
# Lowercased, with leading and trailing whitespace removed, so `Hosted` or
# `hosted ` work; whitespace inside the value stays, so `ho sted` is unknown.
runner_setting="$(printf '%s' "${RUNNER_SETTING:-}" | tr '[:upper:]' '[:lower:]')"
runner_setting="${runner_setting#"${runner_setting%%[![:space:]]*}"}"
runner_setting="${runner_setting%"${runner_setting##*[![:space:]]}"}"

choose() {
  local runner="$1" reason="$2"
  echo "macOS runner: ${runner} (${reason})" >&2
  echo "${runner}"
  exit 0
}

case "${runner_setting}" in
  "" | studio) ;;
  hosted)
    choose "${hosted_runner}" "FORK_CI_MACOS_RUNNER is hosted"
    ;;
  *)
    echo "::warning::FORK_CI_MACOS_RUNNER is '${RUNNER_SETTING}', neither studio nor hosted; using GitHub's runner" >&2
    choose "${hosted_runner}" "FORK_CI_MACOS_RUNNER is an unknown value"
    ;;
esac
if [[ "${repository}" != "${own_repository}" ]]; then
  choose "${hosted_runner}" "repository '${repository}' is not ${own_repository}"
fi
case "${event_name}" in
  push | workflow_dispatch)
    choose "${studio_runner}" "${event_name} on ${own_repository}"
    ;;
  pull_request)
    if [[ "${head_repository}" == "${own_repository}" ]]; then
      choose "${studio_runner}" "pull request from a branch of ${own_repository}"
    fi
    choose "${hosted_runner}" "pull request from '${head_repository}', not ${own_repository}"
    ;;
  *)
    choose "${hosted_runner}" "event '${event_name}' runs on GitHub's runner"
    ;;
esac
