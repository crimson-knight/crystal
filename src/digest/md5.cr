# crystal: strict

require "./digest"
require "./block_hash_compatibility"
require "crystal/vendor/beryl/crypto/compatibility/message_digest_5"

# Implements the MD5 digest algorithm (RFC 1321).
#
# The hash runs on Beryl's implementation, written in Crystal; it
# links no C library.
#
# NOTE: To use `MD5`, you must explicitly import it with `require "digest/md5"`
#
# WARNING: MD5 is no longer a cryptographically secure hash, and should not be
# used in security-related components, like password hashing. For passwords, see
# `Crypto::Bcrypt::Password`. For a generic cryptographic hash, use SHA-256 via
# `Digest::SHA256`.
class Digest::MD5 < ::Crystal::Beryl::Crypto::Compatibility::MessageDigest5
  include BlockHashCompatibility

  # Returns the name of the algorithm, as `OpenSSL::Digest#name` does.
  def name : String
    "MD5"
  end
end
