#!/usr/bin/env bash
# Exercise the host installer and the exports the slice evaluates in /bin/sh.
set -euo pipefail

installer="$(cd "$(dirname "$0")/.." && pwd)/wasm32-tools.sh"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/wasm32-tools.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT
cd "$fixture"

mkdir bin
cat > bin/uname <<'SH'
#!/bin/sh
case "$1" in
  -s) echo "$SYSTEM" ;;
  -m) echo "$ARCH" ;;
  *) exit 1 ;;
esac
SH
cat > bin/curl <<'SH'
#!/bin/sh
echo "$*" >> curl.log
if [ "${FAIL_DOWNLOAD:-}" = 1 ]; then exit 22; fi
while [ "$1" != --output ]; do shift; done
echo "different bytes" > "$2"
SH
chmod +x bin/uname bin/curl
export PATH="$fixture/bin:$PATH"
export SYSTEM=Linux ARCH=x86_64
# The directory name must survive eval as literal text in the slice.
export WASM32_TOOLS_DIR="$fixture/tools with \$spaces"
binaryen="$WASM32_TOOLS_DIR/binaryen-release"
node="$WASM32_TOOLS_DIR/gc-node-25"

fail() {
  echo "FAIL $1"
  cat log
  exit 1
}

status=0
"$installer" --gc-spec >log 2>&1 || status=$?
if [ "$status" != 1 ] || ! grep -Fq "SHA-256 mismatch" log || [ -e "$binaryen" ] || [ -e "$binaryen.download" ]; then
  fail "digest mismatch"
fi
echo "ok   a digest mismatch removes the download and installs nothing"

status=0
FAIL_DOWNLOAD=1 "$installer" --gc-spec >log 2>&1 || status=$?
if [ "$status" = 0 ] || [ -e "$binaryen" ]; then
  fail "failed download"
fi
echo "ok   a failed download installs nothing"

status=0
ARCH=riscv64 "$installer" --gc-spec >log 2>&1 || status=$?
if [ "$status" != 1 ] || ! grep -Fq "macOS arm64 and Linux x86_64 and aarch64" log; then
  fail "unsupported Linux-riscv64"
fi
echo "ok   Linux-riscv64 reports the supported platforms"

check_platform() {
  export SYSTEM="$1" ARCH="$2"
  local folder="node-v25.2.1-$3" binaryen_pin="$4" node_pin="$5"
  local platform="$SYSTEM-$ARCH"
  mkdir -p "$binaryen/binaryen-version_126/bin"
  echo "$binaryen_pin" > "$binaryen/.sha256"
  touch "$binaryen/keep"

  # With Binaryen cached, the next download must be this platform's Node.
  local status=0
  "$installer" --gc-spec >log 2>&1 || status=$?
  if [ "$status" != 1 ] || ! grep -Fq "SHA-256 mismatch for https://nodejs.org/dist/v25.2.1/$folder.tar.gz: expected $node_pin" log; then
    fail "$platform Node archive and pin"
  fi
  mkdir -p "$node/$folder/bin"
  echo "$node_pin" > "$node/.sha256"
  touch "$node/$folder/bin/node"
  chmod +x "$node/$folder/bin/node"
  rm -f curl.log
  if ! "$installer" --gc-spec >log 2>&1 || [ -e curl.log ] || [ ! -f "$binaryen/keep" ] || [ ! -x "$node/$folder/bin/node" ]; then
    fail "$platform cached tools"
  fi
  echo "ok   $platform keeps both verified downloads and calls no curl"

  if ! sh -ec '
    exports=$("$1" --env)
    eval "$exports"
    test "$(command -v node)" = "$WASM32_TOOLS_DIR/gc-node-25/$2/bin/node"
    case ":$PATH:" in *":$WASM32_TOOLS_DIR/binaryen/bin:"*) ;; *) exit 1 ;; esac
    case ":$PATH:" in *":$WASM32_TOOLS_DIR/wasmtime:$WASM32_TOOLS_DIR/wasm-ld:"*) ;; *) exit 1 ;; esac
    test "$CRYSTAL_SPEC_WASM32_LIBS" = "$WASM32_TOOLS_DIR/wasm-libs"
    test -z "${CHROME:-}"
  ' sh "$installer" "$folder" >log 2>&1; then
    fail "$platform exports"
  fi
  rm -rf "$node"
  "$installer" --env >log
  if grep -Fq gc-node-25 log; then fail "$platform absent Node"; fi
  echo "ok   $platform exports Binaryen and only an installed Node"
}

unset CHROME
check_platform Darwin arm64 darwin-arm64 \
  3f1e1379894944531501a8ccc6b59c57f0c7a00fc136dd933f8a6b0c53515a88 \
  be87e21bd235a451fad02c89e5bf7cb17e206e4cd89dd5664f20d19e7dfde6f9

chrome="$WASM32_TOOLS_DIR/headless/chrome-headless-shell-mac-arm64/chrome-headless-shell"
mkdir -p "$(dirname "$chrome")"
touch "$chrome"
chmod +x "$chrome"
sh -ec 'exports=$("$1" --env); eval "$exports"; test "$CHROME" = "$2"' sh "$installer" "$chrome"
echo "ok   Chrome is exported independently of Node"
rm "$chrome"

check_platform Linux x86_64 linux-x64 \
  e487e0eac1f02a6739816c617270b033e5d3f8ca90439301fd0286460322fd76 \
  2094ecdc844ea11e9777cac42672b0d89cd63d27204193a587dc5a2d276bb940
check_platform Linux aarch64 linux-arm64 \
  4013cbcee8928abca015884e3f89d01804f6e1d9f40a4ea01dcdd0aba3e609f5 \
  905238a17be9ae62c16e596019268d8ca9f0fc3142602a1f860dc4a7c1ddbf82
