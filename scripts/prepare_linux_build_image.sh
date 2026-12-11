#!/usr/bin/env bash
#
# Prepares `$RUNNER_TEMP/in-image` for fork-ci.yml's Linux jobs.
#
# Selects the execution mode from RUNNER_ENVIRONMENT (GitHub Actions'
# `runner.environment` context), NOT from FORK_CI_IN_BUILD_IMAGE:
#
#   self-hosted    Our Mac Studio runner: always validates the VM image and
#                  physical checkout path via scripts/check_studio_linux_env.sh
#                  (refusing an unset or empty FORK_CI_IN_BUILD_IMAGE without
#                  ever invoking Docker), then writes the direct `/mnt` wrapper.
#   github-hosted  GitHub's runner: pulls the build image with Docker and writes
#                  the `docker run` wrapper.
#   anything else  Refused (exit 1) without invoking Docker.
#
# Arguments:
#   $1  EXPECTED_BUILD_IMAGE  The workflow's BUILD_IMAGE (required, non-empty).
#   $2  EXPECTED_WORKSPACE    The expected physical checkout path on self-hosted
#                             runners (`/mnt` in fork-ci.yml).
#
# Environment:
#   RUNNER_ENVIRONMENT        `self-hosted` or `github-hosted` (required).
#   RUNNER_TEMP               Directory where `in-image` is written (required).
#   FORK_CI_IN_BUILD_IMAGE    Required on `self-hosted` (checked by validator).
#   GITHUB_WORKSPACE          Required on `self-hosted` (checked by validator).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR

expected_image="${1:-}"
expected_workspace="${2:-}"
runner_environment="${RUNNER_ENVIRONMENT:-}"
runner_temp="${RUNNER_TEMP:-}"

if [[ -z "${runner_temp}" ]]; then
  echo "::error::RUNNER_TEMP is not set"
  exit 1
fi

case "${runner_environment}" in
  self-hosted)
    # Our Mac Studio runner: the whole job runs in a Linux VM made from
    # the build image (FORK_CI_IN_BUILD_IMAGE names it). The checkout
    # is /mnt itself (the runner's work folder links to it), as in
    # the docker command below, so each command runs here directly
    # with a clean environment carrying the same named variables Docker
    # forwards (plus the image's PATH) and every path matches.
    "${SCRIPT_DIR}/check_studio_linux_env.sh" "${expected_image}" "${expected_workspace}"
    escaped_workspace="'${expected_workspace//\'/\'\\\'\'}'"
    cat > "${runner_temp}/in-image" <<EOF
#!/bin/sh
cd ${escaped_workspace} || exit 1
if [ "\${SPEC_SPLIT_DOTS+set}" = set ]; then
  exec env -i \\
    PATH="\$PATH" \\
    HOME=/mnt/.ci/home \\
    CRYSTAL_CACHE_DIR=/mnt/.ci/cache \\
    CRYSTAL_PATH=lib:/mnt/src \\
    SPEC_SPLIT_DOTS="\$SPEC_SPLIT_DOTS" \\
    TZ=America/New_York \\
    /bin/sh -c "\$1"
else
  exec env -i \\
    PATH="\$PATH" \\
    HOME=/mnt/.ci/home \\
    CRYSTAL_CACHE_DIR=/mnt/.ci/cache \\
    CRYSTAL_PATH=lib:/mnt/src \\
    TZ=America/New_York \\
    /bin/sh -c "\$1"
fi
EOF
    ;;
  github-hosted)
    if [[ -z "${expected_image}" ]]; then
      echo "::error::expected build image is not set"
      exit 1
    fi
    docker pull "${expected_image}"
    cat > "${runner_temp}/in-image" <<'EOF'
#!/bin/sh
# Runs one shell command in the build image, in the checkout, with the
# standard library on CRYSTAL_PATH as bin/crystal gives it. An init
# process reaps the processes the build server leaves behind, as on a
# host. Seccomp is off because the default profile blocks io_uring.
exec docker run --rm --init -t -u "$(id -u):$(id -g)" \
  -v "$GITHUB_WORKSPACE":/mnt -w /mnt \
  -v /etc/passwd:/etc/passwd:ro -v /etc/group:/etc/group:ro \
  -e HOME=/mnt/.ci/home -e CRYSTAL_CACHE_DIR=/mnt/.ci/cache \
  -e CRYSTAL_PATH=lib:/mnt/src \
  -e SPEC_SPLIT_DOTS -e TZ=America/New_York \
  --security-opt seccomp=unconfined \
  "$BUILD_IMAGE" /bin/sh -c "$1"
EOF
    ;;
  *)
    echo "::error::RUNNER_ENVIRONMENT must be self-hosted or github-hosted, not '${runner_environment}'"
    exit 1
    ;;
esac

chmod +x "${runner_temp}/in-image"
