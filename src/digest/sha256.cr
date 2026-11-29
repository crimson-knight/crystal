require "./digest"
require "./block_hash_compatibility"
require "crystal/vendor/beryl/crypto/v1/secure_hash_with_256_bit_digest"

# Implements the SHA-256 digest algorithm (FIPS 180-4).
#
# The hash runs on Beryl's implementation, written in Crystal, with the
# processor's SHA-256 instructions where it has them; it links no C library.
#
# NOTE: To use `SHA256`, you must explicitly import it with `require "digest/sha256"`
class Digest::SHA256 < ::Crystal::Beryl::Crypto::V1::SecureHashWith256BitDigest
  include BlockHashCompatibility

  # Returns the name of the algorithm, as `OpenSSL::Digest#name` does.
  def name : String
    "SHA256"
  end
end
