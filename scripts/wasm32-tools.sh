#!/usr/bin/env bash
# Fetches the tools a wasm32-wasi build and run needs into .wasm32-tools/,
# each pinned to an exact release and checked against its SHA-256 (the digest
# GitHub publishes for the release asset; the wasm-libs pin is the one
# .github/workflows/wasm32.yml uses). A mismatch stops the script.
#
#   Binaryen 126 (wasm-opt, wasm-merge)   the post-link step of every build
#   wasmtime 41.0.3                       runs WASI modules outside a browser
#   lbguilherme/wasm-libs 0.0.3           wasi-libc, libgc, libpcre2 for wasm32
#   wasi-sdk 34.0 (bin/lld as wasm-ld, and lib/)   the linker (LLD 23.1)
#   --proof: wasm-tools 1.264.0           independent WasmGC validator and WAT reader
#   --check-host: verify the preinstalled Node and Chrome on the proof mini
#   --bench-node: install Node 23.6.0 on an arm64 Mac without a browser
#
# The tools go to $WASM32_TOOLS_DIR when it is set (a cache shared by several
# checkouts), else to .wasm32-tools/ in this checkout.
#
# Usage: scripts/wasm32-tools.sh                   fetch what is missing
#        scripts/wasm32-tools.sh --gc              fetch only the WasmGC validator
#        scripts/wasm32-tools.sh --gc-host         install the two arm64 macOS proof engines
#        eval "$(scripts/wasm32-tools.sh --env)"   export PATH and the library path
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
tools="${WASM32_TOOLS_DIR:-$root/.wasm32-tools}"

case "$(uname -s)-$(uname -m)" in
  Darwin-arm64)
    proof_asset=wasm-tools-1.264.0-aarch64-macos.tar.gz
    proof_sha256=d62e818727b3ee2d7c90835ab8cf6f0c5aea3eb14e02ea883dc8332b8ee6a3f1
    binaryen_asset=binaryen-version_126-arm64-macos.tar.gz
    binaryen_sha256=3f1e1379894944531501a8ccc6b59c57f0c7a00fc136dd933f8a6b0c53515a88
    wasmtime_asset=wasmtime-v41.0.3-aarch64-macos.tar.xz
    wasmtime_sha256=f1db748d63bea4df0181d0170c232e1f423caf5ff816495f0153eb2cf6d57a1d
    wasi_sdk_asset=wasi-sdk-34.0-arm64-macos.tar.gz
    wasi_sdk_sha256=9c59398106b417f8f14913380fdf0097a8cc0ff4af9eb3ce0065a859e88d49e9
    ;;
  Linux-x86_64)
    proof_asset=wasm-tools-1.264.0-x86_64-linux.tar.gz
    proof_sha256=cd8f0476b2cf39b5ea938b1617cfd26b288323049ba623db111b49da718fd4a1
    binaryen_asset=binaryen-version_126-x86_64-linux.tar.gz
    binaryen_sha256=e487e0eac1f02a6739816c617270b033e5d3f8ca90439301fd0286460322fd76
    wasmtime_asset=wasmtime-v41.0.3-x86_64-linux.tar.xz
    wasmtime_sha256=797d0a4f790e79c33ccaf43bfe413f077fff951e3a35145afe7b5a8324f14644
    wasi_sdk_asset=wasi-sdk-34.0-x86_64-linux.tar.gz
    wasi_sdk_sha256=b761e3a0721dbae9c09a0059e5fdb2bf917d1b4a8a7b430fb3b5aafb0984b2c4
    ;;
  Linux-aarch64)
    proof_asset=wasm-tools-1.264.0-aarch64-linux.tar.gz
    proof_sha256=1646cc35fb7c740c466595608588ee82e98b09f46b3976c6c79340c942df5bda
    binaryen_asset=binaryen-version_126-aarch64-linux.tar.gz
    binaryen_sha256=4013cbcee8928abca015884e3f89d01804f6e1d9f40a4ea01dcdd0aba3e609f5
    wasmtime_asset=wasmtime-v41.0.3-aarch64-linux.tar.xz
    wasmtime_sha256=1dd1f69089eeefc3826f38463f8375d6ff2e59684a2a85b44a6622516d0a5677
    wasi_sdk_asset=wasi-sdk-34.0-arm64-linux.tar.gz
    wasi_sdk_sha256=f7e243dff54d60bcc576e94d6166b69f410f2500ae4a9ceef34315be10e77971
    ;;
  *)
    echo "scripts/wasm32-tools.sh supports macOS arm64 and Linux x86_64 and aarch64" >&2
    exit 1
    ;;
