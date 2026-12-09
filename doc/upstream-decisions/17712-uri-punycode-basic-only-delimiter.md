# Upstream #17712: Fix `URI::Punycode.encode` to add the delimiter after basic-only input

- **Upstream PR:** https://github.com/crystal-lang/crystal/pull/17712
- **Upstream commit:** 0247856e3a6fa6c1b3443ccea9c5a2f35b15cd3e (merged 2026-11-20)
- **Decision:** adopt
- **Decided:** 2026-12-09
- **Port:** the HTTP stability lane, as a new commit on its own branch

## What upstream changed

RFC 3492 section 6.3 copies the basic code points to the output, followed by
a delimiter when there was at least one. `URI::Punycode.encode`
(`src/uri/punycode.cr`) returned before writing the delimiter when the input
held only basic (ASCII) code points, so `encode("abc")` gave `"abc"` where the
RFC gives `"abc-"`. Upstream writes the delimiter whenever basic code points
were copied, with a spec.

## Reason

Punycode output must match the RFC so that other implementations decode it
to the same string. Our `src/uri/punycode.cr` is unchanged from the
separation point.

## Compatibility

`URI::Punycode.encode` on input with non-ASCII code points is unchanged.
`encode` on all-ASCII input now ends with `-`, as the RFC specifies.
`URI::Punycode.to_ascii` encodes only labels that hold non-ASCII characters,
so host names it produces are unchanged. The port lane confirms this against
the crystal-conformance suite.
