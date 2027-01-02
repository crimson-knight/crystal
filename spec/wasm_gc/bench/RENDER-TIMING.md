# M1 page render on a Mac mini M4

**Release took 81.1875 µs at p50, 7.9% less time than plain and 7.67 times the hand-written WasmGC comparison.** Release cut the gzip download from 2,029 to 1,149 bytes. It still took 5.80 times as long as WASI at p50. WASI had the longest single render at 900 µs.

On December 19, 2026 at 20:33 ET, the pool reserved the entire M4 mini for timing after the queue reached zero running and zero waiting. The four implementations ran in five configurations. Each round rotated their order and used a fresh process per configuration. Each process rendered 200 warmups and 2,000 measured pages. **All 55,000 checksums matched** the independent Ruby oracle, alternating 944275942 and 944896358.

One sample covers constructing 511 view objects, walking them, building 4,855 bytes of HTML and computing a position-weighted checksum. Each process reports the mean of the two central durations, nearest-rank p99 at position 1,980 and its maximum. Each summary cell is the median of the five process values. The longest column in the summary is the median of the five maxima.

## Median of five processes

| Lane | Run | Raw B | Gzip B | p50 µs | p99 µs | Longest µs | Peak RSS B |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Native | median | 921032 | 393638 | 6.916 | 34.708 | 37.916 | 4784128 |
| WASI / Boehm | median | 281474 | 82804 | 14 | 19 | 875 | 84525056 |
| Hand-written WasmGC | median | 677 | 479 | 10.583 | 34.667 | 74.084 | 64847872 |
| Compiler plain | median | 5089 | 2029 | 88.125 | 128.084 | 174.791 | 75939840 |
| Compiler --release | median | 2462 | 1149 | 81.1875 | 115.625 | 157.458 | 76005376 |

The longest render is a pause proxy. It includes application work and scheduling. Collector-only pauses were not measured. Peak process RSS includes Node for the WebAssembly lanes. Sizes exclude hosts and HTML. Native and WASI measure the render and checksum with Time.instant. The hand-written module times one render call from Node. Both compiler variants measure the same in-memory work with clock callbacks around the generated instructions. All lanes exclude decimal formatting and output.

## Where V8 spent time

Separate warm Node 25.2.1 processes sampled 52,800 further renders each at a requested interval of 100 µs. Each share counts the samples whose innermost frame was that function, divided by **all** samples in the profile, including host work and GC. The profiles cover the entire loop, including label changes and clock callbacks. V8 gives a Wasm function offset here. Source links identify the operations emitted in that function. Samples cannot separate individual instructions or work inlined into a caller.

### Three largest release costs

