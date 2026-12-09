# Upstream #17711: Fix `URI.parse` to raise `URI::Error` when the port overflows

- **Upstream PR:** https://github.com/crystal-lang/crystal/pull/17711
- **Upstream commit:** bfbd93be4149ca2fed9e57976dacbc40bc72d94c (merged 2026-11-18)
- **Decision:** adopt
- **Decided:** 2026-12-09
- **Port:** the HTTP stability lane, as a new commit on its own branch

## What upstream changed

`URI::Parser` (`src/uri/uri_parser.cr`) summed the port digits into an
`Int32` by hand, so a port longer than `Int32` holds raised `OverflowError`.
Upstream reads the digits with `String#to_i?` and raises
`URI::Error` ("Invalid URI: bad port at character N") when they do not fit,
with a spec.

## Reason

`URI.parse` runs on untrusted input, such as request targets and `Location`
headers. Callers rescue `URI::Error` for a bad URI; an `OverflowError` from
the same input escapes that rescue and can end a request handler or a fiber.
Our `src/uri/uri_parser.cr` is unchanged from the separation point.

## Compatibility

Valid ports parse as before. A port too large for `Int32` raises `URI::Error`
in place of `OverflowError`. `URI::Error` is the error `URI.parse` documents,
so programs that handle bad URIs keep working and now also catch this case.
