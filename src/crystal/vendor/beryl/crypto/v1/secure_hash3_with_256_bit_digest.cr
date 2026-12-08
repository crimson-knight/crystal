require "./secure_hash3_function"

module Crystal::Beryl::Crypto::V1
  # SHA3-256 (FIPS 202 §6.1): a 256-bit digest from the Keccak sponge.
  #
  # ```
  # Crystal::Beryl::Crypto::V1::SHA3_256.hexdigest("abc")
  # # => "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532"
  # ```
  class SecureHash3With256BitDigest < SecureHash3Function
    extend ::Digest::ClassMethods

    # The number of bytes in the digest.
    DIGEST_SIZE = 32

    def digest_size : Int32
      DIGEST_SIZE
    end
  end

  # The common name of `SecureHash3With256BitDigest`.
  alias SHA3_256 = SecureHash3With256BitDigest
end
