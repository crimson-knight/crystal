# Type worklist snapshots

These three JSON files are acceptance fixtures for the worklist command. The CLI suite reads them on every incremental CI run, validates the schema and ordering, and checks Hash#fit_in_indices at 194 copies across 97 receivers for Amber, 442 across 221 for tier_50 and 472 across 236 for the compiler. Keep the pinned answers tied to these source revisions. To refresh a fixture, analyze the matching input, reproduce its independent counts and update the test and this record together.

These are the first 100 ranked entries of each analysis with all their signatures. The compiler was built from a85f9c7420dd83841f55fe3f323d550f9b629c2e with the Crystal 1.22.3 alpha bootstrap and LLVM 21.1.8. Its SHA-256 was `871f85af8a79cfc05b63cd93429c066588b21185aaba484268a2d91a7dcd89c2`.

| Snapshot | Input | SHA-256 of the input tree or Git commit |
|---|---|---|
| [reference_app](reference_app.json) | 1,124 files | `38b1554a112cdef430702e1ea69a95da8514576a0aefd2e31d88bef6be1c13a2` |
| [tier_50](tier_50.json) | 2,812 files | `466202284a910a48765d6332ee2eb03af64b46d96781c90a6daac0cb1f21ef0a` |
| [compiler](compiler.json) | src/compiler/crystal.cr | `a85f9c7420dd83841f55fe3f323d550f9b629c2e` |

Use the compiler_benchmark trees at `a984c4247d6ebf3684e3cbabb0262c9d198b0a43` and the standard library at `bc3bb9a09622e1040362b6c087031bdf45256b5c` for the two application runs. Set CRYSTAL_PATH to the app's lib and the absolute path to that standard library. Run each from the corresponding project root. For the self-analysis use the compiler checkout's lib and src, its wrapper environment and the Makefile defines.

```sh
crystal-alpha tool type-worklist src/reference_app.cr --release --format json
crystal-alpha tool type-worklist src/sized_app.cr --release --format json
crystal-alpha tool type-worklist src/compiler/crystal.cr --format json --top 100 \
  -Dstrict_multi_assign -Dpreview_overload_order -Dwithout_libxml2 -Dwithout_openssl -Dwithout_zlib
```

The follow-up compiler at `024c8f3c18d5cdd29f6f40f0230d2230840d6323` reproduced the compiler snapshot after the CLI and scope fixes.

The first two full reports contained 7,219 and 17,938 entries. The snapshots preserve their first 100 in rank order. [comparison.tsv](comparison.tsv) compares all 50 rows from [#441](https://github.com/crimson-knight/crystal/pull/441) against both full reports. The first seven columns transcribe #441. The lossless columns show what the tool credits after requiring one primitive that can represent every input. The observed columns count every numeric family as #441 does. The tolerance is zero for the latter comparison.

The lossless columns differ on five method and app pairs. For the reference app the excluded groups are Pointer(UInt8)#+ (13 variants), Pointer(UInt8)#[] (11), Int32#=== (10), and UInt64.new! (6). For tier_50 the excluded group is UInt64.new! (6). Every such group includes both a signed type and UInt128. All their input types remain visible in the signatures. No Crystal integer can cover both full domains. Counting these families as #441 did adds one fewer extra than the number of variants per group.

The tool estimates savings from normalizing callers. Verify semantics and output after each change. Instance allocations round the full target ABI layout to 16 bytes. Generated code costs and runtime populations are unknown in a semantic pass.