esac
wasm_libs_sha256=cd36f319f8f9f9cd08f723d10e6ec2b92f2e44d3ce3b20344b8041386d85c261

# The folder that holds wasm-ld, the pinned one from wasi-sdk.
wasm_ld_dir() {
  echo "$tools/wasm-ld"
}

if [ "${1:-}" = "--env" ]; then
  if [ -x "$tools/gc-node-25/node-v25.2.1-darwin-arm64/bin/node" ]; then
    echo "export PATH=\"$tools/gc-node-25/node-v25.2.1-darwin-arm64/bin:\$PATH\""
    echo "export CHROME=\"$tools/headless/chrome-headless-shell-mac-arm64/chrome-headless-shell\""
  fi
  echo "export PATH=\"$tools/binaryen/bin:$tools/wasmtime:$(wasm_ld_dir):\$PATH\""
  echo "export CRYSTAL_SPEC_WASM32_LIBS=\"$tools/wasm-libs\""
  if [ -x "$tools/proof/bin/wasm-tools" ]; then
    echo "export PATH=\"$tools/proof/bin:\$PATH\""
  fi
  exit 0
fi

sha256_of() {
  if command -v shasum >/dev/null; then shasum -a 256 "$1" | cut -d' ' -f1; else sha256sum "$1" | cut -d' ' -f1; fi
}

if [ "${1:-}" = "--check-host" ]; then
  # Versions installed on the arm64 macOS measurement host.
  app="/Applications/Google Chrome.app/Contents"
  [ "$(sha256_of "$(command -v node)")" = 61c31f0be5ddc3d1f8e728a01fe4d4ed47138436d322b3ac2e7a471f7d8d6fbe ] || { echo "Node digest mismatch" >&2; exit 1; }
  [ "$(node --version)" = v23.6.0 ]
  [ "$(sha256_of "$app/MacOS/Google Chrome")" = 7025a2a0452265ba872f425d8b8365a1839a8151ae50321d9ef8bd3eac7d15dd ] || { echo "Chrome digest mismatch" >&2; exit 1; }
  framework="$app/Frameworks/Google Chrome Framework.framework/Versions/Current"
  [ "$(sha256_of "$framework/Google Chrome Framework")" = 242e5120db9eec8f22d7f464a540745b578eaf429b3d42670ac225ef57a29dfb ] || { echo "Chrome framework digest mismatch" >&2; exit 1; }
  [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Info.plist")" = 137.0.7151.120 ]
  echo "Verified Node 23.6.0 and Chrome 137.0.7151.120"
  exit 0
fi

# fetch NAME URL SHA256 TAR_FLAGS [MEMBER...] downloads URL, checks it and
# unpacks it (only MEMBER, when given) into $tools/NAME, unless $tools/NAME
# already holds that checked download.
fetch() {
  local name=$1 url=$2 sha256=$3 tar_flags=$4
  shift 4
  local destination="$tools/$name"
  if [ "$(cat "$destination/.sha256" 2>/dev/null)" = "$sha256" ]; then
    return
  fi
  rm -rf "$destination" "$destination.download"
  mkdir -p "$destination.download"
  curl --fail --silent --show-error --location --output "$destination.download/archive" "$url"
  local actual
  actual="$(sha256_of "$destination.download/archive")"
  if [ "$actual" != "$sha256" ]; then
    echo "$name: SHA-256 mismatch for $url: expected $sha256, got $actual" >&2
    rm -rf "$destination.download"
    exit 1
  fi
  mkdir -p "$destination.download/unpacked"
  tar "$tar_flags" "$destination.download/archive" -C "$destination.download/unpacked" "$@"
  rm "$destination.download/archive"
  echo "$sha256" > "$destination.download/unpacked/.sha256"
  mv "$destination.download/unpacked" "$destination"
  rm -rf "$destination.download"
  echo "$name: fetched and checked ($sha256)"
}

