# TLS, digests and HMAC without OpenSSL (the default)

A program that requires `http`, `http/server`, `http/client`,
`http/web_socket`, `digest`, `oauth`, `oauth2`, `uuid`, `crypto/bcrypt` or
`random/secure` links no OpenSSL. There is no `libssl` or `libcrypto` in
`otool -L` (or `ldd`), and the binary imports no `SSL_`, `BIO_`, `ERR_`,
`EVP_` or `X509_` symbol:

```console
$ crystal build app.cr             # require "http", "digest", "oauth", ...
$ otool -L app                     # or ldd: no libssl, no libcrypto
$ nm -u app | grep -cE '_(SSL|BIO|ERR|EVP|X509)_'
0
```

TLS (client and server) runs on Beryl (`src/crystal/vendor/beryl`,
`Crystal::Beryl`), TLS 1.3 written in Crystal. The digests and HMAC run on
Beryl's hash functions, which use the processor's SHA-1, SHA-256 and SHA-512
instructions where it has them.

`require "openssl"` still works and still binds the system OpenSSL, for
programs that ask for it. `-Duse_openssl` puts `HTTP::Client`,
`HTTP::WebSocket` and `HTTP::Server#bind_tls` back on OpenSSL for one
release.

## Digests

`Digest::MD5`, `Digest::SHA1`, `Digest::SHA224`, `Digest::SHA256`,
`Digest::SHA384` and `Digest::SHA512` subclass Beryl's hash functions
(`Crystal::Beryl::Crypto::V1::SecureHashWith256BitDigest` and its siblings)
instead of `OpenSSL::Digest`. `Crystal::Digest::MD5`, `SHA1` and `SHA256`,
which the compiler uses, are aliases of the same classes, so each algorithm
has one implementation.

Kept: `.digest`, `.hexdigest`, `.base64digest` (with data or a block),
`#update`, `#<<`, `#file`, `#final`, `#final(dst)`, `#hexfinal` (all three
forms), `#reset`, `#dup`, `#digest_size`, `#block_size` and `#name` (`"SHA256"`
and so on). A buffer of the wrong size given to `#final(dst)` raises
`ArgumentError`, as before.

Speed, as `Digest::X.digest(message)` against OpenSSL's EVP digest of the same
name (what `Digest::X` ran on before): equal on 1 MiB messages, where both run
the same processor instructions, and faster on short ones, which do not pay
for OpenSSL's context allocation and lookup. The measured table is in the
pull request that made the change.

## HTTP::Server TLS

`HTTP::Server#bind_tls` and the `tls://` scheme of `HTTP::Server#bind` live in
`src/http/server/tls.cr`. They take an `HTTP::Server::TLSServerContext`,
which is `Crystal::Beryl::TLS::Context::Server` (or
`OpenSSL::SSL::Context::Server` in a `-Duse_openssl` build):

```crystal
require "http/server"
require "http/server/tls"

server = HTTP::Server.new { |context| context.response.print "ok" }
context = HTTP::Server::TLSServerContext.new
context.certificate_chain = "server.crt"
context.private_key = "server.key"
server.bind_tls "0.0.0.0", 8443, context
```

A program gets the listener by requiring any of:

| Require | Gets the TLS listener |
|---|---|
| `http/server` | no |
| `http/server/tls` | yes, on Beryl |
| `http` | yes, on Beryl |
| `openssl`, before or after `http/server` | yes: Beryl, plus `bind_tls` for an `OpenSSL::SSL::Context::Server` |

`tls://host:port?key=...&cert=...` takes the parameters it took before:
`key`, `cert`, `verify_mode` (`none`, `peer`, `force-peer`) and `ca` (a PEM
file of the CAs that issue client certificates; a directory of CAs needs
`-Duse_openssl`).

## OAuth and OAuth2

`OAuth::Signature` (HMAC-SHA1) and `OAuth2::AccessToken::Mac` (HMAC-SHA1 and
HMAC-SHA256) compute their MACs with `Crystal::Beryl::Crypto::V1::HMAC`.
Signatures are byte-for-byte the same.

## Compatibility for plain Crystal programs

| Program | Before | Now |
|---|---|---|
| `require "digest"` and `Digest::SHA256` (or MD5, SHA1, SHA512) | links libcrypto | links nothing; same digests |
| Code that names `OpenSSL::...` after requiring only `digest`, `oauth` or `oauth2` | worked: they required parts of `openssl` | `undefined constant OpenSSL`. Fix: `require "openssl"` (or `"openssl/hmac"`) |
| `Digest::SHA256.new.is_a?(OpenSSL::Digest)`, `#to_unsafe`, `#to_unsafe_md` | `true`, OpenSSL pointers | `false`; no OpenSSL pointers. Use `OpenSSL::Digest.new("SHA256")` for an EVP context |
| `require "http"` and `bind_tls` with an `OpenSSL::SSL::Context::Server` | worked | add `require "openssl"`; or build the context as `HTTP::Server::TLSServerContext` |
| `require "http"` and `bind("tls://...")` | OpenSSL server | Beryl server, TLS 1.3 only. `-Duse_openssl` keeps OpenSSL for one release |
| `HTTP::Server` with TLS 1.2 clients | served | refused (TLS 1.3 only); `-Duse_openssl` for one release |
| `require "http/server"`, plain HTTP | links no OpenSSL | unchanged |
| `HTTP::WebSocket` split (`http/web_socket/core.cr` for servers, `http/web_socket/client.cr` for opening connections) | | unchanged |

Shards that support stock Crystal and want a server without OpenSSL can
require `http/server` (instead of `http`) and
`http/server/handlers/websocket_handler` (instead of `http/web_socket`).

## What still uses OpenSSL

- `require "openssl"` and everything under `OpenSSL::` (`OpenSSL::Cipher`,
  `OpenSSL::HMAC`, `OpenSSL::PKCS5`, `OpenSSL::Digest`, `OpenSSL::SSL`),
  for programs that ask for them.
- `-Duse_openssl` builds.
- Windows: the system root store is read through OpenSSL
  (`src/crystal/system/win32/crypto.cr`).
