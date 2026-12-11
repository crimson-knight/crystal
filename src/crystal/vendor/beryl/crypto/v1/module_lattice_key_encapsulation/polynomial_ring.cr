require "../keccak_sponge"
require "../../secret_wiping"

module Crystal::Beryl::Crypto::V1::ModuleLatticeKeyEncapsulation
  # :nodoc:
  #
  # Arithmetic in R_q = Z_q[X]/(X^256 + 1), q = 3329, and the encodings and
  # samplers of FIPS 203 §4. The design follows Go's
  # `crypto/internal/fips140/mlkem` (field.go): a coefficient is a `UInt16`
  # below q, products are reduced with Barrett's method, and every
  # conditional subtraction of q is a mask, so no operation on a coefficient
  # branches or indexes memory by its value. The one exception is
  # `sample_ntt`, the rejection sampler of the public matrix, which runs on
  # the public seed ρ.
  #
  # A polynomial is 256 coefficients in a row, handed around as a pointer to
  # the first; a vector of k is 256 · k in a row. The callers own the
  # storage (stack arrays and the key objects), so nothing here allocates.
  module PolynomialRing
    Q                    = 3329_u16
    COEFFICIENT_COUNT    =      256
    ENCODED_12_BYTESIZE  =      384
    PSEUDORANDOM_BYTES   =      128 # 64 · η for η = 2 (ML-KEM-768 and ML-KEM-1024)
    BARRETT_MULTIPLIER   = 5039_u64 # ⌊2^24 / q⌋
    BARRETT_SHIFT        =       24
    INVERSE_OF_128       = 3303_u16 # 128⁻¹ mod q
    MATRIX_SAMPLER_BLOCK =      168 # the SHAKE128 rate

    # ζ^BitRev7(k) mod q for k = 0..127, ζ = 17 (FIPS 203 Appendix A).
    ZETAS = StaticArray(UInt16, 128).new { |index| power_of_17(bit_reverse_7(index)) }

    # ζ^(2·BitRev7(i) + 1) mod q for i = 0..127, the moduli of the degree-two
    # products in `multiply_ntts` (FIPS 203 Appendix A).
    GAMMAS = StaticArray(UInt16, 128).new { |index| power_of_17(2 * bit_reverse_7(index) + 1) }

    private def self.bit_reverse_7(value : Int32) : Int32
      reversed = 0
      7.times { |bit| reversed |= ((value >> bit) & 1) << (6 - bit) }
      reversed
    end

    private def self.power_of_17(exponent : Int32) : UInt16
      result = 1_u32
      exponent.times { result = result * 17_u32 % Q.to_u32 }
      result.to_u16
    end

    # Returns *value* − q when *value* is at least q, else *value*; for
    # *value* < 2q. The top bit of *value* − q is set exactly when it
    # underflowed, and it becomes a mask that adds q back.
    @[AlwaysInline]
    def self.reduce_once(value : UInt16) : UInt16
      difference = value &- Q
      difference &+ ((0_u16 &- (difference >> 15)) & Q)
    end

    # Returns *value* mod q for *value* < 2q², by Barrett reduction.
    @[AlwaysInline]
    def self.reduce(value : UInt32) : UInt16
      quotient = ((value.to_u64 &* BARRETT_MULTIPLIER) >> BARRETT_SHIFT).to_u32!
      reduce_once((value &- quotient &* Q.to_u32).to_u16!)
    end

    @[AlwaysInline]
    def self.add(first : UInt16, second : UInt16) : UInt16
      reduce_once(first &+ second)
    end

    @[AlwaysInline]
    def self.subtract(first : UInt16, second : UInt16) : UInt16
      reduce_once(first &- second &+ Q)
    end

    @[AlwaysInline]
    def self.multiply(first : UInt16, second : UInt16) : UInt16
      reduce(first.to_u32 &* second.to_u32)
    end

    # Returns *factor* · (*minuend* − *subtrahend*) mod q.
    @[AlwaysInline]
    def self.multiply_difference(factor : UInt16, minuend : UInt16, subtrahend : UInt16) : UInt16
      reduce(factor.to_u32 &* (minuend &- subtrahend &+ Q).to_u32)
    end

    # Returns *first_factor* · *second_factor* + *third_factor* · *fourth_factor*
    # mod q.
    @[AlwaysInline]
    def self.add_products(first_factor : UInt16, second_factor : UInt16, third_factor : UInt16, fourth_factor : UInt16) : UInt16
      reduce(first_factor.to_u32 &* second_factor.to_u32 &+ third_factor.to_u32 &* fourth_factor.to_u32)
    end

    # Replaces the polynomial at *coefficients* by its NTT (FIPS 203
    # Algorithm 9).
    def self.ntt(coefficients : Pointer(UInt16)) : Nil
      zeta_index = 1
      length = 128
      while length >= 2
        start = 0
        while start < COEFFICIENT_COUNT
          zeta = ZETAS.unsafe_fetch(zeta_index)
          zeta_index += 1
          low = coefficients + start
          high = low + length
          length.times do |offset|
            product = multiply(zeta, high[offset])
            high[offset] = subtract(low[offset], product)
            low[offset] = add(low[offset], product)
          end
          start += 2 * length
        end
        length //= 2
      end
    end

    # Replaces the NTT at *coefficients* by the polynomial it represents
    # (FIPS 203 Algorithm 10).
    def self.inverse_ntt(coefficients : Pointer(UInt16)) : Nil
      zeta_index = 127
      length = 2
      while length <= 128
        start = 0
        while start < COEFFICIENT_COUNT
          zeta = ZETAS.unsafe_fetch(zeta_index)
          zeta_index -= 1
          low = coefficients + start
          high = low + length
          length.times do |offset|
            kept = low[offset]
            low[offset] = add(kept, high[offset])
            high[offset] = multiply_difference(zeta, high[offset], kept)
          end
          start += 2 * length
        end
        length *= 2
      end
      COEFFICIENT_COUNT.times { |index| coefficients[index] = multiply(coefficients[index], INVERSE_OF_128) }
    end

    # Adds the product of the NTTs *first* and *second* to *sum* (FIPS 203
    # Algorithms 11 and 12, then an addition).
    def self.add_ntt_product(sum : Pointer(UInt16), first : Pointer(UInt16), second : Pointer(UInt16)) : Nil
      (COEFFICIENT_COUNT // 2).times do |pair|
        index = 2 * pair
        a0 = first[index]
        a1 = first[index + 1]
        b0 = second[index]
        b1 = second[index + 1]
        even = add_products(a0, b0, multiply(a1, b1), GAMMAS.unsafe_fetch(pair))
        odd = add_products(a0, b1, a1, b0)
        sum[index] = add(sum[index], even)
        sum[index + 1] = add(sum[index + 1], odd)
      end
    end

    # Adds the polynomial *addend* to *sum*, coefficient by coefficient.
    def self.add_into(sum : Pointer(UInt16), addend : Pointer(UInt16)) : Nil
      COEFFICIENT_COUNT.times { |index| sum[index] = add(sum[index], addend[index]) }
    end

    # Subtracts the polynomial *subtrahend* from *difference*.
    def self.subtract_from(difference : Pointer(UInt16), subtrahend : Pointer(UInt16)) : Nil
      COEFFICIENT_COUNT.times { |index| difference[index] = subtract(difference[index], subtrahend[index]) }
    end

    # Fills *coefficients* from the centered binomial distribution with
    # η = 2, over the 128 pseudorandom bytes PRF(*seed*, *counter*) =
    # SHAKE256(*seed* ‖ *counter*) (FIPS 203 Algorithm 8 and §4.1). Each
    # coefficient is (b0 + b1) − (b2 + b3) for four consecutive bits.
    def self.sample_centered_binomial(coefficients : Pointer(UInt16), seed : Bytes, counter : UInt8) : Nil
      pseudorandom = uninitialized UInt8[PSEUDORANDOM_BYTES]
      sponge = KeccakSponge.new(136, KeccakSponge::EXTENDABLE_OUTPUT_DOMAIN)
      sponge.absorb(seed)
      sponge.absorb(counter)
      sponge.squeeze(pseudorandom.to_slice)
      sponge.wipe

      PSEUDORANDOM_BYTES.times do |byte_index|
        byte = pseudorandom[byte_index].to_u16
        low_positive = (byte & 1) &+ ((byte >> 1) & 1)
        low_negative = ((byte >> 2) & 1) &+ ((byte >> 3) & 1)
        high_positive = ((byte >> 4) & 1) &+ ((byte >> 5) & 1)
        high_negative = ((byte >> 6) & 1) &+ (byte >> 7)
        coefficients[2 * byte_index] = subtract(low_positive, low_negative)
        coefficients[2 * byte_index + 1] = subtract(high_positive, high_negative)
      end
      SecretWiping.wipe(pseudorandom.to_slice)
    end

    # Fills *coefficients* with the NTT sampled from SHAKE128(*rho* ‖ *first*
    # ‖ *second*) by rejection (FIPS 203 Algorithm 7). *rho* is public, so
    # the loop may end and branch as the bytes decide.
    def self.sample_ntt(coefficients : Pointer(UInt16), rho : Bytes, first : UInt8, second : UInt8) : Nil
      sponge = KeccakSponge.new(MATRIX_SAMPLER_BLOCK, KeccakSponge::EXTENDABLE_OUTPUT_DOMAIN)
      sponge.absorb(rho)
      sponge.absorb(first)
      sponge.absorb(second)
      block = uninitialized UInt8[MATRIX_SAMPLER_BLOCK]
      filled = 0
      while filled < COEFFICIENT_COUNT
        sponge.squeeze(block.to_slice)
        offset = 0
        while offset < MATRIX_SAMPLER_BLOCK && filled < COEFFICIENT_COUNT
          b0 = block[offset].to_u16
          b1 = block[offset + 1].to_u16
          b2 = block[offset + 2].to_u16
          candidate = b0 | ((b1 & 0x0f) << 8)
          if candidate < Q
            coefficients[filled] = candidate
            filled += 1
          end
          candidate = (b1 >> 4) | (b2 << 4)
          if candidate < Q && filled < COEFFICIENT_COUNT
            coefficients[filled] = candidate
            filled += 1
          end
          offset += 3
        end
      end
    end

    # Writes the 256 coefficients at *coefficients*, each below 2^12, as
    # 384 bytes (ByteEncode₁₂, FIPS 203 Algorithm 5).
    def self.encode_12(destination : Bytes, coefficients : Pointer(UInt16)) : Nil
      (COEFFICIENT_COUNT // 2).times do |pair|
        first = coefficients[2 * pair]
        second = coefficients[2 * pair + 1]
        destination[3 * pair] = first.to_u8!
        destination[3 * pair + 1] = ((first >> 8) | (second << 4)).to_u8!
        destination[3 * pair + 2] = (second >> 4).to_u8!
      end
    end

    # Reads 384 bytes as 256 twelve-bit values, each reduced mod q
    # (ByteDecode₁₂, FIPS 203 Algorithm 6). Used for secret keys, so the
    # reduction is a mask, not a check.
    def self.decode_12(coefficients : Pointer(UInt16), source : Bytes) : Nil
      (COEFFICIENT_COUNT // 2).times do |pair|
        b0 = source[3 * pair].to_u16
        b1 = source[3 * pair + 1].to_u16
        b2 = source[3 * pair + 2].to_u16
        coefficients[2 * pair] = reduce_once(b0 | ((b1 & 0x0f) << 8))
        coefficients[2 * pair + 1] = reduce_once((b1 >> 4) | (b2 << 4))
      end
    end

    # Reads 384 bytes of a public encapsulation key as 256 twelve-bit
    # values and returns whether each is below q: the modulus check of FIPS
    # 203 §7.2, ByteEncode₁₂(ByteDecode₁₂(bytes)) = bytes.
    def self.decode_12_below_modulus?(coefficients : Pointer(UInt16), source : Bytes) : Bool
      is_below = true
      (COEFFICIENT_COUNT // 2).times do |pair|
        b0 = source[3 * pair].to_u16
        b1 = source[3 * pair + 1].to_u16
        b2 = source[3 * pair + 2].to_u16
        first = b0 | ((b1 & 0x0f) << 8)
        second = (b1 >> 4) | (b2 << 4)
        is_below &&= first < Q && second < Q
        coefficients[2 * pair] = first
        coefficients[2 * pair + 1] = second
      end
      is_below
    end

    # Returns Compress_d(*value*) = ⌈(2^d / q) · value⌋ mod 2^d (FIPS 203
    # §4.2.1), with Barrett's quotient in place of a division, whose
    # running time could depend on the value. The quotient's remainder is
    # in [0, 2q), and two masked comparisons round it to nearest.
    @[AlwaysInline]
    def self.compress(value : UInt16, bit_count : Int32) : UInt16
      dividend = value.to_u32 << bit_count
      quotient = ((dividend.to_u64 &* BARRETT_MULTIPLIER) >> BARRETT_SHIFT).to_u32!
      remainder = dividend &- quotient &* Q.to_u32
      quotient &+= ((Q.to_u32 // 2) &- remainder) >> 31
      # Defensive: for d ≤ 11 Barrett's quotient falls short only when the
      # fraction is below 0.15, so the remainder stays under 1.15q and this
      # step never adds 1. It mirrors Go's code, costs two instructions and
      # keeps the rounding right should the reduction ever change.
      quotient &+= ((Q.to_u32 + Q.to_u32 // 2) &- remainder) >> 31
      (quotient & ((1_u32 << bit_count) &- 1)).to_u16!
    end

    # Returns Decompress_d(*value*) = ⌈(q / 2^d) · value⌋ (FIPS 203
    # §4.2.1).
    @[AlwaysInline]
    def self.decompress(value : UInt16, bit_count : Int32) : UInt16
      dividend = value.to_u32 &* Q.to_u32
      quotient = dividend >> bit_count
      quotient &+= (dividend >> (bit_count - 1)) & 1
      quotient.to_u16!
    end

    # Writes ByteEncode_d(Compress_d(f)) for the polynomial at
    # *coefficients* into *destination* (32·d bytes). The bit buffer's
    # flushes depend only on d.
    def self.compress_and_encode(destination : Bytes, coefficients : Pointer(UInt16), bit_count : Int32) : Nil
      buffer = 0_u64
      buffered_bits = 0
      written = 0
      COEFFICIENT_COUNT.times do |index|
        buffer |= compress(coefficients[index], bit_count).to_u64 << buffered_bits
        buffered_bits += bit_count
        while buffered_bits >= 8
          destination[written] = buffer.to_u8!
          written += 1
          buffer >>= 8
          buffered_bits -= 8
        end
      end
    end

    # Reads Decompress_d(ByteDecode_d(*source*)) into *coefficients*.
    def self.decode_and_decompress(coefficients : Pointer(UInt16), source : Bytes, bit_count : Int32) : Nil
      buffer = 0_u64
      buffered_bits = 0
      read = 0
      mask = (1_u64 << bit_count) &- 1
      COEFFICIENT_COUNT.times do |index|
        while buffered_bits < bit_count
          buffer |= source[read].to_u64 << buffered_bits
          read += 1
          buffered_bits += 8
        end
        coefficients[index] = decompress((buffer & mask).to_u16!, bit_count)
        buffer >>= bit_count
        buffered_bits -= bit_count
      end
    end
  end
end
