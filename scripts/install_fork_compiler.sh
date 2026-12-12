#!/usr/bin/env bash
# Downloaded artifacts lose their executable mode. Install the compiler only
# after checking its bytes against the producing job's independent output.
set -euo pipefail

compiler=.ci/compiler/crystal
if [ ! -f "$compiler" ] || [ ! -s "$compiler" ] || [ -L "$compiler" ]; then
  echo "::error::downloaded compiler is missing or empty"
  exit 1
fi
if [[ ! ${EXPECTED_SHA256:-} =~ ^[0-9a-f]{64}$ ]]; then
  echo "::error::compiler build job returned an invalid SHA-256"
  exit 1
fi
if command -v sha256sum >/dev/null; then
  actual="$(sha256sum "$compiler")"
else
  actual="$(shasum -a 256 "$compiler")"
fi
if [ "${actual%% *}" != "$EXPECTED_SHA256" ]; then
  echo "::error::compiler SHA-256 mismatch (expected $EXPECTED_SHA256, got ${actual%% *})"
  exit 1
fi

# The slice has already made llvm_ext.o. A fresh timestamp keeps Make from
# rebuilding .build/crystal as a prerequisite of primitives_spec.
mkdir -p .build
install -m 755 "$compiler" .build/crystal
echo "Verified compiler SHA-256 $EXPECTED_SHA256"
