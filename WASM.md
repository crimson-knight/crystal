# What a wasm32 build can do: the tested map

This is the map an agent reads before writing Crystal for WebAssembly with this
compiler. Every row was measured with a small program, and
`spec/compiler-cli/wasm32-boundary_spec.cr` measures it again: it builds each
row's proof, runs it under wasmtime and in headless Chrome, and fails when a
row's verdict here stops being true. Change a boundary and you change this
file in the same pull request.

**Headline: of 72 measured rows, 47 work on both hosts, 9 work partly or on one host only, and 16 are not supported (10 of those stop the build, so an agent hears about them before anything runs).**

Measured on 2026-12-10 with this branch's compiler (LLVM 21.1.8), Binaryen 126,
wasm-ld from LLD 23.1 (wasi-sdk 34.0), wasm-libs 0.0.3, wasmtime 41.0.3 and
headless Google Chrome 159.0.8154.58, on a Mac Studio (macOS, arm64).

## At a glance

By area: 2 work, 6 work partly, 2 are not supported, and 1 (size and startup) is a measurement.

| Area | Verdict | What decides it |
|---|---|---|
| Fibers and concurrency | partly | Only in `--release` builds; about 510 live fibers; in a browser `sleep` does not wait. |
| Garbage collection and memory | partly | Collects and finalizes; the heap stops near 3.8 GiB with a trap, not an exception. |
| Exceptions | partly | `raise`/`rescue`/`ensure` work; `backtrace` is empty; stack overflow traps. |
| Input, output and files | partly | Only inside preopened directories; no `chmod` or `realpath`; the browser shim has no stdin, rename or delete. |
| Time | partly | UTC only; no named zones. |
| Random numbers | works | |
| Networking | no | No sockets, DNS or `HTTP::Client` (compile-time errors); parsing works. |
| Threads, processes and signals | no | Compile-time errors; use fibers. |
| C bindings and the host | partly | wasi-libc and host-supplied functions work; native libraries without a wasm32 build (libgmp, OpenSSL) do not link. |
| Strings, regular expressions, data formats | works | Regex, encodings, JSON, YAML, gzip and digests are all written in Crystal. |
| Size and startup | measured | A release hello world is 269,089 bytes gzipped (51,661 at the leanest); it starts in about 0.02 s under wasmtime. |

Verdicts: **works** means it does what it does natively; **partly** means it
works up to the limit in the row; **no** means it is not supported, and the row
says how you find out (a compile-time error where we could make one).

## Build it like this

```sh
scripts/wasm32-tools.sh                      # fetch the pinned tools once
eval "$(scripts/wasm32-tools.sh --env)"      # wasm-opt, wasmtime and wasm-ld on PATH
CRYSTAL_LIBRARY_PATH=$CRYSTAL_SPEC_WASM32_LIBS \
  crystal-alpha build app.cr -o app.wasm --target wasm32-wasi --release
wasmtime run -W exceptions=y --dir ./data::/data app.wasm
```

- `crystal-alpha` here means a compiler with this map's changes: one built from
  this branch, or a release made after it.
- `--target wasm32-wasi` is the only flag a program needs. The compiler sets
  `without_mt` itself on this target (there are no threads), so the older
  recipe's `-Dwithout_mt` is no longer needed.
- Ship and test with `--release`. In a build without it the first fiber switch
  traps (see Fibers); a program that never spawns runs either way. A
  `--release` build of a small program takes about 20 seconds on a Mac Studio.
- Leave `-Dwithout_iconv` out unless you need the size: it removes the encoding
  engine (`String#encode` then stops the build with a message) and cuts a hello
  world from 269,089 to 102,566 bytes gzipped. `-Dwithout_zlib` and
  `-Dwithout_openssl` change nothing for programs that do not use them.
- The module uses WebAssembly exception handling (exnref). wasmtime needs
  `-W exceptions=y`; without it the module does not load
  ("exceptions proposal not enabled"). Chrome 159 loads it as is; Node 23.10
  does not (found by Deck Designer, below).
- A browser needs a WASI shim. `samples/wasm/frontend/crystal_wasi.mjs` is the
  fork's own: an in-memory file system with `/` preopened, stdout and stderr to
  callbacks, the clock, `random_get` and `poll_oneoff`.
  `spec/compiler-cli/fixtures/wasm32-boundary/browser/runner.js` shows how a
  page hosts a module with it. The shim lacks some WASI imports
  (`path_rename`, `path_unlink_file` and others), and a module that calls
  `File.rename` or `File.delete` imports them, so with the shim alone
  `WebAssembly.instantiate` fails with a `LinkError`. `runner.js` answers each
  missing import with `ENOSYS` (52), which is what the browser verdicts
  below measure: the call raises at run time and the rest of the module runs.

