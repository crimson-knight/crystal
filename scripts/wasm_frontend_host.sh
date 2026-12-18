#!/usr/bin/env bash
# Sourced by the release builder and Fork CI. Read expectations only from the
# committed lock. Neither the cache marker nor PATH is an authority for pins.
frontend_script_dir="$(cd "${BASH_SOURCE[0]%/*}" && pwd)"
frontend_lock="$frontend_script_dir/wasm_frontend.lock"

# The signed system shell and Perl are the bootstrap trust base. Verify
# the exact reviewed roster, including the launchers and the CLT programs
# behind them, before looking up or executing the remaining build tools.
verify_frontend_host_tools() {
  /usr/bin/perl -MDigest::SHA=sha256_hex -e '
    use strict;
    use warnings;
    my ($lock, $expected) = @ARGV;
    open my $fh, "<", $lock or die "missing host tool inventory: $!\n";
    my $text = do { local $/; <$fh> };
    die "host tool inventory SHA-256 mismatch\n" unless sha256_hex($text) eq $expected;
    my %seen;
    for (split /\n/, $text) {
      next if /^#/;
      my ($path, $version, $pin) = split;
      die "bad host pin: $_\n" unless $pin =~ /^[a-f0-9]{64}$/ && !$seen{$path}++;
      die "missing executable $path\n" unless -f $path && -x $path;
      open my $file, "<", $path or die "$path: $!\n";
      my $actual = Digest::SHA->new(256)->addfile($file)->hexdigest;
      die "$path ($version) SHA-256 mismatch\n" unless $actual eq $pin;
    }
    print "Verified ", scalar(keys %seen), " pinned host executables\n";
  ' "$1" 3286341be5612981d271d63f475c7ab91dd117ded00dcb28d423c751b1037b22
}

claim_frontend_build() {
  mkdir "$1" 2>/dev/null || {
    echo "Frontend build directory already claimed or unavailable: $1" >&2
    return 1
  }
}

# Binaryen prints one expression per line. A fiber-free reactor can
# rewind memory between calls only with a static table and the ABI stack
# pointer as its sole mutable global. Data segments must stay available.
audit_frontend_checkpoint() {
  LC_ALL=C awk '
    /^\(module/ { modules++ }
    /^ +\(memory / { memories++ }
    /\(global .*\(mut / {
      globals++
      if ($0 !~ /\(mut i32\) \(i32.const [0-9]+\)/) bad++
    }
    /\((table\.(set|grow|fill|copy|init)|memory\.init|data\.drop|elem\.drop)[ )]/ { bad++ }
    /\(import .*\((memory|table|global) / { bad++ }
    END {
      if (modules != 1 || memories != 1 || globals != 1 || bad) {
        print "incompatible checkpoint ABI", modules, memories, globals, bad > "/dev/stderr"
        exit 1
      }
      print "Verified reactor checkpoint ABI"
    }
  '
}

frontend_platform="${frontend_platform:-$(uname -s)-$(uname -m)}"

sha256_of() {
  if [[ -x /usr/bin/perl ]]; then
    /usr/bin/perl -MDigest::SHA -e 'open my $f, "<", $ARGV[0] or die $!; print Digest::SHA->new(256)->addfile($f)->hexdigest, "\n" ' "$1"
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

frontend_git_head() {
  if [[ -e .git ]]; then
    git rev-parse --verify HEAD
  else
    printf '%s\n' "${GIT_HEAD_SHA:-exported-tree}"
  fi
}

# Recompute both identities immediately before publication. A build from
# an exported tree has no Git client state, so it uses the supplied SHA.
verify_frontend_sources() {
  local current head
  current="$(frontend_source_stamp)" && head="$(frontend_git_head)" &&
    [[ -n "$current" && "$current" == "$SOURCE_TREE_STAMP" && -n "$head" && "$head" == "$FRONTEND_GIT_HEAD" ]] || {
      echo "frontend source generation changed during release" >&2
      return 1
    }
}

frontend_source_stamp() {
  python3 - "$ACTUAL_BOOTSTRAP_SHA256" "$LLVM_CONFIG_SHA256" "$frontend_lock" "$frontend_script_dir/wasm_frontend_host.lock" "${BASH_SOURCE[0]}" <<'PY'
import hashlib, os, sys

digest = hashlib.sha256()
for pin in [*sys.argv[1:3], os.getcwd(), os.environ.get("NATIVE_LIB_PATH", ""), os.environ.get("LLVM_CONFIG", "")]:
    digest.update(pin.encode() + b"\0")

def include(path, label):
    digest.update(os.fsencode(label) + b"\0")
    if os.path.islink(path):
        if not os.path.realpath(path).startswith(os.getcwd() + os.sep):
            raise ValueError("host source symlink leaves tree: " + path)
        digest.update(b"link\0" + os.fsencode(os.readlink(path)) + b"\0")
    else:
        with open(path, "rb") as source:
            digest.update(hashlib.sha256(source.read()).digest())

for path in ["Makefile", "bin/crystal", *sys.argv[3:]]:
    include(path, os.path.basename(path))
def fail_scan(error):
    raise error

for root in ["src", "lib"]:
    for directory, dirs, files in os.walk(root, onerror=fail_scan):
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
      version="$("$output" --version)"
      if [[ "$version" == "Crystal $(cat src/VERSION) [$SOURCE_TREE_STAMP]"* ]]; then
        echo "→ Reusing verified host $BUILT_HOST_BIN_SHA256"
        return
      fi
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

# Bind the integration suite to the two absolute paths being certified.
test_frontend_modules() {
  local release="$1"
  shift
  CRYSTAL_FRONTEND_COMMAND_WASM="$release/crystal-frontend.wasm" \
  CRYSTAL_FRONTEND_REACTOR_WASM="$release/crystal-frontend-reactor.wasm" \
    "$@"
}

# Stage all products before changing the prior release. Retire the old
# certificate and encodings before any module replacement. The manifest
# moves last, so interruption cannot certify a partially installed pair.
publish_frontend_release() {
  python3 - "$1" "$2" <<'PY'
import os, sys
from pathlib import Path
stage, output = map(Path, sys.argv[1:])
modules = ["crystal-frontend.wasm", "crystal-frontend-reactor.wasm"]
encodings = [module + suffix for module in modules for suffix in [".gz", ".br"]]
manifest = "wasm-build-manifest.json"
files = [manifest, *encodings, *modules, "crystal-frontend"]
for name in files:
    item = stage / name
    if not item.is_file() or item.is_symlink() or not item.stat().st_size:
        sys.exit("incomplete frontend release: " + name)
    existing = output / name
    if existing.is_symlink() or (existing.exists() and not existing.is_file()):
        sys.exit("invalid frontend destination: " + name)
previous = stage / "previous"
previous.mkdir()
try:
    for name in files:
        if (output / name).exists():
            os.replace(output / name, previous / name)
    for name in reversed(files):
        os.replace(stage / name, output / name)
except OSError:
    for name in files:
        if not (stage / name).exists() and (output / name).exists():
            os.replace(output / name, stage / name)
    for name in reversed(files):
        if (previous / name).exists():
            os.replace(previous / name, output / name)
    raise
PY
}
