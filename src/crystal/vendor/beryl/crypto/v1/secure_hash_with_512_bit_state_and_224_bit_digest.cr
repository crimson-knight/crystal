require "./secure_hash_with_64_bit_words"

module Crystal::Beryl::Crypto::V1
  # SHA-512/224 (FIPS 180-4 §6.6): SHA-512's compression function with its
  # own initial state (§5.3.6.1), and a digest cut to 224 bits, which ends
  # halfway through the fourth state word.
  #
  # ```
  # Crystal::Beryl::Crypto::V1::SHA512_224.hexdigest("abc")
  # # => "4634270f707b6a54daae7530460842e20e37ed265ceee9a43e8924aa"
  # ```
  class SecureHashWith512BitStateAnd224BitDigest < SecureHashWith64BitWords
    extend ::Digest::ClassMethods

    # The number of bytes in the digest.
    DIGEST_SIZE = 28

    private def initial_state : StaticArray(UInt64, 8)
      StaticArray[
        0x8c3d37c819544da2_u64, 0x73e1996689dcd4d6_u64, 0x1dfab7ae32ff9c82_u64, 0x679dd514582f9fcf_u64,
        0x0f6d2b697bd44da8_u64, 0x77e36f7304c48942_u64, 0x3f9d85a86a1d36c8_u64, 0x1112e6ad91d692a1_u64,
      ]
    end

    def digest_size : Int32
      DIGEST_SIZE
    end
  end

  # The common name of `SecureHashWith512BitStateAnd224BitDigest`.
  alias SHA512_224 = SecureHashWith512BitStateAnd224BitDigest
end
