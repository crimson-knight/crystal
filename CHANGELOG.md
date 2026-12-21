# Changelog

## crystal-alpha (crimson-knight fork), unreleased

- **UUID URNs** must use hyphens at all four separators (#455). Replace
  other separators before parsing. `UUID.parse?` returns `nil` for a bad
  separator and `UUID.new` reports its position in the full URN.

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
  `src/crystal/vendor/` is regenerated from the tag by
  `scripts/vendor_beryl.rb --tag v0.2.13`.

- **`@[Bounds]` states a method's accepted inputs once.** The new built-in
  annotation goes directly above a `def` and names ordinary typed parameters
  (and `returns`): a range for a number, a String's characters, an Array's
  items or the bytes of a `Bytes`; a list of allowed values; `:non_nil` or
  `:nilable`. A limit may name a constant (`1..MAX_PORT`, `-LIMIT..LIMIT`),
  and a rule may name the exception class and message the method raises. The
  compiler checks every declaration, used or not, including a default that
  lies outside its bound. `crystal docs` shows a Bounds section per field,
  and the new `crystal tool bounds-specs FILE -o FILE_spec.cr --openapi
  FILE.json` writes boundary specs (each accepted edge, each neighbor one
  step outside with the exact error, wrong types, nil and missing
  arguments) and OpenAPI 3.1 schema fragments. The annotation declares; the
  method keeps its own guard, and the generated spec fails when the guard
  disagrees. See `crystal tool bounds-specs --help` and
  `doc/man/crystal-tool-bounds-specs.adoc`.

  Upgrade notes: the top-level name `Bounds` is reserved for the annotation,
  so an application's own top-level `Bounds` type moves into a namespace
  (inside it, the bare name `Bounds` still means your type). An annotation
  written where no declaration takes it (above a statement, inside a method
  body, a constant's value or a `typeof`, at the end of a file) used to be
  dropped unread; its name is now looked up, so a misspelled or missing
  annotation there is an "undefined constant" error. Macro text inside a
  method, a fun, a constant's value or a `typeof`, and the text of a macro
  called by name from there, is checked without expanding it, so an
  annotation in that text has its name written out: `@[{{ name }}]` there is
  an error that says so.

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
