<a href="#install">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="doc/brand/hero-dark.svg">
  <img src="doc/brand/hero-light.svg" width="100%" alt="crystal-alpha: Crystal for agents. Against Crystal 1.22.3 on one Amber web app: 70% faster repeat release builds, 39% faster clean release builds, 60% less memory in a clean debug build. Targets iOS, watchOS, Android, WebAssembly, macOS and Linux.">
</picture>
</a>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="doc/brand/badges-dark.svg">
    <img src="doc/brand/badges-light.svg" width="860" alt="Targets Crystal 1.22.x compatibility · LLVM 21 · wasm32 target · macOS and Linux bottles · Apache-2.0">
  </picture>
</p>

<p align="center">
  <b>crystal-alpha is the Crystal compiler and standard library, maintained here on its own since 2026-12-09.</b><br>
  The goal is compatibility with Crystal 1.22.x. See the <a href="doc/http_tls_opt_in.md">HTTP and TLS differences</a>.
</p>

<br>

## Install

```sh
brew install crimson-knight/agent-crystal/agent-crystal
crystal-alpha --version
```

The formula installs three names for one compiler: `crystal-alpha`, `agent-crystal` and `acrystal`. Homebrew pours a prebuilt bottle on macOS arm64, Linux arm64 and Linux x86_64. If Homebrew 7 asks you to trust the tap first, run `brew trust --tap crimson-knight/agent-crystal`. The checksum-verified installer, the bottles and the release steps are in the [tap's README](https://github.com/crimson-knight/homebrew-agent-crystal#readme).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="doc/brand/crystal-terminal-dark.svg">
  <img src="doc/brand/crystal-terminal-light.svg" width="100%" alt="A terminal: crystal-alpha run hello.cr prints hello from crystal-alpha, then crystal-alpha help lists the commands init, build, clear_cache, docs, env, eval, play, run, spec, tool, watch and version.">
</picture>

## The numbers

### Release and debug builds on an M1 Max

One Amber web app, built by Crystal 1.22.3 and by crystal-alpha 1.22.3-incremental-12 on an Apple M1 Max with 32 GB. Each figure is the middle value of five runs. "70% faster" means the build takes 70% less time. In the picture, "release rebuilds" are release builds repeated with no change, and the memory figure is a clean debug build.

| Build | Crystal 1.22.3 | crystal-alpha | Result |
|---|---|---|---|
| Release, no change | 23.8 s | 7.2 s | **70% faster** |
| Release, small edit | 24.0 s | 13.8 s | 43% faster |
| Release, clean | 29.9 s | 18.1 s | **39% faster** |
| Release, clean, memory | 1,812 MB | 1,407 MB | 22% less |
| Debug, clean | 10.7 s | 7.9 s | 26% faster |
| Debug, clean, memory | 2,218 MB | 881 MB | **60% less** |
| Debug, no change | 4.4 s | 5.0 s | 14% slower |
| Debug, small edit | 4.0 s | 5.1 s | 28% slower |

<details>
<summary>How it was measured</summary>

Both compilers ran the same command, `build src/reference_app.cr -o out`, with `--release` for the release rows. A clean build starts with an empty `CRYSTAL_CACHE_DIR`. "No change" repeats that build with its cache. "Small edit" adds two lines to one controller first. Memory is the peak resident memory of the compiler and its child processes, sampled every 50 ms.

</details>

### Debug builds on an M4 Mac mini

On an M4 Mac mini with 16 GB, the installed crystal-alpha took **20.3% less time on an unchanged build** and **10.2% less time after a one-line edit** than Crystal 1.22.3. It used 7.1% and 18.5% more CPU time, respectively.

| Debug build | Crystal 1.22.3 | crystal-alpha 1.22.3-incremental-12 | crystal-alpha [from source](https://github.com/crimson-knight/crystal/commit/de9c76864d691a156ed82d64e6a5e9103a1d6000) |
|---|---:|---:|---:|
| Clean | 14.218 s | 4.238 s | 4.149 s |
| No change | 3.562 s | 2.839 s | 2.710 s |
| One controller line | 3.217 s | 2.890 s | 2.780 s |

The source build used the same CPU time as stock on an unchanged build (3.54 s) and 12.9% more after the edit (3.60 s versus 3.19 s).

<details>
<summary>How the M4 comparison was measured</summary>

Each time is the median of five runs of `build src/reference_app.cr -o out` on the [reference Amber V2 app in #584](https://github.com/crimson-knight/crystal/issues/584). Each group started with a fresh copy and an empty compiler cache. The next build kept the same files, output path and cache. For the third build, one line in `HomeController#index` set an `X-Benchmark-Edit` response header.

Crystal 1.22.3 and the installed crystal-alpha alternated order. The compiler built from source ran the same five edits in a separate session on the same idle Mac. It used profile-guided optimization and ThinLTO. Both crystal-alpha compilers used an ECR helper prepared before timing. The installed compiler's helper used its default CPU target. The source build's helper used the installer’s `--mcpu generic` setting. CPU time includes user and system time across the build. These are local measurements, unverified by CI.

</details>

## What is in it

| Area | What you get | Guide |
|---|---|---|
| Incremental builds | `crystal-alpha watch` compiles, watches the files the build read, and recompiles when one changes. `build --incremental` saves file fingerprints on disk. Watch mode also keeps parsed files in memory between builds. | [INCREMENTAL_PLAN.md](INCREMENTAL_PLAN.md), one article per phase (`IC_PHASE_*.md`) |
| WebAssembly | Use `--target wasm32-wasi -Dwithout_mt --release` with older bottles, including incremental-10. The [compatibility map](WASM.md) covers compilers built with this branch’s WebAssembly changes, which select `without_mt` automatically. | [WASM_GUIDE.md](WASM_GUIDE.md), [WASM.md](WASM.md) |
| Pure-Crystal libraries | Regex, YAML, text encodings and compression run on [Mica](https://github.com/amberframework/mica); Digest, OAuth and HTTP over TLS run on [Beryl](https://github.com/amberframework/beryl). Programs link no PCRE2, libyaml, zlib, iconv or OpenSSL by default. | [CHANGELOG.md](CHANGELOG.md), [doc/](doc/) |
| Stricter checks | `crystal-alpha tool strict` converts files to strict form from inferred types, so code written by an agent is checked early and reads one way. | [SEPARATION.md](SEPARATION.md) |
| Compatibility, measured | The [crystal-conformance](https://github.com/crimson-knight/crystal-conformance) suite runs Crystal 1.22.x programs on both compilers and compares the results. | [SEPARATION.md](SEPARATION.md) |

> [!NOTE]
> The diagram below shows multi-module builds. Release builds generate a single IR module, then by default split it into partitions so unchanged partitions can reuse compiled objects.

> [!TIP]
> The interpreter is gone. Try `crystal-alpha i` to see the diagnostic. Use `crystal-alpha run FILE` to run a program.

## How an incremental rebuild works

```mermaid
flowchart LR
    save(["Build requested"]) --> parse["Parse input and discover dependencies"]
    parse --> fingerprint{"Cached fingerprints, other inputs,<br/>build settings and output match?"}
    fingerprint -- yes --> keep(["Keep executable and skip<br/>semantic analysis and code generation"])
    fingerprint -- no --> check["Run semantic analysis"]
    check --> modules{"Cached object valid for this module<br/>and its dependencies?"}
    modules -- yes --> reuse["Reuse its object file<br/>no IR generated"]
    modules -- no --> generate["Generate IR,<br/>compile object"]
    reuse --> link(["Link"])
    generate --> link
    classDef step fill:#FBF8F2,stroke:#8A6A1F,color:#23293A
    classDef gold fill:#DAB56E,stroke:#8A6A1F,color:#23293A
    class parse,check,generate,reuse step
    class save,fingerprint,keep,link,modules gold
```

Each stage is a phase with its own article: [watch](IC_PHASE_1_WATCH.md), [cache](IC_PHASE_2_CACHE.md), [parallel parse](IC_PHASE_3_PARALLEL_PARSE.md), [codegen cache](IC_PHASE_4_CODEGEN_CACHE.md), [checker design](IC_PHASE_5_PARALLEL_CHECKS.md), [signatures](IC_PHASE_6_SIGNATURES.md) and [semantic](IC_PHASE_7_SEMANTIC.md).

## Questions

<details>
<summary><b>Is this stock Crystal?</b></summary>
<br>

It began as a fork of upstream Crystal and separated fully on 2026-12-09. The whole tree is maintained here. Upstream is a reference we read; every upstream change enters through a filed decision record ([SEPARATION.md](SEPARATION.md), [doc/upstream-decisions/](doc/upstream-decisions/)).

</details>

<details>
<summary><b>Where is the language reference?</b></summary>
<br>

Start with the upstream [Language Reference](https://crystal-lang.org/reference) and [standard library API](https://crystal-lang.org/api). See [HTTP and TLS differences](doc/http_tls_opt_in.md) for changes to client accessors and protocol support.

</details>

<details>
<summary><b>How do I build it from source?</b></summary>
<br>

Start with [Build and test this fork](.github/CONTRIBUTING.md#build-and-test-this-fork). The [upstream guide](CONTRIBUTING.md#the-compiler-itself) covers prerequisites. See the [Makefile](Makefile) for build targets.

</details>

## Contributing

Discuss your plan on the issue, then link it from your pull request for a fresh review. The steps are in [.github/CONTRIBUTING.md](.github/CONTRIBUTING.md). Something off? [Open an issue](../../issues/new/choose). Help is in [.github/SUPPORT.md](.github/SUPPORT.md), and security problems go privately to [SECURITY.md](SECURITY.md).

## License

Apache License 2.0 ([LICENSE](LICENSE), [NOTICE.md](NOTICE.md)). crystal-alpha is derived from [Crystal](https://crystal-lang.org), created by Manas Technology Solutions and the Crystal contributors. The Crystal authors do not maintain or endorse it.

<br>

<p align="center"><sub>Built and maintained by</sub></p>
<p align="center"><a href="https://agentc.consulting"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="doc/brand/wordmark-dark.png">
  <img src="doc/brand/wordmark-light.png" alt="AgentC Consulting" width="220">
</picture></a></p>
