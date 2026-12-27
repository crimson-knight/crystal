#!/usr/bin/env bash
set -euo pipefail
scripts=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/test/release_helpers.sh
source "$scripts/test/release_helpers.sh"
build=$scripts/build_native_archive.sh
usage_cases "$build" TARGET
expect 1 'unsupported target linux' "$build" linux
root=$(cd "$scripts/.." && pwd)
cd "$RELEASE_TMP"
unset LDFLAGS
export GIT_DIR="$root/.git" GIT_WORK_TREE="$RELEASE_TMP" PATH="$RELEASE_TMP/tools:$PATH"
export RUNNER_TEMP="" SHA=""
target=darwin-arm64
expect 1 'checkout does not match SHA' "$build" "$target"
commit=$(git rev-parse HEAD)
for SHA in "${commit%?}" "${commit}0" "x${commit#?}"; do
  expect 1 'checkout does not match SHA' "$build" "$target"
done
export SHA=$commit
expect 1 'missing RUNNER_TEMP' "$build" "$target"
export RUNNER_TEMP=$RELEASE_TMP/run
mkdir run tools scripts bin spec
expect 1 'missing bootstrap compiler' "$build" "$target"
cp "$root/Makefile" "$root/LICENSE" "$root/NOTICE.md" .
cp "$root/bin/crystal" bin/
mkdir -p src/llvm/ext boot/{bin,lib,licenses,libexec/gc}
touch src/llvm/ext/llvm_ext.cc
cp "$root/src/VERSION" src/
export SHORT
SHORT=$(git rev-parse --short HEAD)
cat > boot/bin/crystal-alpha <<'EOF'
#!/bin/bash
case "$*" in
  'env CRYSTAL_VERSION') echo 1.22.3 ;;
  'build --help') echo --release-units ;;
  '--version')
    [[ ! -e $RUNNER_TEMP/bootstrap && ! ${CRYSTAL_PATH+x} && ! ${CRYSTAL_LIBRARY_PATH+x} ]] || exit 1
    echo "${VERSION_TEXT-$SHORT}" ;;
  'build hello.cr')
    [[ $RESULT != fail ]] || exit 1
    printf '#!/bin/sh\necho "%s"\n' "$RESULT" > hello
    chmod +x hello ;;
esac
EOF
cat > tools/curl <<'EOF'
#!/bin/bash
cp bottle "$RUNNER_TEMP/llvm.tgz" 2>/dev/null
EOF
# Exercise the real Makefile expansion with the exact arguments sent to the
# monitor. A dry run prints the compiler command and builds nothing.
cat > tools/python3 <<'EOF'
#!/bin/bash
set -eu
[[ $1 == scripts/measure_release_build.py && $2 == /usr/bin/time && $3 == "$TIME_FLAG" && $4 == make ]] || { echo "wrong build environment or measurement command"; exit 1; }
[[ $CRYSTAL == "$RUNNER_TEMP/bootstrap/bin/crystal-alpha" && $CRYSTAL_WORKERS == 1 ]] || { echo "wrong build environment or measurement command"; exit 1; }
[[ $LLVM_VERSION == 21.1.8 && $LLVM_TARGETS == AArch64 ]] || { echo "wrong build environment or measurement command"; exit 1; }
shift 4
make -n "$@" > command 2> make.log || { cat make.log; exit 1; }
tr -s ' ' < command | grep -F -- "build --no-debug --mcpu $CPU -D strict_multi_assign -D preview_overload_order --release --release-units 8 -Dwithout_libxml2 -Dwithout_openssl -Dwithout_zlib" >/dev/null ||
  { echo 'published build requires fixed release flags and eight partitions'; cat command; exit 1; }
mkdir -p .build
touch .build/crystal
EOF
for tool in codesign install_name_tool; do
  printf '#!/bin/sh\nexit 0\n' > "tools/$tool"
done
printf '#!/bin/sh\ncat links\n' > tools/otool
cp tools/otool tools/ldd
chmod +x tools/* boot/bin/crystal-alpha
cp -R boot run/bootstrap
expect 1 'download failed llvm.tgz' "$build" "$target"
printf x > bottle
expect 1 'checksum mismatch llvm.tgz' "$build" "$target"

fixture() {
  local digest
  digest=$(shasum -a 256 bottle)
  sed -E "s/headers=[0-9a-f]{64}/headers=${digest%% *}/" "$build" > build
  rm -rf run package dist
  mkdir run
  cp -R boot run/bootstrap
  expect "$1" "$2" bash build "$target"
}
fixture 1 'invalid archive llvm.tgz'
include=llvm@21/21.1.8_1/include
mkdir -p "$include/llvm/Config"
tar czf bottle "$include"
fixture 1 'missing LLVM targets'
touch "$include/llvm/Config/Targets.def"
tar czf bottle "$include"
fixture 1 'missing LLVM targets'
echo 'LLVM_TARGET(AArch64)' > "$include/llvm/Config/Targets.def"
tar czf bottle "$include"
export CRYSTAL_PATH=outside CRYSTAL_LIBRARY_PATH=outside RESULT=42 CPU TIME_FLAG
for target in darwin-arm64 linux-arm64 linux-x86_64; do
  echo binary: > links
  case $target in
    darwin-arm64) CPU=apple-m1; TIME_FLAG=-l ;;
    linux-arm64) CPU=generic; TIME_FLAG=-v ;;
    linux-x86_64) CPU=x86-64; TIME_FLAG=-v ;;
  esac
  fixture 1 "unexpected library links $target"
  if [[ $target == darwin-arm64 ]]; then
    echo ' @loader_path/libLLVM.dylib' >> links
    fixture 1 "unexpected library links $target"
    printf 'binary:\n @loader_path/../lib/libLLVM.dylib\n /usr/lib/libSystem.B.dylib\n' > good
    tail -n +2 good >> links
    fixture 1 "unexpected library links $target"
    cp good links
  else
    echo 'libLLVM.so.21.1 => /usr/lib/libLLVM.so.21.1' > links
    fixture 1 "unexpected library links $target"
    echo 'libLLVM.so.21.1 => /package/libexec/../lib/libLLVM.so.21.1' > links
  fi
  fixture 0 ''
  [[ ! -d run/bootstrap && -f dist/crystal-alpha-$target.tar.gz ]] || { echo "unexpected bootstrap or missing archive"; exit 1; }
done
VERSION_TEXT=wrong fixture 1 'wrong packaged compiler commit'
VERSION_TEXT='' fixture 1 'wrong packaged compiler commit'
RESULT=fail fixture 1 'smoke build failed'
for RESULT in '' 41 43; do
  fixture 1 'smoke program did not print 42'
done
report "Native build"
