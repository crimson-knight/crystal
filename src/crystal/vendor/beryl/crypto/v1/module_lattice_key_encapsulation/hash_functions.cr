require "../keccak_sponge"

module Crystal::Beryl::Crypto::V1::ModuleLatticeKeyEncapsulation
  # :nodoc:
  #
  # The hash functions of FIPS 203 §4.1, each over the concatenation of its
  # inputs: H = SHA3-256, G = SHA3-512, J = SHAKE256 with 32 bytes of
  # output. They run on a sponge on the stack, wiped afterward, since their
  # inputs are often secret.
  module HashFunctions
    # Writes H(*list_of_parts*) (32 bytes) into *destination*.
    def self.hash_h(destination : Bytes, *list_of_parts : Bytes) : Nil
      squeeze_into(destination, KeccakSponge.new(136, KeccakSponge::HASH_DOMAIN), list_of_parts)
    end

    # Writes G(*list_of_parts*) (64 bytes) into *destination*.
    def self.hash_g(destination : Bytes, *list_of_parts : Bytes) : Nil
      squeeze_into(destination, KeccakSponge.new(72, KeccakSponge::HASH_DOMAIN), list_of_parts)
    end

    # Writes J(*list_of_parts*) (32 bytes) into *destination*.
    def self.hash_j(destination : Bytes, *list_of_parts : Bytes) : Nil
      squeeze_into(destination, KeccakSponge.new(136, KeccakSponge::EXTENDABLE_OUTPUT_DOMAIN), list_of_parts)
    end

    private def self.squeeze_into(destination : Bytes, sponge : KeccakSponge, list_of_parts : Tuple) : Nil
      list_of_parts.each { |part| sponge.absorb(part) }
      sponge.squeeze(destination)
      sponge.wipe
    end
  end
end
