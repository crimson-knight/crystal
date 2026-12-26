# Page render benchmark

One render allocates a complete binary tree of 511 views. Each of the 255 parents writes a pair of `ul` tags around its children. Each of the 256 leaves writes an `li` containing the frame's letter, alternating A and B. The builder writes 4,855 bytes in document order. A 32-bit checksum sums each byte times its one-based position, then the tree and string go out of scope. The Ruby verifier builds its own expected HTML by repeated string doubling and checks every frame, including warmup.

The native and WASI lanes compile [render.cr](render.cr) with optimizations. WASI links the pinned Boehm collector with fibers disabled. [handwritten.wat](handwritten.wat) implements the same shape, uses managed structs and arrays, starts at 64 bytes, and grows a packed buffer by copying its live prefix. This is a hand-written comparison. It omits the Crystal runtime and uses a different builder implementation. Its module size and throughput do not predict the compiler's future results.

## Reproduce on the measurement host

Run the following inside one `cluster-pool dispatch --on m4-mini-02 --isolate timing` job from the repository root with a fresh output directory. Use the pinned arm64 macOS toolchain and Ruby 2.6.10. Node 25.2.1 supports the exception reference types emitted by the WASI build. Use the same executable for all WebAssembly lanes.

```sh
set -eu
export WASM32_TOOLS_DIR="$PWD/.wasm32-tools"
scripts/wasm32-tools.sh --gc-host
scripts/wasm32-tools.sh --proof
scripts/wasm32-tools.sh
eval "$(scripts/wasm32-tools.sh --env)"
node spec/wasm_gc/bench/growth_spec.mjs
ruby spec/wasm_gc/bench/measure_spec.rb
bash spec/wasm_gc/bench/build.sh measurements
ruby spec/wasm_gc/bench/measure.rb measurements
cat measurements/runs.csv
```

For the full comparison, use a checkout with the M1 backend and these fixtures. Pass its compiler as the second argument to `build.sh` in place of the build and measurement steps above. For separate hosts, transfer the two original modules with their source and binary SHA-256 receipts, verify them, and run `prepare.mjs INPUT OUTPUT` for each on the mini.

```sh
bench=spec/wasm_gc/bench
bash "$bench/build.sh" measurements bin/crystal
node "$bench/timing_spec.mjs" measurements/compiled.wasm measurements/release.wasm
ruby "$bench/measure.rb" measurements --compiled
cat measurements/runs.csv
```

The compiler builds the same Crystal program plain and with `--release`. Both original commands print the checksum on every iteration. The ABI has no clock. [prepare.mjs](prepare.mjs) uses pinned wasm-tools to add clock imports to private copies after optimization. In plain mode it brackets the call to `render_page` through the checksum load. In release mode Binaryen inlines the call, so timing starts at the tree construction arguments. The finish callback consumes the checksum directly, replacing decimal formatting and output. The host rejects I/O. The adapter matches the specific M1 lowering at 8a3b09a8c. Check the emitted instructions and update the boundary tests when that lowering changes.

Run a separate warm V8 sample after measurement for each GC variant. The last argument enables the inspector for 24 further batches of 2,200 renders. Count leaf samples by function number to distinguish the two append methods.

```sh
for lane in handwritten compiled release; do
  module=$lane
  if [ "$lane" != handwritten ]; then module=$lane-timed; fi
  node "$bench/run.mjs" "$lane" "measurements/$module.wasm" "measurements/$lane.cpuprofile" > "measurements/$lane-profile.txt"
done
```

## Reading the measurements

Each lane runs in five fresh processes with rotated ordering. Each process warms up for 200 renders and times 2,000 more. Native and WASI use `Time.instant` around rendering and checksum calculation. The hand-written lane times each exported call from Node. Sample collection excludes module setup and printing the final results. The CSV reports the mean of the two central samples, nearest-rank p99 (sample 1,980), and maximum render latency per process in nanoseconds. Each summary cell is the median of five per-process measurements.

The longest render is a pause proxy that includes application work, scheduling and collection. The benchmark does not isolate collector-only pauses. Peak RSS in bytes comes from macOS `/usr/bin/time -l` for the executing process, including Node in hosted lanes. Build logs are separate. Sizes are original executable or command module bytes and level-9 gzip bytes. The host runtime, loader and HTML are outside these sizes.