## Build

| What | wasmtime | Browser | Exact limit | Proof |
|---|---|---|---|---|
| `--target wasm32-wasi` with no other flag | works | works | The compiler sets `without_mt` itself on this target. | `build.target_only` |
| `-Dwithout_iconv` | works | works | Removes the encoding engine: a hello world drops from 269,089 to 102,566 bytes gzipped, and `String#encode` stops the build. | `build.without_iconv` |
| `-Dfrontend_no_fibers` | works | works | No `spawn`; saves about 3 KB gzipped on a hello world, more in large programs. | `build.no_fibers` |

## Fibers and concurrency

| What | wasmtime | Browser | Exact limit | Proof |
|---|---|---|---|---|
| `spawn` and `Fiber.yield` | works | works | Fibers switch through Binaryen's asyncify, on the one thread. | `fibers.spawn_yield` |
| `Channel`, buffered and unbuffered | works | works | | `fibers.channel` |
| `sleep` inside a fiber | works | no | In a browser `sleep` returns at once: the fork's shim answers `poll_oneoff` without waiting, because a page's main thread cannot block. Wait with a host timer instead (an exported `fun` the page calls back). | `fibers.sleep` |
| `select` with `timeout` | works | works | | `fibers.select_timeout` |
| `WaitGroup` | works | works | | `fibers.wait_group` |
| `Mutex#synchronize` across fibers | works | works | | `fibers.mutex` |
| Many live fibers | partly | partly | Each fiber's stack is 8 MiB of linear memory, which ends at 4 GiB: 510 live fibers fit on both hosts (the spec requires at least 500), then `spawn` raises `RuntimeError` ("Cannot allocate new fiber stack ..."). | `crash.many_fibers` |
| Fibers in a build without `--release` | no | no | The first fiber switch traps (`uninitialized element` under wasmtime, `null function` in Chrome). Build with `--release`; issue #107 tracks it. | `debug.fibers` |

## Garbage collection and memory

| What | wasmtime | Browser | Exact limit | Proof |
|---|---|---|---|---|
| Automatic and `GC.collect` collections | works | works | Boehm GC, conservative, one thread. | `gc.collects` |
| Live objects survive collections | works | works | | `gc.roots_survive` |
| `finalize` | works | works | Runs for most objects (199 of 200 here); a finalizer must not switch fibers. | `gc.finalize` |
| `WeakRef` | works | works | | `gc.weak_ref` |
| `GC.stats` | works | works | | `gc.stats` |
| Heap size | partly | partly | wasm32 addresses 4 GiB. Allocating in 16 MiB steps reached 3,872 MiB on both hosts, and the next step trapped (integer divide by zero in the collector) instead of raising, so a program cannot recover from running out. | `memory.total_heap` |

## Exceptions

| What | wasmtime | Browser | Exact limit | Proof |
|---|---|---|---|---|
| `raise` and `rescue` by class | works | works | WebAssembly exception handling (exnref): wasmtime needs `-W exceptions=y`. | `exceptions.raise_rescue` |
| `ensure` | works | works | | `exceptions.ensure` |
| `OverflowError` from arithmetic | works | works | | `exceptions.overflow` |
| `IndexError`, `KeyError` | works | works | | `exceptions.index_and_nil` |
| `raise` and `rescue` inside a fiber | works | works | | `exceptions.in_fiber` |
| `Exception#backtrace` | no | no | Always empty. | `exceptions.backtrace` |
| An unhandled exception | works | works | Prints `Unhandled exception: <message> (<class>)`, runs `at_exit` and exits with status 1, as natively. | `crash.unhandled` |
| An unhandled exception inside a fiber | works | works | Prints `Unhandled exception in spawn: ...` and the program goes on. | `crash.fiber_unhandled` |
| Stack overflow | no | no | Deep recursion traps (`call stack exhausted` under wasmtime after about 16,000 frames of a small method, `RangeError: Maximum call stack size exceeded` in Chrome); it cannot be rescued. | `crash.stack_overflow` |

## Input, output and files

