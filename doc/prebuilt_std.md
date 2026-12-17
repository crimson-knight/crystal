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

The destination must be new. Keep the printed manifest SHA-256 in the trusted release index alongside the exact compiler commit, executable SHA-256, target, flags and LLVM version. Install the bundle read-only, outside the build cache and output tree. The manifest itself carries both objects. Treat the package like executable code.

## Build another application

Set `BUNDLE` to the installed directory and `TRUSTED_SHA256` to the separately authenticated digest. Preserve the toolchain path, target and flags.

```sh
crystal-alpha build src/app.cr --release --release-units 10 --stats \
  --prebuilt-std "$BUNDLE" --prebuilt-std-sha256 "$TRUSTED_SHA256"
```

Only a `prebuilt std: kept` line means the compiler retained a shipped object. A local cache can have other hits. The compiler prints a reason when the package or an individual unit cannot be used and continues compiling from source. To compare against the same object layout with an empty cache, replace the two import options with `--std-units`. Ten total partitions leave eight ordinary partitions and two dedicated ones. Ordinary `--release` is the baseline for overall performance.

## Scope

An opted-in build still runs the full frontend, generates IR, simplifies the whole module, and checks the exact inputs and live exports of the two designated units. Only generation of the final native object can be skipped. A user or shard can reopen a type, including through a macro or an explicit method receiver. The compiler declines reuse for affected units. Unsupported dependency information also declines reuse. A missing pin, bad manifest, altered object or incompatible compiler causes a local rebuild.

Each opted-in build checks the two reserved slots again, even with a warm cache. A refusal invalidates the previous record for that slot before the ordinary partition reader runs. An empty reopening can therefore trigger a rebuild even when it leaves the generated code unchanged. Unrelated partitions retain their usual local cache behavior.
