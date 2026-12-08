require "./keccak_sponge"

module Crystal::Beryl::Crypto::V1
  # The shared shape of SHAKE128 and SHAKE256 (FIPS 202 §6.2): a Keccak
  # sponge with the SHAKE domain bits, from which any number of bytes can be
  # read. Input is absorbed with `update`; the first `squeeze` pads it, and
  # each later `squeeze` continues the same output stream, so two reads of
  # 10 and 22 bytes give the same 32 bytes as one read of 32.
  abstract class ExtendableOutputFunction
    @sponge : KeccakSponge

    # Returns the number of bytes absorbed per permutation: 168 for
    # SHAKE128, 136 for SHAKE256.
    abstract def block_size : Int32

    def initialize
      @sponge = KeccakSponge.new(block_size, KeccakSponge::EXTENDABLE_OUTPUT_DOMAIN)
    end

    # Absorbs *data*. Raises `AbsorbAfterSqueeze` once output has been read.
    def update(data : Bytes | String) : self
      @sponge.absorb(data.to_slice)
      self
    end

    # Fills *output* with the next `output.size` bytes of output.
    def squeeze(output : Bytes) : Nil
      @sponge.squeeze(output)
    end

    # Returns the next *bytesize* bytes of output. Raises
    # `OutputSizeMismatch` for a negative *bytesize*.
    def squeeze(bytesize : Int32) : Bytes
      raise OutputSizeMismatch.new("cannot read #{bytesize} bytes of output") if bytesize < 0

      output = Bytes.new(bytesize)
      @sponge.squeeze(output)
      output
    end

    # Returns whether output has been read, after which `update` raises.
    def squeezing? : Bool
      @sponge.squeezing?
    end

    # Forgets everything absorbed and squeezed, to start a new message.
    def reset : self
      @sponge.reset
      self
    end

    def finalize
      @sponge.wipe
    end

    # Class methods for the concrete functions: `digest(data, bytesize)`.
    module ClassMethods
      # Returns the first *bytesize* bytes of output for *data*.
      def digest(data : Bytes | String, bytesize : Int32) : Bytes
        function = new
        function.update(data)
        output = function.squeeze(bytesize)
        function.reset
        output
      end

      # Returns the first *bytesize* bytes of output for *data*, as
      # lowercase hexadecimal.
      def hexdigest(data : Bytes | String, bytesize : Int32) : String
        digest(data, bytesize).hexstring
      end
    end
  end
end
