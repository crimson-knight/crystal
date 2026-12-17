require "./secure_hash3_function"

module Crystal::Beryl::Crypto::V1
  # SHA3-224 (FIPS 202 §6.1): a 224-bit digest from the Keccak sponge.
  #
  # ```
  # Crystal::Beryl::Crypto::V1::SHA3_224.hexdigest("abc")
  # # => "e642824c3f8cf24ad09234ee7d3c766fc9a3a5168d0c94ad73b46fdf"
  # ```
  class SecureHash3With224BitDigest < SecureHash3Function
    extend ::Digest::ClassMethods

    # The number of bytes in the digest.
    DIGEST_SIZE = 28

    def digest_size : Int32
      DIGEST_SIZE
    end
  end

  # The common name of `SecureHash3With224BitDigest`.
  alias SHA3_224 = SecureHash3With224BitDigest
end
