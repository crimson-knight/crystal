require "./digest"
require "./block_hash_compatibility"
require "crystal/vendor/beryl/crypto/v1/secure_hash_with_512_bit_digest"

# Implements the SHA-512 digest algorithm (FIPS 180-4).
#
# The hash runs on Beryl's implementation, written in Crystal, with the
# processor's SHA-512 instructions where it has them; it links no C library.
#
# NOTE: To use `SHA512`, you must explicitly import it with `require "digest/sha512"`
class Digest::SHA512 < ::Crystal::Beryl::Crypto::V1::SecureHashWith512BitDigest
  include BlockHashCompatibility

  # Returns the name of the algorithm, as `OpenSSL::Digest#name` does.
  def name : String
    "SHA512"
  end
end
