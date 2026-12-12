<a href="#install">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="doc/brand/hero-dark.svg">
  <img src="doc/brand/hero-light.svg" width="100%" alt="crystal-alpha: Crystal that rebuilds only what changed. A faceted gold gem assembles facet by facet beside three labels: incremental builds, wasm32, pure-Crystal TLS. Install with brew install crimson-knight/agent-crystal/agent-crystal.">
</picture>
</a>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="doc/brand/badges-dark.svg">
    <img src="doc/brand/badges-light.svg" width="860" alt="Crystal 1.22.x programs run unchanged · LLVM 21 · wasm32 target · macOS and Linux bottles · Apache-2.0">
  </picture>
</p>

<p align="center">
  <b>crystal-alpha is the Crystal compiler and standard library, maintained here on its own since 2026-12-09.</b><br>
  A program that compiles and runs on Crystal 1.22.x compiles and runs the same on it.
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

## What is in it

| Area | What you get | Guide |
|---|---|---|
| Incremental builds | `crystal-alpha watch` compiles, watches the files the build read, and recompiles when one changes. `build --incremental` saves file fingerprints on disk. Watch mode also keeps parsed files in memory between builds. | [INCREMENTAL_PLAN.md](INCREMENTAL_PLAN.md), one article per phase (`IC_PHASE_*.md`) |
| WebAssembly | `--target wasm32-wasi` builds modules for wasmtime, wasmer and browsers. [WASM.md](WASM.md) is a tested map: each row has a proof that a spec runs again, so the map cannot drift. | [WASM_GUIDE.md](WASM_GUIDE.md), [WASM.md](WASM.md) |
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
    save(["File saved"]) --> fingerprint["Fingerprint files<br/>(what changed?)"]
    fingerprint --> parse["Parse changed files<br/>in parallel"]
    parse --> check["Type-check<br/>read-only phases in parallel"]
    check --> modules{"Cached object valid for this module<br/>and its dependencies?"}
    modules -- yes --> reuse["Reuse its object file<br/>no IR generated"]
    modules -- no --> generate["Generate IR,<br/>compile object"]
    reuse --> link(["Link"])
    generate --> link
    classDef step fill:#FBF8F2,stroke:#8A6A1F,color:#23293A
    classDef gold fill:#DAB56E,stroke:#8A6A1F,color:#23293A
    class fingerprint,parse,check,generate,reuse step
    class save,link,modules gold
```

Each stage is a phase with its own article: [watch](IC_PHASE_1_WATCH.md), [cache](IC_PHASE_2_CACHE.md), [parallel parse](IC_PHASE_3_PARALLEL_PARSE.md), [codegen cache](IC_PHASE_4_CODEGEN_CACHE.md), [parallel checks](IC_PHASE_5_PARALLEL_CHECKS.md), [signatures](IC_PHASE_6_SIGNATURES.md) and [semantic](IC_PHASE_7_SEMANTIC.md).

## Questions

<details>
<summary><b>Is this stock Crystal?</b></summary>
<br>

It began as a fork of upstream Crystal and separated fully on 2026-12-09. The whole tree is maintained here. Upstream is a reference we read; every upstream change enters through a filed decision record ([SEPARATION.md](SEPARATION.md), [doc/upstream-decisions/](doc/upstream-decisions/)).

</details>

<details>
<summary><b>Where is the language reference?</b></summary>
<br>

crystal-alpha keeps Crystal's language and standard library API, so the [Language Reference](https://crystal-lang.org/reference) and the [standard library API](https://crystal-lang.org/api) apply.

</details>

<details>
<summary><b>How do I build it from source?</b></summary>
<br>

The root [CONTRIBUTING.md](CONTRIBUTING.md) and [Makefile](Makefile) describe building the compiler and running its specs. Releases are source archives pinned by SHA-256; the tap's formula builds from one.

</details>

## Contributing

Work starts from an issue you claim with `/claim`; every pull request links it and gets a fresh reviewer. The steps are in [.github/CONTRIBUTING.md](.github/CONTRIBUTING.md). Something off? [Open an issue](../../issues/new/choose). Help is in [.github/SUPPORT.md](.github/SUPPORT.md), and security problems go privately to [SECURITY.md](SECURITY.md).

## License

Apache License 2.0 ([LICENSE](LICENSE), [NOTICE.md](NOTICE.md)). crystal-alpha is derived from [Crystal](https://crystal-lang.org), created by Manas Technology Solutions and the Crystal contributors. The Crystal authors do not maintain or endorse it. The README art is built by `doc/brand/source/`.

<br>

<p align="center"><sub>Built and maintained by</sub></p>
<p align="center"><a href="https://agentc.consulting"><picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/AgentC-Consulting/.github/main/brand/wordmark-dark.png">
  <img src="https://raw.githubusercontent.com/AgentC-Consulting/.github/main/brand/wordmark-light.png" alt="AgentC Consulting" width="220">
</picture></a></p>
