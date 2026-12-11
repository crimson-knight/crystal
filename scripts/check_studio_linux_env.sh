#!/usr/bin/env bash
#
# Verifies the execution environment of a Linux job running directly inside
# our Mac Studio runner's Linux VM (where FORK_CI_IN_BUILD_IMAGE is set):
#
#   1. FORK_CI_IN_BUILD_IMAGE matches the workflow's expected BUILD_IMAGE
#      exactly (tag and digest).
#   2. GITHUB_WORKSPACE resolves physically (`pwd -P`) to the expected
#      checkout mount point (`/mnt` on the Studio runner).
#
# Arguments:
#   $1  EXPECTED_BUILD_IMAGE  The workflow's BUILD_IMAGE (required, non-empty).
#   $2  EXPECTED_WORKSPACE    The expected physical checkout path (required,
#                             non-empty; `/mnt` in fork-ci.yml).
#
# Environment:
#   FORK_CI_IN_BUILD_IMAGE    Build image identifier baked into the VM.
#   GITHUB_WORKSPACE          Checkout directory path (may be a symlink to
#                             EXPECTED_WORKSPACE).
#
# Exits 0 when both checks pass, and 1 with a GitHub Actions `::error::`
# diagnostic on any missing input or mismatch.

set -euo pipefail

expected_image="${1:-}"
expected_workspace="${2:-}"
actual_image="${FORK_CI_IN_BUILD_IMAGE:-}"
workspace="${GITHUB_WORKSPACE:-}"

if [[ -z "${expected_image}" ]]; then
  echo "::error::expected build image is not set"
  exit 1
fi

if [[ -z "${actual_image}" ]]; then
  echo "::error::FORK_CI_IN_BUILD_IMAGE is not set"
  exit 1
fi

if [[ "${actual_image}" != "${expected_image}" ]]; then
  echo "::error::this runner's VM is made from ${actual_image}, and this workflow wants ${expected_image}"
  exit 1
fi

if [[ -z "${expected_workspace}" ]]; then
  echo "::error::expected workspace path is not set"
  exit 1
fi

if [[ -z "${workspace}" ]]; then
  echo "::error::GITHUB_WORKSPACE is not set"
  exit 1
fi

if ! physical_workspace="$(cd "${workspace}" 2>/dev/null && pwd -P)"; then
  echo "::error::the checkout (${workspace}) is not a readable directory on this runner"
  exit 1
fi

if [[ "${physical_workspace}" != "${expected_workspace}" ]]; then
  echo "::error::the checkout (${workspace}) is not ${expected_workspace} on this runner"
  exit 1
fi
