#!/usr/bin/env bash
set -euo pipefail
scripts=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/test/release_helpers.sh
source "$scripts/test/release_helpers.sh"
fetch=$scripts/release_compiler.sh
usage_cases "$fetch" TARGET
for target in darwin-x86_64 linux-arm linux-x86_64x; do
  expect 1 "unsupported target $target" "$fetch" "$target"
done

cd "$RELEASE_TMP"
export RUNNER_TEMP="" GITHUB_PATH=""
expect 1 'missing RUNNER_TEMP' "$fetch" darwin-arm64
export RUNNER_TEMP=$RELEASE_TMP/run
mkdir run
expect 1 'missing GITHUB_PATH' "$fetch" darwin-arm64
export GITHUB_PATH=$RELEASE_TMP/path PATH="$RELEASE_TMP:$PATH"
cat > curl <<'EOF'
#!/bin/bash
[[ $* == "-fsL --retry 3 https://github.com/crimson-knight/crystal/releases/download/v1.22.3-incremental-12/$FILE -o $RUNNER_TEMP/$FILE" ]] || exit 2
cp fixture "$RUNNER_TEMP/$FILE" 2>/dev/null
EOF
chmod +x curl
commit=add764b787a6a1af0f31003e0e1c1cf263382b0e

# Pin each tiny archive in a disposable copy. The real digest and extraction
# commands run, and the production pins are exercised by the hosted jobs.
fixture() {
  local digest
  digest=$(shasum -a 256 fixture)
  sed -E "s/digest=[0-9a-f]{64}/digest=${digest%% *}/" "$fetch" > fetch
  rm -rf run/bootstrap
  : > path
  expect "$1" "$2" bash fetch "$target"
  if [[ $1 == 0 ]]; then
    expect 0 "$RUNNER_TEMP/bootstrap/bin" cat path
  else
    expect 0 '' cat path
  fi
}
for target in darwin-arm64 linux-arm64 linux-x86_64; do
  export FILE=crystal-alpha-$target.tar.gz
  rm -f fixture
  expect 1 "download failed $FILE" "$fetch" "$target"
  printf x > fixture
  expect 1 "checksum mismatch $FILE" "$fetch" "$target"
  [[ ! -e run/bootstrap ]] || { echo "unexpected bootstrap or missing archive"; exit 1; }
  fixture 1 "invalid archive $FILE"
  tar czf fixture curl
  fixture 1 "missing SOURCE_COMMIT.txt in $FILE"
  for wrong in "" "${commit%?}" "${commit%?}0" "${commit}0"; do
    echo "$wrong" > SOURCE_COMMIT.txt
    tar czf fixture SOURCE_COMMIT.txt
    fixture 1 "wrong SOURCE_COMMIT.txt in $FILE"
  done
  echo "$commit" > SOURCE_COMMIT.txt
  tar czf fixture SOURCE_COMMIT.txt
  for GITHUB_REF in refs/pull/1/merge refs/tags/v1; do
    export GITHUB_REF
    fixture 0 ''
    expect 1 'cannot create bootstrap' bash fetch "$target"
  done
  rm -rf run/bootstrap
done
report "Compiler download"
