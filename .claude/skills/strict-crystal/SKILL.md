---
name: strict-crystal
description: Write, migrate, or review Crystal files with crystal-alpha strict mode. Use for type choices, override checks, boundary and transition specs, and measuring compiler specialization.
---

# Strict Crystal checklist

A typed copy is the compiler's version of a method for a particular set of
types. Different receivers, arguments or block results can multiply the copies
of a single definition. Fewer combinations can save compiler memory and time.
Check the whole build before claiming either saving.

## 1. Establish the contract

- [ ] Read the callers, parent signatures, overloads, defaults and specs.
  Include callers outside the main application. Preserve valid public input
  types and caller-specific results. Normalize inputs once at a checked
  boundary when several representations mean the same thing.
- [ ] Follow the [Crystal style guide](references/style.md) for names, files,
  idioms, documentation and specs. Review every changed declaration by hand.
  The compiler can accept a type that is wider than the domain.

## 2. Choose the narrowest correct type

- [ ] State the type of **every parameter, block input and result, method
  return, instance variable and collection element**, including hash keys and
  values. Use one concrete type where one is meant. Replace an untyped
  parameter, `Number`, `Int` or `Int::Primitive` when the contract is narrower.
- [ ] For never-negative integers use the smallest unsigned width that covers
  the full range. A byte fits `UInt8`. A count that can reach 256 needs at
  least `UInt16`. Include the end position and intermediate arithmetic.
  Keep signed types for real negatives such as a −1 sentinel. Validate in
  the original width before narrowing.
- [ ] Choose `Float32` or `Float64` from the required range and precision.
  Use `Char` for one code point, `Bool` for a truth value, `Symbol` for a
  fixed internal tag and `String` for text. Use `Slice(T)` for a view of
  contiguous elements and `Bytes` (`Slice(UInt8)`) for raw bytes.
- [ ] Admit `Nil` only for real absence and a union only for real alternatives.
  Check what each variant means. Instantiate generics with as few distinct
  types as callers need. Share a non-generic helper when its work is
  independent of the element type.

## 3. Opt in and verify

Put `# crystal: strict` on the first line. Save this example as `byte_rule.cr`.
It implements an abstract method and checks both ends of the byte range.

```crystal
# crystal: strict
require "strict"

abstract class ByteRule
  abstract def accepts?(byte : UInt8) : Bool
end

class EndMarker < ByteRule
  @[Override]
  def accepts?(byte : UInt8) : Bool
    byte == 255_u8
  end
end

rule = EndMarker.new
abort "Expected the end marker" unless rule.accepts?(255_u8)
abort "Accepted a zero byte" if rule.accepts?(0_u8)
```

- [ ] Mark a replacement in the same type or an inherited method with the
  same name and argument types with `@[Override]`. This includes abstract
  implementations and matching constructors. Leave a new overload with
  different argument types unmarked. Missing required marks in strict files
  and spurious marks in any file are errors.
- [ ] A strict file automatically types eligible methods against their declared
  signatures. In an ordinary file, put `@[TypeOnce]` on one method to request
  that behavior. Its body must work for every admitted type. Dispatch can
  move to runtime. Different generic receivers can still need separate copies.
  Supply a complete signature, including a typed captured block if needed.
  `initialize` and abstract methods are ineligible. So are methods that
  yield, collect splats, use free type variables or contain macro expressions.
  An explicit invalid request is an error. A strict file can instead warn
  and keep per-caller typing. Preserve required caller-dependent behavior.
- [ ] For stock Crystal, make the [strict shard](../../../compat/strict)
  available as a path dependency named `strict` pointing at `compat/strict`
  in a pinned checkout. Require it before annotations, as above. It declares
  the names for stock Crystal, which treats the marker as a comment and
  applies ordinary typing. On crystal-alpha, `require "strict"` itself opts
  the file in. Run shared specs with both compilers when promising portability.

The fork's help calls this tool `crystal tool strict`. Invoke it with
`crystal-alpha` as shown below. Here the example is both the program and
the file being checked. In a project, use `--entry src/app.cr` for the
program and pass the file it loads as the final argument. Repeat `--entry`
for additional callers. To migrate an existing file, review the preview,
then omit `--dry-run` to write the conversion before running `--check`.

```sh
crystal-alpha tool strict --dry-run --entry byte_rule.cr byte_rule.cr
crystal-alpha tool strict --check --entry byte_rule.cr byte_rule.cr
crystal-alpha tool format --check byte_rule.cr
crystal-alpha run byte_rule.cr
```

Both strict commands should report `byte_rule.cr: unchanged`,
`strict-file warnings in the program: 0 before, 0 after` and
`methods of these files typed once: 1 before, 1 after`. The example exits
silently on success.

- [ ] Review inferred restrictions against the contract. The tool sees only
  reachable callers. Resolve differing types deliberately. Check exit status,
  an unchanged result for **each** file and zero strict warnings. Treat
  `not part of the program` as missing coverage even on exit zero.

## 4. Prove the edges and transitions

- [ ] For each type, accept both legal edges. Reject one step outside each
  bound and missing required input. Test invalid values in a wider or signed
  type so the fixture itself cannot overflow. For the example, compile
  a copy with one extra line at a time. Use `rule.accepts?(256)`,
  `rule.accepts?(-1)` and `rule.accepts?`. Check that
  `crystal-alpha build --no-codegen copy.cr` reports a `UInt8` mismatch
  for the first two and `wrong number of arguments` (given 0, expected 1)
  for the third. In a separate copy, remove `@[Override]` and check for
  `Mark this definition @[Override]`.
  Distinguish a valid byte returning false from an invalid call. Test both
  present and absent cases for optional data.
- [ ] For every grow, rehash, compact, refill, rotate or evict operation,
  check state **before**, **during** and **after** each transition.
  Identify the exact element that triggers it. Check the threshold, inspect
  the moving element and any saved index or pointer, then verify the trigger
  and previous elements immediately, before another write can mask a bug.
  Recompute locations after storage moves. Never dereference a stale pointer.
  In [#441](https://github.com/crimson-knight/crystal/pull/441), insertion
  33 changed the hash mask from 63 to 127. Reusing the old index left
  bucket 127 empty. Checking that bucket immediately caught the fault.
- [ ] Run focused and neighboring specs and exercise a real caller. Prove a
  regression test fails on the old behavior or a deliberate fault. Report
  warnings, skipped cases and any caller changes.
- [ ] [Measure typed copies, first release time and peak RSS](references/measurement.md).
  PRs #434, #440 and #441 measured fewer copies. A faster first release
  remains unproven.
