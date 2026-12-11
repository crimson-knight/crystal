#!/usr/bin/env bash
# Fetches the tools a wasm32-wasi build and run needs into .wasm32-tools/,
# each pinned to an exact release and checked against its SHA-256 (the digest
# GitHub publishes for the release asset; the wasm-libs pin is the one
# .github/workflows/wasm32.yml uses). A mismatch stops the script.
#
#   Binaryen 126 (wasm-opt, wasm-merge)   the post-link step of every build
#   wasmtime 41.0.3                       runs WASI modules outside a browser
#   lbguilherme/wasm-libs 0.0.3           wasi-libc, libgc, libpcre2 for wasm32
#   wasi-sdk 34.0 (bin/lld as wasm-ld, and lib/)   the linker, when no lld 21 is installed
#
# The tools go to $WASM32_TOOLS_DIR when it is set (a cache shared by several
# checkouts), else to .wasm32-tools/ in this checkout.
#
# Usage: scripts/wasm32-tools.sh                   fetch what is missing
#        eval "$(scripts/wasm32-tools.sh --env)"   export PATH and the library path
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
tools="${WASM32_TOOLS_DIR:-$root/.wasm32-tools}"

case "$(uname -s)-$(uname -m)" in
  Darwin-arm64)
    binaryen_asset=binaryen-version_126-arm64-macos.tar.gz
    binaryen_sha256=3f1e1379894944531501a8ccc6b59c57f0c7a00fc136dd933f8a6b0c53515a88
    wasmtime_asset=wasmtime-v41.0.3-aarch64-macos.tar.xz
    wasmtime_sha256=f1db748d63bea4df0181d0170c232e1f423caf5ff816495f0153eb2cf6d57a1d
    wasi_sdk_asset=wasi-sdk-34.0-arm64-macos.tar.gz
    wasi_sdk_sha256=9c59398106b417f8f14913380fdf0097a8cc0ff4af9eb3ce0065a859e88d49e9
    ;;
  Linux-x86_64)
    binaryen_asset=binaryen-version_126-x86_64-linux.tar.gz
    binaryen_sha256=e487e0eac1f02a6739816c617270b033e5d3f8ca90439301fd0286460322fd76
    wasmtime_asset=wasmtime-v41.0.3-x86_64-linux.tar.xz
    wasmtime_sha256=797d0a4f790e79c33ccaf43bfe413f077fff951e3a35145afe7b5a8324f14644
    wasi_sdk_asset=wasi-sdk-34.0-x86_64-linux.tar.gz
    wasi_sdk_sha256=b761e3a0721dbae9c09a0059e5fdb2bf917d1b4a8a7b430fb3b5aafb0984b2c4
    ;;
  Linux-aarch64)
    binaryen_asset=binaryen-version_126-aarch64-linux.tar.gz
    binaryen_sha256=4013cbcee8928abca015884e3f89d01804f6e1d9f40a4ea01dcdd0aba3e609f5
    wasmtime_asset=wasmtime-v41.0.3-aarch64-linux.tar.xz
    wasmtime_sha256=1dd1f69089eeefc3826f38463f8375d6ff2e59684a2a85b44a6622516d0a5677
    wasi_sdk_asset=
    ;;
  *)
    echo "scripts/wasm32-tools.sh supports macOS arm64 and Linux x86_64 and aarch64" >&2
    exit 1
    ;;
esac
wasm_libs_sha256=cd36f319f8f9f9cd08f723d10e6ec2b92f2e44d3ce3b20344b8041386d85c261

# The folder that holds wasm-ld: an installed lld 21, else the one fetched
# from wasi-sdk.
wasm_ld_dir() {
  local candidate
  for candidate in /opt/homebrew/opt/lld@21/bin /opt/homebrew/opt/lld/bin /usr/lib/llvm-21/bin "$tools/wasm-ld"; do
    if [ -x "$candidate/wasm-ld" ]; then
      echo "$candidate"
      return
    fi
  done
}

if [ "${1:-}" = "--env" ]; then
  echo "export PATH=\"$tools/binaryen/bin:$tools/wasmtime:$(wasm_ld_dir):\$PATH\""
  echo "export CRYSTAL_SPEC_WASM32_LIBS=\"$tools/wasm-libs\""
  exit 0
fi

sha256_of() {
  if command -v shasum >/dev/null; then shasum -a 256 "$1" | cut -d' ' -f1; else sha256sum "$1" | cut -d' ' -f1; fi
}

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

mkdir -p "$tools"
fetch binaryen-release "https://github.com/WebAssembly/binaryen/releases/download/version_126/$binaryen_asset" "$binaryen_sha256" -xzf
ln -sfn "binaryen-release/binaryen-version_126" "$tools/binaryen"
fetch wasmtime-release "https://github.com/bytecodealliance/wasmtime/releases/download/v41.0.3/$wasmtime_asset" "$wasmtime_sha256" -xJf
ln -sfn "wasmtime-release/${wasmtime_asset%.tar.xz}" "$tools/wasmtime"
fetch wasm-libs "https://github.com/lbguilherme/wasm-libs/releases/download/0.0.3/wasm32-wasi-libs.tar.gz" "$wasm_libs_sha256" -xzf

if [ -z "$(wasm_ld_dir)" ] && [ -n "$wasi_sdk_asset" ]; then
  wasi_sdk_folder="${wasi_sdk_asset%.tar.gz}"
  fetch wasi-sdk-lld "https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-34/$wasi_sdk_asset" "$wasi_sdk_sha256" -xzf "$wasi_sdk_folder/bin/lld" "$wasi_sdk_folder/lib"
  mkdir -p "$tools/wasm-ld"
  ln -sfn "../wasi-sdk-lld/$wasi_sdk_folder/bin/lld" "$tools/wasm-ld/wasm-ld"
fi
if [ -z "$(wasm_ld_dir)" ]; then
  echo "wasm-ld was not found: install lld 21 (brew install lld@21, or apt install lld-21)" >&2
  exit 1
fi
echo "wasm32 tools are ready in $tools"
