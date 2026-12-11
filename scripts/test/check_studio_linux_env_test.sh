#!/usr/bin/env bash
#
# Boundary tests for scripts/check_studio_linux_env.sh.
#
# Exercises each check independently:
#   1. Build-image check:
#      - accepted at the edge (exact image and digest match)
#      - refused one step outside (digest off by one character, wrong case,
#        trailing space, extra character, one character shorter, tag without
#        digest, different tag with same digest)
#      - refused when the expected build image or FORK_CI_IN_BUILD_IMAGE is
#        missing/empty
#   2. Physical workspace check:
#      - accepted at the edge (exact physical directory match, and a symlink
#        whose physical path resolves to the expected workspace)
#      - refused one step outside (sibling directory one character longer,
#        sibling directory one character shorter, subdirectory one level
#        deeper, symlink to a sibling directory, nonexistent directory)
#      - refused when the expected workspace path or GITHUB_WORKSPACE is
#        missing/empty
#
# Every refusal asserts both exit status 1 and the specific `::error::`
# diagnostic.
#
# Run it from anywhere: scripts/test/check_studio_linux_env_test.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly SCRIPT_DIR REPO_ROOT
readonly CHECK="${REPO_ROOT}/scripts/check_studio_linux_env.sh"

readonly image="crystallang/crystal:1.20.0-build@sha256:8e53b027cd2e9d18051500399ad12ca80d99e5c4230de6a3b32cb9fe944afe61"

tmp_root="$(mktemp -d)"
trap 'rm -rf "${tmp_root}"' EXIT

phys_root="$(cd "${tmp_root}" && pwd -P)"
mkdir -p "${phys_root}/mnt" "${phys_root}/mnt/sub" "${phys_root}/mnt2" "${phys_root}/mn" "${phys_root}/other"
ln -s "${phys_root}/mnt" "${phys_root}/work-link"
ln -s "${phys_root}/mnt2" "${phys_root}/bad-link"

readonly expected_ws="${phys_root}/mnt"

failure_count=0
case_count=0

# expect_accepted DESCRIPTION ACTUAL_IMAGE WORKSPACE EXPECTED_IMAGE EXPECTED_WORKSPACE
expect_accepted() {
  local description="$1" actual_image="$2" workspace="$3" exp_image="$4" exp_ws="$5"
  local output status=0
  case_count=$((case_count + 1))
  output="$(FORK_CI_IN_BUILD_IMAGE="${actual_image}" GITHUB_WORKSPACE="${workspace}" "${CHECK}" "${exp_image}" "${exp_ws}" 2>&1)" || status=$?
  if [[ "${status}" != 0 ]]; then
    echo "FAIL ${description}: exit ${status}, output: ${output}"
    failure_count=$((failure_count + 1))
  elif [[ -n "${output}" ]]; then
    echo "FAIL ${description}: unexpected output: ${output}"
    failure_count=$((failure_count + 1))
  else
    echo "ok   ${description}: exit 0"
  fi
}

# expect_refused DESCRIPTION EXPECTED_DIAGNOSTIC ACTUAL_IMAGE WORKSPACE EXPECTED_IMAGE EXPECTED_WORKSPACE
expect_refused() {
  local description="$1" expected_diag="$2" actual_image="$3" workspace="$4" exp_image="$5" exp_ws="$6"
  local output status=0
  case_count=$((case_count + 1))
  output="$(FORK_CI_IN_BUILD_IMAGE="${actual_image}" GITHUB_WORKSPACE="${workspace}" "${CHECK}" "${exp_image}" "${exp_ws}" 2>&1)" || status=$?
  if [[ "${status}" != 1 ]]; then
    echo "FAIL ${description}: exit ${status}, expected 1 (output: ${output})"
    failure_count=$((failure_count + 1))
  elif [[ "${output}" != "${expected_diag}" ]]; then
    echo "FAIL ${description}: diagnostic '${output}', expected '${expected_diag}'"
    failure_count=$((failure_count + 1))
  else
    echo "ok   ${description}: exit 1 (${output})"
  fi
}

# --- Build-image check ---

# Accepted at the edge: exact image and digest match.
expect_accepted \
  "build-image: exact match with physical workspace" \
  "${image}" "${expected_ws}" "${image}" "${expected_ws}"

# Refused one step outside: digest/tag/length/case variations (with valid workspace).
wrong_last_hex="${image%1}2"
expect_refused \
  "build-image: digest differs in last hex character" \
  "::error::this runner's VM is made from ${wrong_last_hex}, and this workflow wants ${image}" \
  "${wrong_last_hex}" "${expected_ws}" "${image}" "${expected_ws}"

upper_digest="crystallang/crystal:1.20.0-build@sha256:8E53B027CD2E9D18051500399AD12CA80D99E5C4230DE6A3B32CB9FE944AFE61"
expect_refused \
  "build-image: digest differs in case" \
  "::error::this runner's VM is made from ${upper_digest}, and this workflow wants ${image}" \
  "${upper_digest}" "${expected_ws}" "${image}" "${expected_ws}"

expect_refused \
  "build-image: trailing space" \
  "::error::this runner's VM is made from ${image} , and this workflow wants ${image}" \
  "${image} " "${expected_ws}" "${image}" "${expected_ws}"

expect_refused \
  "build-image: one character longer" \
  "::error::this runner's VM is made from ${image}x, and this workflow wants ${image}" \
  "${image}x" "${expected_ws}" "${image}" "${expected_ws}"

expect_refused \
  "build-image: one character shorter" \
  "::error::this runner's VM is made from ${image%?}, and this workflow wants ${image}" \
  "${image%?}" "${expected_ws}" "${image}" "${expected_ws}"