| Release frame and byte offset | Samples of 24,704 | Source and comparison |
|---|---:|---|
| Append HTML bytes, `#func6` at 1457 | 8,101 (32.79%) | [String::Builder#<<](https://github.com/crimson-knight/crystal/blob/8a3b09a8ccf3291c16a51c70643051d69ad2d938/src/wasm_gc/string.cr#L50-L55) reads one byte at a time. Binaryen folded [Array#<<](https://github.com/crimson-knight/crystal/blob/8a3b09a8ccf3291c16a51c70643051d69ad2d938/src/wasm_gc/array.cr#L23-L29) into this loop, including capacity checks, writes and checked increments. The hand-written module copies tags directly with `array.init_data`. |
| Render driver and inline checksum, `#func3` at 484 | 5,467 (22.13%) | The driver contains the checksum loop. [lowering.cr](https://github.com/crimson-knight/crystal/blob/8a3b09a8ccf3291c16a51c70643051d69ad2d938/src/compiler/crystal/codegen_wasm_gc/lowering.cr#L296-L307) dispatches checked arithmetic and boxes conversions. The emitted loop widens, multiplies, adds, checks overflow and constructs numeric structs. Hand-written Wasm uses i32 locals and packed loads. This share includes driver overhead. |
| Copy the buffer, `#func8` at 1875 | 3,970 (16.07%) | [Buffer#resized](https://github.com/crimson-knight/crystal/blob/8a3b09a8ccf3291c16a51c70643051d69ad2d938/src/wasm_gc/prelude.cr#L95-L104) copies the live prefix element by element. The caller was append for 2,497 samples and the driver for 1,472, with one under the recursive writer. The [final snapshot](https://github.com/crimson-knight/crystal/blob/8a3b09a8ccf3291c16a51c70643051d69ad2d938/src/wasm_gc/array.cr#L62-L64) accounts for the driver's copy. The hand-written builder grows with `array.copy` and hashes its live prefix directly. |

The next function, [String#byte_at](https://github.com/crimson-knight/crystal/blob/8a3b09a8ccf3291c16a51c70643051d69ad2d938/src/wasm_gc/string.cr#L10-L12), took 3,755 samples (15.20%). The release profile names above retain the original function numbers. The two clock imports shift the corresponding executable indices to 8, 5 and 10. Offsets disambiguate them.

**Plain compiler** had 31,842 samples. [Buffer#resized](https://github.com/crimson-knight/crystal/blob/8a3b09a8ccf3291c16a51c70643051d69ad2d938/src/wasm_gc/prelude.cr#L95-L104) at 3279 led with 10,776 (33.84%). [Array#<<](https://github.com/crimson-knight/crystal/blob/8a3b09a8ccf3291c16a51c70643051d69ad2d938/src/wasm_gc/array.cr#L23-L29) at 2832 took 7,230 (22.71%). The `_start` driver at 465 took 5,171 (16.24%), including calls generated through [lowering.cr](https://github.com/crimson-knight/crystal/blob/8a3b09a8ccf3291c16a51c70643051d69ad2d938/src/compiler/crystal/codegen_wasm_gc/lowering.cr#L313-L317) and label selection via [String#==](https://github.com/crimson-knight/crystal/blob/8a3b09a8ccf3291c16a51c70643051d69ad2d938/src/wasm_gc/string.cr#L31-L38). The separate builder append at 2393 took 1,935 samples (6.08%).

**Hand-written WasmGC** had 4,029 samples. The recursive writer took 2,577 (63.96%), the JS-to-Wasm entry frame 535 (13.28%), tree construction 350 (8.69%) and reserve 310 (7.69%). V8 attributed 2.38% of hand-written samples, 2.02% of plain and 1.98% of release to GC. Compare shares within their own profiles. The shorter hand-written run yielded fewer samples.

## What ran

The [M1 backend](https://github.com/crimson-knight/crystal/blob/8a3b09a8ccf3291c16a51c70643051d69ad2d938/src/compiler/crystal/codegen_wasm_gc/backend.cr#L17-L28) at `8a3b09a8c` produced both command modules on the Studio from the same source. The compiler executable was a non-release bootstrap. The release **program** went through Binaryen 126 with `--closed-world -O3`. Native and wasm32-wasi used crystal-alpha 1.22.3-incremental-11 with `--release`. WASI used Boehm with fibers disabled. Node reported its experimental WASI API warning. These are render timings for this fixture. They do not measure cold Amber application builds.

The original compiler commands use `puts` to provide a correctness oracle. Private timing copies add two clock imports after optimization. The start callback immediately precedes the plain render call or the inlined tree construction in release. Finish consumes the unboxed checksum in place of decimal conversion and two writes. The host rejects any I/O. Both copies matched all 2,200 original records. Decoding and reversing the function index shift confirmed the same instructions in the measured spans and every other function. The harness removed 39 plain and 36 release output instructions. Clock and JS boundary overhead remains in the measured calls.

Download sizes use the original executable or module and level-9 gzip. For clarity, the separate instrumented files with generated names weighed 8,514 / 2,631 bytes raw / gzip for plain and 4,250 / 1,679 for release. Maximum RSS comes from macOS `/usr/bin/time -l` on each fresh process. The memory figures include startup, warmup and reporting.

## Individual runs

| Lane | Run | Raw B | Gzip B | p50 µs | p99 µs | Longest µs | Peak RSS B |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Native | 1 | 921032 | 393638 | 6.959 | 35.084 | 48.75 | 4784128 |
| Native | 2 | 921032 | 393638 | 6.833 | 33.792 | 36.083 | 4784128 |
| Native | 3 | 921032 | 393638 | 7 | 33.167 | 36 | 4784128 |
| Native | 4 | 921032 | 393638 | 6.875 | 34.708 | 37.916 | 4784128 |
| Native | 5 | 921032 | 393638 | 6.916 | 34.959 | 37.958 | 4784128 |
| WASI / Boehm | 1 | 281474 | 82804 | 13 | 22 | 900 | 84377600 |
| WASI / Boehm | 2 | 281474 | 82804 | 14 | 20 | 870 | 84525056 |
| WASI / Boehm | 3 | 281474 | 82804 | 14 | 19 | 879 | 84541440 |
| WASI / Boehm | 4 | 281474 | 82804 | 14 | 18 | 866 | 84606976 |
| WASI / Boehm | 5 | 281474 | 82804 | 13 | 18 | 875 | 84508672 |
| Hand-written WasmGC | 1 | 677 | 479 | 10.583 | 34.625 | 72.292 | 64864256 |
| Hand-written WasmGC | 2 | 677 | 479 | 10.875 | 35.042 | 76.834 | 64847872 |
| Hand-written WasmGC | 3 | 677 | 479 | 10.792 | 34.667 | 72.917 | 64847872 |
| Hand-written WasmGC | 4 | 677 | 479 | 10.583 | 34.791 | 76.917 | 64831488 |
| Hand-written WasmGC | 5 | 677 | 479 | 10.542 | 34.458 | 74.084 | 64946176 |
| Compiler plain | 1 | 5089 | 2029 | 87.833 | 126.833 | 186.958 | 75874304 |
| Compiler plain | 2 | 5089 | 2029 | 88.4585 | 130.208 | 179.333 | 75956224 |
| Compiler plain | 3 | 5089 | 2029 | 86.6875 | 128.041 | 174.791 | 75972608 |
| Compiler plain | 4 | 5089 | 2029 | 88.25 | 128.084 | 162.25 | 75939840 |
| Compiler plain | 5 | 5089 | 2029 | 88.125 | 132.542 | 164.333 | 75890688 |
| Compiler --release | 1 | 2462 | 1149 | 80.6665 | 115.25 | 180.917 | 75890688 |
| Compiler --release | 2 | 2462 | 1149 | 78.792 | 115.333 | 162.042 | 76021760 |
| Compiler --release | 3 | 2462 | 1149 | 83.542 | 117.084 | 145.25 | 76038144 |
| Compiler --release | 4 | 2462 | 1149 | 81.1875 | 115.625 | 135.333 | 76005376 |
| Compiler --release | 5 | 2462 | 1149 | 83.625 | 116.417 | 157.458 | 75972608 |

See [reproduction commands](README.md).
