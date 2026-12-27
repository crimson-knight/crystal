#!/usr/bin/env bash
# Extracts the signed-off compiler, its runtime libraries and static collector.
set -euo pipefail
if [[ $# != 1 || -z ${1:-} ]]; then
  echo 'usage: release_compiler.sh TARGET' >&2
  exit 64
fi
refuse() { echo "$1" >&2; exit 1; }
target=$1
case $target in
  darwin-arm64) digest=823b4904057da677415b4a15b3693a0999d657d2a0df2f411ff20551d8b01359 ;;
  linux-arm64) digest=f51627f67565508d336f69965d27707104c31bdc0097cf5f7672944af0791a24 ;;
  linux-x86_64) digest=2314219e7529f55a2697886e8f571d3d2a61a85bf0233dc91281e9a8d9e5feb8 ;;
  *) refuse "unsupported target $target" ;;
esac
file=crystal-alpha-$target.tar.gz
url=https://github.com/crimson-knight/crystal/releases/download/v1.22.3-incremental-12
commit=add764b787a6a1af0f31003e0e1c1cf263382b0e
[[ -d ${RUNNER_TEMP:-} ]] || refuse 'missing RUNNER_TEMP'
[[ -n ${GITHUB_PATH:-} ]] || refuse 'missing GITHUB_PATH'
archive=$RUNNER_TEMP/$file
boot=$RUNNER_TEMP/bootstrap
curl -fsL --retry 3 "$url/$file" -o "$archive" || refuse "download failed $file"
actual=$(shasum -a 256 < "$archive")
[[ ${actual%% *} == "$digest" ]] || refuse "checksum mismatch $file"
mkdir "$boot" 2>/dev/null || refuse 'cannot create bootstrap'
tar xzf "$archive" -C "$boot" 2>/dev/null || refuse "invalid archive $file"
[[ -f $boot/SOURCE_COMMIT.txt ]] || refuse "missing SOURCE_COMMIT.txt in $file"
printf '%s\n' "$commit" | cmp -s - "$boot/SOURCE_COMMIT.txt" || refuse "wrong SOURCE_COMMIT.txt in $file"
echo "$boot/bin" >> "$GITHUB_PATH"
