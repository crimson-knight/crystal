#!/usr/bin/env bash
# Sourced by the release builder and Fork CI. Read expectations only from the
# committed lock. Neither the cache marker nor PATH is an authority for pins.
frontend_lock="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/wasm_frontend.lock"
frontend_platform="$(uname -s)-$(uname -m)"

sha256_of() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | cut -d' ' -f1
  else
    sha256sum "$1" | cut -d' ' -f1
  fi
}

verified_frontend_pin() {
  local tool="$1" executable="$2" pin
  pin="$(awk -v platform="$frontend_platform" -v name="$tool" '
    $1 == platform && $2 == name && NF == 4 { print $4 }
  ' "$frontend_lock")" || return 1
  if [[ ! "$pin" =~ ^[0-9a-f]{64}$ ]]; then
    echo "Missing or ambiguous pin for $frontend_platform $tool" >&2
    return 1
  fi
  if [[ ! -f "$executable" || ! -x "$executable" ]]; then
    echo "Missing executable for $tool: $executable" >&2
    return 1
  fi
  if [[ "$(sha256_of "$executable")" != "$pin" ]]; then
    echo "$tool SHA-256 mismatch: $executable" >&2
    return 1
  fi
  printf '%s\n' "$pin"
}

compress_frontend_modules() {
  local node="$1"
  shift
  verified_frontend_pin node "$node" > /dev/null || return 1
  "$node" "$@"
}

frontend_source_stamp() {
  python3 - "$ACTUAL_BOOTSTRAP_SHA256" "$LLVM_CONFIG_SHA256" "$frontend_lock" "${BASH_SOURCE[0]}" <<'PY'
import hashlib, os, sys

digest = hashlib.sha256()
for pin in sys.argv[1:3]:
    digest.update(pin.encode() + b"\0")

def include(path, label):
    digest.update(os.fsencode(label) + b"\0")
    if os.path.islink(path):
        digest.update(b"link\0" + os.fsencode(os.readlink(path)) + b"\0")
    else:
        with open(path, "rb") as source:
            digest.update(hashlib.sha256(source.read()).digest())

for path in ["Makefile", "bin/crystal", *sys.argv[3:]]:
    include(path, os.path.basename(path))
for root in ["src", "lib"]:
    for directory, dirs, files in os.walk(root):
        dirs.sort()
        for name in sorted(files + [d for d in dirs if os.path.islink(os.path.join(directory, d))]):
            path = os.path.join(directory, name)
            if path != "src/llvm/ext/llvm_ext.o":
                include(path, path)
print(digest.hexdigest())
PY
}

# A cached compiler has to match both the build inputs and its stamped bytes.
# A miss runs the wrapper in a fresh tree with only the approved bootstrap
# available. The original checkout may already have an unrelated .build/crystal.
prepare_frontend_host() {
  local stage="$1" output="$ROOT/.build/crystal" stamp="$ROOT/.build/.crystal-host.stamp"
  local version
  SOURCE_TREE_STAMP="$(frontend_source_stamp)"
  if [[ -f "$output" && -x "$output" && ! -L "$output" && -f "$stamp" && ! -L "$stamp" ]]; then
    BUILT_HOST_BIN_SHA256="$(sha256_of "$output")"
    if [[ "$(cat "$stamp")" == "$SOURCE_TREE_STAMP $BUILT_HOST_BIN_SHA256" ]]; then
      echo "→ Reusing verified host $BUILT_HOST_BIN_SHA256"
      return
    fi
  fi

  echo "→ Building host with $HOST_CRYSTAL for $SOURCE_TREE_STAMP"
  mkdir -p "$stage/host/bin" "$stage/host/spec"
  cp bin/crystal "$stage/host/bin/"
  cp -R Makefile lib src "$stage/host/"
  (
    cd "$stage/host"
    export CRYSTAL_PATH="$PWD/lib:$PWD/src" CRYSTAL_LIBRARY_PATH="$NATIVE_LIB_PATH"
    export CRYSTAL_CONFIG_PATH="$ROOT/src" CRYSTAL_CONFIG_LIBRARY_PATH="$NATIVE_LIB_PATH"
    export CRYSTAL_CONFIG_BUILD_COMMIT="$SOURCE_TREE_STAMP" CRYSTAL_CACHE_DIR="$stage/cache"
    export SOURCE_DATE_EPOCH="$(cat src/SOURCE_DATE_EPOCH)"
    make -B llvm_ext LLVM_CONFIG="$LLVM_CONFIG" CRYSTAL="$HOST_CRYSTAL"
    CRYSTAL="$HOST_CRYSTAL" ./bin/crystal build src/compiler/crystal.cr -o "$stage/crystal" \
      -Dstrict_multi_assign -Dpreview_overload_order -Dwithout_libxml2 \
      -Dwithout_openssl -Dwithout_zlib --threads 2 --no-debug --error-on-warnings
  )
  [[ -f "$stage/crystal" && -x "$stage/crystal" && ! -L "$stage/crystal" ]] || {
    echo "Bootstrap did not produce a host compiler" >&2
    return 1
  }
  version="$("$stage/crystal" --version)"
  if [[ "$version" != "Crystal $(cat src/VERSION) [$SOURCE_TREE_STAMP]"* || "$(frontend_source_stamp)" != "$SOURCE_TREE_STAMP" ]]; then
    echo "Host compiler source stamp mismatch" >&2
    return 1
  fi
  BUILT_HOST_BIN_SHA256="$(sha256_of "$stage/crystal")"
  printf '%s %s\n' "$SOURCE_TREE_STAMP" "$BUILT_HOST_BIN_SHA256" > "$stage/stamp"
  # Both renames are local. An interruption leaves a digest mismatch on the next build.
  python3 - "$stage" "$output" "$stamp" <<'PY'
import os, sys
stage, binary, stamp = sys.argv[1:]
os.replace(os.path.join(stage, "crystal"), binary)
os.replace(os.path.join(stage, "stamp"), stamp)
PY
}
