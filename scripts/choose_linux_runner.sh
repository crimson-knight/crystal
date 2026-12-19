#!/usr/bin/env bash
#
# Chooses where fork-ci.yml's Linux jobs of one architecture run, and prints
# the choice as the JSON value of the job's `runs-on`:
#
#   aarch64, our Mac Studio   ["self-hosted","Linux","ARM64","crimson-studio-linux"]
#     for code from crimson-knight/crystal itself: a push or a
#     workflow_dispatch on crimson-knight/crystal, or a pull request whose
#     head repository is crimson-knight/crystal
#   aarch64, GitHub's runner  "ubuntu-24.04-arm"
#     for everything else, a pull request from an outside fork included, and
#     for every event while the repository variable FORK_CI_LINUX_RUNNER is
#     set to anything other than `studio` (`hosted` is the value to use; its
#     case and leading or trailing spaces do not matter)
#   x86_64                    "ubuntu-24.04", always: the Studio has no x86_64
#     processor, and three Linux slots cannot also carry the x86_64 jobs
#
# The Studio's Linux runner gives each job a new Lima VM (Ubuntu 24.04 arm64
# with Docker, the build image already pulled by digest), deleted after the
# job. Its job-started hook (root-owned inside the VM image; kept in the
# private remote_sync_vault folder at
# scripts/ci_runner/studio_crystal_runner/linux-v2/guest/job-started.sh,
# installed with sha256
# 41c72640474903ef0ea51c46e1451aef06d472318b4b264f55a5ed5fe752a8f6 as of
# 2026-12-19) lets a job go on only for a push or workflow_dispatch on
# crimson-knight/crystal or a pull request whose head repository is
# crimson-knight/crystal. On a refusal it kills the job's Runner.Worker
# (SIGKILL), so no later step starts; without a Worker it kills the
# Runner.Listener, and without either it removes the runner's credentials and
# work folder. A pull request that edits this script or the workflow still
# cannot run code there.
#
# When the Studio is down: the laptop's fleet-hygiene check
# studio-linux-runners sets FORK_CI_LINUX_RUNNER to `hosted` once no Studio
# Linux runner has been online for 10 minutes, and back to `studio` when all
# three are online, so runs started after that go to GitHub's runners. When
# it sets `hosted`, it also cancels each Fork CI run that has a job waiting
# for the label crimson-studio-linux and reruns it whole, so linux-runner
# chooses again. By hand: set the variable, then cancel and rerun the run.
#
# Inputs, from the workflow's matrix, github and vars contexts:
#   ARCH             x86_64 or aarch64
#   REPOSITORY       github.repository
#   EVENT_NAME       github.event_name
#   HEAD_REPOSITORY  github.event.pull_request.head.repo.full_name (empty
#                    outside pull requests, and for a deleted head repository)
#   RUNNER_SETTING   vars.FORK_CI_LINUX_RUNNER (empty when unset; empty or
#                    `studio` keeps the choice below, any other value sends
#                    the aarch64 jobs to GitHub's runner)
#
# The reason for the choice goes to stderr, for the job log.

set -euo pipefail

readonly own_repository="crimson-knight/crystal"
readonly studio_runner='["self-hosted","Linux","ARM64","crimson-studio-linux"]'
readonly hosted_aarch64_runner='"ubuntu-24.04-arm"'
readonly hosted_x86_64_runner='"ubuntu-24.04"'

arch="${ARCH:-}"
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
  echo "Linux ${arch} runner: ${runner} (${reason})" >&2
  echo "${runner}"
  exit 0
}

case "${arch}" in
  x86_64) choose "${hosted_x86_64_runner}" "x86_64 always runs on GitHub's runner" ;;
  aarch64) ;;
  *)
    echo "::error::ARCH is '${arch}', neither x86_64 nor aarch64" >&2
    exit 64
    ;;
esac
case "${runner_setting}" in
  "" | studio) ;;
  hosted)
    choose "${hosted_aarch64_runner}" "FORK_CI_LINUX_RUNNER is hosted"
    ;;
  *)
    echo "::warning::FORK_CI_LINUX_RUNNER is '${RUNNER_SETTING}', neither studio nor hosted; using GitHub's runner" >&2
    choose "${hosted_aarch64_runner}" "FORK_CI_LINUX_RUNNER is an unknown value"
    ;;
esac
if [[ "${repository}" != "${own_repository}" ]]; then
  choose "${hosted_aarch64_runner}" "repository '${repository}' is not ${own_repository}"
fi
case "${event_name}" in
  push | workflow_dispatch)
    choose "${studio_runner}" "${event_name} on ${own_repository}"
    ;;
  pull_request)
    if [[ "${head_repository}" == "${own_repository}" ]]; then
      choose "${studio_runner}" "pull request from a branch of ${own_repository}"
    fi
    choose "${hosted_aarch64_runner}" "pull request from '${head_repository}', not ${own_repository}"
    ;;
  *)
    choose "${hosted_aarch64_runner}" "event '${event_name}' runs on GitHub's runner"
    ;;
esac
