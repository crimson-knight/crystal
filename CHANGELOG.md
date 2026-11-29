# Changelog

## crystal-alpha (crimson-knight fork), unreleased

- `HTTP::Client`, `HTTP::WebSocket` and `HTTP::Server#bind_tls` speak TLS
  through Beryl only. The `-Duse_openssl` opt-out is removed everywhere in
  the HTTP stack: `HTTP::Client::TLSClientContext` is always
  `Crystal::Beryl::TLS::Context::Client` and `HTTP::Server::TLSServerContext`
  is always `Crystal::Beryl::TLS::Context::Server`. A program built with
  `-Duse_openssl` compiles, serves and connects on Beryl, and links no
  OpenSSL through `http`. TLS 1.3 only: a server that stops at TLS 1.2 gets
  an error that says so, and a TLS 1.2 client is refused with the
  protocol_version alert. In a program that requires `openssl` (before or
  after `http`), in every build, `bind_tls` still takes an
  `OpenSSL::SSL::Context::Server`, and `HTTP::Client` and `HTTP::WebSocket`
  still take an `OpenSSL::SSL::Context::Client` as `tls`, running that
  connection on OpenSSL; `client.openssl_tls_context` returns it, and
  `client.tls` stays `Crystal::Beryl::TLS::Context::Client` in every
  program; `client.uses_tls?` says whether a client connects over TLS with
  either context (OAuth and OAuth2 sign with it). Macro checks for `HTTP::Client::TLSContext` read false at top
  level; check `HTTP::Client::TLSClientContext`. OpenSSL setters on `HTTP::Client::TLSClientContext`
  (`verify_mode=`, `add_options`, `ciphers=`) no longer compile; use
  `TLSClientContext.insecure` or pass an OpenSSL context. `require "openssl"`
  and the `OpenSSL` module are unchanged for programs that use them
  directly. Migration table: [doc/http_tls_opt_in.md](./doc/http_tls_opt_in.md).

For information on prior releases, refer to the changelogs in [./doc/changelogs](./doc/changelogs/README.md)
