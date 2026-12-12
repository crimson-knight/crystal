require "digest/digest"
require "./keccak_sponge"

module Crystal::Beryl::Crypto::V1
  # The shared shape of SHA3-224, SHA3-256, SHA3-384 and SHA3-512
  # (FIPS 202 §6.1): a Keccak sponge whose capacity is twice the digest
  # size, with the SHA-3 domain bits, read once for a fixed-size digest. It
  # supplies the `::Digest` streaming interface (`update`, `final`, `reset`,
  # `hexfinal`).
  abstract class SecureHash3Function < ::Digest
    @sponge : KeccakSponge

    def initialize
      @sponge = KeccakSponge.new(KeccakSponge::STATE_BYTESIZE - 2 * digest_size, KeccakSponge::HASH_DOMAIN)
    end

    # Returns the number of bytes absorbed per permutation: 144 for
    # SHA3-224, 136 for SHA3-256, 104 for SHA3-384, 72 for SHA3-512.
    def block_size : Int32
      @sponge.rate
    end

    private def update_impl(data : Bytes) : Nil
      @sponge.absorb(data)
    end

    private def final_impl(dst : Bytes) : Nil
      unless dst.size == digest_size
        raise OutputSizeMismatch.new("the digest is #{digest_size} bytes, the buffer holds #{dst.size}")
      end
      @sponge.squeeze(dst)
      @sponge.wipe
    end

    private def reset_impl : Nil
      @sponge.reset
    end

    def finalize
      @sponge.wipe
    end
  end
end
