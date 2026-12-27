#!/usr/bin/env bash
# Build the checked-out commit with the previous release and its LLVM runtime.
set -euo pipefail
target=$1
test "$(git rev-parse HEAD)" = "$SHA"
case "$target" in
  darwin-arm64) cpu=apple-m1; headers=aef68da81e94be677a2260d4901f156b54e70fbde69a92c0b47d28573eca0f8e ;;
  linux-arm64) cpu=generic; headers=95b388f71ef7c9321db7a383be2dfcddcf883b1861839514230cec8545f2cad3 ;;
  linux-x86_64) cpu=x86-64; headers=b133e6bc26a1c352f3280ed27510617986881da02ed5593354b48e9bb9050956 ;;
  *) exit 1 ;;
esac
# The headers are from the same LLVM 21.1.8_1 bottle as the runtime.
curl -fsSL --retry 3 -H 'Authorization: Bearer QQ==' \
  "https://ghcr.io/v2/homebrew/core/llvm/21/blobs/sha256:$headers" -o "$RUNNER_TEMP/llvm.tgz"
echo "$headers  $RUNNER_TEMP/llvm.tgz" | shasum -a 256 -c -
mkdir "$RUNNER_TEMP/headers"
tar xzf "$RUNNER_TEMP/llvm.tgz" -C "$RUNNER_TEMP/headers" --strip-components 2 llvm@21/21.1.8_1/include
include=$RUNNER_TEMP/headers/include
boot=$RUNNER_TEMP/bootstrap
export LLVM_CONFIG='' LLVM_VERSION=21.1.8
LLVM_TARGETS=$(sed -n 's/^LLVM_TARGET(\(.*\))$/\1/p' "$include/llvm/Config/Targets.def" | paste -sd ' ' -)
export LLVM_TARGETS
test -n "$LLVM_TARGETS"
if [[ $target = darwin-arm64 ]]; then
  export LLVM_LDFLAGS="$boot/lib/libLLVM.dylib -Wl,-headerpad_max_install_names"
  measure=(/usr/bin/time -l)
else
  export LLVM_LDFLAGS="-L$boot/lib -l:libLLVM.so.21.1 -Wl,-rpath-link,$boot/lib"
  export LD_RUN_PATH='$ORIGIN/../lib'
  measure=(/usr/bin/time -v)
fi
mkdir -p dist package/libexec
cp -R "$boot/bin" "$boot/lib" "$boot/licenses" package/
cp -R "$boot/libexec/gc" package/libexec/
cp -R src LICENSE NOTICE.md package/
echo "$SHA" > package/SOURCE_COMMIT.txt
export CRYSTAL_WORKERS=1
python3 scripts/measure_release_build.py "${measure[@]}" make crystal release=1 CRYSTAL="$boot/bin/crystal-alpha" \
  CXXFLAGS="-O2 -std=c++17 -fno-exceptions -I$include" FLAGS="--no-debug --mcpu $cpu"
binary=package/libexec/agent-crystal-bin
cp .build/crystal "$binary"
if [[ $target = darwin-arm64 ]]; then
  install_name_tool -change @loader_path/libLLVM.dylib @loader_path/../lib/libLLVM.dylib "$binary"
  codesign --force --sign - "$binary"
  codesign --verify "$binary"
else
  ldd "$binary" | grep -F '/libexec/../lib/libLLVM.so.21.1'
fi
tar czf "dist/crystal-alpha-$target.tar.gz" -C package .
mkdir "$RUNNER_TEMP/clean"
cd "$RUNNER_TEMP/clean"
tar xzf "$GITHUB_WORKSPACE/dist/crystal-alpha-$target.tar.gz"
export PATH="$PWD/bin:/usr/bin:/bin:/usr/sbin:/sbin" CRYSTAL_CACHE_DIR="$PWD/cache"
crystal-alpha --version | grep -F "$(git -C "$GITHUB_WORKSPACE" rev-parse --short HEAD)"
echo 'puts 6 * 7' > hello.cr
crystal-alpha build hello.cr
test "$(./hello)" = 42
