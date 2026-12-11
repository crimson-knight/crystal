require "../error"
require "../secret_wiping"
require "./keccak_permutation"

module Crystal::Beryl::Crypto::V1
  # :nodoc:
  #
  # The sponge construction of FIPS 202 §4 over Keccak-f[1600], with the
  # padding of §5.1 and the domain bits of §6: SHA-3 appends the bits 01
  # (the byte 0x06 with the first padding bit), SHAKE appends 1111 (0x1f).
  #
  # A value type, so the hashes inside ML-KEM keep their state on the stack.
  # The lanes are read and written as bytes in little-endian order, which is
  # the order FIPS 202 §B.1 maps bytes to lanes in; every processor Beryl
  # runs on (AArch64, x86-64) is little-endian.
  struct KeccakSponge
    STATE_BYTESIZE = 200

    # The domain byte of SHA3-224 through SHA3-512 (FIPS 202 §6.1).
    HASH_DOMAIN = 0x06_u8

    # The domain byte of SHAKE128 and SHAKE256 (FIPS 202 §6.2).
    EXTENDABLE_OUTPUT_DOMAIN = 0x1f_u8

    @lanes = StaticArray(UInt64, 25).new(0_u64)
    # Bytes absorbed into, or squeezed from, the current block.
    @position = 0
    @is_squeezing = false

    # The number of bytes absorbed or squeezed per permutation.
    getter rate : Int32
    getter domain : UInt8

    def initialize(@rate : Int32, @domain : UInt8)
    end

    # Returns whether the padding has been applied and output can be read.
    def squeezing? : Bool
      @is_squeezing
    end

    # Exclusive-ors *data* into the state, running the permutation after
    # each full block.
    def absorb(data : Bytes) : Nil
      raise AbsorbAfterSqueeze.new("this sponge has been squeezed; reset it to absorb again") if @is_squeezing

      state = state_bytes
      offset = 0
      remaining = data.size
      if @position > 0
        taken = Math.min(@rate - @position, remaining)
        taken.times { |index| state[@position + index] ^= data.unsafe_fetch(index) }
        @position += taken
        offset = taken
        remaining -= taken
        return if @position < @rate

        permute
        @position = 0
      end

      lane_count = @rate // 8
      while remaining >= @rate
        block = data.to_unsafe + offset
        lane_count.times do |lane|
          @lanes[lane] ^= load_little_endian(block + 8 * lane)
        end
        permute
        offset += @rate
        remaining -= @rate
      end

      remaining.times { |index| state[index] ^= data.unsafe_fetch(offset + index) }
      @position = remaining
    end

    # Exclusive-ors one byte into the state.
    def absorb(byte : UInt8) : Nil
      raise AbsorbAfterSqueeze.new("this sponge has been squeezed; reset it to absorb again") if @is_squeezing

      state_bytes[@position] ^= byte
      @position += 1
      return if @position < @rate

      permute
      @position = 0
    end

    # Writes the next `dst.size` bytes of output into *dst*. The first call
    # pads the input and runs the final permutation of the absorbing phase.
    def squeeze(dst : Bytes) : Nil
      finish_absorbing unless @is_squeezing

      state = state_bytes
      offset = 0
      remaining = dst.size
      while remaining > 0
        if @position == @rate
          permute
          @position = 0
        end
        taken = Math.min(@rate - @position, remaining)
        (state.to_unsafe + @position).copy_to(dst.to_unsafe + offset, taken)
        @position += taken
        offset += taken
        remaining -= taken
      end
    end

    # Zeroes the state and returns to absorbing.
    def reset : Nil
      wipe
      @position = 0
      @is_squeezing = false
    end

    # Overwrites the state, which may hold secrets (a key absorbed, a
    # secret output not yet squeezed).
    def wipe : Nil
      SecretWiping.wipe(@lanes.to_slice)
    end

    private def finish_absorbing : Nil
      state = state_bytes
      state[@position] ^= @domain
      state[@rate - 1] ^= 0x80_u8
      permute
      @position = 0
      @is_squeezing = true
    end

    private def permute : Nil
      KeccakPermutation.permute(@lanes.to_unsafe)
    end

    private def state_bytes : Bytes
      Bytes.new(@lanes.to_unsafe.as(UInt8*), STATE_BYTESIZE)
    end

    @[AlwaysInline]
    private def load_little_endian(source : UInt8*) : UInt64
      lane = 0_u64
      source.copy_to(pointerof(lane).as(UInt8*), 8)
      lane
    end
  end
end
