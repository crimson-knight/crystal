# Crystal in the browser

Serve this directory from a static HTTP server. Open its root in a browser with WasmGC support. The page loads `hello.wasm`, displays its actual byte count and output, and checks the native stdout and exit code. **Run again** fetches a fresh instance.

The checked-in 155-byte module came from [the literal fixture](../../spec/wasm_gc/ladder/01_hello.cr) and compiler revision `cae3a6a815feb639dba36918e6e657e4dd6093c2`. Its SHA-256 is `b35b7dfcbb016e0a3fc5323fad3a635cd3476961dd81c57ec57ad887b71cee19`. The compiled program uses a GC-managed byte array for the string. This example covers literal output.

Reproduce from the repository root with the [proof tools](../../spec/wasm_gc/README.md) on PATH, the backend checkout built at that revision and a new output directory.

```sh
set -eu
ruby spec/wasm_gc/run_ladder.rb --compiler ../backend/bin/crystal --rung 01 --save .build/demo-check
cmp samples/wasm_gc/hello.wasm .build/demo-check/01_hello.wasm
```
