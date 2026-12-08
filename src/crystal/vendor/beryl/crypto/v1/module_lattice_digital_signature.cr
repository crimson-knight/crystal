require "random/secure"
require "../error"
require "../secret_wiping"
require "../data_independent_timing"
require "./keccak_sponge"
require "./module_lattice_digital_signature/polynomial_ring"

module Crystal::Beryl::Crypto::V1
  # :nodoc:
  #
  # ML-DSA, the module-lattice digital signature algorithm of FIPS 204
  # (final, August 2024): what its parameter sets share.
  # `ModuleLatticeDigitalSignatureScheme`, private to this namespace, holds
  # key generation, signing and verification over encoded keys, for the
  # parameters in a `ParameterSet`; `define_parameter_set` writes the key
  # types of one parameter set on top of it.
  # `ModuleLatticeDigitalSignature44`, `65` and `87` are the three it
  # defines.
  #
  # The design follows the pq-crystals reference code (`ref/sign.c`).
  # Signing is the pure ML-DSA of FIPS 204 Algorithm 2, hedged with 32
  # random bytes; HashML-DSA (Algorithm 4) is not provided, as RFC 9881
  # §8.3 advises and the CNSA 2.0 profile for TLS requires.
  #
  # What signing does with secrets, checked in CI by the secret-flow probes
  # (`spec/probes/secret_taint.cr` and `secret_flow.cr`):
  #
  # - s₁, s₂, t₀, K, the mask y, the commitment w and the challenge c of
  #   an attempt are computed on without a branch or a memory index that
  #   depends on them, the challenge included (FIPS 204 Algorithm 29 runs
  #   in a fixed-work form), so nothing shows about an attempt that is
  #   rejected but the fact that it was;
  # - that fact is revealed twice an attempt, grouped as FIPS 204 Algorithm
  #   7 groups it: once for the checks on z and r₀ together (step 23),
  #   once for the checks on c · t₀ and the weight of the hint together
  #   (step 28). How many attempts a signature took tells about the message
  #   and the randomness, not about the key (FIPS 204 §3.6.1, footnote 3);
  # - c̃, z and h are revealed when an attempt passes every check: they are
  #   the signature;
  # - key generation reveals ρ and t₁ (the public key), and which
  #   half-bytes its sampler of s₁ and s₂ drops (Algorithm 31).
  #
  # The private seed ρ″, the mask, μ and every intermediate vector are
  # wiped before signing returns.
  module ModuleLatticeDigitalSignature
    private alias Ring = PolynomialRing

    # The size of the key-generation seed ξ and of the signing randomness.
    SEED_SIZE = 32

    # The size of μ, the message representative, and of tr, the hash of the
    # public key.
    MESSAGE_REPRESENTATIVE_SIZE = 64

    # The longest context string (FIPS 204 Algorithm 2, step 1).
    LARGEST_CONTEXT_SIZE = 255

    # The parameters of one ML-DSA parameter set (FIPS 204 §4, Table 1).
    record ParameterSet,
      # The name FIPS 204 gives it.
      name : String,
      # k, the number of rows of the matrix A.
      row_count : Int32,
      # ℓ, the number of columns of A.
      column_count : Int32,
      # η, the bound of the private key's coefficients: 2 or 4.
      eta : Int32,
      # τ, the number of ±1 coefficients in the challenge.
      challenge_weight : Int32,
      # log₂ γ₁, where γ₁ bounds the mask's coefficients: 17 or 19.
      mask_bit_count : Int32,
      # γ₂, the low-order rounding range: (q − 1)/88 or (q − 1)/32.
      low_order_range : Int32,
      # ω, the largest number of ones in the hint.
      hint_limit : Int32,
      # λ/4, the size of the challenge hash c̃.
      challenge_hash_size : Int32 do
      # β = τ · η.
      def beta : Int32
        challenge_weight * eta
      end

      # γ₁.
      def mask_range : Int32
        1 << mask_bit_count
      end

      # The bits of one packed coefficient of s₁ or s₂.
      def eta_bit_count : Int32
        eta == 2 ? 3 : 4
      end

      # The bits of one packed coefficient of w₁.
      def high_bit_count : Int32
        low_order_range == (Ring::Q - 1) // 32 ? 4 : 6
      end

      def verification_key_size : Int32
        32 + 320 * row_count
      end

      def signing_key_size : Int32
        32 + 32 + MESSAGE_REPRESENTATIVE_SIZE + 32 * ((row_count + column_count) * eta_bit_count + Ring::DROPPED_BIT_COUNT * row_count)
      end

      def signature_size : Int32
        challenge_hash_size + column_count * 32 * (mask_bit_count + 1) + hint_limit + row_count
      end
    end

    ML_DSA_44 = ParameterSet.new("ML-DSA-44", row_count: 4, column_count: 4, eta: 2, challenge_weight: 39,
      mask_bit_count: 17, low_order_range: (PolynomialRing::Q - 1) // 88, hint_limit: 80, challenge_hash_size: 32)
    ML_DSA_65 = ParameterSet.new("ML-DSA-65", row_count: 6, column_count: 5, eta: 4, challenge_weight: 49,
      mask_bit_count: 19, low_order_range: (PolynomialRing::Q - 1) // 32, hint_limit: 55, challenge_hash_size: 48)
    ML_DSA_87 = ParameterSet.new("ML-DSA-87", row_count: 8, column_count: 7, eta: 2, challenge_weight: 60,
      mask_bit_count: 19, low_order_range: (PolynomialRing::Q - 1) // 32, hint_limit: 75, challenge_hash_size: 64)

    # Defines, in the module that calls it, the constants and the
    # `VerificationKey` and `SigningKey` types of the ML-DSA parameter set
    # *parameters* (a constant of `ModuleLatticeDigitalSignature`).
    macro define_parameter_set(parameters)
      # The parameters of this set (FIPS 204 §4, Table 1).
      PARAMETERS = {{ parameters }}

      # The name FIPS 204 gives this parameter set.
      PARAMETER_SET_NAME = PARAMETERS.name

      VERIFICATION_KEY_SIZE = PARAMETERS.verification_key_size
      SIGNING_KEY_SIZE      = PARAMETERS.signing_key_size
      SIGNATURE_SIZE        = PARAMETERS.signature_size

      # The size of the seed ξ a key is generated from.
      SEED_SIZE = ::Crystal::Beryl::Crypto::V1::ModuleLatticeDigitalSignature::SEED_SIZE

      private alias Scheme = ModuleLatticeDigitalSignatureScheme
      private alias Shared = ::Crystal::Beryl::Crypto::V1::ModuleLatticeDigitalSignature

      # A public key: `VERIFICATION_KEY_SIZE` bytes, ρ ‖ t₁ (pkEncode, FIPS
      # 204 Algorithm 22).
      class VerificationKey
        @encoded : Bytes
        # tr = H(pk, 64), which every signature's message representative
        # starts from.
        @key_hash : Bytes

        # Reads *encoded*. Raises `InvalidPublicKey` when its size is not
        # `VERIFICATION_KEY_SIZE`; every value of that size is a key.
        def initialize(encoded : Bytes)
          unless encoded.size == VERIFICATION_KEY_SIZE
            raise InvalidPublicKey.new("an #{PARAMETER_SET_NAME} public key is #{VERIFICATION_KEY_SIZE} bytes, not #{encoded.size}")
          end
          @encoded = encoded.dup
          @key_hash = Scheme.hash_of_verification_key(@encoded)
        end

        # Returns a copy of the key's encoded bytes.
        def to_slice : Bytes
          @encoded.dup
        end

        # Returns whether *other* encodes the same key.
        def ==(other : VerificationKey) : Bool
          @encoded == other.@encoded
        end

        # Hashes the encoded key, so equal keys hash alike.
        def hash(hasher : Crystal::Hasher) : Crystal::Hasher
          @encoded.hash(hasher)
        end

        # Returns whether *signature* is a valid signature of *message*
        # under this key and the context string *context* (ML-DSA.Verify,
        # FIPS 204 Algorithm 3). A context longer than 255 bytes, or a
        # signature of the wrong size or with a malformed hint, is not
        # valid.
        def verify(message : Bytes | String, signature : Bytes, context : Bytes = Bytes.empty) : Bool
          return false if context.size > Shared::LARGEST_CONTEXT_SIZE

          header = StaticArray[0_u8, context.size.to_u8]
          verify_formatted(signature, header.to_slice, context, message.to_slice)
        end

        # Returns whether *signature* is valid for the M′ that
        # *list_of_parts* add up to (ML-DSA.Verify_internal, FIPS 204
        # Algorithm 8). Private, as FIPS 204 §6 asks of the internal
        # functions; the test vectors reach it through `spec/support`.
        private def verify_formatted(signature : Bytes, *list_of_parts : Bytes) : Bool
          mu = uninitialized UInt8[Shared::MESSAGE_REPRESENTATIVE_SIZE]
          Scheme.message_representative(mu.to_slice, @key_hash, *list_of_parts)
          is_valid = Scheme.verify?(PARAMETERS, @encoded, mu.to_slice, signature)
          ::Crystal::Beryl::Crypto::SecretWiping.wipe(mu.to_slice)
          is_valid
        end

        # Returns whether *signature* is valid for the 64-byte message
        # representative *mu*, computed by the caller. Private; for test
        # vectors.
        private def verify_message_representative(mu : Bytes, signature : Bytes) : Bool
          return false unless mu.size == Shared::MESSAGE_REPRESENTATIVE_SIZE

          Scheme.verify?(PARAMETERS, @encoded, mu, signature)
        end

        # :nodoc:
        #
        # tr.
        def key_hash : Bytes
          @key_hash
        end
      end

      # A private key, kept in its `SIGNING_KEY_SIZE`-byte form ρ ‖ K ‖ tr ‖
      # s₁ ‖ s₂ ‖ t₀ (skEncode, FIPS 204 Algorithm 24), with its seed ξ when
      # it was made from one.
      class SigningKey
        @expanded : Bytes
        @seed : Bytes
        @has_seed : Bool
        @is_wiped = false

        getter verification_key : VerificationKey

        # Returns a new key from a 32-byte seed drawn from `Random::Secure`
        # (ML-DSA.KeyGen, FIPS 204 Algorithm 1).
        def self.generate : self
          seed = Bytes.new(SEED_SIZE)
          Random::Secure.random_bytes(seed)
          key = from_seed(seed)
          SecretWiping.wipe(seed)
          key
        end

        # Returns the key that the 32-byte *seed* ξ determines
        # (ML-DSA.KeyGen_internal, FIPS 204 Algorithm 6).
        def self.from_seed(seed : Bytes) : self
          unless seed.size == SEED_SIZE
            raise KeySizeMismatch.new("an ML-DSA seed is #{SEED_SIZE} bytes, not #{seed.size}")
          end
          DataIndependentTiming.run do
            verification_key, expanded = Scheme.generate_key_pair(PARAMETERS, seed)
            new(expanded: expanded, seed: seed.dup, verification_key: VerificationKey.new(verification_key))
          end
        end

        # Reads the `SIGNING_KEY_SIZE`-byte form. Raises `InvalidPrivateKey`
        # when the size is wrong, when a coefficient of s₁ or s₂ is outside
        # −η..η, or when t₀ or tr is not what ρ, s₁ and s₂ determine.
        def initialize(expanded : Bytes)
          verification_key = DataIndependentTiming.run { Scheme.verification_key_of(PARAMETERS, expanded) }
          @expanded = expanded.dup
          @seed = Bytes.new(SEED_SIZE)
          @has_seed = false
          @verification_key = VerificationKey.new(verification_key)
        end

        # :nodoc:
        #
        # Takes the key that key generation computed.
        def initialize(*, @expanded : Bytes, @seed : Bytes, @verification_key : VerificationKey)
          @has_seed = true
        end

        # Returns a copy of the `SIGNING_KEY_SIZE`-byte form.
        def to_slice : Bytes
          @expanded.dup
        end

        # Returns a copy of the 32-byte seed ξ, the form RFC 9881 §6
        # recommends storing (`from_seed` reads it back), or `nil` for a key
        # read from its expanded form, which does not hold ξ.
        def seed : Bytes?
          return nil unless @has_seed

          @seed.dup
        end

        # Returns the `SIGNATURE_SIZE`-byte signature of *message* under the
        # context string *context* (ML-DSA.Sign, FIPS 204 Algorithm 2),
        # hedged with 32 bytes from `Random::Secure`. Raises
        # `ContextTooLong` when *context* is longer than 255 bytes.
        def sign(message : Bytes | String, context : Bytes = Bytes.empty) : Bytes
          randomness = uninitialized UInt8[32]
          Random::Secure.random_bytes(randomness.to_slice)
          signature = sign_with_randomness(message, context, randomness.to_slice)
          SecretWiping.wipe(randomness.to_slice)
          signature
        end

        # Returns the signature of *message* with the 32 bytes *randomness*
        # in place of fresh ones: zeros give the deterministic variant.
        # Private, like the two methods after it: FIPS 204 §6 asks that the
        # internal functions stay out of an application's reach, and one
        # that took M′ as it stands could sign in the format of HashML-DSA.
        # The test vectors reach them through `spec/support`.
        private def sign_with_randomness(message : Bytes | String, context : Bytes, randomness : Bytes) : Bytes
          if context.size > Shared::LARGEST_CONTEXT_SIZE
            raise ContextTooLong.new("an ML-DSA context string is at most #{Shared::LARGEST_CONTEXT_SIZE} bytes, not #{context.size}")
          end
          header = StaticArray[0_u8, context.size.to_u8]
          sign_formatted(randomness, header.to_slice, context, message.to_slice)
        end

        # Returns the signature of the 64-byte message representative *mu*,
        # computed by the caller. Private; for test vectors.
        private def sign_message_representative(mu : Bytes, randomness : Bytes) : Bytes
          unless mu.size == Shared::MESSAGE_REPRESENTATIVE_SIZE && randomness.size == SEED_SIZE
            raise KeySizeMismatch.new("μ is #{Shared::MESSAGE_REPRESENTATIVE_SIZE} bytes and rnd #{SEED_SIZE}, not #{mu.size} and #{randomness.size}")
          end
          refuse_if_wiped
          DataIndependentTiming.run { Scheme.sign(PARAMETERS, @expanded, mu, randomness) }
        end

        # Returns the signature of the M′ that *list_of_parts* add up to
        # (ML-DSA.Sign_internal, FIPS 204 Algorithm 7). Private.
        private def sign_formatted(randomness : Bytes, *list_of_parts : Bytes) : Bytes
          unless randomness.size == SEED_SIZE
            raise KeySizeMismatch.new("ML-DSA signing randomness is #{SEED_SIZE} bytes, not #{randomness.size}")
          end
          refuse_if_wiped
          DataIndependentTiming.run do
            mu = uninitialized UInt8[Shared::MESSAGE_REPRESENTATIVE_SIZE]
            Scheme.message_representative(mu.to_slice, Scheme.public_key_hash_of(@expanded), *list_of_parts)
            signature = Scheme.sign(PARAMETERS, @expanded, mu.to_slice, randomness)
            SecretWiping.wipe(mu.to_slice)
            signature
          end
        end

        # Overwrites the expanded key and the seed with zeros, through
        # calls the optimizer keeps, so the key holds no secret afterward
        # and `#seed` returns nil. The verification key, which is public,
        # is kept. A wiped key no longer signs: `sign` raises `KeyWiped`, and
        # `to_slice` returns zeros.
        def wipe : Nil
          SecretWiping.wipe(@expanded)
          SecretWiping.wipe(@seed)
          @has_seed = false
          @is_wiped = true
        end

        private def refuse_if_wiped : Nil
          raise KeyWiped.new("this #{PARAMETER_SET_NAME} private key was wiped") if @is_wiped
        end

        def finalize
          wipe
        end
      end
    end
  end

  # Key generation, signing and verification for one ML-DSA `ParameterSet`,
  # over keys and signatures in their encoded forms.
  #
  # Private to `Crystal::Beryl::Crypto::V1`: its functions take a message
  # representative μ and the signing randomness as they are (the internal
  # functions of FIPS 204 §6, which an application is not to call), so the
  # only way to them is through the key types `define_parameter_set`
  # writes, which build μ for pure ML-DSA and draw the randomness.
  private module ModuleLatticeDigitalSignatureScheme
    private alias Ring = ModuleLatticeDigitalSignature::PolynomialRing
    private alias ParameterSet = ModuleLatticeDigitalSignature::ParameterSet

    private COEFFICIENT_COUNT           = Ring::COEFFICIENT_COUNT
    private MESSAGE_REPRESENTATIVE_SIZE = ModuleLatticeDigitalSignature::MESSAGE_REPRESENTATIVE_SIZE

    # The parts of an encoded signing key (skDecode, FIPS 204 Algorithm
    # 25), with s₁, s₂ and t₀ as coefficient vectors.
    private class DecodedSigningKey
      getter rho : Bytes
      getter signing_seed : Bytes
      getter public_key_hash : Bytes
      getter first_secret : Slice(Int32)
      getter second_secret : Slice(Int32)
      getter low_public_part : Slice(Int32)

      def initialize(@rho, @signing_seed, @public_key_hash, @first_secret, @second_secret, @low_public_part)
      end

      def wipe : Nil
        SecretWiping.wipe(@signing_seed)
        Ring.wipe(@first_secret)
        Ring.wipe(@second_secret)
        Ring.wipe(@low_public_part)
      end
    end

    # Returns the encoded verification key and signing key that the
    # 32-byte *seed* ξ determines (ML-DSA.KeyGen_internal, FIPS 204
    # Algorithm 6).
    def self.generate_key_pair(parameters : ParameterSet, seed : Bytes) : {Bytes, Bytes}
      rows = parameters.row_count
      columns = parameters.column_count

      # (ρ, ρ′, K) = H(ξ ‖ k ‖ ℓ, 128)
      expanded_seed = Bytes.new(128)
      sponge = shake256
      sponge.absorb(seed)
      sponge.absorb(rows.to_u8)
      sponge.absorb(columns.to_u8)
      sponge.squeeze(expanded_seed)
      sponge.wipe
      # ρ is half of the public key.
      rho = Declassification.reveal(expanded_seed[0, 32].dup)
      secret_seed = expanded_seed[32, 64]
      signing_seed = expanded_seed[96, 32]

      first_secret = Slice(Int32).new(columns * COEFFICIENT_COUNT)
      second_secret = Slice(Int32).new(rows * COEFFICIENT_COUNT)
      columns.times { |index| Ring.sample_bounded(first_secret.to_unsafe + index * COEFFICIENT_COUNT, secret_seed, index.to_u16, parameters.eta) }
      rows.times { |index| Ring.sample_bounded(second_secret.to_unsafe + index * COEFFICIENT_COUNT, secret_seed, (columns + index).to_u16, parameters.eta) }

      high_part, low_part = public_parts(parameters, expand_matrix(parameters, rho), first_secret, second_secret)
      # ρ ‖ t₁ is the public key, handed out from here on.
      verification_key = Declassification.reveal(encode_verification_key(parameters, rho, high_part))
      public_key_hash = Bytes.new(MESSAGE_REPRESENTATIVE_SIZE)
      hash_into(public_key_hash, verification_key)
      signing_key = encode_signing_key(parameters, rho, signing_seed, public_key_hash, first_secret, second_secret, low_part)

      SecretWiping.wipe(expanded_seed)
      Ring.wipe(first_secret)
      Ring.wipe(second_secret)
      Ring.wipe(low_part)
      {verification_key, signing_key}
    end

    # Returns the encoded verification key of the encoded *signing_key*,
    # recomputed from ρ, s₁ and s₂. Raises `InvalidPrivateKey` when the
    # key is the wrong size, holds a coefficient of s₁ or s₂ outside
    # −η..η, or when its t₀ or its hash tr disagrees with what ρ, s₁ and
    # s₂ determine.
    def self.verification_key_of(parameters : ParameterSet, signing_key : Bytes) : Bytes
      decoded = decode_signing_key(parameters, signing_key)
      begin
        high_part, low_part = public_parts(parameters, expand_matrix(parameters, decoded.rho), decoded.first_secret, decoded.second_secret)
        verification_key = Declassification.reveal(encode_verification_key(parameters, decoded.rho, high_part))
        public_key_hash = Bytes.new(MESSAGE_REPRESENTATIVE_SIZE)
        hash_into(public_key_hash, verification_key)

        # Both comparisons join every difference before deciding, since t₀
        # is part of the private key.
        difference = 0
        low_part.size.times { |index| difference |= low_part[index] ^ decoded.low_public_part[index] }
        MESSAGE_REPRESENTATIVE_SIZE.times { |index| difference |= (public_key_hash[index] ^ decoded.public_key_hash[index]).to_i32 }
        Ring.wipe(low_part)
        # The verdict on the key is the caller's to see: it is the error.
        unless Declassification.reveal(difference == 0)
          raise InvalidPrivateKey.new("this #{parameters.name} private key's t₀ or tr does not match its ρ, s₁ and s₂")
        end
        verification_key
      ensure
        decoded.wipe
      end
    end

    # Writes μ = H(tr ‖ M′, 64) into *destination*, where M′ is the
    # concatenation of *list_of_parts* (FIPS 204 Algorithm 7, step 6).
    def self.message_representative(destination : Bytes, public_key_hash : Bytes, *list_of_parts : Bytes) : Nil
      sponge = shake256
      sponge.absorb(public_key_hash)
      list_of_parts.each { |part| sponge.absorb(part) }
      sponge.squeeze(destination)
      sponge.wipe
    end

    # Returns the tr stored in the encoded *signing_key*.
    def self.public_key_hash_of(signing_key : Bytes) : Bytes
      signing_key[64, MESSAGE_REPRESENTATIVE_SIZE]
    end

    # Returns the signature of the message representative *mu* under the
    # encoded *signing_key*, with the 32 bytes *randomness* (rnd): the
    # loop of ML-DSA.Sign_internal (FIPS 204 Algorithm 7) from step 7 on.
    def self.sign(parameters : ParameterSet, signing_key : Bytes, mu : Bytes, randomness : Bytes) : Bytes
      rows = parameters.row_count
      columns = parameters.column_count
      beta = parameters.beta
      mask_range = parameters.mask_range
      low_order_range = parameters.low_order_range
      key = decode_signing_key(parameters, signing_key)

      # ρ″ = H(K ‖ rnd ‖ μ, 64)
      mask_seed = Bytes.new(64)
      sponge = shake256
      sponge.absorb(key.signing_seed)
      sponge.absorb(randomness)
      sponge.absorb(mu)
      sponge.squeeze(mask_seed)
      sponge.wipe

      # ρ is public (the verification key starts with it); it is read here
      # from the decoded private key, which the checks treat as secret.
      matrix = expand_matrix(parameters, Declassification.reveal(key.rho))
      first_secret_ntt = key.first_secret.dup
      second_secret_ntt = key.second_secret.dup
      low_part_ntt = key.low_public_part.dup
      columns.times { |index| Ring.ntt(first_secret_ntt.to_unsafe + index * COEFFICIENT_COUNT) }
      rows.times do |index|
        Ring.ntt(second_secret_ntt.to_unsafe + index * COEFFICIENT_COUNT)
        Ring.ntt(low_part_ntt.to_unsafe + index * COEFFICIENT_COUNT)
      end

      mask = Slice(Int32).new(columns * COEFFICIENT_COUNT)
      mask_ntt = Slice(Int32).new(columns * COEFFICIENT_COUNT)
      response = Slice(Int32).new(columns * COEFFICIENT_COUNT)
      commitment_high = Slice(Int32).new(rows * COEFFICIENT_COUNT)
      commitment_low = Slice(Int32).new(rows * COEFFICIENT_COUNT)
      product = Slice(Int32).new(rows * COEFFICIENT_COUNT)
      challenge = Slice(Int32).new(COEFFICIENT_COUNT)
      hint = Slice(Int32).new(rows * COEFFICIENT_COUNT)
      packed_commitment = Bytes.new(rows * 32 * parameters.high_bit_count)
      challenge_hash = Bytes.new(parameters.challenge_hash_size)
      counter = 0_u16
      signature = Bytes.empty

      loop do
        # y = ExpandMask(ρ″, κ); w = NTT⁻¹(Â ∘ NTT(y))
        columns.times { |index| Ring.sample_mask(mask.to_unsafe + index * COEFFICIENT_COUNT, mask_seed, counter &+ index.to_u16, parameters.mask_bit_count) }
        counter &+= columns.to_u16
        mask.copy_to(mask_ntt)
        columns.times { |index| Ring.ntt(mask_ntt.to_unsafe + index * COEFFICIENT_COUNT) }
        multiply_matrix(commitment_high, matrix, mask_ntt, rows, columns)

        # (w₁, w₀) = Decompose(w); c̃ = H(μ ‖ w1Encode(w₁))
        (rows * COEFFICIENT_COUNT).times do |index|
          high, low = Ring.decompose(Ring.canonical(commitment_high[index]), low_order_range)
          commitment_high[index] = high
          commitment_low[index] = low
        end
        rows.times do |index|
          Ring.pack(packed_commitment[index * 32 * parameters.high_bit_count, 32 * parameters.high_bit_count],
            commitment_high.to_unsafe + index * COEFFICIENT_COUNT, parameters.high_bit_count)
        end
        sponge = shake256
        sponge.absorb(mu)
        sponge.absorb(packed_commitment)
        sponge.squeeze(challenge_hash)
        sponge.wipe
        # c = SampleInBall(c̃), in fixed work: this attempt may be rejected,
        # and then its challenge stays secret.
        # Whether the fixed work was enough depends on c̃ alone, and it is
        # not for fewer than one c̃ in 2²⁰⁰; that verdict, and then that
        # c̃, are let through to Algorithm 29 as written.
        is_sampled = Ring.sample_challenge_in_constant_time(challenge.to_unsafe, challenge_hash, parameters.challenge_weight)
        unless Declassification.reveal(is_sampled)
          Ring.sample_challenge(challenge.to_unsafe, Declassification.reveal(challenge_hash), parameters.challenge_weight)
        end
        Ring.ntt(challenge.to_unsafe)

        # z = y + c · s₁ and r₀ = w₀ − c · s₂. The attempt is rejected unless
        # ‖z‖∞ < γ₁ − β and ‖r₀‖∞ < γ₂ − β: one verdict for the two checks,
        # as in step 23 of Algorithm 7, so a rejected attempt does not show
        # which of them it failed.
        columns.times do |index|
          target = response.to_unsafe + index * COEFFICIENT_COUNT
          COEFFICIENT_COUNT.times { |position| target[position] = 0 }
          Ring.add_pointwise_product(target, challenge.to_unsafe, first_secret_ntt.to_unsafe + index * COEFFICIENT_COUNT)
          Ring.inverse_ntt(target)
          COEFFICIENT_COUNT.times { |position| target[position] = Ring.reduce(target[position] &+ mask[index * COEFFICIENT_COUNT + position]) }
        end
        multiply_by_challenge(product, challenge, second_secret_ntt, rows)
        (rows * COEFFICIENT_COUNT).times { |index| commitment_low[index] = Ring.reduce(commitment_low[index] &- product[index]) }
        is_rejected = Ring.any_at_least?(response.to_unsafe, columns * COEFFICIENT_COUNT, mask_range - beta) |
                      Ring.any_at_least?(commitment_low.to_unsafe, rows * COEFFICIENT_COUNT, low_order_range - beta)
        next if Declassification.reveal(is_rejected)

        # h = MakeHint(−c · t₀, w − c · s₂ + c · t₀). The attempt is rejected
        # unless ‖c · t₀‖∞ < γ₂ and h has at most ω ones: again one verdict
        # for the two checks (step 28), and the hint is made with masks,
        # since it is not yet known to be published.
        multiply_by_challenge(product, challenge, low_part_ntt, rows)
        Ring.reduce_all(product.to_unsafe, rows * COEFFICIENT_COUNT)
        hint_weight = Ring.make_hint(hint.to_unsafe, commitment_low.to_unsafe, product.to_unsafe, commitment_high.to_unsafe, rows * COEFFICIENT_COUNT, low_order_range)
        is_over_weight = ((parameters.hint_limit &- hint_weight) >> 31) != 0
        is_rejected = Ring.any_at_least?(product.to_unsafe, rows * COEFFICIENT_COUNT, low_order_range) | is_over_weight
        next if Declassification.reveal(is_rejected)

        # The attempt passed every check, so c̃, z and h are the signature.
        signature = encode_signature(parameters, Declassification.reveal(challenge_hash), revealed(response), revealed(hint))
        break
      end

      SecretWiping.wipe(mask_seed)
      key.wipe
      {first_secret_ntt, second_secret_ntt, low_part_ntt, mask, mask_ntt, response, commitment_high, commitment_low, product, challenge, hint}.each do |secret|
        Ring.wipe(secret)
      end
      SecretWiping.wipe(packed_commitment)
      SecretWiping.wipe(challenge_hash)
      signature
    end

    # Returns whether *signature* is a valid signature of the message
    # representative *mu* under the encoded *verification_key*
    # (ML-DSA.Verify_internal, FIPS 204 Algorithm 8, from step 7 on).
    # Every input is public.
    def self.verify?(parameters : ParameterSet, verification_key : Bytes, mu : Bytes, signature : Bytes) : Bool
      rows = parameters.row_count
      columns = parameters.column_count
      return false unless verification_key.size == parameters.verification_key_size
      return false unless signature.size == parameters.signature_size

      challenge_hash = signature[0, parameters.challenge_hash_size]
      response_bytesize = 32 * (parameters.mask_bit_count + 1)
      response = Slice(Int32).new(columns * COEFFICIENT_COUNT)
      columns.times do |index|
        Ring.unpack_offset(response.to_unsafe + index * COEFFICIENT_COUNT,
          signature[parameters.challenge_hash_size + index * response_bytesize, response_bytesize],
          parameters.mask_bit_count + 1, parameters.mask_range)
      end
      hint = decode_hint(parameters, signature[parameters.challenge_hash_size + columns * response_bytesize, parameters.hint_limit + rows])
      unless hint && !Ring.any_at_least?(response.to_unsafe, columns * COEFFICIENT_COUNT, parameters.mask_range - parameters.beta)
        Ring.wipe(response)
        Ring.wipe(hint) if hint
        return false
      end

      rho = verification_key[0, 32]
      matrix = expand_matrix(parameters, rho)
      challenge = Slice(Int32).new(COEFFICIENT_COUNT)
      Ring.sample_challenge(challenge.to_unsafe, challenge_hash, parameters.challenge_weight)
      Ring.ntt(challenge.to_unsafe)

      # w′ = NTT⁻¹(Â ∘ NTT(z) − NTT(c) ∘ NTT(t₁ · 2^d))
      columns.times { |index| Ring.ntt(response.to_unsafe + index * COEFFICIENT_COUNT) }
      commitment = Slice(Int32).new(rows * COEFFICIENT_COUNT)
      multiply_matrix_in_ntt_domain(commitment, matrix, response, rows, columns)
      high_part = Slice(Int32).new(COEFFICIENT_COUNT)
      scaled = Slice(Int32).new(COEFFICIENT_COUNT)
      packed_commitment = Bytes.new(rows * 32 * parameters.high_bit_count)
      rows.times do |row|
        Ring.unpack(high_part.to_unsafe, verification_key[32 + row * 320, 320], 10)
        COEFFICIENT_COUNT.times { |position| high_part[position] = high_part[position] << Ring::DROPPED_BIT_COUNT }
        Ring.ntt(high_part.to_unsafe)
        COEFFICIENT_COUNT.times { |position| scaled[position] = 0 }
        Ring.add_pointwise_product(scaled.to_unsafe, challenge.to_unsafe, high_part.to_unsafe)
        target = commitment.to_unsafe + row * COEFFICIENT_COUNT
        COEFFICIENT_COUNT.times { |position| target[position] = Ring.reduce(target[position] &- scaled[position]) }
        Ring.inverse_ntt(target)

        # w₁′ = UseHint(h, w′)
        COEFFICIENT_COUNT.times do |position|
          target[position] = Ring.use_hint(Ring.canonical(target[position]), hint[row * COEFFICIENT_COUNT + position], parameters.low_order_range)
        end
        Ring.pack(packed_commitment[row * 32 * parameters.high_bit_count, 32 * parameters.high_bit_count], target, parameters.high_bit_count)
      end

      expected_hash = Bytes.new(parameters.challenge_hash_size)
      sponge = shake256
      sponge.absorb(mu)
      sponge.absorb(packed_commitment)
      sponge.squeeze(expected_hash)
      sponge.wipe
      # μ may come from a message held in confidence, so the comparison
      # reads every byte and only its verdict is revealed.
      difference = 0_u8
      expected_hash.size.times { |index| difference |= expected_hash[index] ^ challenge_hash[index] }
      is_valid = Declassification.reveal(difference == 0_u8)

      # FIPS 204 §3.6.3 asks verification to destroy its intermediate
      # values too, since a caller may hold the message or the signature
      # in confidence.
      {response, commitment, high_part, scaled, challenge, hint, matrix}.each { |values| Ring.wipe(values) }
      SecretWiping.wipe(packed_commitment)
      SecretWiping.wipe(expected_hash)
      is_valid
    end

    # Returns H(*verification_key*, 64), the tr of that key.
    def self.hash_of_verification_key(verification_key : Bytes) : Bytes
      public_key_hash = Bytes.new(MESSAGE_REPRESENTATIVE_SIZE)
      hash_into(public_key_hash, verification_key)
      public_key_hash
    end

    # Returns *coefficients* as values that are about to be published (the
    # z and the h of an accepted signature): the same memory, passed
    # through `Declassification.reveal`.
    private def self.revealed(coefficients : Slice(Int32)) : Slice(Int32)
      published = Declassification.reveal(Bytes.new(coefficients.to_unsafe.as(UInt8*), coefficients.size * 4))
      Slice(Int32).new(published.to_unsafe.as(Int32*), coefficients.size)
    end

    private def self.shake256 : KeccakSponge
      KeccakSponge.new(Ring::SHAKE256_RATE, KeccakSponge::EXTENDABLE_OUTPUT_DOMAIN)
    end

    private def self.hash_into(destination : Bytes, input : Bytes) : Nil
      sponge = shake256
      sponge.absorb(input)
      sponge.squeeze(destination)
    end

    # Â[r][s] = RejNTTPoly(ρ ‖ s ‖ r) (ExpandA, FIPS 204 Algorithm 32),
    # row by row: entry (r, s) starts at 256 · (ℓ · r + s). *rho* is
    # public, and the sampler takes a time that depends on it.
    private def self.expand_matrix(parameters : ParameterSet, rho : Bytes) : Slice(Int32)
      rows = parameters.row_count
      columns = parameters.column_count
      matrix = Slice(Int32).new(rows * columns * COEFFICIENT_COUNT)
      rows.times do |row|
        columns.times do |column|
          Ring.sample_ntt(matrix.to_unsafe + (row * columns + column) * COEFFICIENT_COUNT, rho, column.to_u8, row.to_u8)
        end
      end
      matrix
    end

    # Writes NTT⁻¹(Â ∘ *vector_ntt*) into *destination* (k polynomials);
    # *vector_ntt* is ℓ polynomials in the NTT domain.
    private def self.multiply_matrix(destination : Slice(Int32), matrix : Slice(Int32), vector_ntt : Slice(Int32), rows : Int32, columns : Int32) : Nil
      multiply_matrix_in_ntt_domain(destination, matrix, vector_ntt, rows, columns)
      rows.times do |row|
        target = destination.to_unsafe + row * COEFFICIENT_COUNT
        Ring.reduce_all(target, COEFFICIENT_COUNT)
        Ring.inverse_ntt(target)
      end
    end

    # Writes Â ∘ *vector_ntt*, still in the NTT domain and times 2⁻³².
    private def self.multiply_matrix_in_ntt_domain(destination : Slice(Int32), matrix : Slice(Int32), vector_ntt : Slice(Int32), rows : Int32, columns : Int32) : Nil
      rows.times do |row|
        target = destination.to_unsafe + row * COEFFICIENT_COUNT
        COEFFICIENT_COUNT.times { |position| target[position] = 0 }
        columns.times do |column|
          Ring.add_pointwise_product(target, matrix.to_unsafe + (row * columns + column) * COEFFICIENT_COUNT, vector_ntt.to_unsafe + column * COEFFICIENT_COUNT)
        end
      end
    end

    # Writes NTT⁻¹(ĉ ∘ *vector_ntt*) into *destination*, for a vector of
    # *count* polynomials.
    private def self.multiply_by_challenge(destination : Slice(Int32), challenge_ntt : Slice(Int32), vector_ntt : Slice(Int32), count : Int32) : Nil
      count.times do |index|
        target = destination.to_unsafe + index * COEFFICIENT_COUNT
        COEFFICIENT_COUNT.times { |position| target[position] = 0 }
        Ring.add_pointwise_product(target, challenge_ntt.to_unsafe, vector_ntt.to_unsafe + index * COEFFICIENT_COUNT)
        Ring.inverse_ntt(target)
      end
    end

    # Returns (t₁, t₀) = Power2Round(NTT⁻¹(Â ∘ NTT(s₁)) + s₂), each k
    # polynomials, for the expanded *matrix* Â.
    private def self.public_parts(parameters : ParameterSet, matrix : Slice(Int32), first_secret : Slice(Int32), second_secret : Slice(Int32)) : {Slice(Int32), Slice(Int32)}
      rows = parameters.row_count
      columns = parameters.column_count
      first_secret_ntt = first_secret.dup
      columns.times { |index| Ring.ntt(first_secret_ntt.to_unsafe + index * COEFFICIENT_COUNT) }
      high_part = Slice(Int32).new(rows * COEFFICIENT_COUNT)
      low_part = Slice(Int32).new(rows * COEFFICIENT_COUNT)
      multiply_matrix(high_part, matrix, first_secret_ntt, rows, columns)
      (rows * COEFFICIENT_COUNT).times do |index|
        high, low = Ring.power2round(Ring.canonical(high_part[index] &+ second_secret[index]))
        high_part[index] = high
        low_part[index] = low
      end
      Ring.wipe(first_secret_ntt)
      {high_part, low_part}
    end

    # pkEncode (FIPS 204 Algorithm 22): ρ ‖ t₁, ten bits a coefficient.
    private def self.encode_verification_key(parameters : ParameterSet, rho : Bytes, high_part : Slice(Int32)) : Bytes
      encoded = Bytes.new(parameters.verification_key_size)
      rho.copy_to(encoded[0, 32])
      parameters.row_count.times do |row|
        Ring.pack(encoded[32 + row * 320, 320], high_part.to_unsafe + row * COEFFICIENT_COUNT, 10)
      end
      encoded
    end

    # skEncode (FIPS 204 Algorithm 24): ρ ‖ K ‖ tr ‖ s₁ ‖ s₂ ‖ t₀.
    private def self.encode_signing_key(parameters : ParameterSet, rho : Bytes, signing_seed : Bytes, public_key_hash : Bytes,
                                        first_secret : Slice(Int32), second_secret : Slice(Int32), low_part : Slice(Int32)) : Bytes
      encoded = Bytes.new(parameters.signing_key_size)
      rho.copy_to(encoded[0, 32])
      signing_seed.copy_to(encoded[32, 32])
      public_key_hash.copy_to(encoded[64, MESSAGE_REPRESENTATIVE_SIZE])
      offset = 64 + MESSAGE_REPRESENTATIVE_SIZE
      secret_bytesize = 32 * parameters.eta_bit_count
      parameters.column_count.times do |index|
        Ring.pack(encoded[offset, secret_bytesize], first_secret.to_unsafe + index * COEFFICIENT_COUNT, parameters.eta_bit_count, parameters.eta)
        offset += secret_bytesize
      end
      parameters.row_count.times do |index|
        Ring.pack(encoded[offset, secret_bytesize], second_secret.to_unsafe + index * COEFFICIENT_COUNT, parameters.eta_bit_count, parameters.eta)
        offset += secret_bytesize
      end
      low_bytesize = 32 * Ring::DROPPED_BIT_COUNT
      parameters.row_count.times do |index|
        Ring.pack(encoded[offset, low_bytesize], low_part.to_unsafe + index * COEFFICIENT_COUNT, Ring::DROPPED_BIT_COUNT, 1 << (Ring::DROPPED_BIT_COUNT - 1))
        offset += low_bytesize
      end
      encoded
    end

    private def self.decode_signing_key(parameters : ParameterSet, encoded : Bytes) : DecodedSigningKey
      unless encoded.size == parameters.signing_key_size
        raise InvalidPrivateKey.new("an #{parameters.name} private key is #{parameters.signing_key_size} bytes, not #{encoded.size}")
      end
      rows = parameters.row_count
      columns = parameters.column_count
      first_secret = Slice(Int32).new(columns * COEFFICIENT_COUNT)
      second_secret = Slice(Int32).new(rows * COEFFICIENT_COUNT)
      low_part = Slice(Int32).new(rows * COEFFICIENT_COUNT)
      offset = 64 + MESSAGE_REPRESENTATIVE_SIZE
      secret_bytesize = 32 * parameters.eta_bit_count
      columns.times do |index|
        Ring.unpack_offset(first_secret.to_unsafe + index * COEFFICIENT_COUNT, encoded[offset, secret_bytesize], parameters.eta_bit_count, parameters.eta)
        offset += secret_bytesize
      end
      rows.times do |index|
        Ring.unpack_offset(second_secret.to_unsafe + index * COEFFICIENT_COUNT, encoded[offset, secret_bytesize], parameters.eta_bit_count, parameters.eta)
        offset += secret_bytesize
      end
      low_bytesize = 32 * Ring::DROPPED_BIT_COUNT
      rows.times do |index|
        Ring.unpack_offset(low_part.to_unsafe + index * COEFFICIENT_COUNT, encoded[offset, low_bytesize], Ring::DROPPED_BIT_COUNT, 1 << (Ring::DROPPED_BIT_COUNT - 1))
        offset += low_bytesize
      end

      # A coefficient of s₁ or s₂ below −η comes from a packed value above
      # 2η, which no key that key generation wrote holds. The scan joins
      # every verdict before deciding.
      is_out_of_range = Ring.any_at_least?(first_secret.to_unsafe, columns * COEFFICIENT_COUNT, parameters.eta + 1) |
                        Ring.any_at_least?(second_secret.to_unsafe, rows * COEFFICIENT_COUNT, parameters.eta + 1)
      if Declassification.reveal(is_out_of_range)
        Ring.wipe(first_secret)
        Ring.wipe(second_secret)
        Ring.wipe(low_part)
        raise InvalidPrivateKey.new("this #{parameters.name} private key holds a coefficient of s₁ or s₂ outside −η..η")
      end
      # ρ is public: the verification key starts with it.
      DecodedSigningKey.new(Declassification.reveal(encoded[0, 32].dup), encoded[32, 32].dup, encoded[64, MESSAGE_REPRESENTATIVE_SIZE].dup, first_secret, second_secret, low_part)
    end

    # sigEncode (FIPS 204 Algorithm 26): c̃ ‖ z ‖ the hint (HintBitPack,
    # Algorithm 20).
    private def self.encode_signature(parameters : ParameterSet, challenge_hash : Bytes, response : Slice(Int32), hint : Slice(Int32)) : Bytes
      signature = Bytes.new(parameters.signature_size)
      challenge_hash.copy_to(signature[0, parameters.challenge_hash_size])
      offset = parameters.challenge_hash_size
      response_bytesize = 32 * (parameters.mask_bit_count + 1)
      parameters.column_count.times do |index|
        Ring.pack(signature[offset, response_bytesize], response.to_unsafe + index * COEFFICIENT_COUNT, parameters.mask_bit_count + 1, parameters.mask_range)
        offset += response_bytesize
      end
      packed_hint = signature[offset, parameters.hint_limit + parameters.row_count]
      position = 0
      parameters.row_count.times do |row|
        COEFFICIENT_COUNT.times do |index|
          next if hint[row * COEFFICIENT_COUNT + index] == 0

          packed_hint[position] = index.to_u8
          position += 1
        end
        packed_hint[parameters.hint_limit + row] = position.to_u8
      end
      signature
    end

    # HintBitUnpack (FIPS 204 Algorithm 21): the hint as k polynomials of
    # zeros and ones, or nil for an encoding that is not the one
    # HintBitPack writes (positions out of order or repeated, a count
    # that goes down or passes ω, a nonzero byte in the unused part).
    private def self.decode_hint(parameters : ParameterSet, packed_hint : Bytes) : Slice(Int32)?
      rows = parameters.row_count
      limit = parameters.hint_limit
      hint = Slice(Int32).new(rows * COEFFICIENT_COUNT)
      position = 0
      rows.times do |row|
        row_end = packed_hint[limit + row].to_i32
        return nil if row_end < position || row_end > limit

        row_start = position
        while position < row_end
          return nil if position > row_start && packed_hint[position - 1] >= packed_hint[position]

          hint[row * COEFFICIENT_COUNT + packed_hint[position]] = 1
          position += 1
        end
      end
      (position...limit).each { |index| return nil unless packed_hint[index] == 0 }
      hint
    end
  end
end
