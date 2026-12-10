# Upstream #17997: Fix use byte offset in `HTTP::Request#hostname`

- **Upstream PR:** https://github.com/crystal-lang/crystal/pull/17997
- **Upstream commit:** b15557de125fb648afb9efa70c194edd62f535e7 (merged 2026-11-22)
- **Decision:** adopt
- **Decided:** 2026-12-09
- **Port:** the HTTP stability lane, as a new commit on its own branch

## What upstream changed

`HTTP::Request#hostname` (`src/http/request.cr`) found the `]` of an IPv6
literal and the `:` before the port with `String#index`, a character index,
and then cut the `Host` header with `String#byte_slice`, which takes a byte
index. Upstream uses `String#byte_index` for both, and adds a spec with a
non-ASCII host.

## Reason

A `Host` header that holds a multi-byte character before the port gives a
wrong host name, so the server reads a host the client did not send. Request
routing by host must read the header exactly. Our `src/http/request.cr` is
unchanged from the separation point, so the fix applies as written.

## Compatibility

For ASCII `Host` headers, which is every valid one, the result is unchanged.
Only headers with multi-byte characters change, from a wrong slice to the
correct one.
