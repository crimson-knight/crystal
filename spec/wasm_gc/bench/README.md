# Page render benchmark

One render allocates a complete binary tree of 511 views. Each of the 255 parents writes a pair of `ul` tags around its children. Each of the 256 leaves writes an `li` containing the frame's letter, alternating A and B. The builder starts at 64 bytes and writes 4,855 bytes in document order. A 32-bit checksum sums each byte times its one-based position, then the tree and string go out of scope. The Ruby verifier builds its own expected HTML by repeated string doubling and checks every frame, including warmup.

The native and WASI lanes compile [render.cr](render.cr) with optimizations. WASI links the pinned Boehm collector with fibers disabled. [handwritten.wat](handwritten.wat) implements the same shape, uses managed structs and arrays, and grows a packed buffer by copying its live prefix. This is a hand-written comparison. It omits the Crystal runtime and uses a different builder implementation. Its module size and throughput do not predict the compiler's future results.

## Reproduce on the measurement host

Run the following inside one `cluster-pool dispatch --on m4-mini-02 --isolate timing` job from the repository root with a fresh output directory. Use the pinned arm64 macOS toolchain and Ruby 2.6.10. Node 25.2.1 supports the exception reference types emitted by the WASI build. Use the same executable for both WebAssembly lanes.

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

Once the backend supports the program, pass its compiler as the second argument to `build.sh` and append `--compiled` to the measurement command. This explicitly requests a fourth lane from the same source. A compile or execution error fails the command. The two-import WasmGC ABI lacks a clock. In this lane the `wasm_gc_bench` flag switches the timing driver to newline-delimited checksum completions, timestamped by the host. Those intervals include output overhead.

## Reading the measurements

Each lane runs in five fresh processes with rotated ordering. Each process warms up for 200 renders and times 2,000 more. Native and WASI use `Time.instant` around rendering and checksum calculation. The hand-written lane times each exported call from Node. Sample collection excludes module setup and printing the final results. The CSV reports the mean of the two central samples, nearest-rank p99 (sample 1,980), and maximum render latency per process in nanoseconds. Each summary cell is the median of five per-process measurements.

The longest render is a pause proxy that includes application work, scheduling and collection. The benchmark does not isolate collector-only pauses. Peak RSS in bytes comes from macOS `/usr/bin/time -l` for the executing process, including Node in hosted lanes. Build logs are separate. Sizes are executable or module bytes and level-9 gzip bytes. The host runtime, loader and HTML are outside these sizes.
