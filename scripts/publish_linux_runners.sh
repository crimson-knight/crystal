#!/usr/bin/env bash
#
# Resolves both Linux runner outputs (aarch64 and x86_64) via
# scripts/choose_linux_runner.sh, verifies both succeeded and are non-empty,
# and writes them to $GITHUB_OUTPUT.
#
# Capturing each chooser invocation in a standalone assignment (under
# `set -euo pipefail`) propagates chooser failure instead of swallowing it in
# `echo ...=$(...)`. Neither output is written if either architecture fails or
# returns an empty value.
#
# Environment:
#   GITHUB_OUTPUT        Path to the GitHub Actions output file (required).
#   CHOOSE_LINUX_RUNNER  Optional path override for scripts/choose_linux_runner.sh
#                        (used by scripts/test/publish_linux_runners_test.sh).
#   REPOSITORY, EVENT_NAME, HEAD_REPOSITORY, RUNNER_SETTING
#                        Forwarded to choose_linux_runner.sh.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly choose_script="${CHOOSE_LINUX_RUNNER:-${SCRIPT_DIR}/choose_linux_runner.sh}"
readonly output_file="${GITHUB_OUTPUT:-}"

if [[ -z "${output_file}" ]]; then
  echo "::error::GITHUB_OUTPUT is not set" >&2
  exit 1
fi

aarch64_runner="$("${choose_script}" aarch64)"
x86_64_runner="$("${choose_script}" x86_64)"

if [[ -z "${aarch64_runner}" ]]; then
  echo "::error::choose_linux_runner.sh returned an empty runner for aarch64" >&2
  exit 1
fi

if [[ -z "${x86_64_runner}" ]]; then
  echo "::error::choose_linux_runner.sh returned an empty runner for x86_64" >&2
  exit 1
fi

printf 'aarch64=%s\n' "${aarch64_runner}" >> "${output_file}"
printf 'x86_64=%s\n' "${x86_64_runner}" >> "${output_file}"
