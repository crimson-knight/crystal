#!/usr/bin/env bash
#
# Chooses where fork-ci.yml's Linux jobs of one architecture run, and prints
# the choice as the JSON value of the job's `runs-on`:
#
#   our Mac Studio runner   ["self-hosted","Linux","ARM64","crimson-studio-linux"]
#                           (x86_64: ["self-hosted","Linux","X64","crimson-studio-linux"])
#     for code from crimson-knight/crystal itself (a push or a
#     workflow_dispatch on crimson-knight/crystal, or a pull request whose
#     head repository is crimson-knight/crystal):
#       aarch64  always, unless FORK_CI_LINUX_RUNNER is `hosted`
#       x86_64   only while FORK_CI_LINUX_RUNNER is `studio`; the Studio runs
#                x86_64 under Rosetta and has room for few slots, so x86_64
#                stays on GitHub's x86_64 hardware by default
#     Each job runs in a new Linux VM (Apple's container tool) made from the
#     workflow's build image, by the same digest.
#   GitHub's runner         "ubuntu-24.04-arm" (aarch64) or "ubuntu-24.04" (x86_64)
#     for everything else, a pull request from an outside fork included, and
#     for every event while FORK_CI_LINUX_RUNNER is `hosted` (the switch that
#     sends all Linux jobs back to GitHub's runners without a change to this
#     file)
#
# The Studio runner's job-started hook (in the runner image, out of a job's
# reach) makes the same check as the job's first step. The runner runs that
# hook with the condition always(), so its exit status alone would only mark
# the job failed while later always() steps still ran; on a refusal the hook
# therefore kills the job's Runner.Worker (SIGKILL), and no later step starts.
# A pull request that edits this script or the workflow still cannot run code
# there.
#
# Argument: ARCH, aarch64 or x86_64 (anything else exits 2).
# Inputs, from the workflow's github and vars contexts:
#   REPOSITORY       github.repository
#   EVENT_NAME       github.event_name
#   HEAD_REPOSITORY  github.event.pull_request.head.repo.full_name (empty
#                    outside pull requests, and for a deleted head repository)
#   RUNNER_SETTING   vars.FORK_CI_LINUX_RUNNER (empty when unset)
#
# The reason for the choice goes to stderr, for the job log.

set -euo pipefail

readonly own_repository="crimson-knight/crystal"

case "${1:-}" in
  aarch64)
    readonly studio_runner='["self-hosted","Linux","ARM64","crimson-studio-linux"]'
    readonly hosted_runner='"ubuntu-24.04-arm"'
    ;;
  x86_64)
    readonly studio_runner='["self-hosted","Linux","X64","crimson-studio-linux"]'
    readonly hosted_runner='"ubuntu-24.04"'
    ;;
  *)
    echo "choose_linux_runner.sh: ARCH is aarch64 or x86_64, not '${1:-}'" >&2
    exit 2
    ;;
esac
readonly arch="$1"

repository="${REPOSITORY:-}"
event_name="${EVENT_NAME:-}"
head_repository="${HEAD_REPOSITORY:-}"
runner_setting="${RUNNER_SETTING:-}"

choose() {
  local runner="$1" reason="$2"
  echo "Linux ${arch} runner: ${runner} (${reason})" >&2
  echo "${runner}"
  exit 0
}

if [[ "${runner_setting}" == "hosted" ]]; then
  choose "${hosted_runner}" "FORK_CI_LINUX_RUNNER is hosted"
fi
if [[ "${arch}" == "x86_64" && "${runner_setting}" != "studio" ]]; then
  choose "${hosted_runner}" "x86_64 runs on GitHub's runner unless FORK_CI_LINUX_RUNNER is studio"
fi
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
