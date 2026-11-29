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
  protocol_version alert. `bind_tls` with an `OpenSSL::SSL::Context::Server`
  still works in a program that requires `openssl`, and `require "openssl"`
  and the `OpenSSL` module are unchanged for programs that use them
  directly.

For information on prior releases, refer to the changelogs in [./doc/changelogs](./doc/changelogs/README.md)
