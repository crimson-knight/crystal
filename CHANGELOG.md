# Changelog

## crystal-alpha (crimson-knight fork), unreleased

- **Concurrent first builds can share a template helper** (#764). Each
  compiler links its own file and renames it to `macro_run` when complete.
  `Dir.mkdir_p` accepts a directory another process just created and still
  reports a file blocking the path.

  Builds now exit with status 1 and name the requested folder when
  `CRYSTAL_CACHE_DIR` is empty or unusable. Set it to a writable directory
  or unset it to use automatic cache discovery.

- **Ameba builds from its published sources** (#539). A tool that reopens
  `Crystal::Location` as a class gets PCRE2 unless it selects an engine
  explicitly. Ordinary programs keep the eight-byte struct and Mica.
  Use `-Dsyntax_location_class` to select the class before compilation and
  [avoid repeating early macros](doc/regex_mica.md#syntax-tools).

- **`@[Bounds]` states a method's accepted inputs once.** The new built-in
  annotation goes directly above a `def` and names ordinary typed parameters
  (and `returns`): a range for a number, a String's characters, an Array's
  items or the bytes of a `Bytes`; a list of allowed values; `:non_nil` or
  `:nilable`. A limit may name a constant (`1..MAX_PORT`, `-LIMIT..LIMIT`),
  and a rule may name the exception class and message the method raises. The
  compiler checks every declaration, used or not. The annotation declares;
  the method keeps its own guard.

  Upgrade notes: the annotation is `Crystal::MethodBounds`, and `@[Bounds]` names
  it wherever a program has no annotation of its own called `Bounds`. No
  top-level name is taken: your own `Bounds` type or annotation keeps
  working. The standard library's own methods carry no `@[Bounds]` yet.

  A `@[Bounds]` above anything but a method is an error in `crystal build`
  and `crystal docs`. One written inside a method, a `fun`, a constant's value
  or a `typeof` is an error when the compiler types that code: in a method
  nothing calls it goes unreported (#555), and `crystal docs` accepts it.
  Every other annotation behaves as before.

- **Fixed: two types could have one name in the generated code** (#573). A
  generic type and its instance shared a name when the type argument was a
  class with the name of the type variable: with `class Model` and
  `class Builder(Model)`, `Builder` and `Builder(Model)`. The build then
  stopped with "Invalid record", or a method of one ran for the other.
  Private generic types with the same name in two files, and types inside
  private types with the same name in two files, shared a name too, so one
  file could run the other file's method. Each of them now has its own name.
  A symbol names a generic owner without its type variables
  (`*Array(Int32)@Indexable#each` where it was `@Indexable(T)#each`), and so
  does the output of `CRYSTAL_DUMP_TYPE_INFO`. `to_s` and `name` of a type
  print what they printed before.

- **Fixed: a class variable and a constant with the same name shared one
  piece of memory** (#573). A program with `X = [1, 2, ARGV.size]` and
  `@@X : String` in one class stopped with an invalid memory access. The
  symbol of a class variable is now `Foo..x` where it was `Foo::x`. A
  debugger still shows it as `Foo::x`.

- **The LLDB formatter shows the value of a union that holds a private type**
  (#573).

- **LLVM bitcode emission** works with `--no-cache` and
  `--straight-through` (#409). Use `--emit llvm-bc` to save the same
  unoptimized module as a cached native build. A bitcode file that cannot be
  written now ends every build, cached, uncached or `--cross-compile`, with
  status 1, "Could not write output file" and the system's reason. A cross
  build used to exit 0 without the file, and a cached build with a directory
  at the path used to copy into the directory and exit 0.

- **BigInt modulo** now gives the floored remainder for negative primitive
  divisors in both builds (#99). For example, `BigInt.new(-5) % -3` and
  `BigInt.new(-5).unsafe_floored_mod(-3)` now return `-2`, and so does
  `BigInt.new(-5).modulo(-3)`. Crystal 1.22
  returns `-1`; upstream master has the same fix (crystal-lang/crystal#18132).
  Remove any workaround that adjusted the former result.

- **Fork generation** uses `UInt32` in `Thread` and both pthread wrappers
  (#452). Update runtime overlays that copy these fields together. The
  generation still wraps after 2^32 forks along one line of descent.

- **UUID URNs** must use hyphens at all four separators (#455). Replace
  other separators before parsing. `UUID.parse?` returns `nil` for a bad
  separator and `UUID.new` reports its position in the full URN.

## crystal-alpha 1.22.3-incremental-12 (2026-12-24)

1.22.3-incremental-11 with Beryl 0.2.14 in place of 0.2.12 and one repair to
the compiler. The rest of the compiler and of the standard library are those
of 1.22.3-incremental-11, but for one alias named below.

- **Fixed: values of different classes in one collection could answer as the
  same class** (#580). The compiler gives one function to methods that differ
  only in a class they pass around. A method that stores a value into a slot
  of a mixed type (one that can hold a class instance or a pointer and also a
  struct, a number or `nil`) writes the type id of the value, so it must keep
  its own function. Two kinds of method shared one all the same.
  The first stores a class instance through a pointer into such a slot. With
  `module S`, classes `C` and `D` and a struct `B` that include it,
  `[C.new, D.new, B.new] of S` held `C, C, B`: the second element ran `C`'s
  methods and `is_a?(D)` was false. No message at compile time or at run time.
  Affected: a program that puts instances of two or more classes without
  subclasses into an `Array`, `Deque`, `Slice`, `StaticArray`, `Channel` or
  through a `Pointer` whose element type is a module that a struct also
  includes, a union of a class with a struct or a primitive
  (`Base | Int32`), or such a module with `nil` (`S?`). Class instances in
  `Hash` values, a `Set`, tuples and instance variables were stored right, and
  so were collections of a plain class hierarchy (`Array(Base)`).
  The second kind stores a pointer to a class (`Pointer(C)`, `Pointer(D)`)
  into a slot whose type is a module that `Pointer` or `Value` includes. There
  the second pointer came back as a `Pointer(C)`, from a collection and also
  from a `Hash` value, a `Set`, an instance variable or a class variable.
  Affected: a program that includes a module in `Pointer` or `Value` and
  stores pointers to two or more such classes in a slot of that module.
  Both faults are in the code since 1.21.0-incremental-5 and were measured on
  1.22.3-incremental-11. Workaround for older builds: set
  `CRYSTAL_SHARE_OWNER_SHAPES=0` in the environment of the build. From this
  release on, both kinds of method keep their own function; the rest is shared
  as before.

- **Beryl 0.2.14** is a security release for certificate verification. A
  certificate check now counts its work instead of its time, so a slow or
  busy machine gives the same answer, and a peer's certificate chain cannot
  make one check cost more than its budget
  ([GHSA-7w3q-w36p-rx82](https://github.com/amberframework/beryl/security/advisories/GHSA-7w3q-w36p-rx82),
  [GHSA-h667-pq85-8f78](https://github.com/amberframework/beryl/security/advisories/GHSA-h667-pq85-8f78)).
  Names from a peer's certificate are printed on one line, escaped and cut
  at 512 bytes, in error messages and logs
  ([GHSA-wfpq-vx2q-gg5f](https://github.com/amberframework/beryl/security/advisories/GHSA-wfpq-vx2q-gg5f)).
  `HTTP::Client`, `HTTP::WebSocket` and `HTTP::Server#bind_tls` use it
  without a change in your program. A program that compares the printed form
  of a `Crystal::Beryl::Certificates::DistinguishedName` or
  `GeneralName` compares the names with `==` instead. See the
  [fork integration guide](doc/http_tls_opt_in.md#beryl-0214-in-the-fork) and the
  [Beryl 0.2.14 upgrade notes](https://github.com/amberframework/beryl/blob/v0.2.14/CHANGELOG.md#0214-2026-12-23).
  `src/crystal/vendor/` is regenerated from the tag by
  `scripts/vendor_beryl.rb --tag v0.2.14`.

- **Beryl 0.2.13** builds the 64 Edwards25519 base-point window tables in
  place and reads them through a pointer, so the `-O3` startup
  `:const_init` no longer copies 2,560-byte `StaticArray` values; the
  table's type and values are unchanged (amberframework/beryl#258). The
  release also makes wiped keys raise `KeyWiped`, enforces the NIST
  SP 800-38D limits on AES-GCM with 4- and 8-byte tags and non-12-byte
  nonces, refuses `oid_filters` in a ClientHello with `illegal_parameter`,
  raises `ArgumentError` for a non-positive `TLS::Limits` handshake timeout
  and for `TLS::KeySchedule.expand_label` lengths outside 0 through 65,535,
  and returns `UInt32` from the Compatibility AES-CBC/CTR size helpers. See
  the [Beryl 0.2.13 upgrade notes](https://github.com/amberframework/beryl/blob/v0.2.13/CHANGELOG.md#0213-2026-12-18).

- **LLVM.** Our own builds use LLVM 21. The whole test suite runs with
  LLVM 21 on macOS and on Linux, and with LLVM 20 on Linux in every pull
  request. A compiler built with LLVM 16 works, but optimizes a release build
  as one module instead of splitting it; the macOS tests cover LLVM 16 without
  the 30 examples that need the split (named in
  `spec/compiler/needs_llvm_17.txt`). LLVM 17 to 19 are not covered.

- A program that loads the compiler's own syntax (`compiler/crystal/syntax`)
  can read a certificate directory with
  `Crystal::Beryl::Certificates::TrustStore.from_directory`, which is new in
  this copy: `Path` inside the copy is the file path, not the compiler's node
  of that name. This is one alias in `src/compiler/crystal/syntax/ast.cr`; no
  compiler behavior changes.

- Test and workflow files only: the macOS tests run with LLVM 16 and with
  LLVM 21, the compatibility test runs on macOS 26, and the front-end release
  spec no longer depends on when the collector runs (#462).

- A release tag is published only after the tag's own CI run passed on every
  platform, macOS included (`.github/workflows/release.yml`).

## crystal-alpha (crimson-knight fork), through 1.22.3-incremental-11

- **One Mica and one Beryl in the standard library, each from a tagged
  release.** The standard library carried three copies of Mica, each with its
  own `Mica::Core`, at three versions (`Regex::Mica` from v0.2.0,
  `YAML::Mica` and `Crystal::Mica` from two untagged commits). It now carries
  one, `Crystal::Mica` in `src/crystal/mica/`, generated from Mica v0.4.2:
  the regex engine, the YAML pull parser and emitter, DEFLATE with zlib and
  gzip, the encoding engine, and `Mica::Core` once. `Crystal::Beryl` is
  regenerated from Beryl v0.2.12. `scripts/vendor_crystal_mica.cr` and
  `scripts/vendor_beryl.rb` take a tag, stop unless it is the pinned tag
  object, resolves to the pinned commit and tree, and its release tarball
  (`git archive --format=tar.gz --prefix=NAME-VERSION/`) has the pinned
  sha256, and write a manifest naming the tag, tag object, commit, tree,
  tarball sha256 and every file's sha256 (`src/crystal/mica/VENDORED.json`,
  `src/crystal/vendor/BERYL_VENDORED.json`). Specs check the files against
  the manifests offline, and each script's `--check` (run by the
  `Vendored Sources` workflow) regenerates the copy from the tag and fails on
  any difference. Regex and YAML run the same engine code as before. From
  the newer Mica: CRC-32 and Adler-32 pick a kernel for the processor at
  startup on Linux and x86-64 as well as on Apple silicon
  (`-Dmica_generic_kernels` forces the generic bodies), and the UTF-16 and
  CJK legacy encoders and decoders take faster paths. From the newer Beryl:
  `Crystal::Beryl::TLS::Socket#close_write` and `#write_closed?`.

- **Beryl 0.2.12** fixes AES-CTR counter wrap and wipes writable AES-CBC
  output on decryption failure. TLS adds secp384r1 as the last default
  group and warns on `crystal.beryl.tls` for each connection using a
  classical group. ALPN setters now reject empty names and names over
  255 bytes at configuration time. Verifier subclasses that previously
  inherited a trust-anchor declaration must now explicitly declare it
  for the CNSA 2.0 profile. Malformed P-256 share diagnostics now include
  the required length of 65 bytes. The alert remains `illegal_parameter`.
  `TLS::Socket#io` exposes the underlying transport even before acceptance.
  Tests can now supply `instant_source` for the chain verification budget
  and `now_unix_milliseconds` for server ticket issuance and resumption.
  CBC size calculations now raise `ArgumentError` for invalid counts and
  `MessageTooLong` for output exceeding the slice size limit.
  See the [fork integration guide](doc/http_tls_opt_in.md#beryl-0212-in-the-fork).

- **wasm32 programs run about twice as fast where they allocate.** Asyncify
  (the pass that lets fibers switch) assumes any indirect call can switch
  fibers, and Boehm GC and wasi-libc's exit and stdio functions make indirect
  calls, so every function that allocates was instrumented. The compiler now
  leaves those C functions out (`Crystal::Compiler.wasm_asyncify_removelist`)
  and passes the build's optimization level to asyncify as a setting
  (`--optimize-level`, `--shrink-level`), so it optimizes its own
  instrumentation. On the Amber codec benchmark in Chrome on an Apple M4,
  JSON went from 2.5-5.4 times its native arm64 time to 1.0-2.2 times, and
  CBOR from 2.5-3.2 to 1.2-1.7. A finalizer now runs inside the uninstrumented
  collector, so on wasm32 a finalizer that switches fibers (for example, one
  that waits on a `Mutex`, `Channel`, `sleep` or IO while another fiber is
  runnable) stops the program with a FATAL message; see WASM_GUIDE.md,
  "Finalizers".

- The interpreter is removed. `crystal i`, `crystal interactive` and
  `crystal interpret` print one line saying so, point to `crystal run`, and
  exit with status 1. The compiler no longer carries the interpreter or its
  libffi binding (`Crystal::Repl`, `Crystal::FFI`), so no build of it links
  libffi, and the vendored `reply` shard (the REPL line editor) is dropped
  from `shard.yml` and `lib/`. The `interpreter=1` make switch, the
  `-Dwithout_interpreter` flag, the `interpreter_spec` and `crystal-pu` make
  targets, and the standard library's `flag?(:interpreted)` code paths and
  interpreter primitives (`Crystal::Interpreter`) are gone; compiled programs
  build and behave as before. `make interpreter=1` still builds, and the
  variable has no effect.

- **Portable binaries by default.** Without `--mcpu`, code is generated for
  the target's baseline CPU again: `generic` (the x86-64 instruction set)
  for x86_64, `apple-m1` for AArch64 macOS, `generic` (Armv8.0-A) for other
  AArch64 targets. Since 2026-02 (550402b08) the compiler had used the CPU
  of the machine running it, so a binary built on a runner with AVX-512 died
  with an illegal instruction (SIGILL, exit 132) on one without it; Homebrew
  bottles, release archives and macro run seeds all carried the build
  machine's features. The standard library's runtime-dispatched paths
  (Beryl's SHA, AES, AVX2 and AVX-512 code, BigNum's BMI2/ADX kernels,
  Mica's CRC) still run on processors that have them. To keep the old
  host tuning for a program that only runs where it is built, pass
  `--mcpu native`. The object and IR caches key on the effective CPU, so
  switching between the default and `--mcpu native` never reuses objects
  built for the other. On x86-64 the floor is SSE3 rather than plain
  x86-64: the statically linked collector from the agent-crystal keg carries
  one SSE3 instruction (`movddup` in `GC_init_headers`); every x86-64
  processor since about 2005 has it.
- `String#valid_encoding?` (`Unicode.valid?`, which Regex runs on its
  haystack) picks a body compiled for BMI2 at run time on x86-64, so the
  portable default validates as fast as a host-tuned build on Intel
  processors (35% faster than the baseline body on a Xeon 6975P). For
  benches and tests, `-Dunicode_baseline_validation` forces the baseline
  body, alongside `-Dberyl_portable_hashes`, `-Dberyl_portable_ciphers` and
  `-Dbignum_generic_kernels`, which force the portable Beryl and BigNum
  bodies.
- `@[TargetFeature]` functions keep the features given with `--mattr` (and
  those a target always enables) in front of their own. Before, any
  `--mattr` kept such a function from inlining its callees; BigInt
  arithmetic ran 4.9x slower with `--mattr +popcnt` on x86-64.

- `HTTP::Client`, `HTTP::WebSocket` and `HTTP::Server#bind_tls` speak TLS
  through Beryl only. The `-Duse_openssl` opt-out is removed everywhere in
  the HTTP stack: `HTTP::Client::TLSClientContext` is always
  `Crystal::Beryl::TLS::Context::Client` and `HTTP::Server::TLSServerContext`
  is always `Crystal::Beryl::TLS::Context::Server`. A program built with
  `-Duse_openssl` compiles, serves and connects on Beryl, and links no
  OpenSSL through `http`. TLS 1.3 only: a server that stops at TLS 1.2 gets
  an error that says so, and a TLS 1.2 client is refused with the
  protocol_version alert. In a program that requires `openssl` (before or
  after `http`), in every build, `bind_tls` still takes an
  `OpenSSL::SSL::Context::Server`, and `HTTP::Client` and `HTTP::WebSocket`
  still take an `OpenSSL::SSL::Context::Client` as `tls`, running that
  connection on OpenSSL; `client.openssl_tls_context` returns it, and
  `client.tls` stays `Crystal::Beryl::TLS::Context::Client` in every
  program; `client.uses_tls?` says whether a client connects over TLS with
  either context (OAuth and OAuth2 sign with it). Macro checks for `HTTP::Client::TLSContext` read false at top
  level; check `HTTP::Client::TLSClientContext`. OpenSSL setters on `HTTP::Client::TLSClientContext`
  (`verify_mode=`, `add_options`, `ciphers=`) no longer compile; use
  `TLSClientContext.insecure` or pass an OpenSSL context. `require "openssl"`
  and the `OpenSSL` module are unchanged for programs that use them
  directly. Migration table: [doc/http_tls_opt_in.md](./doc/http_tls_opt_in.md).

For information on prior releases, refer to the changelogs in [./doc/changelogs](./doc/changelogs/README.md)
