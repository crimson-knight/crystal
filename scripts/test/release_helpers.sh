#!/usr/bin/env bash
# Shared by the release fixtures. Compare status and both output streams.
set -euo pipefail
RELEASE_TMP=$(mktemp -d "${TMPDIR:-/tmp}/release.XXXXXXXX")
trap 'rm -rf "$RELEASE_TMP"' EXIT
cases=0
expect() {
  local status=$1 message=$2 actual=0 output
  shift 2
  output=$("$@" 2>&1) || actual=$?
  if [[ $actual != "$status" || $output != "$message" ]]; then
    printf '%s: expected %s [%s], got %s [%s]\n' "$*" "$status" "$message" "$actual" "$output" >&2
    exit 1
  fi
  cases=$((cases + 1))
}
usage_cases() {
  local line="usage: ${1##*/} $2"
  expect 64 "$line" "$1"
  expect 64 "$line" "$1" ''
  expect 64 "$line" "$1" x y
}

report() { echo "$1: $cases cases passed."; }