| What | wasmtime | Browser | Exact limit | Proof |
|---|---|---|---|---|
| `STDOUT`, `STDERR` | works | works | In a browser they go to the callbacks the page gives the shim. | `io.stdout_stderr` |
| `STDIN` | works | no | The fork's browser shim answers end of file. | `io.stdin` |
| `ARGV`, `ENV` from the host | works | works | | `io.argv_env` |
| `ENV[]=` | works | works | | `io.env_set` |
| `File.write`, `File.read`, append | works | works | Only under a preopened directory (`wasmtime --dir host::guest`; the browser shim preopens its in-memory `/`). | `files.write_read` |
| `File#seek`, `File#info` | works | works | | `files.seek_info` |
| A path outside every preopened directory | works | works | Raises `File::Error`, as a missing file does. | `files.outside_preopen` |
| `Dir.mkdir`, `Dir.children`, `Dir.exists?` | works | works | | `files.directories` |
| `Dir.mkdir_p` | partly | works | Under wasmtime it raises at `/` when the preopened directory is not `/`; create each level with `Dir.mkdir`. | `files.mkdir_p` |
| `File.rename` | works | no | The fork's browser shim has no `path_rename`. | `files.rename` |
| `File.delete` | works | no | The fork's browser shim has no `path_unlink_file`. | `files.delete` |
| `File.tempfile(dir: ...)` | works | works | Give it a preopened directory. | `files.tempfile` |
| `File.chmod` | no | no | Raises `NotImplementedError`: WASI has no permissions. | `files.permissions` |
| `File.realpath` | no | no | Raises `NotImplementedError`. | `files.realpath` |
| `Dir.current` | works | works | Always `/`. | `files.current_dir` |

## Time and random numbers

| What | wasmtime | Browser | Exact limit | Proof |
|---|---|---|---|---|
| `Time.utc` | works | works | | `time.now_utc` |
| `Time.instant` | works | works | | `time.monotonic` |
| Formatting and parsing | works | works | | `time.format_parse` |
| `Time::Location.local` | partly | partly | Always UTC: the host's zone is not passed in. | `time.local_zone` |
| `Time::Location.load("America/New_York")` | no | no | Raises `InvalidLocationNameError`: no zone database is reachable. | `time.named_zone` |
| `Time::Location.fixed` | works | works | | `time.fixed_offset` |
| `Random::Secure` | works | works | Reads the host's `random_get` (`crypto.getRandomValues` in a browser). | `random.secure` |
| `Random.new(seed)` | works | works | | `random.seeded` |
| `rand` | works | works | | `random.default` |

## Networking

| What | wasmtime | Browser | Exact limit | Proof |
|---|---|---|---|---|
| `URI`, `HTTP::Request` parsing | works | works | Parse what the host hands in; no socket needed. | `network.parse_only` |
| `TCPSocket.new` | no | no | Compile-time error: `wasm32-wasi has no sockets`. | `guard.tcp_socket` |
| `TCPServer.new` | no | no | Compile-time error. | `guard.tcp_server` |
| `Socket::Addrinfo.resolve` (DNS) | no | no | Compile-time error. | `guard.dns` |
| `HTTP::Client` | no | no | Compile-time error. Have the host fetch and pass the bytes in through an imported `fun`. | `guard.http_client` |

## Threads, processes and signals

| What | wasmtime | Browser | Exact limit | Proof |
|---|---|---|---|---|
| `Thread.new` | no | no | Compile-time error: `wasm32-wasi has no threads`. Use fibers. | `guard.thread` |
| `Process.run`, `Process.new`, `Process.exec`, backticks | no | no | Compile-time error: `wasm32-wasi cannot start processes`. | `guard.process_run` |
| `Signal::INT.trap` | no | no | Compile-time error: `undefined constant Signal::INT`. | `guard.signal_trap` |

## C bindings and the host

| What | wasmtime | Browser | Exact limit | Proof |
|---|---|---|---|---|
| A `lib` fun from wasi-libc | works | works | | `c_bindings.libc` |
| A `lib` fun the host supplies (`@[Link(wasm_import_module: "...")]`) | no | works | The wasmtime command line cannot supply one, so the module does not load there (`unknown import`); a page supplies it in the import object. | `import.host_function` |
| `require "big"` (libgmp) | no | no | The build fails at link: wasm-libs has no libgmp. | `link.big_int` |
| `require "openssl"` | no | no | The build fails at link: wasm-libs has no OpenSSL. | `link.openssl` |

## Strings, regular expressions and data formats

