#!/usr/bin/env bash
set -euo pipefail
target=$1
work=$PWD
mkdir -p dist bundle/{bin,lib,libexec,licenses} inputs
fetch() {
  if [[ ! -f $2 ]]; then curl -fLsS --retry 3 -H 'Authorization: Bearer QQ==' "$1" -o "$2"; fi
  echo "$3  $2" | shasum -a 256 -c -
}
tap() {
  if [[ ! -f $2 ]]; then curl -fLsS --retry 3 "$1" -o "$2"; fi
  echo "$3  $2" | shasum -a 256 -c -
  mkdir "$4"
  tar xzf "$2" -C "$4" --strip-components 2
}
case $target in
  linux-arm64) sys=arm64_linux; sha=17a38705d39bf42541502d023aa5f959a39d54cc279c25db8e60b8e1d6870e5c ;;
  linux-x86_64) sys=x86_64_linux; sha=1c08df72c7650f1cceea9d059ebe14550b960cb9349c0c10aaa74dfd74f3de0d ;;
  darwin-arm64) sys=arm64_tahoe; sha=dd6a6be0ff672f04c55270dfe781ba30620c98673e1a54c8323c8b40c6ac8d05 ;;
  *) exit 1 ;;
esac
version=1.22.3-incremental-12
file=agent-crystal-$version.$sys.bottle.1.tar.gz
tap "https://github.com/crimson-knight/homebrew-agent-crystal/releases/download/agent-crystal-$version/$file" "inputs/$file" "$sha" tool
cp -R tool/share/agent-crystal/src bundle/src
mkdir -p bundle/libexec/gc/lib
cp tool/libexec/gc/lib/libgc.a bundle/libexec/gc/lib/
cp tool/libexec/agent-crystal-bin bundle/libexec/
cp tool/LICENSE tool/NOTICE.md bundle/
echo add764b787a6a1af0f31003e0e1c1cf263382b0e >bundle/SOURCE_COMMIT.txt
cat >bundle/bin/crystal-alpha <<'WRAPPER'
#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/.." && pwd -P)
export CRYSTAL_PATH="${CRYSTAL_PATH:-lib:$root/src}"
export CRYSTAL_LIBRARY_PATH="$root/libexec/gc/lib${CRYSTAL_LIBRARY_PATH:+:$CRYSTAL_LIBRARY_PATH}"
exec "$root/libexec/agent-crystal-bin" "$@"
WRAPPER
chmod +x bundle/bin/crystal-alpha
while read -r platform formula version_pin digest; do
  [[ $sys = "$platform" ]] || continue
  input=inputs/$formula.tgz
  fetch "https://ghcr.io/v2/homebrew/core/${formula//@//}/blobs/sha256:$digest" "$input" "$digest"
  mkdir "$formula"
  tar xzf "$input" -C "$formula" --strip-components 2
  test -d "$formula/lib"
  mkdir "bundle/licenses/$formula"
  find "$formula" -maxdepth 1 \( -iname '*license*' -o -iname COPYING \) -exec cp {} "bundle/licenses/$formula/" \;
done < scripts/native_pins.txt
if [[ $sys = arm64_tahoe ]]; then
  cp -L llvm@21/lib/libLLVM.dylib zstd/lib/libzstd.1.dylib bundle/lib/
  chmod u+w bundle/lib/*.dylib
  prefix=@@HOMEBREW_PREFIX@@/opt
  install_name_tool -id @loader_path/libzstd.1.dylib bundle/lib/libzstd.1.dylib
  install_name_tool -id @loader_path/libLLVM.dylib -change "$prefix/zstd/lib/libzstd.1.dylib" @loader_path/libzstd.1.dylib bundle/lib/libLLVM.dylib
  install_name_tool -change "$prefix/llvm@21/lib/libLLVM.dylib" @loader_path/../lib/libLLVM.dylib bundle/libexec/agent-crystal-bin
  for f in bundle/lib/*.dylib bundle/libexec/agent-crystal-bin; do
    codesign --force --sign - "$f"
    codesign --verify "$f"
    otool -L "$f"
  done
else
  cp -L llvm@21/lib/libLLVM.so.21.1 libffi/lib/libffi.so.8 libedit/lib/libedit.so.0 zstd/lib/libzstd.so.1 zlib-ng-compat/lib/libz.so.1 ncurses/lib/libncursesw.so.6 bundle/lib/
  for f in ncurses/lib/lib{tinfo,ncurses}.so.6; do
    if [[ -e $f ]]; then cp -L "$f" bundle/lib/; fi
  done
  chmod u+w bundle/lib/*
  python3 scripts/relocate_bottle.py bundle/libexec/agent-crystal-bin bundle/lib/*
  ldd bundle/libexec/agent-crystal-bin
fi
tar czf "dist/crystal-alpha-$target.tar.gz" -C bundle .
if [[ $target = linux-arm64 ]]; then
  tap https://github.com/amberframework/homebrew-amber_cli/releases/download/minecart-2025.11.25.14_1/minecart-2025.11.25.14_1.arm64_linux.bottle.2.tar.gz inputs/cart.tgz 5356df1d66ad420400eb9cdf5913216de323d5d07fafb04fae2d3c46f62caad1 cart
  tap https://github.com/crimson-knight/shards/releases/download/v2025.11.25.14/minecart-source-2025.11.25.14.tar.gz inputs/source.tgz 03ae3004bc3ee23c11b72b748b1d26c1762c7e6547fb85c30fbdc8bc0d53506d source
  cp cart/LICENSE source/shard.yml.5 source/shards.1 cart/libexec/
  python3 scripts/relocate_bottle.py cart/libexec/minecart
  ldd cart/libexec/minecart
  tar czf dist/minecart-linux-arm64.tar.gz -C cart/libexec .
fi
(cd dist && shasum -a 256 *.tar.gz > SHA256SUMS)
