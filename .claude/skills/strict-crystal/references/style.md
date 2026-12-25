# Crystal style for strict files

Use the [language reference](https://crystal-lang.org/reference/latest/conventions/coding_style.html)
and [standard library API](https://crystal-lang.org/api/latest/) alongside
the surrounding code. The [strict checklist](../SKILL.md) adds explicit type
choices, especially for numeric widths and block signatures.

## Names and layout

- Use PascalCase for types, snake_case for methods, variables and files, and
  SCREAMING_SNAKE_CASE for constants. Keep acronyms uppercase in types and
  lowercase in methods, as in `HTTP` and `from_json`. Name C bindings `LibFoo`.
- Name predicates `ready?` and accessors `size` and `size=`. Use `getter`,
  `setter`, `property`, `getter?` or `property?` as appropriate. Use `!` to
  distinguish a dangerous or raising variant. Preserve established pairs
  such as `[]` and `[]?`. Use sentence case for exception messages.
- Mirror namespaces in paths. `HTTP::WebSocket` lives in
  `src/http/web_socket.cr`. Keep executables in `bin/`. A shard exposes
  `src/<shard_name>.cr` as its entry point. Load standard library files,
  then shards, then relative files using `require "./file"`. A dependency's
  `require "name"` normally resolves to `lib/name/src/name.cr`.
- Use two spaces and let `crystal-alpha tool format` decide layout. Put
  Markdown comments immediately above definitions. Start with a third-person
  present-tense summary such as “Returns the next byte.” Use backticks for
  API names, italics for parameters and fenced examples with `# =>` for results.
  Put `:nodoc:` first on internal public definitions. Start notices with
  `NOTE`, `TODO`, `WARNING` or `DEPRECATED`. Mark deprecated APIs with
  `@[Deprecated]`.

## Values and behavior

- Prefer a small immutable struct or `record` with `copy_with` for values.
  Structs copy by value and can inherit only from abstract structs. Use
  classes for identity, shared state or large objects. For a closed public
  choice prefer an enum with generated predicates and symbol autocasting.
  Use `@[Flags]` for combinable options.
- Declare instance variables directly or through typed constructor parameters.
  Use named arguments with defaults or a record for options. Use `def self`,
  `class_getter` or `extend self` for type-level APIs. Prefer a wrapper or
  module function to reopening a core type in a shard.
- Overload by type when operations differ. Narrow optional values with
  `if value = maybe` and copy an instance variable to a local first. Use
  `[]?`, `try` or `||` when their absence and false semantics fit. Prefer a
  descriptive error to forcing `not_nil!` or a cast. Give a shard an error
  base derived from `Exception` and rescue specific subclasses.
- Match external widths and signedness at API boundaries. Use typed literal
  suffixes for arithmetic. Check the range before converting counts, IDs and
  timestamps. Build strings with interpolation, `String.build` or
  `to_s(io : IO) : Nil`. Stream large output directly to the IO.
- Use `JSON::Serializable` or `YAML::Serializable` on a typed object.
  Map external keys with field annotations and choose `Strict` or `Unmapped`
  when needed. Deserialize with the type's `from_json` or `from_yaml`.
- In ordinary code prefer `yield` for an immediate block. Declare the block
  parameter and its signature. Capture a typed block for storage or a method
  typed once. Use `&.method` for simple forwarding and `with … yield` for
  a scoped DSL. Prefer methods, generics and modules for ordinary behavior.
  Reserve macros for declarative APIs or repetitive generation.
- Keep compile-time flags for platform and build variants. Keep runtime
  settings in the application's configuration and package metadata in
  `shard.yml`. Give libraries a scoped `::Log.for` logger and use lazy log
  blocks. Leave `Log.setup` to the application.
- Coordinate fibers with `spawn` and `Channel`. Keep mutable state local or
  protect shared access with a `Mutex` or appropriate `Atomic` operations.

## Specs and checks

Put `*_spec.cr` files under `spec/` and share `spec/spec_helper.cr`.
Use `describe` for the type, `"#method"` or `".method"` for the operation,
and `context` for conditions. Check values with `should eq`, `be_nil` and
`be_a`, and specific failures with `expect_raises`. Mark unfinished cases
`pending` and remove focused examples before committing.

Use the project's test commands. For a shard with a lockfile, install frozen
dependencies verified by checksum. Run `crystal-alpha tool format --check`
on changed files, the configured linter and `crystal-alpha spec` for the
affected suite. Check for debug calls, forced nil assertions, focused tests,
shared fiber state, naming mistakes and avoidable allocations.
