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

A later argument, block or cleanup can write a value after the program evaluates it but before the caller uses it. Dispatch chooses a method using the original tag. The compiler then applies [one decision](../src/compiler/crystal/codegen_wasm_gc/delayed_read.cr) to arguments, receivers, yielded values, exits and handler results.

- A snapshot holds a newly produced value, an unobserved payload’s tag or a value that intervening code cannot change. The [effect check](../src/compiler/crystal/codegen_wasm_gc/delayed_use.cr) recognizes a closed set of expressions. It checks every child of a quiet expression and all possible sources of a conditional. For a handler or a simple forwarding block, it must prove that every source is separate from every possible write. An intervening yield requires a whole-body check before treating an uncaptured local as fixed.
- A live read can use a local, a captured cell, a field, a single-target getter or an `if` selecting one of those locations. The original, intermediate and final representations must agree. The compiler checks each containing struct, including the implicit receiver. A rescue variable and a declaration with an initializer both write their bindings. A call can change a field or captured cell.
- A compatible struct replacement can supply fields in the same order and of the same types. Writes through a receiver require shared storage. Children of a fieldless abstract struct can share identical scalar layouts while retaining distinct tags. A parent that contributes a field keeps it inline.
- A proc literal at the call site has a known body. An indirect call can reach a different body on the next loop iteration. If a payload would be safe only when ignored, the compiler checks the position against every emitted closure before publishing the module. An unrelated closure reading that position can make the check fail.

The compiler points to the pending expression if it cannot prove a safe transfer. Examples include a replaced struct enclosing a field, an incompatible payload, a write during a widening return and an opaque yielding body whose result may alias a changed field. The [driver examples](../spec/compiler/codegen_wasm_gc/delayed_use_spec.cr) cover both command modes. The [compiler tests](../spec/compiler/wasm_gc_delayed_read_spec.cr) check each AST node class and compare the decision with writes to the original locations.

Each file loaded with `require` has its own top-level locals. If the
caller sets `counter = 11` and the required file sets `counter = 22`,
the caller still sees 11 afterward. A proc in the required file shares
that file's binding. Requiring the same file again keeps the first
load's effects and runs its statements only once.

## Ladder

The compiler and prelude at `2256eccee` produced all 16 modules. Binaryen 126 and wasm-tools 1.264.0 validated each. Node 25.2.1 and Chrome Headless Shell 137.0.7151.119 matched the proof fixtures from `9f83e9c4e` byte for byte with empty stderr and status 0. The size column counts unoptimized module bytes. The [proof ladder](https://github.com/crimson-knight/crystal/pull/515) supplies the independent native fixtures. The tests in `spec/compiler/codegen_wasm_gc/` also probe invalid inputs and transitions.

| Rung | Behavior | Evidence | Bytes |
| --- | --- | --- | ---: |
| 01 | Literal line | Pass | 779 |
| 02 | Checked arithmetic and overflow rescue | Pass | 8,277 |
| 03 | While, conditionals and recursion | Pass | 1,044 |
| 04 | Mutable class instances | Pass | 1,190 |
| 05 | Virtual dispatch | Pass | 1,083 |
| 06 | Nilable and reference unions | Pass | 1,426 |
| 07 | Mixed unions | Pass | 1,318 |
| 08 | Generic specializations | Pass | 994 |
| 09 | Struct assignment | Pass | 1,286 |
| 10 | Yield, break and next | Pass | 1,236 |
| 11 | Independent captured state | Pass | 1,337 |
| 12 | Raise, rescue and ensure | Pass | 1,275 |
| 13 | String building and UTF-8 indexing | Pass | 3,531 |
| 14 | Array growth and bounds | Pass | 3,404 |
| 15 | Hash update and missing lookup | Pass | 4,975 |
| 16 | Retained linked graph under allocation | Pass | 1,561 |

A separate test checks that two closures sharing one captured variable observe each other’s writes and later assignments by the caller. The closure holds a function reference and an environment of managed cells. The release-mode hello module wrote the same line. An uncaught raise wrote only its message and LF on fd 2 and exited 1.

The graph fixture constructed 32,768 chains of 128 links and retained two other links. Both engines printed `255`, `266338304` and `0` on separate lines.

## Limits and next steps

The target is a proof of concept. The [exit and exception examples](../spec/compiler/codegen_wasm_gc/early_exit_spec.cr) cover nested handlers, cleanup on early exits and typed rescue matching. A `while` expression returns its `break` value or nil on exhaustion. A block's `break` supplies the call result and `next` supplies the yield result. A return in an inlined method finishes that call. A return in its attached block leaves the method that contains the block. Captured blocks use `next` to finish the proc.

The [block storage](../spec/compiler/codegen_wasm_gc/block_storage_spec.cr) and [struct value](../spec/compiler/codegen_wasm_gc/struct_value_spec.cr) examples cover escaping captures and nested copies. A plain `while` keeps the enclosing scope's cells across iterations. A concrete generic struct can be copied when its fields have a finite layout. The semantic pass refuses recursive structs.

[Float output](../spec/compiler/codegen_wasm_gc/float_spec.cr) follows `Float::Printer`. Decimal point positions from −3 through 15 use fixed notation. Other finite nonzero values use a signed exponent. Both widths preserve `-0.0` and print `Infinity`, `-Infinity` and `NaN`.

Pointer access to managed data, address-taking, C calls and fiber scheduling are outside this milestone. The backend reports unsupported operations at their source location before writing a module. These include nonliteral constants, executable type bodies, scoped yields, splat block parameters, runtime module and metaclass tests, 128-bit integers, float-to-integer conversions, and values of enum, tuple, static array and pointer types. The compiler resolves aliases and expanded macros before it accepts `sizeof` or `alignof`. Accepted operands are integers up to 64 bits, floats, Bool, Char and Symbol. Object layouts are unavailable. The managed `Buffer(T)` stores engine array elements and cannot accept extra instance fields. Allocation pressure alone does not measure collections or prove a memory bound.

Runtime `responds_to?` and compile-time `has_method?` inspect the requested receiver before the compiler folds the result. A method on a class that includes a module says nothing about the module’s own declarations. The compiler recognizes application methods. It accepts a missing name on application types only after checking their ancestors and the native root methods, including metaclasses. For example, `Reference.unsafe_construct` is inherited by user classes. The compiler refuses a missing library answer at the query unless it has an exact native control for that receiver.

The [native catalog](../src/compiler/crystal/codegen_wasm_gc/native_methods.tsv) contains those root methods and verified negative answers for integer `bytesize` and `String#call` in both kinds of query. The container finalization controls apply only at runtime. A user query about `finalize` takes the ordinary path. A separate internal marker identifies the compiler's own constructor check. The [specs](../spec/compiler/codegen_wasm_gc/refusals_spec.cr) check the catalog version, SHA-256 and output of a [fresh generation](../scripts/wasm-gc-native-methods.cr). The prelude also reserves the native `Box(T)` declaration and its required field. Its C pointer bridge is unavailable.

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
