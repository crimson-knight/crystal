require "./secure_hash3_function"

module Crystal::Beryl::Crypto::V1
  # SHA3-512 (FIPS 202 §6.1): a 512-bit digest from the Keccak sponge.
  #
  # ```
  # Crystal::Beryl::Crypto::V1::SHA3_512.hexdigest("abc")
  # # => "b751850b1a57168a5693cd924b6b096e08f621827444f70d884f5d0240d2712e10e116e9192af3c91a7ec57647e3934057340b4cf408d5a56592f8274eec53f0"
  # ```
  class SecureHash3With512BitDigest < SecureHash3Function
    extend ::Digest::ClassMethods

    # The number of bytes in the digest.
    DIGEST_SIZE = 64

    def digest_size : Int32
      DIGEST_SIZE
    end
  end

  # The common name of `SecureHash3With512BitDigest`.
  alias SHA3_512 = SecureHash3With512BitDigest
end
