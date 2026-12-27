# Crystal on WebAssembly GC

The experimental `wasm32-gc` target emits a command module for hosts with WebAssembly GC, reference types, bulk memory and the current exception-handling proposal. The host owns collection. A program uses one of the two preludes at compile time. Use the ordinary prelude for the native reference and `wasm_gc/prelude` for this backend.

## Build and run

Use the compiler built from this checkout. On Linux x86_64, Linux aarch64 and macOS arm64, `--gc-spec` installs Binaryen 126 and Node 25.2.1 after verifying the SHA-256 of each archive.

```sh
scripts/wasm32-tools.sh --gc-spec
eval "$(scripts/wasm32-tools.sh --env)"
bin/crystal spec spec/compiler/codegen_wasm_gc
printf 'puts "hello"\n' > hello.cr
bin/crystal build --target wasm32-gc --prelude wasm_gc/prelude hello.cr -o hello.wasm
```

If an example needs `wasm-opt` or `node` and the tool is missing from `PATH`, the example is pending with an install hint. The fork's compiler slices set `CRYSTAL_SPEC_REQUIRE_WASM_GC=1` so a missing tool fails the example. In-memory checks run either way.

The Linux compiler job sets `CRYSTAL_SPEC_COMPARE_NATIVE=1` to compare stdout and exit status with a native build of the same source. A managed-only example supplies its reason through `native_difference:` and still checks the guest output.

For validation alone, use `scripts/wasm32-tools.sh --gc`. On macOS arm64, `scripts/wasm32-tools.sh --gc-host` installs Node and Chrome Headless Shell 137.0.7151.119 for the host checks.

The modules use `try_table` for exception handling. Older versions such as Node 23.6.0 require `--experimental-wasm-exnref`.

A minimal Node host reads the exact returned bytes, including UTF-8 continuation bytes. Save this as `run.mjs` and run `node run.mjs hello.wasm`.

```js
import {readFileSync, writeSync} from "node:fs"

const module = new WebAssembly.Module(readFileSync(process.argv[2]))
const instance = new WebAssembly.Instance(module, {
  crystal_host: {
    write(fd, bytes, offset, length) {
      const out = Buffer.alloc(length)
      for (let i = 0; i < length; i++) {
        out[i] = instance.exports.bytes_get(bytes, offset + i)
      }
      writeSync(fd, out)
    },
    exit(code) { process.exit(code) }
  }
})
instance.exports._start()
```

The host must terminate the guest when it receives `exit`. Browser hosts can throw a private sentinel and catch it around `_start()`. The write import accepts an i32 file descriptor, a non-null reference to the mutable i8 array, then an i32 offset and length. Standard output is fd 1. Uncaught Crystal errors go to fd 2 with status 1.

## Pipeline

1. `src/compiler/crystal/command.cr` recognizes the target and `codegen/target.cr` identifies the managed environment. `compiler.cr` runs the existing parser and semantic passes. The managed route skips target machine construction and branches before LLVM compilation units and linking.
2. `src/compiler/crystal/codegen_wasm_gc/refusals.cr` checks normalized source positions for unsupported operations. A typed external call has a second guard in `lowering.cr`. A source position belongs to the operation that needs the unavailable feature.
3. `type_planner.cr` registers ancestors before descendants. Concrete references carry a heap type. The engine tests dynamic types with `ref.test`. Fields start at index zero. For a plain scalar struct that can share a mixed union with another struct, field zero can instead hold a reference to the mutable fields. Distinct outer types preserve the dispatch tag. A generated initializer that only assigns fields in order can use `struct.new` directly. Stores make fields mutable, including inherited fields. Scalars use i32, i64, f32 or f64, with packed i8 and i16 storage and signed or unsigned loads. Mixed unions use eqref with a typed box for a scalar. Nil uses a null reference.
4. `lowering.cr` walks cleaned AST nodes and registers functions before visiting their bodies, including recursive calls. `frame.cr` assigns local indices after parameters and tracks active exit targets, yields and cleanups per function. `instructions.cr` resolves a branch to the exact enclosing instruction sequence selected by its semantic target. `numeric.cr` checks integer operations with widening, sign tests or carry checks. `managed_values.cr` handles buffers, inlined yielding methods and closures.
   - Block locals and arguments use the joined types in the block's semantic variable map. Each block entry and each inlined method entry resets its own implicitly nil variables and allocates fresh cells for its captures. Procs created during that entry share those cells. Enclosing variables retain their original storage.
   - Ordinary struct assignments copy the value into its destination. Replacing the same concrete type updates its existing storage, including a nested field. Copies of reference fields preserve reference identity. A direct method takes its argument value at evaluation. Dispatch uses the saved tag to choose the method.
   - A rescue `try_table` covers only the body. When there is an `ensure`, a surrounding `try_table` also covers the rescues and `else`. Normal completion keeps the result of the body, the successful `else` or the selected rescue. A handler with no returning path ends in `unreachable`.
   - A `return`, `break` or `next` crossing an `ensure` evaluates its expression once. An i32 reason selects normal completion, rethrow or continuation through the remaining cleanups, innermost first. A raise in cleanup supersedes the pending action. Exits crossing no cleanup branch directly.
