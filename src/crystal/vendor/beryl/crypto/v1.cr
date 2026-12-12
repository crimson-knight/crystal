require "./v1/secure_hash_with_224_bit_digest"
require "./v1/secure_hash_with_256_bit_digest"
require "./v1/secure_hash_with_384_bit_digest"
require "./v1/secure_hash_with_512_bit_digest"
require "./v1/secure_hash_with_512_bit_state_and_224_bit_digest"
require "./v1/secure_hash_with_512_bit_state_and_256_bit_digest"
require "./v1/secure_hash3_with_224_bit_digest"
require "./v1/secure_hash3_with_256_bit_digest"
require "./v1/secure_hash3_with_384_bit_digest"
require "./v1/secure_hash3_with_512_bit_digest"
require "./v1/extendable_output_function_with_128_bit_security"
require "./v1/extendable_output_function_with_256_bit_security"
require "./v1/hash_based_message_authentication_code"
require "./v1/hash_based_key_derivation_function"
require "./v1/authenticated_encryption_with_chacha20_and_poly1305"
require "./v1/authenticated_encryption_with_extended_nonce_chacha20_and_poly1305"
require "./v1/advanced_encryption_standard_in_galois_counter_mode"
require "./v1/diffie_hellman_over_curve25519"
require "./v1/edwards_curve_signatures_over_curve25519"
require "./v1/elliptic_curve_p256"
require "./v1/elliptic_curve_p384"
require "./v1/rivest_shamir_adleman"
require "./v1/module_lattice_key_encapsulation_768"
require "./v1/module_lattice_key_encapsulation_1024"
require "./v1/module_lattice_digital_signature_44"
require "./v1/module_lattice_digital_signature_65"
require "./v1/module_lattice_digital_signature_87"

# The first generation of Beryl's algorithms, each under a name that states
# what it is and a short alias that matches its common name:
#
# | Alias | Class | Standard |
# |---|---|---|
# | `SHA224` | `SecureHashWith224BitDigest` | FIPS 180-4 |
# | `SHA256` | `SecureHashWith256BitDigest` | FIPS 180-4 |
# | `SHA384` | `SecureHashWith384BitDigest` | FIPS 180-4 |
# | `SHA512` | `SecureHashWith512BitDigest` | FIPS 180-4 |
# | `SHA512_224` | `SecureHashWith512BitStateAnd224BitDigest` | FIPS 180-4 |
# | `SHA512_256` | `SecureHashWith512BitStateAnd256BitDigest` | FIPS 180-4 |
# | `SHA3_224` | `SecureHash3With224BitDigest` | FIPS 202 |
# | `SHA3_256` | `SecureHash3With256BitDigest` | FIPS 202 |
# | `SHA3_384` | `SecureHash3With384BitDigest` | FIPS 202 |
# | `SHA3_512` | `SecureHash3With512BitDigest` | FIPS 202 |
# | `SHAKE128` | `ExtendableOutputFunctionWith128BitSecurity` | FIPS 202 |
# | `SHAKE256` | `ExtendableOutputFunctionWith256BitSecurity` | FIPS 202 |
# | `HMAC(D)` | `HashBasedMessageAuthenticationCode(D)` | RFC 2104 |
# | `HKDF(D)` | `HashBasedKeyDerivationFunction(D)` | RFC 5869 |
# | `XChaCha20Poly1305` | `AuthenticatedEncryptionWithExtendedNonceChaCha20AndPoly1305` | draft-irtf-cfrg-xchacha-03 |
# | `ChaCha20Poly1305` | `AuthenticatedEncryptionWithChaCha20AndPoly1305` | RFC 8439 |
# | `AESGCM` | `AdvancedEncryptionStandardInGaloisCounterMode` | FIPS 197, SP 800-38D |
# | `X25519` | `DiffieHellmanOverCurve25519` | RFC 7748 |
# | `Ed25519` | `EdwardsCurveSignaturesOverCurve25519` | RFC 8032 |
# | `P256` | `EllipticCurveP256` (ECDSA with RFC 6979 nonces, ECDH) | FIPS 186-5, SP 800-186, RFC 6979 |
# | `P384` | `EllipticCurveP384` (ECDSA with RFC 6979 nonces, ECDH) | FIPS 186-5, SP 800-186, RFC 6979 |
# | `RSA` | `RivestShamirAdleman` | RFC 8017 (PKCS #1 v1.5 and PSS signatures, OAEP) |
# | `MLKEM768` | `ModuleLatticeKeyEncapsulation768` | FIPS 203 |
# | `MLKEM1024` | `ModuleLatticeKeyEncapsulation1024` | FIPS 203 |
# | `MLDSA44`, `MLDSA65`, `MLDSA87` | `ModuleLatticeDigitalSignature44`, `65`, `87` | FIPS 204 |
#
# Code that must keep producing the same bytes names its algorithm here. Code
# that wants today's recommended choice calls `Crystal::Beryl::Crypto.digest`,
# `Crystal::Beryl::Crypto.authenticate`, `Crystal::Beryl::Crypto.derive_key` or
# `Crystal::Beryl::Crypto.encrypt`, whose algorithm
# may move to a later generation.
module Crystal::Beryl::Crypto::V1
end