tag_only="crystallang/crystal:1.20.0-build"
expect_refused \
  "build-image: tag without digest" \
  "::error::this runner's VM is made from ${tag_only}, and this workflow wants ${image}" \
  "${tag_only}" "${expected_ws}" "${image}" "${expected_ws}"

wrong_tag="crystallang/crystal:1.20.1-build@sha256:8e53b027cd2e9d18051500399ad12ca80d99e5c4230de6a3b32cb9fe944afe61"
expect_refused \
  "build-image: different tag with same digest" \
  "::error::this runner's VM is made from ${wrong_tag}, and this workflow wants ${image}" \
  "${wrong_tag}" "${expected_ws}" "${image}" "${expected_ws}"

# Refused when expected or actual build image is missing.
expect_refused \
  "build-image: expected BUILD_IMAGE is empty" \
  "::error::expected build image is not set" \
  "${image}" "${expected_ws}" "" "${expected_ws}"

expect_refused \
  "build-image: both expected and actual build image are empty" \
  "::error::expected build image is not set" \
  "" "${expected_ws}" "" "${expected_ws}"

expect_refused \
  "build-image: FORK_CI_IN_BUILD_IMAGE is empty" \
  "::error::FORK_CI_IN_BUILD_IMAGE is not set" \
  "" "${expected_ws}" "${image}" "${expected_ws}"

# --- Workspace physical path check ---

# Accepted at the edge: symlink whose physical path resolves to expected workspace.
expect_accepted \
  "workspace: symlink resolving to expected physical path" \
  "${image}" "${phys_root}/work-link" "${image}" "${expected_ws}"

# Refused one step outside: sibling/child/symlink/missing workspace (with valid image).
expect_refused \
  "workspace: sibling directory one character longer" \
  "::error::the checkout (${phys_root}/mnt2) is not ${expected_ws} on this runner" \
  "${image}" "${phys_root}/mnt2" "${image}" "${expected_ws}"

expect_refused \
  "workspace: sibling directory one character shorter" \
  "::error::the checkout (${phys_root}/mn) is not ${expected_ws} on this runner" \
  "${image}" "${phys_root}/mn" "${image}" "${expected_ws}"

expect_refused \
  "workspace: subdirectory one level deeper" \
  "::error::the checkout (${phys_root}/mnt/sub) is not ${expected_ws} on this runner" \
  "${image}" "${phys_root}/mnt/sub" "${image}" "${expected_ws}"

expect_refused \
  "workspace: symlink resolving to sibling directory" \
  "::error::the checkout (${phys_root}/bad-link) is not ${expected_ws} on this runner" \
  "${image}" "${phys_root}/bad-link" "${image}" "${expected_ws}"

expect_refused \
  "workspace: unrelated directory" \
  "::error::the checkout (${phys_root}/other) is not ${expected_ws} on this runner" \
  "${image}" "${phys_root}/other" "${image}" "${expected_ws}"

expect_refused \
  "workspace: nonexistent checkout directory" \
  "::error::the checkout (${phys_root}/missing) is not a readable directory on this runner" \
  "${image}" "${phys_root}/missing" "${image}" "${expected_ws}"

# Refused when expected workspace or GITHUB_WORKSPACE is missing.
expect_refused \
  "workspace: expected workspace path is empty" \
  "::error::expected workspace path is not set" \
  "${image}" "${expected_ws}" "${image}" ""

expect_refused \
  "workspace: GITHUB_WORKSPACE is empty" \
  "::error::GITHUB_WORKSPACE is not set" \
  "${image}" "" "${image}" "${expected_ws}"

# Omitted positional arguments and unset environment variables.
expect_refused_cmd() {
  local description="$1" expected_diag="$2"
  shift 2
  local output status=0
  case_count=$((case_count + 1))
  output="$("$@" 2>&1)" || status=$?
  if [[ "${status}" != 1 ]]; then
    echo "FAIL ${description}: exit ${status}, expected 1 (output: ${output})"
    failure_count=$((failure_count + 1))
  elif [[ "${output}" != "${expected_diag}" ]]; then
    echo "FAIL ${description}: diagnostic '${output}', expected '${expected_diag}'"
    failure_count=$((failure_count + 1))
  else
    echo "ok   ${description}: exit 1 (${output})"
  fi
}

expect_refused_cmd \
  "build-image: expected BUILD_IMAGE argument omitted" \
  "::error::expected build image is not set" \
  env FORK_CI_IN_BUILD_IMAGE="${image}" GITHUB_WORKSPACE="${expected_ws}" "${CHECK}"

expect_refused_cmd \
  "build-image: FORK_CI_IN_BUILD_IMAGE unset" \
  "::error::FORK_CI_IN_BUILD_IMAGE is not set" \
  env -u FORK_CI_IN_BUILD_IMAGE GITHUB_WORKSPACE="${expected_ws}" "${CHECK}" "${image}" "${expected_ws}"

expect_refused_cmd \
  "workspace: expected workspace argument omitted" \
  "::error::expected workspace path is not set" \
  env FORK_CI_IN_BUILD_IMAGE="${image}" GITHUB_WORKSPACE="${expected_ws}" "${CHECK}" "${image}"

expect_refused_cmd \
  "workspace: GITHUB_WORKSPACE unset" \
  "::error::GITHUB_WORKSPACE is not set" \
  env -u GITHUB_WORKSPACE FORK_CI_IN_BUILD_IMAGE="${image}" "${CHECK}" "${image}" "${expected_ws}"

echo "${case_count} cases, ${failure_count} failed"
if [[ "${failure_count}" != 0 ]]; then
  exit 1
fi
