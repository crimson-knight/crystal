require "./digest"
require "./block_hash_compatibility"
require "crystal/vendor/beryl/crypto/v1/secure_hash_with_384_bit_digest"

# Implements the SHA-384 digest algorithm (FIPS 180-4).
#
# The hash runs on Beryl's implementation, written in Crystal, with the
# processor's SHA-384 instructions where it has them; it links no C library.
#
# NOTE: To use `SHA384`, you must explicitly import it with `require "digest/sha384"`
class Digest::SHA384 < ::Crystal::Beryl::Crypto::V1::SecureHashWith384BitDigest
  include BlockHashCompatibility

  # Returns the name of the algorithm, as `OpenSSL::Digest#name` does.
  def name : String
    "SHA384"
  end
end