| What | wasmtime | Browser | Exact limit | Proof |
|---|---|---|---|---|
| `String`, Unicode case mapping | works | works | | `text.string_unicode` |
| `Regex` | works | works | Mica's engine, written in Crystal; no PCRE. | `text.regex` |
| Number printing and parsing | works | works | | `text.number_format` |
| `String#encode`, `String.new(bytes, encoding)` | works | works | Mica's engine (about 166 KB gzipped of a hello world). | `text.encoding` |
| `String#encode` under `-Dwithout_iconv` | no | no | Compile-time error naming the flag. | `guard.encode_without_iconv` |
| `JSON::Serializable` | works | works | | `text.json` |
| `YAML::Serializable` | works | works | Mica's YAML, no libyaml. | `text.yaml` |
| `Compress::Gzip` | works | works | Mica's deflate, no zlib. | `text.gzip` |
| `Digest::SHA256`, `MD5`, `CRC32` | works | works | No OpenSSL needed. | `text.digest` |
| `Base64` | works | works | | `text.base64` |

## Size and startup

Sizes are of `fixtures/wasm32-boundary/hello.cr` (one `puts`), each built with
the flags in the first column. The spec fails if a build grows past its ceiling,
which is about 10% over what was measured.

| Flags | Bytes | Gzipped bytes | Ceiling (gzipped bytes) | Proof |
|---|---|---|---|---|
| `--target wasm32-wasi --release` | 694,890 | 269,089 | 296,000 | `size.release` |
| `--target wasm32-wasi --release -Dfrontend_no_fibers` | 686,840 | 266,085 | 293,000 | `size.no_fibers` |
| `--target wasm32-wasi --release -Dwithout_iconv` | 367,518 | 102,566 | 113,000 | `size.without_iconv` |
| `--target wasm32-wasi --release -Dwithout_iconv -Dfrontend_no_fibers -Dgc_none --no-debug` | 175,094 | 51,661 | 57,000 | `size.lean` |

Startup: the release hello world runs in 0.02 s under wasmtime once wasmtime has cached its compiled code (0.06 s the first time). In headless Chrome 159 the probe modules (0.7 to 1.3 MB) took 26 to 91 ms from fetching the module to its exit, compiling included (the 4 GiB memory probe took 363 ms).

## Compile-time errors

A program that reaches one of these boundaries does not build, so an agent
hears about it before anything runs. The target's own messages start with
`wasm32-wasi` and name this file:

| Call | Message begins |
|---|---|
| `TCPSocket.new`, `TCPServer.new`, `UDPSocket`, `UNIXSocket`, `Socket.new`, `HTTP::Client`, `Socket::Addrinfo.resolve` | `wasm32-wasi has no sockets: ...` |
| `Thread.new` | `wasm32-wasi has no threads: ...` |
| `Process.run`, `Process.new`, `Process.exec`, backticks | `wasm32-wasi cannot start processes: ...` |
| `String#encode`, `String.new(bytes, encoding)` under `-Dwithout_iconv` (any target) | `String#encode and String.new(bytes, encoding) have no encoding engine under -Dwithout_iconv ...` |

Three more stop the build in the compiler's or the linker's own words:
`Signal::INT` is an undefined constant on wasm32, and `require "big"` and
`require "openssl"` fail to link because wasm-libs has no libgmp or OpenSSL.

## Worked example: Deck Designer

Deck Designer (crimson-knight/deck_designer, deck-designer.agentc.consulting)
runs most of its browser logic as Crystal compiled with this target: 3,582 of
its 5,668 shipped browser lines. Its audit on 2026-12-10 found:

- ten `fun` exports called through one JSON bridge, and fifteen imports, all
  standard WASI;
- a 1,235,490-byte module (303,476 gzipped) that instantiates in 11 to 28 ms in
  headless Chrome 158 and uses 9.9 to 12.9 MiB over its full self-test;
- it relies on exception handling, the collector and `fun` exports, and builds
  with `-Dfrontend_no_fibers`, which saved 21.8 KB gzipped and cut its build from
  200 to 24.6 seconds;
- Node 23.10 cannot load the module (no exnref).

## Keeping this map true

```sh
make crystal
scripts/wasm32-tools.sh
eval "$(scripts/wasm32-tools.sh --env)"      # also sets CRYSTAL_SPEC_WASM32_LIBS
bin/crystal build spec/compiler-cli/wasm32-boundary_spec.cr -o .build/wasm32_boundary_spec
CRYSTAL_SPEC_COMPILER_BIN=.build/crystal .build/wasm32_boundary_spec
```

Each row of the map tables ends with its proof. A proof named like
`fibers.channel` is a line one of the probe programs in
`spec/compiler-cli/fixtures/wasm32-boundary/` prints; `guard.*`, `link.*`,
`crash.*`, `debug.*`, `import.*`, `memory.*` and `build.*` proofs are described
at the top of the spec. The browser half runs when Chrome is installed
(`CRYSTAL_SPEC_CHROME` names another one); fork CI runs the wasmtime half on
every pull request, in its wasm32 job.