5. `module_builder.cr` groups types in a recursion group, resolves indices and emits the sections in binary order. `binary.cr` provides the byte and signed and unsigned LEB128 encodings. A module start function copies passive data into the packed arrays of immutable string globals with `array.init_data` once per instance. `wat_printer.cr` disassembles the encoded bytes through Binaryen. Unreachable declarations can disappear from this rendering.
6. `backend.cr` validates with Binaryen before writing the output. Release builds request closed-world optimization and validate the transformed bytes. The optimizer skips `remove-unused-brs` because Binaryen 126 otherwise allocates exception objects before successful checks. `scripts/wasm32-tools.sh` supplies Binaryen 126.
7. `src/wasm_gc/prelude.cr` declares the host and buffer primitives and loads the numeric and container implementations. `float.cr` formats Float32 and Float64 for `puts` with Dragon4. It compares integer distances to rounding boundaries in managed UInt32 buffers and sends the shortest decimal to the existing string writer. Only calls that print floats reach the formatter. The string builder doubles from 64 bytes, uses `array.copy` to grow and append, and shares a length-delimited prefix with snapshots. It trims a buffer larger than 256 bytes when less than half full. The small map keeps parallel key and value arrays and uses linear lookup. Every container uses a traced buffer.

## Delayed mixed-union values

A call, yield or exit can evaluate a value before a later argument, block or cleanup changes it. The [same rule](../src/compiler/crystal/codegen_wasm_gc/delayed_use.cr) applies at every such transfer. The compiler keeps a snapshot when the location cannot change or the selected code ignores the payload. Otherwise it can reread only a local, a captured cell, a field, a getter with one target, or an `if` selecting among those locations. It counts assignments inside closures and treats any intervening call as a possible writer to a field or cell. A compatible struct replacement can supply fields in the same order and of the same types. Writes through a receiver require shared storage. Children of a fieldless abstract struct can share identical scalar layouts while retaining separate dispatch tags. A parent that contributes a field keeps it inline, so a cross-member write that would modify a detached copy is refused. If a result depends on reinterpreting another member's bytes, or on a mutable location carried through an inner handler, loop, yielding call, multi-target getter, widened yield or receiver block, compilation stops at that expression. The [examples](../spec/compiler/codegen_wasm_gc/delayed_use_spec.cr) cover both command modes.

## Ladder

