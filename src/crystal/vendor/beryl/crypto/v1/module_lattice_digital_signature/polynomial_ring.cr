require "../keccak_sponge"
require "../../secret_wiping"
require "../../declassification"

module Crystal::Beryl::Crypto::V1::ModuleLatticeDigitalSignature
  # :nodoc:
  #
  # Arithmetic in R_q = Z_q[X]/(X^256 + 1), q = 8,380,417, with the
  # samplers, the rounding functions and the bit packing of FIPS 204 §7.
  # The design follows the pq-crystals reference code (`ref/ntt.c`,
  # `reduce.c`, `rounding.c`, `poly.c`): a coefficient is an `Int32`,
  # products are reduced with Montgomery's method, and the rounding
  # functions are sequences of shifts, multiplications and masks, so no
  # operation on a coefficient branches or indexes memory by its value.
  #
  # Three samplers are the exceptions, and each is confined:
  # - the matrix sampler (`sample_ntt`) runs on the public seed ρ;
  # - the sampler of the secret vectors (`sample_bounded`) decides, half-byte
  #   by half-byte, whether to keep a piece of its own SHAKE256 output. Each
  #   verdict passes through `Declassification.reveal`: a dropped half-byte
  #   is one of the values the rule drops, and the ones kept stay uniformly
  #   distributed whatever was dropped around them (FIPS 204 Algorithm 31
  #   is this rejection rule);
  # - the challenge sampler comes in two forms. `sample_challenge` is FIPS
  #   204 Algorithm 29 as written and takes a time that depends on c̃, so it
  #   is for a c̃ that is public: verification. Signing uses
  #   `sample_challenge_in_constant_time`, since the challenge of an attempt
  #   that is later rejected must stay secret.
  #
  # A polynomial is 256 coefficients in a row, handed around as a pointer to
  # the first. The functions that work on a whole polynomial are kept out
  # of line, so the static secret-flow check (`scripts/check_secret_flow.rb`)
  # finds each one by name and treats everything behind its pointers as
  # secret.
  module PolynomialRing
    Q                 = 8_380_417
    COEFFICIENT_COUNT =       256
    # d, the number of low bits of t that the public key drops.
    DROPPED_BIT_COUNT = 13

    SHAKE128_RATE = 168
    SHAKE256_RATE = 136

    # q⁻¹ mod 2^32, by Newton's iteration: each step doubles the number of
    # correct low bits.
    Q_INVERSE = begin
      inverse = 1_u32
      5.times { inverse = inverse &* (2_u32 &- Q.to_u32 &* inverse) }
      inverse.to_i32!
    end

    # 2^32 mod q, the Montgomery factor.
    private MONTGOMERY_FACTOR = ((1_i64 << 32) % Q)

    # ζ^BitRev8(k) · 2^32 mod q for k = 0..255, ζ = 1753 (FIPS 204 §7.5 and
    # Appendix B), in Montgomery form.
    ZETAS = StaticArray(Int32, 256).new do |index|
      ((power_modulo(1753_i64, bit_reverse_8(index).to_i64) * MONTGOMERY_FACTOR) % Q).to_i32
    end

    # 2^64 / 256 mod q: the inverse transform's last factor, which divides
    # by 256 and leaves the result in Montgomery form.
    INVERSE_NTT_FACTOR = ((MONTGOMERY_FACTOR * MONTGOMERY_FACTOR % Q) * power_modulo(256_i64, Q.to_i64 - 2) % Q).to_i32

    private def self.bit_reverse_8(value : Int32) : Int32
      reversed = 0
      8.times { |bit| reversed |= ((value >> bit) & 1) << (7 - bit) }
      reversed
    end

    private def self.power_modulo(base : Int64, exponent : Int64) : Int64
      result = 1_i64
      factor = base % Q
      remaining = exponent
      while remaining > 0
        result = result * factor % Q if remaining.odd?
        factor = factor * factor % Q
        remaining >>= 1
      end
      result
    end

    # Returns r ≡ *value* · 2⁻³² (mod q) with −q < r < q, for
    # |*value*| < 2^31 · q.
    @[AlwaysInline]
    def self.montgomery_reduce(value : Int64) : Int32
      quotient = value.to_i32! &* Q_INVERSE
      ((value &- quotient.to_i64 &* Q) >> 32).to_i32!
    end

    # Returns r ≡ *value* (mod q) with −6,283,009 ≤ r ≤ 6,283,008. A value
    # whose true size is below 2^21 comes back as itself.
    @[AlwaysInline]
    def self.reduce(value : Int32) : Int32
      quotient = (value &+ (1 << 22)) >> 23
      value &- quotient &* Q
    end

    # Adds q to a negative *value*, by a mask.
    @[AlwaysInline]
    def self.add_q_if_negative(value : Int32) : Int32
      value &+ ((value >> 31) & Q)
    end

    # Returns the representative of *value* in 0...q.
    @[AlwaysInline]
    def self.canonical(value : Int32) : Int32
      add_q_if_negative(reduce(value))
    end

    # The number-theoretic transform, in place (FIPS 204 Algorithm 41). For
    # coefficients below q in absolute value, the output is below 9q.
    @[NoInline]
    def self.ntt(coefficients : Pointer(Int32)) : Nil
      zeta_index = 0
      length = 128
      while length > 0
        start = 0
        while start < COEFFICIENT_COUNT
          zeta_index += 1
          zeta = ZETAS.unsafe_fetch(zeta_index).to_i64
          index = start
          while index < start + length
            product = montgomery_reduce(zeta &* coefficients[index + length])
            coefficients[index + length] = coefficients[index] &- product
            coefficients[index] = coefficients[index] &+ product
            index += 1
          end
          start += 2 * length
        end
        length >>= 1
      end
    end

    # The inverse transform, in place, times 2^32 (FIPS 204 Algorithm 42
    # with the Montgomery factor kept): applied to a product from
    # `multiply_pointwise`, it gives the plain product. For coefficients
    # below q in absolute value, so is the output.
    @[NoInline]
    def self.inverse_ntt(coefficients : Pointer(Int32)) : Nil
      zeta_index = 256
      length = 1
      while length < COEFFICIENT_COUNT
        start = 0
        while start < COEFFICIENT_COUNT
          zeta_index -= 1
          zeta = -ZETAS.unsafe_fetch(zeta_index).to_i64
          index = start
          while index < start + length
            low = coefficients[index]
            coefficients[index] = low &+ coefficients[index + length]
            coefficients[index + length] = montgomery_reduce(zeta &* (low &- coefficients[index + length]))
            index += 1
          end
          start += 2 * length
        end
        length <<= 1
      end
      COEFFICIENT_COUNT.times do |index|
        coefficients[index] = montgomery_reduce(INVERSE_NTT_FACTOR.to_i64 &* coefficients[index])
      end
    end

    # Adds to *sum* the product of the NTT-domain polynomials *first* and
    # *second*, times 2⁻³².
    @[NoInline]
    def self.add_pointwise_product(sum : Pointer(Int32), first : Pointer(Int32), second : Pointer(Int32)) : Nil
      COEFFICIENT_COUNT.times do |index|
        sum[index] = sum[index] &+ montgomery_reduce(first[index].to_i64 &* second[index])
      end
    end

    # Applies `reduce` to *count* coefficients.
    @[NoInline]
    def self.reduce_all(coefficients : Pointer(Int32), count : Int32) : Nil
      count.times { |index| coefficients[index] = reduce(coefficients[index]) }
    end

    # Applies `canonical` to *count* coefficients.
    def self.canonical_all(coefficients : Pointer(Int32), count : Int32) : Nil
      count.times { |index| coefficients[index] = canonical(coefficients[index]) }
    end

    # Returns whether any of *count* coefficients, each reduced by `reduce`,
    # is at least *bound* in absolute value. The answer is public by the
    # time it is used (a rejected signing attempt is dropped and tells
    # nothing about the key), so the scan covers every coefficient and
    # joins the verdicts without stopping early.
    @[NoInline]
    def self.any_at_least?(coefficients : Pointer(Int32), count : Int32, bound : Int32) : Bool
      is_over = 0
      count.times do |index|
        value = coefficients[index]
        # |value| without a branch on its sign.
        sign_mask = value >> 31
        magnitude = value &- (sign_mask & (value &* 2))
        is_over |= ((bound &- 1 &- magnitude) >> 31) & 1
      end
      is_over != 0
    end

    # Power2Round (FIPS 204 Algorithm 35) for *value* in 0...q: returns
    # {r1, r0} with *value* = r1 · 2^d + r0 and −2^(d−1) < r0 ≤ 2^(d−1).
    @[AlwaysInline]
    def self.power2round(value : Int32) : {Int32, Int32}
      high = (value &+ (1 << (DROPPED_BIT_COUNT - 1)) &- 1) >> DROPPED_BIT_COUNT
      {high, value &- (high << DROPPED_BIT_COUNT)}
    end

    # Decompose (FIPS 204 Algorithm 36) for *value* in 0...q: returns
    # {r1, r0} with *value* ≡ r1 · 2γ₂ + r0 and −γ₂ < r0 ≤ γ₂, except that
    # the top bucket wraps to r1 = 0 with r0 one lower. *low_order_range*
    # is γ₂: (q − 1)/88 or (q − 1)/32.
    @[AlwaysInline]
    def self.decompose(value : Int32, low_order_range : Int32) : {Int32, Int32}
      high = (value &+ 127) >> 7
      if low_order_range == (Q - 1) // 32
        high = (high &* 1025 &+ (1 << 21)) >> 22
        high &= 15
      else
        high = (high &* 11275 &+ (1 << 23)) >> 24
        high ^= ((43 &- high) >> 31) & high
      end
      low = value &- high &* 2 &* low_order_range
      low = low &- ((((Q - 1) // 2 &- low) >> 31) & Q)
      {high, low}
    end

    # UseHint (FIPS 204 Algorithm 40) for *value* in 0...q. Runs on public
    # values only (verification).
    def self.use_hint(value : Int32, hint : Int32, low_order_range : Int32) : Int32
      high, low = decompose(value, low_order_range)
      return high if hint == 0

      if low_order_range == (Q - 1) // 32
        low > 0 ? (high + 1) & 15 : (high - 1) & 15
      elsif low > 0
        high == 43 ? 0 : high + 1
      else
        high == 0 ? 43 : high - 1
      end
    end

    # Fills *coefficients* with the NTT-domain polynomial sampled from
    # SHAKE128(*rho* ‖ *column* ‖ *row*) by rejection (RejNTTPoly, FIPS 204
    # Algorithm 30). *rho* is public.
    def self.sample_ntt(coefficients : Pointer(Int32), rho : Bytes, column : UInt8, row : UInt8) : Nil
      sponge = KeccakSponge.new(SHAKE128_RATE, KeccakSponge::EXTENDABLE_OUTPUT_DOMAIN)
      sponge.absorb(rho)
      sponge.absorb(column)
      sponge.absorb(row)
      block = uninitialized UInt8[SHAKE128_RATE]
      filled = 0
      while filled < COEFFICIENT_COUNT
        sponge.squeeze(block.to_slice)
        offset = 0
        while offset < SHAKE128_RATE && filled < COEFFICIENT_COUNT
          candidate = block[offset].to_i32 | (block[offset + 1].to_i32 << 8) | ((block[offset + 2].to_i32 & 0x7f) << 16)
          if candidate < Q
            coefficients[filled] = candidate
            filled += 1
          end
          offset += 3
        end
      end
    end

    # Fills *coefficients* with values in −η..η sampled from
    # SHAKE256(*seed* ‖ *counter*) by rejection (RejBoundedPoly, FIPS 204
    # Algorithm 31). Whether a half-byte is kept is a verdict the code
    # branches on, through `Declassification.reveal`: the half-bytes that
    # are dropped are independent of the ones that are kept, so which are
    # dropped tells nothing about the coefficients.
    @[NoInline]
    def self.sample_bounded(coefficients : Pointer(Int32), seed : Bytes, counter : UInt16, eta : Int32) : Nil
      sponge = KeccakSponge.new(SHAKE256_RATE, KeccakSponge::EXTENDABLE_OUTPUT_DOMAIN)
      sponge.absorb(seed)
      sponge.absorb((counter & 0xff).to_u8)
      sponge.absorb((counter >> 8).to_u8)
      block = uninitialized UInt8[SHAKE256_RATE]
      filled = 0
      while filled < COEFFICIENT_COUNT
        sponge.squeeze(block.to_slice)
        offset = 0
        while offset < SHAKE256_RATE && filled < COEFFICIENT_COUNT
          low = (block[offset] & 0x0f).to_i32
          high = (block[offset] >> 4).to_i32
          if eta == 2
            if Declassification.reveal(low < 15)
              coefficients[filled] = 2 - (low - ((205 * low) >> 10) * 5)
              filled += 1
            end
            if filled < COEFFICIENT_COUNT && Declassification.reveal(high < 15)
              coefficients[filled] = 2 - (high - ((205 * high) >> 10) * 5)
              filled += 1
            end
          else
            if Declassification.reveal(low < 9)
              coefficients[filled] = 4 - low
              filled += 1
            end
            if filled < COEFFICIENT_COUNT && Declassification.reveal(high < 9)
              coefficients[filled] = 4 - high
              filled += 1
            end
          end
          offset += 1
        end
      end
      SecretWiping.wipe(block.to_slice)
      sponge.wipe
    end

    # Fills *coefficients* with values in −γ₁+1..γ₁ from
    # SHAKE256(*seed* ‖ *counter*) (one polynomial of ExpandMask, FIPS 204
    # Algorithm 34). *mask_bit_count* is log₂ γ₁: 17 or 19.
    @[NoInline]
    def self.sample_mask(coefficients : Pointer(Int32), seed : Bytes, counter : UInt16, mask_bit_count : Int32) : Nil
      packed_bit_count = mask_bit_count + 1
      packed = Bytes.new(32 * packed_bit_count)
      sponge = KeccakSponge.new(SHAKE256_RATE, KeccakSponge::EXTENDABLE_OUTPUT_DOMAIN)
      sponge.absorb(seed)
      sponge.absorb((counter & 0xff).to_u8)
      sponge.absorb((counter >> 8).to_u8)
      sponge.squeeze(packed)
      sponge.wipe
      unpack_offset(coefficients, packed, packed_bit_count, 1 << mask_bit_count)
      SecretWiping.wipe(packed)
    end

    # Fills *coefficients* with the challenge c: τ coefficients of ±1 and
    # the rest zero, from SHAKE256(*challenge_hash*) (SampleInBall, FIPS 204
    # Algorithm 29). The time it takes depends on *challenge_hash* (c̃), so
    # it is for a c̃ that is public: the one a signature carries.
    def self.sample_challenge(coefficients : Pointer(Int32), challenge_hash : Bytes, weight : Int32) : Nil
      sponge = KeccakSponge.new(SHAKE256_RATE, KeccakSponge::EXTENDABLE_OUTPUT_DOMAIN)
      sponge.absorb(challenge_hash)
      sign_bytes = uninitialized UInt8[8]
      sponge.squeeze(sign_bytes.to_slice)
      signs = 0_u64
      8.times { |index| signs |= sign_bytes[index].to_u64 << (8 * index) }

      COEFFICIENT_COUNT.times { |index| coefficients[index] = 0 }
      one_byte = uninitialized UInt8[1]
      (COEFFICIENT_COUNT - weight...COEFFICIENT_COUNT).each do |index|
        position = 0
        loop do
          sponge.squeeze(one_byte.to_slice)
          position = one_byte[0].to_i32
          break if position <= index
        end
        coefficients[index] = coefficients[position]
        coefficients[position] = 1 - 2 * (signs & 1).to_i32
        signs >>= 1
      end
    end

    # The number of SHAKE256 output bytes `sample_challenge_in_constant_time`
    # reads: two blocks of 136, 8 bytes of signs and 264 candidate positions.
    CHALLENGE_STREAM_BYTESIZE = 272

    # Fills *coefficients* with the same challenge c as `sample_challenge`,
    # in a time and with a memory trace that do not depend on
    # *challenge_hash*, and returns true; or returns false, having read
    # all of its candidates without finishing, in which case the caller
    # falls back on `sample_challenge`.
    #
    # Signing needs this form: the challenge of an attempt that the
    # rejection checks discard is never published, and what an attacker
    # learns about such challenges adds up to information about s₁ and s₂.
    #
    # Algorithm 29 reads one byte j at a time and keeps it when j ≤ i, for
    # i from 256 − τ to 255. Here the first 264 candidate bytes are all
    # read and all handled alike: each one scans the whole polynomial to
    # pick up c[j] and to write ±1 at j, then the last τ coefficients to
    # write c[i], with masks deciding whether anything changes. A candidate
    # is dropped with probability at most 59/256, so 264 of them fail to
    # give the τ ≤ 60 accepted ones with probability below 2⁻²⁰⁰.
    @[NoInline]
    def self.sample_challenge_in_constant_time(coefficients : Pointer(Int32), challenge_hash : Bytes, weight : Int32) : Bool
      sponge = KeccakSponge.new(SHAKE256_RATE, KeccakSponge::EXTENDABLE_OUTPUT_DOMAIN)
      sponge.absorb(challenge_hash)
      stream = uninitialized UInt8[CHALLENGE_STREAM_BYTESIZE]
      sponge.squeeze(stream.to_slice)
      sponge.wipe
      signs = 0_u64
      8.times { |index| signs |= stream[index].to_u64 << (8 * index) }

      COEFFICIENT_COUNT.times { |index| coefficients[index] = 0 }
      first_index = COEFFICIENT_COUNT - weight
      # i of Algorithm 29: public at the start, secret from the first
      # candidate on.
      current_index = first_index
      (8...CHALLENGE_STREAM_BYTESIZE).each do |offset|
        candidate = stream[offset].to_i32
        # −1 while coefficients are still owed and this candidate is one
        # Algorithm 29 keeps (j ≤ i), else 0.
        # Both masks pass a value barrier, so the optimizer cannot turn one
        # into a test that skips a loop.
        is_accepted = barred(((current_index &- COEFFICIENT_COUNT) >> 31) & ((candidate &- current_index &- 1) >> 31))
        is_distinct = barred(nonzero_mask(candidate ^ current_index))
        sign = 1 &- 2 &* (signs & 1).to_i32!

        # c[j], read by passing over every coefficient, and c[j] = ±1.
        carried = 0
        COEFFICIENT_COUNT.times do |position|
          is_here = is_accepted & ~nonzero_mask(position ^ candidate)
          value = coefficients[position]
          carried |= value & is_here
          coefficients[position] = value ^ ((value ^ sign) & is_here)
        end
        # c[i] = the old c[j], when i is not j itself.
        (first_index...COEFFICIENT_COUNT).each do |position|
          is_here = is_accepted & is_distinct & ~nonzero_mask(position ^ current_index)
          value = coefficients[position]
          coefficients[position] = value ^ ((value ^ carried) & is_here)
        end

        current_index &-= is_accepted
        signs ^= (signs ^ (signs >> 1)) & is_accepted.to_i64!.to_u64!
      end
      SecretWiping.wipe(stream.to_slice)
      # Whether all τ coefficients were placed: false for fewer than one
      # challenge in 2²⁰⁰, and the same for every key. Computed from c̃, so
      # the caller passes it through `Declassification.reveal`.
      current_index == COEFFICIENT_COUNT
    end

    # Writes into *hint* the *count* hint bits of *low* + *addend* and
    # *high* (see `hint_bit`) and returns how many are one, without a
    # branch on any of them.
    @[NoInline]
    def self.make_hint(hint : Pointer(Int32), low : Pointer(Int32), addend : Pointer(Int32), high : Pointer(Int32), count : Int32, low_order_range : Int32) : Int32
      weight = 0
      count.times do |index|
        bit = hint_bit(low[index] &+ addend[index], high[index], low_order_range)
        hint[index] = bit
        weight &+= bit
      end
      weight
    end

    # Returns *mask* through a value barrier: an empty piece of inline
    # assembly the optimizer cannot see through, so what it returns stays
    # a mask in the compiled code.
    @[AlwaysInline]
    def self.barred(mask : Int32) : Int32
      barred = mask
      asm("" : "=r"(barred) : "0"(mask))
      barred
    end

    # −1 when *value* is not zero, else 0.
    @[AlwaysInline]
    def self.nonzero_mask(value : Int32) : Int32
      (value | (0 &- value)) >> 31
    end

    # One bit of MakeHint in the form of the reference code (`make_hint`
    # in `rounding.c`, the method of §5.1 of the Dilithium specification
    # that FIPS 204 §6.2 allows in place of Algorithm 39): 1 when *low* is
    # above γ₂, or below −γ₂, or equal to −γ₂ with *high* not zero; else 0.
    # Built from masks, since it runs on an attempt that the hint-weight
    # check may still reject.
    @[AlwaysInline]
    def self.hint_bit(low : Int32, high : Int32, low_order_range : Int32) : Int32
      is_above = (low_order_range &- low) >> 31
      is_below = (low &+ low_order_range) >> 31
      is_at_edge = ~nonzero_mask(low &+ low_order_range)
      (is_above | is_below | (is_at_edge & nonzero_mask(high))) & 1
    end

    # Writes 256 values of *bit_count* bits each, least significant bit
    # first, into *destination* (32 · *bit_count* bytes): for each
    # coefficient c, the value *offset* − c when *offset* is given (BitPack,
    # FIPS 204 Algorithm 17) and c itself otherwise (SimpleBitPack,
    # Algorithm 16).
    @[NoInline]
    def self.pack(destination : Bytes, coefficients : Pointer(Int32), bit_count : Int32, offset : Int32? = nil) : Nil
      buffer = 0_u64
      buffered_bits = 0
      position = 0
      COEFFICIENT_COUNT.times do |index|
        value = offset ? offset &- coefficients[index] : coefficients[index]
        buffer |= value.to_u32!.to_u64 << buffered_bits
        buffered_bits += bit_count
        while buffered_bits >= 8
          destination.unsafe_put(position, buffer.to_u8!)
          position += 1
          buffer >>= 8
          buffered_bits -= 8
        end
      end
    end

    # Reads 256 values of *bit_count* bits each from *source* into
    # *coefficients*, as they are (SimpleBitUnpack, FIPS 204 Algorithm 18).
    @[NoInline]
    def self.unpack(coefficients : Pointer(Int32), source : Bytes, bit_count : Int32) : Nil
      each_packed_value(source, bit_count) { |index, value| coefficients[index] = value }
    end

    # Reads 256 values of *bit_count* bits each from *source* and stores
    # *offset* minus each (BitUnpack, FIPS 204 Algorithm 19).
    @[NoInline]
    def self.unpack_offset(coefficients : Pointer(Int32), source : Bytes, bit_count : Int32, offset : Int32) : Nil
      each_packed_value(source, bit_count) { |index, value| coefficients[index] = offset &- value }
    end

    private def self.each_packed_value(source : Bytes, bit_count : Int32, & : Int32, Int32 ->) : Nil
      buffer = 0_u64
      buffered_bits = 0
      position = 0
      mask = (1_u64 << bit_count) &- 1
      COEFFICIENT_COUNT.times do |index|
        while buffered_bits < bit_count
          buffer |= source.unsafe_fetch(position).to_u64 << buffered_bits
          position += 1
          buffered_bits += 8
        end
        yield index, (buffer & mask).to_i32!
        buffer >>= bit_count
        buffered_bits -= bit_count
      end
    end

    # Overwrites *coefficients* with zeros through a call the optimizer
    # keeps.
    def self.wipe(coefficients : Slice(Int32)) : Nil
      SecretWiping.wipe(Bytes.new(coefficients.to_unsafe.as(UInt8*), coefficients.size * 4))
    end
  end
end
