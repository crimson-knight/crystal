require "./digest"
require "./block_hash_compatibility"
require "crystal/vendor/beryl/crypto/v1/secure_hash_with_224_bit_digest"

# Implements the SHA-224 digest algorithm (FIPS 180-4).
#
# The hash runs on Beryl's implementation, written in Crystal, with the
# processor's SHA-224 instructions where it has them; it links no C library.
#
# NOTE: To use `SHA224`, you must explicitly import it with `require "digest/sha224"`
class Digest::SHA224 < ::Crystal::Beryl::Crypto::V1::SecureHashWith224BitDigest
  include BlockHashCompatibility

  # Returns the name of the algorithm, as `OpenSSL::Digest#name` does.
  def name : String
    "SHA224"
  end
end
