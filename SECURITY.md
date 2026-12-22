# Security policy

## Reporting a vulnerability

crystal-alpha is maintained here, separately from upstream Crystal, so report to this repository.

Report it privately: [open a private advisory](https://github.com/crimson-knight/crystal/security/advisories/new). Please do not open a public issue or pull request for a vulnerability.

Include the crystal-alpha version (`crystal-alpha --version`), what you did, what happened, and what you expected. We confirm each report, keep you posted while we fix it, and credit you in the advisory unless you would rather not be named.

Email works too: agent_c@agentc.consulting.

## What counts

- The compiler or the standard library does something unsafe with input it should refuse: out-of-bounds reads or writes, malformed input acted on, a bypass of a check in `Crystal::Beryl` (TLS and cryptography) or `Crystal::Mica` (regex, YAML, compression, encodings).
- A release archive, bottle or build step that does not match its published checksum.

A problem that also exists in stock Crystal 1.22.x and that crystal-alpha does not change can go to the Crystal core team too ([security@manas.tech](mailto:security@manas.tech)); tell us as well so we can fix our copy.

## Supported versions

The latest release (see the [releases page](https://github.com/crimson-knight/crystal/releases)) and the `incremental-compilation` branch.
