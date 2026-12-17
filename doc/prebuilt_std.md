# Experimental standard library objects

Use the same native compiler and standard library installation for publication and consumption. Build the compiler with a full 40-digit `CRYSTAL_CONFIG_BUILD_COMMIT`. The experiment supports a non-incremental partitioned release with four or more units on macOS or Linux. The default layout remains available by leaving off all the experiment's switches.

## Publish a package

Use an empty working directory and a fresh compiler cache. The example exercises the UTF-8 validator and the portable digest implementation already used by the standard library. The example's SHA-1 operation is a workload. The package pins use SHA-256.

```sh
cat >std.cr <<'CR'
require "digest/sha1"
require "crystal/mica/core"
text = ARGV[0]
puts Crystal::Mica::Core::UTF8.first_invalid_offset(text.to_slice)
puts Digest::SHA1.hexdigest(text)
CR
CRYSTAL_CACHE_DIR="$PWD/publisher-cache" crystal-alpha build std.cr --release \
  --release-units 10 --export-prebuilt-std "$PWD/bundle"
```

The destination must be new. Keep the printed manifest SHA-256 in the trusted release index alongside the exact compiler commit, executable SHA-256, target, flags and LLVM version. Install the bundle read-only, outside the build cache and output tree. The manifest carries the objects with live exports. Treat the package like executable code.

Only `build` accepts the package switches. A publisher omits any slot with no live exports. For example, hardware SHA-1 can leave the portable slot empty. To verify portable compression, add `-Dberyl_portable_hashes` to the publisher, clean split and recipient builds alike. Keep the ordinary release benchmark on its default hardware path.

## Build another application

Set `BUNDLE` to the installed directory and `TRUSTED_SHA256` to the separately authenticated digest. Preserve the toolchain path, target and flags.

```sh
crystal-alpha build src/app.cr --release --release-units 10 --stats \
  --prebuilt-std "$BUNDLE" --prebuilt-std-sha256 "$TRUSTED_SHA256"
```

Only a `prebuilt std: kept` line means the compiler retained a shipped object. A local cache can have other hits. The compiler prints a reason when the package or an individual unit cannot be used and continues compiling from source. To compare against the same object layout with an empty cache, replace the two import options with `--std-units`. Ten total partitions leave eight ordinary partitions and two dedicated ones. Ordinary `--release` is the baseline for overall performance.

## Scope

This experiment shares the independent manifest pin and compiler identity checks with the scaffold cache in [#435](https://github.com/crimson-knight/crystal/pull/435). The std reader accepts its own versioned JSON manifest and imports only native units. The scaffold cache uses a separate format with application-specific records and numbering. Compare these partitioned releases with ordinary `--release`. The scaffold's multi-module O3 timings cover a different build mode.

An opted-in build still runs the full frontend, generates IR, simplifies the whole module, and checks the exact inputs and live exports of the two designated units. Only generation of the final native object can be skipped. A user or shard can reopen a type, including through a macro or an explicit method receiver. The compiler declines reuse for affected units. Unsupported dependency information also declines reuse. A missing pin, bad manifest, altered object or incompatible compiler causes a local rebuild.

Each opted-in build checks the two reserved slots again, even with a warm cache. A refusal invalidates the previous record for that slot before the ordinary partition reader runs. An empty reopening can therefore trigger a rebuild even when it leaves the generated code unchanged. Unrelated partitions retain their usual local cache behavior.
