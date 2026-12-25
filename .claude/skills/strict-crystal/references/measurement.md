# Measuring strict Crystal

## Compare one change at a time

1. Use the same machine, compiler binary, application, dependency pins,
   build flags and worker count for both builds. Record hashes and revisions.
   For a standard library change, verify that the compiler loads each tree's
   sources. Check `crystal-alpha env CRYSTAL_PATH` and the actual resolved
   paths. An installed compiler may select its bundled library in both runs.
2. Measure the **first from-scratch release** first. Start each side with an
   empty cache, fresh output path and no prebuilt helpers. Record any seeds
   that the toolchain supplies. Run and compare the resulting programs.
   Keep warm builds and seeded repetitions in separate rows.
3. On macOS, run this in the example directory, substituting the real entry
   file and matching flags for an application. Read elapsed seconds from
   `real` and peak resident set size (RSS) in bytes from
   `maximum resident set size`. On Linux use GNU time's `-v` and label RSS
   in KiB. For a whole-build limit also sample the compiler and concurrent
   children together. A single process peak misses overlap. Samples can
   miss brief peaks and double-count shared pages.

```sh
run=$(mktemp -d ./release.XXXXXXXX)
CRYSTAL_CACHE_DIR="$run/cache" /usr/bin/time -l \
  crystal-alpha build --release byte_rule.cr -o "$run/byte_rule"
"$run/byte_rule"
```

4. Count typed method copies in a **separate diagnostic run**. Use a fresh
   directory for each revision. This pass sets the release flag for conditional
   code and skips code generation and linking. The census adds work of its own.

```sh
probe=$(mktemp -d ./probe.XXXXXXXX)
CRYSTAL_CACHE_DIR="$probe/cache" CRYSTAL_MEMORY_CENSUS=- CRYSTAL_COPY_CAUSES=1 \
  crystal-alpha build -Drelease --no-codegen byte_rule.cr 2>"$probe/census.log" &&
  grep '^causes  *all typed copies' "$probe/census.log"
```

Read the count on the **causes** row. The **source** row uses a different
population. A missing row means the measurement failed. Neither the number of
methods typed once nor the number of emitted functions is the typed-copy total.
Repeat matched pairs in alternating order to assess noise. Report raw results
and any regressions.

## What the pull requests measured

These are paired results for the reference Amber V2 application on a Mac mini M4.
Each arrow runs from the comparison's own control to its candidate.

| Pull request and measured revision | Count reported | First release | Peak RSS from time (bytes) |
| --- | ---: | ---: | ---: |
| [#434 · Strict Crystal pilot: three hot std areas](https://github.com/crimson-knight/crystal/pull/434), three-file pilot | 38,300 → 38,297 semantic copies | 12.76 → 12.52 s | 1,880,834,048 → 2,009,104,384 |
| [#440 · Extend strict Crystal across hot standard library methods](https://github.com/crimson-knight/crystal/pull/440), batch 11 (`f117e1a3b`) | 37,662 → 35,847 typed copies | 12.24 → 12.46 s | 1,947,402,240 → 1,957,609,472 |
| [#441 · Reduce integer specializations in Hash probing and Array slicing](https://github.com/crimson-knight/crystal/pull/441), rerun of `bc3bb9a09` and `9ebb826a5` | 37,418 → 37,128 typed copies | 10.62 → 10.54 s | 1,712,324,608 → 1,725,579,264 |

**All three comparisons measured fewer copies.** The pilot's faster first
release used more memory. Its seeded medians were 11.356 and 11.396 seconds,
within the reported noise. Batch 11 reduced copies by 1,815 while the first
release took 0.22 seconds longer. Both comparisons started unseeded.

The #441 rerun used an installed ECR seed with empty application caches.
The reviewed revision took 0.08 seconds less and used 13,254,656 more bytes
of peak RSS. The original pair went the other way, from 10.50 to 10.56
seconds. Compare within each pair. These results alone do not establish
a repeatable speedup from reducing typed copies.
