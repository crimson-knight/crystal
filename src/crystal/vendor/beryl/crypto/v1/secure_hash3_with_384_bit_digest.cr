require "./secure_hash3_function"

module Crystal::Beryl::Crypto::V1
  # SHA3-384 (FIPS 202 §6.1): a 384-bit digest from the Keccak sponge.
  #
  # ```
  # Crystal::Beryl::Crypto::V1::SHA3_384.hexdigest("abc")
  # # => "ec01498288516fc926459f58e2c6ad8df9b473cb0fc08c2596da7cf0e49be4b298d88cea927ac7f539f1edf228376d25"
  # ```
  class SecureHash3With384BitDigest < SecureHash3Function
    extend ::Digest::ClassMethods

    # The number of bytes in the digest.
    DIGEST_SIZE = 48

    def digest_size : Int32
      DIGEST_SIZE
    end
  end

  # The common name of `SecureHash3With384BitDigest`.
  alias SHA3_384 = SecureHash3With384BitDigest
end