The compiler and prelude at `3e72e88a5` produced all 16 modules. Binaryen 126 and wasm-tools 1.264.0 validated each. Node 25.2.1 and Chrome Headless Shell 137.0.7151.119 matched the proof fixtures from `9f83e9c4e` byte for byte with empty stderr and status 0. The size column counts unoptimized module bytes. The [proof ladder](https://github.com/crimson-knight/crystal/pull/515) supplies the independent native fixtures. The tests in `spec/compiler/codegen_wasm_gc/` also probe invalid inputs and transitions.

| Rung | Behavior | Evidence | Bytes |
| --- | --- | --- | ---: |
| 01 | Literal line | Pass | 776 |
| 02 | Checked arithmetic and overflow rescue | Pass | 8,274 |
| 03 | While, conditionals and recursion | Pass | 1,041 |
| 04 | Mutable class instances | Pass | 1,187 |
| 05 | Virtual dispatch | Pass | 1,080 |
| 06 | Nilable and reference unions | Pass | 1,423 |
| 07 | Mixed unions | Pass | 1,315 |
| 08 | Generic specializations | Pass | 991 |
| 09 | Struct assignment | Pass | 1,283 |
| 10 | Yield, break and next | Pass | 1,233 |
| 11 | Independent captured state | Pass | 1,334 |
| 12 | Raise, rescue and ensure | Pass | 1,272 |
| 13 | String building and UTF-8 indexing | Pass | 3,528 |
| 14 | Array growth and bounds | Pass | 3,401 |
| 15 | Hash update and missing lookup | Pass | 4,972 |
| 16 | Retained linked graph under allocation | Pass | 1,558 |

A separate test checks that two closures sharing one captured variable observe each other’s writes and later assignments by the caller. The closure holds a function reference and an environment of managed cells. The release-mode hello module wrote the same line. An uncaught raise wrote only its message and LF on fd 2 and exited 1.

The graph fixture constructed 32,768 chains of 128 links and retained two other links. Both engines printed `255`, `266338304` and `0` on separate lines.

## Limits and next steps

The target is a proof of concept. The [exit and exception examples](../spec/compiler/codegen_wasm_gc/early_exit_spec.cr) cover nested handlers, cleanup on early exits and typed rescue matching. A `while` expression returns its `break` value or nil on exhaustion. A block's `break` supplies the call result and `next` supplies the yield result. A return in an inlined method finishes that call. A return in its attached block leaves the method that contains the block. Captured blocks use `next` to finish the proc.

The [block storage](../spec/compiler/codegen_wasm_gc/block_storage_spec.cr) and [struct value](../spec/compiler/codegen_wasm_gc/struct_value_spec.cr) examples cover escaping captures and nested copies. A plain `while` keeps the enclosing scope's cells across iterations. A concrete generic struct can be copied when its fields have a finite layout. The semantic pass refuses recursive structs.

[Float output](../spec/compiler/codegen_wasm_gc/float_spec.cr) follows `Float::Printer`. Decimal point positions from −3 through 15 use fixed notation. Other finite nonzero values use a signed exponent. Both widths preserve `-0.0` and print `Infinity`, `-Infinity` and `NaN`.

Pointer access to managed data, address-taking, C calls and fiber scheduling are outside this milestone. The backend reports unsupported operations at their source location before writing a module. These include nonliteral constants, executable type bodies, scoped yields, splat block parameters, runtime module and metaclass tests, 128-bit integers, float-to-integer conversions, and values of enum, tuple, static array and pointer types. The compiler resolves aliases and expanded macros before it accepts `sizeof` or `alignof`. Accepted operands are integers up to 64 bits, floats, Bool, Char and Symbol. Object layouts are unavailable. The managed `Buffer(T)` stores engine array elements and cannot accept extra instance fields. Allocation pressure alone does not measure collections or prove a memory bound.

Runtime `responds_to?` and compile-time `has_method?` check the receiver, its class and its ancestors before folding a result. The compiler preserves methods supplied by application types. A missing method on a partial library type or a name supplied only by a managed helper can make the answer unreliable. For example, the compiler can distinguish `String` from `Int32` with `bytesize`, but refuses that query on `Char` and `String::Builder`. For user types the [native name list](../src/compiler/crystal/codegen_wasm_gc/native_methods.tsv) covers inherited class, reference, struct and exception methods such as `Object#to_s`. The specs verify its SHA-256 and compare it with a fresh [native run](../scripts/wasm-gc-native-methods.cr).

The [conversion examples](../spec/compiler/codegen_wasm_gc/conversion_spec.cr) check how accepted values compare with native builds. The same tests check which conversions fail at the source location.

- The backend names each pair of types that it can convert. Using a value as any other type is an error.
- A class value works when the compiler knows the class, as in `Cat.new` or `x = Cat; x.new`. A value that can be one of several classes, or a class or nil, is an error where it arises. This covers unions, families such as `Animal.class`, arrays and fields.
- A proc with a result can be used as `Proc(..., Nil)`, and a proc that never returns can be used with any result type. At a call that requires one signature, the backend wraps the selected callback when its result needs conversion. When choosing an overload, the backend checks the stored signature first. A `Proc(Int32)` in a union with `Proc(Nil)` selects the `Proc(Int32)` overload even when the result-discarding overload is declared first.
- A type test that a wrapped proc would answer differently, such as `is_a?(Proc(Nil))` on a union that also holds a `Proc(Int32)`, is an error.
- A number entering a mixed slot is boxed. A slot expecting `Proc(Nil)?` adapts a callback with a return value on write. In a mixed slot such as `Proc(Nil) | String`, an array, hash or proc parameter retains the incoming callback’s signature. A call after narrowing adapts the callback at that point. Assignment returns the supplied value with its original type.
- A generic module can hold its different concrete implementations. A generic class in a rescue clause matches its concrete instantiations. A boxed boolean keeps its truth value through a module in a union. A closure inside a method on an abstract struct sees the receiver as it was at method entry.
- A method with a block is inlined at its call. A call that reaches a method inside its own inlined body is an error, also through other methods with blocks. Pass a proc as an ordinary argument to recurse.

Four differences from the native library remain. A `KeyError` message does not show the key. `String::Builder#to_s` can be called more than once. An uncaught exception writes its message without a class name or backtrace. The managed prelude declares fewer names, so a program can declare a type that conflicts with the native library, such as `struct Fiber`. A native build refuses it, because `Fiber` is a class there.

1. Compare randomized Float32 and Float64 bit patterns with the native printer.
2. Extend checked arithmetic to additional mixed-width operations and conversions.
3. Expand the container tests to randomized growth, collisions, deletion and iteration and replace the linear map with indexed lookup.
4. Exercise a small browser application under sustained allocation, measuring retained objects, collections and latency separately from compiler memory.

## Scalar and array operations

Logical negation treats only nil and false as falsey. For equal-width integer operands of the same signedness, `//` rounds down and `%` follows the divisor's sign. Both raise `DivisionByZeroError` on zero. Signed `MIN // -1` raises `ArgumentError`, and `MIN % -1` returns zero.

The managed literal expansion reserves capacity and appends initialized values in source order. It supports nested literals and typed empty arrays. `Array#each` reads the current size after each yield, so growth during iteration is visible. A block can skip with `next` or return a value with `break`. A negative Int32 index reads from the end. Assignment takes a UInt32 index, so a negative one is a source error.

`Array#size`, `Hash#size` and `String#bytesize` return `Int32`, matching the
native signatures. This preserves overload selection and lets a size
difference be negative. The managed buffers use `UInt32` for their
internal lengths and offsets.

## Reproduce the render counter

Use the pinned proof fixture and host from commit `9f83e9c4ea29fe4f8a0815aaca4d81d65fab88d8` of `wasmgc/m1-proof`. The commands below expect that revision in `$proof`, a new output directory in `$out`, and the checked Node 25.2.1, Binaryen 126 and wasm-tools 1.264.0 on PATH.

```sh
fixture="$proof/spec/wasm_gc"
bin/crystal build --target wasm32-gc --prelude wasm_gc/prelude -Dwasm_gc_bench --release \
  "$fixture/bench/render.cr" -o "$out/release.wasm"
node scripts/wasm-gc-prepare.mjs "$fixture" "$out/release.wasm" "$out/release-timed.wasm"
node scripts/wasm-gc-allocations.mjs "$out/release-timed.wasm"
```

Omit `--release` for plain output. The adapter checks 2,200 records against the original module. The counter instruments a separate copy and compares every frame with an independent HTML checksum. Counts measure executed allocation instructions before engine optimization. Use only the timed copy for latency measurements.
