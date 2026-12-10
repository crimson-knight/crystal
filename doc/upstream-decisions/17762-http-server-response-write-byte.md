# Upstream #17762: Forward `HTTP::Server::Response#write_byte` to its output

- **Upstream PR:** https://github.com/crystal-lang/crystal/pull/17762
- **Upstream commit:** 674ca40bc3e2594695f118161ff3977ee05845f8 (merged 2026-10-31)
- **Decision:** adopt
- **Decided:** 2026-12-09
- **Port:** the HTTP stability lane, as a new commit on its own branch

## What upstream changed

`HTTP::Server::Response` overrode only `IO#write`, so `write_byte` wrapped
each byte in a one-byte slice and went through `write`. Upstream adds
`Response#write_byte`, which passes the byte to the buffered output directly,
with specs (`src/http/server/response.cr`).

## Reason

Response bodies written a byte at a time, as some encoders and template
renderers do, cost one store per byte in place of a slice and a copy. The
change is small and leaves the response's output path as it was. Our
`src/http/server/response.cr` is unchanged from the separation point.

## Compatibility

The bytes written are the same; only the cost per byte changes. The response
output still writes the headers before the first body byte, as it does for
`write`.
