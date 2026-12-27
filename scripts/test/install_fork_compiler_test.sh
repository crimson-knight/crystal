#!/usr/bin/env bash
# Exercise the slice's install step and the command immediately after it.
set -euo pipefail

installer="$(cd "$(dirname "$0")/.." && pwd)/install_fork_compiler.sh"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/fork-compiler.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT
cd "$fixture"

mkdir -p .ci/compiler
printf '%s\n' '#!/bin/sh' 'touch ran-spec' > original
digest=6b97995b896a8137b6e53224a8b34b8bada1aa269011ed0bfa9bc7ed2e3ba09c

run_slice() {
  EXPECTED_SHA256="$1" "$installer" && .build/crystal spec
}

expect_refusal() {
  local label="$1" expected_error="$2" expected_digest="$3"
  if run_slice "$expected_digest" >log 2>&1 || [ -e ran-spec ] || [ -e .build/crystal ] || ! grep -Fq "$expected_error" log; then
    echo "FAIL $label"
    cat log
    exit 1
  fi
  echo "ok   $label"
}

expect_refusal "missing compiler" "missing or empty" "$digest"
: > .ci/compiler/crystal
expect_refusal "empty compiler" "missing or empty" "$digest"
cp original .ci/compiler/crystal
expect_refusal "missing job output" "invalid SHA-256" ""
expect_refusal "63 hex digits" "invalid SHA-256" "${digest%?}"
expect_refusal "65 hex digits" "invalid SHA-256" "${digest}0"
expect_refusal "non-hex digit" "invalid SHA-256" "${digest%?}z"
printf '\n' >> .ci/compiler/crystal
expect_refusal "one extra byte stops the slice before specs" "SHA-256 mismatch" "$digest"

cp original .ci/compiler/crystal
chmod 644 .ci/compiler/crystal
run_slice "$digest"
cmp original .build/crystal
test -f ran-spec
echo "ok   exact digest restores execute permission and runs the slice"

# The extension is a compiler prerequisite. Exercise Make with known times
# so this also distinguishes an equal timestamp from a later edit.
mkdir -p src/llvm/ext
object=src/llvm/ext/llvm_ext.o
echo object > "$object"
echo source > input.cr
printf '%s\n' '.build/crystal: src/llvm/ext/llvm_ext.o input.cr' $'\t@exit 1' > Makefile
touch -t 202501010001.00 .build/crystal "$object" input.cr
make -q .build/crystal
for input in "$object" input.cr; do
  touch -t 202501010001.01 "$input"
  result=0
  make -q .build/crystal || result=$?
  [ "$result" -eq 1 ]
  EXPECTED_SHA256="$digest" "$installer"
  make -q .build/crystal
  cmp original .build/crystal
  touch -t 202501010001.00 .build/crystal "$input"
  echo "ok   installing after $input restores freshness"
done
mv "$object" saved-object
result=0
make -q .build/crystal 2>missing || result=$?
[ "$result" -eq 2 ]
grep -Fq "$object" missing
mv saved-object "$object"
make -q .build/crystal
echo "ok   a missing prerequisite stops the slice"
