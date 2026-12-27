#!/usr/bin/env bash
# Extracts the signed-off compiler, its runtime libraries and static collector.
set -euo pipefail
target=$1
case $target in
  darwin-arm64) digest=823b4904057da677415b4a15b3693a0999d657d2a0df2f411ff20551d8b01359 ;;
  linux-arm64) digest=f51627f67565508d336f69965d27707104c31bdc0097cf5f7672944af0791a24 ;;
  linux-x86_64) digest=2314219e7529f55a2697886e8f571d3d2a61a85bf0233dc91281e9a8d9e5feb8 ;;
  *) echo "unsupported target $target" >&2; exit 1 ;;
esac
file=crystal-alpha-$target.tar.gz
url=https://github.com/crimson-knight/crystal/releases/download/v1.22.3-incremental-12
if [[ ${GITHUB_REF:-} == refs/heads/release/verified-native-archives ]]; then
  gh run download 52051098658 -R crimson-knight/crystal -n "native-$target" -D "$RUNNER_TEMP"
else
  curl -fsSL --retry 3 "$url/$file" -o "$RUNNER_TEMP/$file"
fi
echo "$digest  $RUNNER_TEMP/$file" | shasum -a 256 -c -
mkdir "$RUNNER_TEMP/bootstrap"
tar xzf "$RUNNER_TEMP/$file" -C "$RUNNER_TEMP/bootstrap"
test "$(cat "$RUNNER_TEMP/bootstrap/SOURCE_COMMIT.txt")" = add764b787a6a1af0f31003e0e1c1cf263382b0e
echo "$RUNNER_TEMP/bootstrap/bin" >> "$GITHUB_PATH"