if [ "${1:-}" = "--bench-node" ]; then
  [ "$(uname -s)-$(uname -m)" = Darwin-arm64 ] || { echo "Expected arm64 macOS" >&2; exit 1; }
  # Digest from nodejs.org/dist/v23.6.0/SHASUMS256.txt.
  mkdir -p "$tools"
  fetch bench-node https://nodejs.org/dist/v23.6.0/node-v23.6.0-darwin-arm64.tar.gz \
    93e84485e41e7f35246e11329ea920ee5a8e7e12e90bfcea2f8205953c869bc2 -xzf \
    node-v23.6.0-darwin-arm64/bin/node
  exit 0
fi

if [ "${1:-}" = "--proof" ]; then
  mkdir -p "$tools/proof"
  fetch proof/release "https://github.com/bytecodealliance/wasm-tools/releases/download/v1.264.0/$proof_asset" "$proof_sha256" -xzf
  ln -sfn "release/${proof_asset%.tar.gz}" "$tools/proof/bin"
  exit 0
fi

mkdir -p "$tools"
if [ "${1:-}" = "--gc-host" ]; then
  [ "$(uname -s)-$(uname -m)" = Darwin-arm64 ] || { echo "Expected arm64 macOS" >&2; exit 1; }
  # Node's published SHASUMS256 and the Chrome for Testing release archive.
  fetch gc-node-25 https://nodejs.org/dist/v25.2.1/node-v25.2.1-darwin-arm64.tar.gz \
    be87e21bd235a451fad02c89e5bf7cb17e206e4cd89dd5664f20d19e7dfde6f9 -xzf \
    node-v25.2.1-darwin-arm64/bin/node
  fetch headless https://storage.googleapis.com/chrome-for-testing-public/137.0.7151.119/mac-arm64/chrome-headless-shell-mac-arm64.zip \
    bb970ac1288c9141fa362daffcd0f49c82613d2f2ed4deafd792f30750192b94 -xf
  exit 0
fi
fetch binaryen-release "https://github.com/WebAssembly/binaryen/releases/download/version_126/$binaryen_asset" "$binaryen_sha256" -xzf
ln -sfn "binaryen-release/binaryen-version_126" "$tools/binaryen"
if [ "${1:-}" = "--gc" ]; then
  exit 0
fi
fetch wasmtime-release "https://github.com/bytecodealliance/wasmtime/releases/download/v41.0.3/$wasmtime_asset" "$wasmtime_sha256" -xJf
ln -sfn "wasmtime-release/${wasmtime_asset%.tar.xz}" "$tools/wasmtime"
fetch wasm-libs "https://github.com/lbguilherme/wasm-libs/releases/download/0.0.3/wasm32-wasi-libs.tar.gz" "$wasm_libs_sha256" -xzf

wasi_sdk_folder="${wasi_sdk_asset%.tar.gz}"
fetch wasi-sdk-lld "https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-34/$wasi_sdk_asset" "$wasi_sdk_sha256" -xzf "$wasi_sdk_folder/bin/lld" "$wasi_sdk_folder/lib"
mkdir -p "$tools/wasm-ld"
ln -sfn "../wasi-sdk-lld/$wasi_sdk_folder/bin/lld" "$tools/wasm-ld/wasm-ld"
echo "wasm32 tools are ready in $tools"
