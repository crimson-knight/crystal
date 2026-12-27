#!/usr/bin/env bash
# Render the pull request's standard library and README with the released
# x86_64 Linux compiler. Its relocatable Homebrew bottle uses LLVM 21.
set -euo pipefail

work="$(mktemp -d "${RUNNER_TEMP:?}/released-docs.XXXXXX")"
trap 'rm -rf "$work"' EXIT
version=1.22.3-incremental-12
bottle="agent-crystal-$version.x86_64_linux.bottle.1.tar.gz"
llvm="libllvm21_21.1.8~++20251221032922+2078da43e25a-1~exp1~20251221153059.70_amd64.deb"

fetch() {
  curl --fail --location --silent --show-error "$1" -o "$work/$2"
  printf '%s  %s\n' "$3" "$work/$2" | sha256sum -c -
}

# Bottle digest in agent-crystal.rb at 53a59bdb9247ebecc950acae783896ae815e26bc.
fetch "https://github.com/crimson-knight/homebrew-agent-crystal/releases/download/agent-crystal-$version/$bottle" \
  "$bottle" 1c08df72c7650f1cceea9d059ebe14550b960cb9349c0c10aaa74dfd74f3de0d
# Signed llvm-toolchain-noble-21 package index, amd64.
fetch "https://apt.llvm.org/noble/pool/main/l/llvm-toolchain-21/$llvm" \
  "$llvm" f1f058fff19f9d711c32b9efe5cd473dd2f0e7d5338d082fa5a25858322048cd

compiler="agent-crystal/$version/libexec/agent-crystal-bin"
tar -C "$work" -xzf "$work/$bottle" "$compiler"
dpkg-deb -x "$work/$llvm" "$work/llvm"
# Use the runner's ELF loader explicitly, as the bottle's interpreter
# path is a Homebrew installation placeholder.
crystal_alpha=(/lib64/ld-linux-x86-64.so.2 --library-path "$work/llvm/usr/lib/x86_64-linux-gnu" "$work/$compiler")
export CRYSTAL_PATH="lib:$PWD/src" CRYSTAL_CACHE_DIR="$work/cache"
"${crystal_alpha[@]}" --version
"${crystal_alpha[@]}" docs src/docs_main.cr --project-name=Crystal \
  --project-version="$(cat src/VERSION)" --source-refname="$(git rev-parse --short HEAD)" \
  --output="$work/rendered"
index="$work/rendered/index.html"
if [[ ! -f "$index" || ! -s "$index" || -L "$index" ]]; then
  echo "::error::documentation build did not produce a regular, nonempty index" >&2
  exit 1
fi
cp -R -P -p doc/ "$work/rendered/"
