# The Mica YAML engine (the default)

`YAML` runs on [Mica](https://github.com/amberframework/mica)'s YAML
parser and emitter. Mica is written in Crystal, and nothing links a C
YAML library. Existing code keeps working unchanged:
`YAML.parse`, `YAML.parse_all`, `YAML::Serializable`, `from_yaml`,
`to_yaml`, `YAML.build`, `YAML::PullParser`, `YAML::Builder`, `YAML::Nodes`
and `YAML::Schema::Core` keep their API and their results.

```console
$ crystal build app.cr
$ otool -L app      # or ldd: no libyaml
```

## Choosing the engine

| Build | YAML engine |
|---|---|
| `crystal build app.cr` | Mica |
| `crystal build -Duse_libyaml app.cr` | libyaml (links `libyaml`) |
| `crystal build -Duse_mica app.cr` | Mica; the flag is accepted so build scripts written while Mica was opt-in keep working |

`-Duse_libyaml` wins over `-Duse_mica`. The regex engine has its own
opt-out, `-Duse_pcre2` (`doc/regex_mica.md`); the two are independent, and
a program built with neither links neither PCRE2 nor libyaml.

Build with `-Duse_libyaml` for libyaml's own readings where they differ
(see "Differences"), or to follow a libyaml newer than 0.2.5. Such a
program needs the libyaml library where it is built and where it runs.

Evidence behind the default (Mica's `docs/yaml.md` and
`docs/benchmarks.md`): yaml-test-suite 402 of 402, 6,000,000 generated
documents compared against libyaml 0.2.5 with 0 disagreements, and
`spec/std/yaml` passing on both engines.

## How Mica reaches the standard library

- `src/crystal/mica/` holds the standard library's one copy of Mica, in
  the `Crystal::Mica` namespace: the regex engine, the YAML pull parser
  and emitter, DEFLATE with zlib and gzip, the encoding engine, and the
  `Mica::Core` files those use, once. `scripts/vendor_crystal_mica.cr`
  generates it from a tagged Mica release (`--tag v0.10.5`): it stops
  unless the tag is the pinned tag object and resolves to the pinned commit
  and tree and the release tarball (`git archive --format=tar.gz
  --prefix=mica-VERSION/`) has the pinned sha256, reads every file from
  that commit, and writes `src/crystal/mica/VENDORED.json` with the tag, tag
  object, commit, tree, tarball sha256 and the sha256 of every file.
  `spec/std/crystal/vendor/mica_vendored_spec.cr` checks the committed files
  against that manifest, and `--check` (run by
  `.github/workflows/vendored-sources.yml`) regenerates the copy from the
  tag and fails on any difference. Nothing there is edited by hand.
- The copy lives in `Crystal::Mica`, apart from the top-level `Mica` an
  application may require as a shard. The script rewrites `module Mica`
  to `module Crystal::Mica` and `::Mica::` to `::Crystal::Mica::`.
- Mica's node API (composer, schema, values) is not vendored: the standard
  library's own `YAML::Nodes`, `YAML::Schema::Core` and `YAML::Any` run on
  the pull parser as they do with libyaml.
- A program built with `-Duse_libyaml` compiles nothing in `src/crystal/mica/yaml/`
  or `src/yaml/mica_engine/`.

The two classes that touch the engine are selected in
`src/yaml/pull_parser.cr` and `src/yaml/builder.cr`:

| Class | `-Duse_libyaml` | Mica (default) |
|---|---|---|
| `YAML::PullParser` | `src/yaml/libyaml/pull_parser.cr` | `src/yaml/mica_engine/pull_parser.cr` on `Crystal::Mica::YAML::PullParser` |
| `YAML::Builder` | `src/yaml/libyaml/builder.cr` | `src/yaml/mica_engine/builder.cr` on `Crystal::Mica::YAML::Emitter` |
| `LibYAML` binding | `src/yaml/libyaml/lib_yaml.cr` | not compiled |

## What stays the same

Mica reads in its libyaml dialect, which follows **libyaml 0.2.5** (the
version applications link today): the same events, the same start and end
marks, the same `YAML::ParseException` messages, lines, columns and
context. Mica's differential campaigns compare the two on millions of
generated documents and require zero disagreements (see Mica's
`docs/yaml.md`). The emitter is a port of libyaml 0.2.5's and writes the
same bytes.

- `spec/std/yaml` passes on both engines (465 examples each).
- `YAML.libyaml_version` returns 0.2.5 on Mica: the dialect the
  engine reads, so version checks written for libyaml see that version.
- The pull parser's nesting guard (`max_nesting`) and alias-to-anchor
  guard are the standard library's own and apply on both engines.
- An `IO` with an encoding set receives the builder's output transcoded,
  as with libyaml.

## Differences

- An `IO` source is read to its end before the first event (libyaml reads
  it in chunks). Events, marks and errors are the same; only the moment
  the `IO` is consumed differs.
- A document that holds a syntax error and, later, a byte that is invalid
  UTF-8 or a forbidden control character: libyaml decodes a block ahead
  and reports the invalid byte; Mica reports the error that comes first in
  the document. Both raise `YAML::ParseException`; the message differs.
- libyaml 0.2.6 (2026-11-20) changed two readings that the engine does not
  follow, because it states 0.2.5: `[? ]` (an explicit key closed by the
  end of a flow sequence) fails as in 0.2.5, where 0.2.6 reads a
  single-pair mapping; and 0.2.6's cap of 1,000 nested collections does
  not exist in the engine. The standard library's own `max_nesting` (512)
  stops deep nesting first on both engines.
- `YAML::Builder` raises `YAML::Error` for a scalar, tag or anchor that is
  not valid UTF-8 at the call that passes it. libyaml fails the same way
  for scalars, but leaves an emitter that reports the earlier event again
  on later calls.
- Speed: over Mica's YAML benchmark corpus, `YAML::PullParser` is 1.89x,
  `YAML.parse_all` 1.61x and `to_yaml` 1.62x as fast as on libyaml on macOS
  arm64; on Linux (aarch64 and x86-64) they are 1.67x to 1.68x, 1.48x to
  1.51x and 1.29x. `to_yaml` is faster than libyaml on every file of the
  corpus (Mica's `docs/benchmarks.md`, "YAML").

## Updating the vendored copy

1. Tag the new Mica release in Mica's repository.
2. Add the tag to `PINS` in `scripts/vendor_crystal_mica.cr`, with
   `git rev-parse <tag>`, `git rev-parse <tag>^{commit}`,
   `git rev-parse <tag>^{tree}` and the sha256 of
   `git archive --format=tar.gz --prefix=mica-<version>/ <commit>`.
3. `crystal run scripts/vendor_crystal_mica.cr -- --tag <tag>`
4. Run the specs the script's header lists, on Mica and on the C
   libraries (`-Duse_pcre2 -Duse_libyaml -Duse_libz -Duse_libiconv`).
