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
programs that ask for it. `-Duse_openssl`, the one-release fallback, is
removed: a program built with it compiles, links no OpenSSL through `http`,
and speaks TLS on Beryl, in `HTTP::Client`, `HTTP::WebSocket` and
`HTTP::Server#bind_tls` alike. TLS is 1.3 only; a peer that speaks only
TLS 1.2 needs to upgrade.

## Beryl 0.2.14 in the fork

The fork vendors Beryl 0.2.14. A certificate check has a budget of
50,000,000 work units and, by default, no time limit. A TLS peer whose
certificates spend the budget is refused with the same alert as before, and
the message begins "the certificate check ran out of its budget before it
reached a verdict" ("the client certificate check ..." on a server). A
program that calls `Crystal::Beryl::Certificates::ChainVerification` itself
sets `largest_work_unit_count`, and keeps a time limit with
`largest_elapsed_time: 50.milliseconds`.

`DistinguishedName` and `GeneralName` print on one line: a separator gets a
backslash, a character that shows nothing is written in hexadecimal, and a
name is cut after 512 bytes. Compare names with `==`.

`TrustStore.from_directory` reads a directory of OpenSSL-style hashed
certificate files. PEM text with padding inside a group raises
`MalformedEncoding`. The
[Beryl 0.2.14 upgrade notes](https://github.com/amberframework/beryl/blob/v0.2.14/CHANGELOG.md#0214-2026-12-23)
list every change.

## Beryl 0.2.13 in the fork

A wiped key raises
`Crystal::Beryl::Crypto::KeyWiped` when used. AES-GCM with a 4-byte tag
takes at most 1,024 bytes of message and associated data and allows 2,048
decryptions per cipher; with an 8-byte tag the limits are 32,768 bytes and
2^32 decryptions (NIST SP 800-38D Appendix C). Past a limit it raises
`MessageTooLong` or `InvocationLimitReached`. A TLS server refuses a
ClientHello carrying `oid_filters` with `illegal_parameter`.
`TLS::Limits.new` refuses a handshake timeout that is not positive, and the
Compatibility AES-CBC/CTR size helpers return `UInt32`. The
[Beryl 0.2.13 upgrade notes](https://github.com/amberframework/beryl/blob/v0.2.13/CHANGELOG.md#0213-2026-12-18)
list every change.

## Beryl 0.2.12 in the fork

The default TLS group list ends with `secp384r1`. The client sends its
P-384 share on request (HelloRetryRequest). Each socket that negotiates
a classical group logs a warning under **`crystal.beryl.tls`**. Use that
source when configuring logging for the fork.

The ALPN setters accept protocol names of 1 through 255 bytes. Assign the
complete list with `context.alpn_protocols = ["h2", "http/1.1"]` to
validate every name before replacing the current list.

Subclasses of `WebPkiVerifier` and `ClientCertificateVerifier` must declare
their own trust-anchor validation for the CNSA 2.0 profile. Override
`validates_chain_to_trust_anchor?` to return `true` only when every chain
accepted by `verify_chain` leads to a trusted anchor.

For deterministic session ticket tests, `Crystal::Beryl::TLS::ServerHandshake.new`
accepts `now_unix_milliseconds`, a clock returning Unix time in milliseconds
as an `Int64`. It defaults to `Time.utc.to_unix_ms` for issuing tickets and
checking their age.

### Crypto examples

For AES-CBC decryption into a caller's buffer, `"".to_slice` is an empty
read-only destination. With empty ciphertext it is accepted in both modes.
PKCS#7 returns `nil` because the padding block is missing, while
`padding: :none` returns `0`. A nonempty read-only destination raises
`ArgumentError` before any write. A writable buffer is wiped when
decryption returns `nil`.

For P-384 ECDH, decode the peer's SEC 1 point in the fork's namespace.

```crystal
require "crystal/vendor/beryl/crypto"

peer_point = Crystal::Beryl::Crypto::V1::P384::PrivateKey.generate.public_key.to_uncompressed
private_key = Crystal::Beryl::Crypto::V1::P384::PrivateKey.generate
peer_key = Crystal::Beryl::Crypto::V1::P384::PublicKey.new(peer_point)
shared_secret = private_key.shared_secret(peer_key) # 48 bytes
```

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
name (what `Digest::X` ran on before), measured for crimson-knight/crystal#110:

| Chip family | 64 B and 1 KiB | 1 MiB |
|---|---|---|
| Apple M4, macOS (OpenSSL 4.1.0) | 1.1 to 3.9 times | 1.00 to 1.07 times |
| Apple M4 and Neoverse, Linux aarch64 (OpenSSL 3.0.13) | 1.5 to 6.6 times | 1.00 to 1.34 times |
| AMD Zen 5 (EPYC 9V45) and Zen 4 (EPYC 9V74), x86-64 | faster | 1.00 to 1.06 times |
| AMD Zen 3 (EPYC 7763), x86-64 | faster | MD5, SHA-1 and SHA-256 1.00 to 1.06 times; SHA-384 and SHA-512 0.98 times |
| Intel Xeon 6975P-C and Platinum 8573C, x86-64 | faster | SHA-1 0.98 times; the others 1.00 to 1.09 times |

Short messages are faster everywhere because they do not pay for OpenSSL's
context allocation and lookup. At 1 MiB both run the same processor SHA
instructions where the chip has them. The two cases under 1.00 are tracked
in amberframework/beryl#52.

MD5's 1 MiB figure on AMD comes from amberframework/beryl#50, which keeps each
step's last addition a two-operand add: it was 0.86 times on Zen 3 and 0.87
times on Zen 5 before, 1.06 times after. Intel Xeon was already 1.06 times.

## HTTP::Server TLS

`HTTP::Server#bind_tls` and the `tls://` scheme of `HTTP::Server#bind` live in
`src/http/server/tls.cr`. They take an `HTTP::Server::TLSServerContext`,
which is `Crystal::Beryl::TLS::Context::Server` in every build.
`certificate_chain=` and `private_key=` are the setters it shares with
`OpenSSL::SSL::Context::Server`, so code that sets only those compiles with
either context. Client certificates are
set differently: `client_verify_mode = :required` and
`client_ca_certificates = "clients-ca.pem"` on Beryl, `verify_mode=` and
`ca_certificates=` on OpenSSL.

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
file of the CAs that issue client certificates; for a directory of CAs,
require `openssl` and pass an `OpenSSL::SSL::Context::Server` to
`bind_tls`).

## HTTP::Client and HTTP::WebSocket TLS

`HTTP::Client` and `HTTP::WebSocket` take `tls: true` (the default context,
`HTTP::Client.default_tls_context`), `false` or `nil`, or an
`HTTP::Client::TLSClientContext`, which is `Crystal::Beryl::TLS::Context::Client`
in every build. `-Duse_openssl` does not change that alias.

A program that also requires `openssl`, before or after `http`, can pass an
`OpenSSL::SSL::Context::Client` as `tls` in every build, as on stock Crystal.
That connection runs on OpenSSL (`OpenSSL::SSL::Socket::Client`), and
`client.openssl_tls_context` returns the context it was given. `client.tls`
is `Crystal::Beryl::TLS::Context::Client` in every program, whatever else it
requires, so Beryl calls such as `client.tls.list_of_alpn_protocols << "h2"`
keep compiling when a shard adds `require "openssl"` or `"openssl/hmac"`. For
a client given an OpenSSL context, `client.tls?` is `nil` and `client.tls`
raises `NilAssertionError`; `client.uses_tls?` answers whether a client
connects over TLS with either context.

```crystal
require "http/client"
require "openssl"

context = OpenSSL::SSL::Context::Client.new
context.verify_mode = OpenSSL::SSL::VerifyMode::NONE
client = HTTP::Client.new("localhost", 8443, tls: context)
client.openssl_tls_context # => context
client.get("/")
```

## OAuth and OAuth2

`OAuth::Signature` (HMAC-SHA1) and `OAuth2::AccessToken::Mac` (HMAC-SHA1 and
HMAC-SHA256) compute their MACs with `Crystal::Beryl::Crypto::V1::HMAC`.
Signatures are byte-for-byte the same.

## Compatibility for plain Crystal programs

| Program | Before | Now |
|---|---|---|
| `require "digest"` and `Digest::SHA256` (or MD5, SHA1, SHA512) | links libcrypto | links nothing; same digests |
| Code that names `OpenSSL::...` after requiring only `http`, `digest`, `oauth` or `oauth2` | worked: they required `openssl` or parts of it | `undefined constant OpenSSL`. Fix: `require "openssl"` (or `"openssl/hmac"`) anywhere in the program; the order of requires does not matter |
| A shard that requires only `http` and declares an OpenSSL type, such as Kemal's `@ssl : OpenSSL::SSL::Context::Server?` | worked | fails to compile with `undefined constant`, even when the app never uses TLS. Fix: `require "openssl"` anywhere in the app |
| `Digest::SHA256.new.is_a?(OpenSSL::Digest)`, `#to_unsafe`, `#to_unsafe_md` | `true`, OpenSSL pointers | `false`; no OpenSSL pointers. Use `OpenSSL::Digest.new("SHA256")` for an EVP context |
| `require "http"` and `bind_tls` with an `OpenSSL::SSL::Context::Server` | worked | add `require "openssl"`; or build the context as `HTTP::Server::TLSServerContext` |
| `require "http"` and `bind("tls://...")` | OpenSSL server | Beryl server, TLS 1.3 only |
| `bind("tls://...?key=missing.key")` | raised `OpenSSL::Error` | raises `File::NotFoundError` (an `IO::Error`); a `rescue OpenSSL::Error` around `bind` no longer matches |
| `HTTP::Client.new(..., tls: OpenSSL::SSL::Context::Client.new)`, and the same for `HTTP::WebSocket.new` and `HTTP::Client.get` and its siblings | compiled only with `-Duse_openssl` | compiles in every build when the program requires `openssl` (before or after `http`); the connection runs on OpenSSL. Without `require "openssl"`: `undefined constant OpenSSL`; add the require, or build the context as `HTTP::Client::TLSClientContext` |
| `client.tls` for a client given an `OpenSSL::SSL::Context::Client` | returned that context (with `-Duse_openssl`) | `client.tls?` is `nil` and `client.tls` raises `NilAssertionError`; read it from `client.openssl_tls_context` (defined when the program requires `openssl`). `client.tls` stays `Crystal::Beryl::TLS::Context::Client` in every program |
| Code that asks whether a client is HTTPS with `client.tls?` (or `!client.tls?.nil?`) | worked for every context | `nil` for a client given an `OpenSSL::SSL::Context::Client`. Call `client.uses_tls?` instead, which is `true` for a Beryl or an OpenSSL context; `OAuth` and `OAuth2` sign with it |
| Macro code that detects the full `HTTP::Client` with `HTTP::Client.has_constant?("TLSContext")` | `true` | `false` at top level: `TLSContext` is declared in a `macro finished` hook. Check `HTTP::Client.has_constant?("TLSClientContext")` instead; types, restrictions and aliases that name `TLSContext` are unchanged |
| OpenSSL setters on `HTTP::Client::TLSClientContext`, such as `verify_mode = OpenSSL::SSL::VerifyMode::NONE`, `add_options` or `ciphers=` | compiled only with `-Duse_openssl` | fails: `TLSClientContext` is Beryl's context in every build. Fix: `HTTP::Client::TLSClientContext.insecure` for no verification (`ca_certificates=`, `certificate_chain=` and `private_key=` carry over), or `require "openssl"` and pass an `OpenSSL::SSL::Context::Client` |
| `HTTP::Client` to a TLS 1.2-only server, default or Beryl context | connected with `-Duse_openssl` | raises `Crystal::Beryl::TLS::Error` naming TLS 1.3; the server needs to support TLS 1.3. A client given an `OpenSSL::SSL::Context::Client` negotiates the versions that context allows |
| `HTTP::Server` with TLS 1.2 clients | served | refused with the protocol_version alert (TLS 1.3 only). The clients need to upgrade; the `-Duse_openssl` fallback is removed |
| `require "http/server"`, plain HTTP | links no OpenSSL | unchanged |
| `HTTP::WebSocket` split (`http/web_socket/core.cr` for servers, `http/web_socket/client.cr` for opening connections) | | unchanged |

Shards that support stock Crystal and want a server without OpenSSL can
require `http/server` (instead of `http`) and
`http/server/handlers/websocket_handler` (instead of `http/web_socket`).

## What still uses OpenSSL

- `require "openssl"` and everything under `OpenSSL::` (`OpenSSL::Cipher`,
  `OpenSSL::HMAC`, `OpenSSL::PKCS5`, `OpenSSL::Digest`, `OpenSSL::SSL`),
  for programs that ask for them.
- Windows: the system root store is read through OpenSSL
  (`src/crystal/system/win32/crypto.cr`).
