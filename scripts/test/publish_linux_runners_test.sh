#!/usr/bin/env bash
#
# Boundary tests for scripts/publish_linux_runners.sh.
#
# Verifies that:
#   - when both aarch64 and x86_64 selection succeed, both outputs are written
#     to $GITHUB_OUTPUT
#   - when aarch64 selection fails (non-zero exit) while x86_64 succeeds, the
#     publisher fails and writes nothing to $GITHUB_OUTPUT
#   - when aarch64 selection returns an empty string (exit 0) while x86_64
#     succeeds, the publisher fails with an explicit diagnostic and writes
#     nothing to $GITHUB_OUTPUT
#   - when x86_64 selection fails or returns empty while aarch64 succeeds, the
#     publisher fails and writes nothing to $GITHUB_OUTPUT
#   - when GITHUB_OUTPUT is empty or unset, the publisher fails
#
# Run it from anywhere: scripts/test/publish_linux_runners_test.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
readonly SCRIPT_DIR REPO_ROOT
readonly PUBLISH="${REPO_ROOT}/scripts/publish_linux_runners.sh"

tmp_root="$(mktemp -d)"
trap 'rm -rf "${tmp_root}"' EXIT

failure_count=0
case_count=0

# Case 1: real chooser succeeds for both architectures on an own-repo push.
case_count=$((case_count + 1))
out_file="${tmp_root}/ok.out"
: > "${out_file}"
status=0
REPOSITORY="crimson-knight/crystal" EVENT_NAME="push" HEAD_REPOSITORY="" RUNNER_SETTING="" \
  GITHUB_OUTPUT="${out_file}" "${PUBLISH}" >/dev/null 2>&1 || status=$?
expected_ok=$'aarch64=["self-hosted","Linux","ARM64","crimson-studio-linux"]\nx86_64="ubuntu-24.04"'
actual_ok="$(cat "${out_file}")"
if [[ "${status}" != 0 ]]; then
  echo "FAIL normal publish: exit ${status}, expected 0"
  failure_count=$((failure_count + 1))
elif [[ "${actual_ok}" != "${expected_ok}" ]]; then
  echo "FAIL normal publish: output '${actual_ok}', expected '${expected_ok}'"
  failure_count=$((failure_count + 1))
else
  echo "ok   normal publish: writes both aarch64 and x86_64 outputs"
fi

make_stub() {
  local path="$1" body="$2"
  printf '#!/usr/bin/env bash\n%s\n' "${body}" > "${path}"
  chmod +x "${path}"
}

# expect_publish_failed DESCRIPTION EXPECTED_DIAG_SUBSTRING STUB_BODY
expect_publish_failed() {
  local description="$1" expected_diag="$2" stub_body="$3"
  local stub="${tmp_root}/stub.sh"
  local out="${tmp_root}/fail.out"
  local output status=0
  case_count=$((case_count + 1))
  make_stub "${stub}" "${stub_body}"
  : > "${out}"
  output="$(CHOOSE_LINUX_RUNNER="${stub}" GITHUB_OUTPUT="${out}" "${PUBLISH}" 2>&1)" || status=$?
  if [[ "${status}" == 0 ]]; then
    echo "FAIL ${description}: exited 0, expected non-zero"
    failure_count=$((failure_count + 1))
  elif [[ -n "${expected_diag}" && "${output}" != *"${expected_diag}"* ]]; then
    echo "FAIL ${description}: diagnostic '${output}' missing '${expected_diag}'"
    failure_count=$((failure_count + 1))
  elif [[ -s "${out}" ]]; then
    echo "FAIL ${description}: GITHUB_OUTPUT was written despite failure ($(cat "${out}"))"
    failure_count=$((failure_count + 1))
  else
    echo "ok   ${description}: exit ${status}, GITHUB_OUTPUT untouched"
  fi
}

# shellcheck disable=SC2016
expect_publish_failed \
  "aarch64 chooser exits 1 while x86_64 succeeds" \
  "" \
  'if [[ "$1" == "aarch64" ]]; then echo "boom" >&2; exit 1; fi; echo "\"ubuntu-24.04\""'

# shellcheck disable=SC2016
expect_publish_failed \
  "aarch64 chooser prints empty output (exit 0) while x86_64 succeeds" \
  "::error::choose_linux_runner.sh returned an empty runner for aarch64" \
  'if [[ "$1" == "aarch64" ]]; then exit 0; fi; echo "\"ubuntu-24.04\""'

# shellcheck disable=SC2016
expect_publish_failed \
  "x86_64 chooser exits 1 while aarch64 succeeds" \
  "" \
  'if [[ "$1" == "x86_64" ]]; then echo "boom" >&2; exit 1; fi; echo "\"ubuntu-24.04-arm\""'

# shellcheck disable=SC2016
expect_publish_failed \
  "x86_64 chooser prints empty output (exit 0) while aarch64 succeeds" \
  "::error::choose_linux_runner.sh returned an empty runner for x86_64" \
  'if [[ "$1" == "x86_64" ]]; then exit 0; fi; echo "\"ubuntu-24.04-arm\""'

# Missing GITHUB_OUTPUT (empty and unset).
for mode in empty unset; do
  case_count=$((case_count + 1))
  output=""
  status=0
  if [[ "${mode}" == "empty" ]]; then
    output="$(GITHUB_OUTPUT="" "${PUBLISH}" 2>&1)" || status=$?
  else
    output="$(env -u GITHUB_OUTPUT "${PUBLISH}" 2>&1)" || status=$?
  fi
  if [[ "${status}" != 1 ]]; then
    echo "FAIL GITHUB_OUTPUT ${mode}: exit ${status}, expected 1"
    failure_count=$((failure_count + 1))
  elif [[ "${output}" != "::error::GITHUB_OUTPUT is not set" ]]; then
    echo "FAIL GITHUB_OUTPUT ${mode}: diagnostic '${output}', expected '::error::GITHUB_OUTPUT is not set'"
    failure_count=$((failure_count + 1))
  else
    echo "ok   GITHUB_OUTPUT ${mode}: exit 1 (${output})"
  fi
done

echo "${case_count} cases, ${failure_count} failed"
if [[ "${failure_count}" != 0 ]]; then
  exit 1
fi
