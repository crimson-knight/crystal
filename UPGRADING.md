# Upgrading

This guide provides instructions for upgrading Crystal from one release to the next.
Upgrades must be run sequentially, meaning you should not skip minor/major releases while upgrading.

Crystal commits to a backwards-compatibility guarantee that code should continue
to work with all future minor releases of the same major release series.

Still, even bug fixes introduce changes that may break existing code in some edge cases.
We're only listing the most relevant changes here that could have a relevant impact.

The [changelogs](./doc/changelogs/README.md) contain more information about all changes in
a specific release.

## Opting in to a prebuilt scaffold cache

Ordinary builds keep their existing behavior. Re-export prototype bundles with
a compiler built with the full 40-character `CRYSTAL_CONFIG_BUILD_COMMIT`.
The compiler also checks its executable SHA-256, version, LLVM version, target
triple, effective flags and the SHA-256 of the project root's nonempty
`shard.lock`. Run both commands from their respective project roots.

```sh
crystal-alpha build src/app.cr -O3 -Drelease --incremental --export-prebuilt-cache /tmp/new-bundle
crystal-alpha build src/app.cr -O3 -Drelease --incremental --stats \
  --prebuilt-cache /opt/scaffolds/app --prebuilt-cache-sha256 "$TRUSTED_MANIFEST_SHA256"
```

Export needs a new directory under an existing parent. Publish the printed
manifest digest in the trusted build recipe separately from the download.
A bundle contains executable code. Obtain the pin from the publisher through
a trusted channel and verify the archive before unpacking it. Keep the
bundle read-only, separate from the compiler's writable cache and outputs.
This includes the default cache selected from the environment. On macOS
the output also reserves its `.dwarf` and `.dwarf.tmp` companions.

The directory and digest can also be set with `CRYSTAL_PREBUILT_CACHE` and
`CRYSTAL_PREBUILT_CACHE_SHA256`. Each explicit CLI value wins over its
environment variable. Use matching native partitioned `--release` builds or
incremental multi-module builds with IR skipping enabled. Multi-module
export requires a manifest written by that build. With either cache option,
an impossible release partition count or an unsafe overlap stops the build
before allocating partitions or writing to the bundle. A missing pin, incompatible or damaged
bundle, unsupported mode or populated local program cache prints the reason
and continues with ordinary compilation. Export errors stop the command.
A verified seed supplies candidates. See `--stats` for actual reuse.

A successful incremental export or import leaves a `portable_paths` marker in
the local program cache. Later incremental edits keep relative debug paths
without another import. Use a fresh `CRYSTAL_CACHE_DIR` with both options and
environment variables unset to return to ordinary absolute debug paths.

On macOS, portable debug links set `ZERO_AR_DATE=1` for the linker so
copying an object cannot change its timestamp in the executable's debug
map. For a byte comparison, build at identical recipient paths with an
empty local cache in both runs. Use a fresh export as the clean control
for portable debug builds. With `--no-debug`, an ordinary clean build
also gives a matching control.

## Crystal 1.13

- `CRYSTAL_LIBRARY_RPATH` and the `preview_win32_delay_load` feature flag have
  been removed. Individual DLLs can be explicitly delay-loaded with the MSVC
  toolchain by using `/DELAYLOAD` as a linker flag. Similarly RPATH can be added
  with GCC or Clang toolchains by adding `-Wl,-rpath`.

## Crystal 1.9

- The implementation of the comparison operator `#<=>` between `Big*` (`BigDecimal`,
  `BigFloat`, `BigInt`, `BigRational`) and `Float` (`Float32`, `Float64`) number types
  is now nilable. When invoking these comparisons, `Nil` values must be handled.
