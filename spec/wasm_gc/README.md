# WasmGC conformance ladder

Each numbered program is an independent compiler input. The adjacent `.out` is binary stdout captured from `crystal-alpha run` with the standard prelude. Each final native run exited zero and wrote no stderr. Rung 10 uses ordinary mode to exercise `yield` with a nonlocal `break`. The other inputs opt into strict checking.

Run from the checkout root on an arm64 Mac with Ruby, Node and Chrome. The compiler argument points to the **backend checkout's built compiler wrapper**. First verify that its `.build/crystal` is executable and that its version identifies the revision under test. The wrapper can fall back to a bootstrap compiler.

```sh
export WASM32_TOOLS_DIR="$PWD/.wasm32-tools"
scripts/wasm32-tools.sh --gc
scripts/wasm32-tools.sh --gc-host
scripts/wasm32-tools.sh --proof
eval "$(scripts/wasm32-tools.sh --env)"
export CRYSTAL=crystal-alpha
export CRYSTAL_CACHE_DIR="$PWD/.build/ladder-cache"
test -x ../backend/.build/crystal
../backend/bin/crystal --version
ruby spec/wasm_gc/native_spec.rb
ruby spec/wasm_gc/runner_spec.rb
ruby spec/wasm_gc/run_ladder.rb --compiler ../backend/bin/crystal --rung 01 --save .build/hello
ruby spec/wasm_gc/run_ladder.rb --compiler ../backend/bin/crystal
```

The host installer verifies Node 25.2.1 and Chrome Headless Shell 137.0.7151.119. Both support exception references. The earlier `--check-host` mode verifies the preinstalled Node 23.6.0 and Chrome 137.0.7151.120 binaries used for the first literal-only comparison. Set `CHROME` to the browser executable for a separate comparison with another verified installation. The proof tools use wasm-tools 1.264.0 for validation and disassembly. The backend also uses Binaryen 126.

Each repeated `--rung N` selects one number in 1 through 16. The default requests all 16. The runner creates a fresh target for each build and validates before execution. Each engine receives the same bytes and its own fresh instance. The host copies the requested byte range immediately through `bytes_get`. It compares stdout and stderr separately and preserves the full guest exit status. The table reports bytes on disk and gzip level 9. A dash marks a stage that could not run. Status 0 requires all requested rows to pass, 1 means a failed row, and 2 means invalid arguments.

Use a fresh `--save` directory per run. Only validated modules and their WAT are copied there. A saved module still needs two host passes. Inspect the WAT for the relevant managed arrays and structs before making representation claims. The handwritten control creates a temporary compiler stand-in to check the command line and a split write with a nonzero offset. Its intentional failures exercise the diagnostics and exit status. Only the backend compiler can supply a ladder result.

## Refresh a native fixture

Run this in a pool job after reviewing a source change. Compare before accepting any new bytes.

```sh
set -eu
file=spec/wasm_gc/ladder/01_hello.cr
mkdir -p .build
export CRYSTAL_CACHE_DIR="$PWD/.build/native-cache"
/usr/bin/time -l -o .build/native.time crystal-alpha run "$file" >.build/native.out 2>.build/native.err
test ! -s .build/native.err
cmp .build/native.out "${file%.cr}.out"
```

## What each program observes

| Rung | Observable behavior |
| --- | --- |
| 01 | A string literal and final LF |
| 02 | Signed arithmetic, fractional division, Int32 maximum and checked overflow |
| 03 | A branch, loop and recursive factorial from zero to five |
| 04 | Mutation through an alias and a separate instance |
| 05 | Dispatch to a base method and a subclass override |
| 06 | Missing and present references, then two reference types |
| 07 | Negative Int32, String and Nil in one parameter |
| 08 | A generic instantiated with a byte and a reference |
| 09 | A copied struct changes while the original keeps its value |
| 10 | A skipped position and an early exit across a yield |
| 11 | Two independent escaped closures and a repeated call |
| 12 | Cleanup after success and after rescue |
| 13 | Two UTF-8 characters, three bytes, one missing byte |
| 14 | Third insertion into two slots, saved index, last valid and first invalid reads |
| 15 | Insert, replace, absent lookup and stable size |
| 16 | 32,768 chains of 128 links, full checksum and a separately retained tail |

Rung 16 creates allocation pressure. The checksum tests reachability. Counting collections requires separate engine instrumentation.

See [the render comparison](bench/README.md) and [the static browser sample](../../samples/wasm_gc/).
