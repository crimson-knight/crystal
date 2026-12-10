# Upstream #17638: Fix numeric `dns_timeout` on Windows and deprecate it

- **Upstream PR:** https://github.com/crystal-lang/crystal/pull/17638
- **Upstream commit:** 9dc86aa8f267cc26bcdfa14bb11c49de84c9c95c (merged 2026-10-28)
- **Decision:** adopt
- **Decided:** 2026-12-09
- **Port:** the HTTP stability lane, as a new commit on its own branch

## What upstream changed

`TCPSocket.new("localhost", 5432, dns_timeout: 5)` failed to compile on
Windows: the number went unchanged to the IOCP event loop, which takes a
`Time::Span`. Upstream makes the DNS timeout parameters of
`Socket::Addrinfo.resolve`, `.tcp`, `.udp`, `TCPSocket.new` and
`TCPServer.new` take `Time::Span?`, and adds overloads that take a `Number`,
convert it with `.seconds`, and are deprecated
(`src/socket/addrinfo.cr`, `src/socket/tcp_server.cr`,
`src/socket/tcp_socket.cr`).

## Reason

Every event loop then receives the same `Time::Span`, so a call that compiles
on one platform compiles on all of them. `Time::Span` is the one type for a
timeout, which suits the stricter, AI-first direction. Our three socket files
are unchanged from the separation point.

## Compatibility

Calls with a `Time::Span` or `nil` are unchanged. Calls with a number compile
and behave as before on macOS and Linux; they also compile on Windows now.
The one visible difference is a deprecation warning at each numeric call.
The port keeps the numeric overloads so that such programs still compile.
