# crystal: strict

require "./digest"
require "./block_hash_compatibility"
require "crystal/vendor/beryl/crypto/compatibility/secure_hash_algorithm_1"

# Implements the SHA-1 digest algorithm (FIPS 180-4).
#
# The hash runs on Beryl's implementation, written in Crystal, with the
# processor's SHA-1 instructions where it has them; it links no C library.
#
# NOTE: To use `SHA1`, you must explicitly import it with `require "digest/sha1"`
#
# WARNING: SHA1 is no longer a cryptographically secure hash, and should not be
# used in security-related components, like password hashing. For passwords, see
# `Crypto::Bcrypt::Password`. For a generic cryptographic hash, use SHA-256 via
# `Digest::SHA256`.
class Digest::SHA1 < ::Crystal::Beryl::Crypto::Compatibility::SecureHashAlgorithm1
  include BlockHashCompatibility

  # Returns the name of the algorithm, as `OpenSSL::Digest#name` does.
  def name : String
    "SHA1"
  end
end
