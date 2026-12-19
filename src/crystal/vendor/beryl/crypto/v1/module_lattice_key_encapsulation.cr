require "random/secure"
require "../error"
require "../secret_wiping"
require "../constant_time_selection"
require "../data_independent_timing"
require "../declassification"
require "./module_lattice_key_encapsulation/polynomial_ring"
require "./module_lattice_key_encapsulation/hash_functions"

module Crystal::Beryl::Crypto::V1
  # :nodoc:
  #
  # What the parameter sets of ML-KEM (FIPS 203, final, August 2024) share:
  # the ring R_q with its encodings and samplers, the hash functions H, G
  # and J, and `define_parameter_set`, which writes the key types of one
  # parameter set from k, d_u and d_v. `ModuleLatticeKeyEncapsulation768`
  # and `ModuleLatticeKeyEncapsulation1024` are the two it defines; both use
  # η₁ = η₂ = 2, the only value the sampler in `PolynomialRing` draws.
  #
  # The design follows Go's `crypto/internal/fips140/mlkem` (Filippo
  # Valsorda's implementation, itself checked against the pq-crystals
  # reference code): coefficients below q in `UInt16`, Barrett reduction,
  # compression by multiplication instead of division, and the matrix Â
  # expanded once when a key is read and kept with it.
  #
  # Nothing that touches a secret (the seeds d and z, ŝ, the decrypted
  # message, the re-encryption and its comparison with the ciphertext)
  # branches on it or indexes memory by it. Decapsulation compares the two
  # ciphertexts by accumulating their difference and picks between K′ and
  # K̄ = J(z ‖ c) with `ConstantTimeSelection.copy_if`, whose mask passes a
  # value barrier, so a ciphertext that does not re-encrypt is rejected
  # implicitly, in the same time. Intermediate secrets are wiped.
  module ModuleLatticeKeyEncapsulation
    # Overwrites *count* coefficients with zeros through a call the
    # optimizer keeps.
    def self.wipe_coefficients(coefficients : Pointer(UInt16), count : Int32) : Nil
      SecretWiping.wipe(Bytes.new(coefficients.as(UInt8*), count * 2))
    end

    # Defines, in the module that calls it, the constants and the
    # `Encapsulation`, `EncapsulationKey` and `DecapsulationKey` types of the
    # ML-KEM parameter set called *name* (FIPS 203 §8, Table 2):
    # *vector_length* is k, *u_bit_count* is d_u and *v_bit_count* is d_v.
    # All three must be number literals, since the sizes of the stack arrays
    # come from them.
    macro define_parameter_set(name, vector_length, u_bit_count, v_bit_count)
      # k, the number of polynomials in each vector.
      VECTOR_LENGTH = {{ vector_length }}

      # The name FIPS 203 gives this parameter set.
      PARAMETER_SET_NAME = {{ name }}

      ENCAPSULATION_KEY_SIZE = {{ 384 * vector_length + 32 }}
      DECAPSULATION_KEY_SIZE = {{ 768 * vector_length + 96 }}
      CIPHERTEXT_SIZE        = {{ 32 * (u_bit_count * vector_length + v_bit_count) }}
      SHARED_SECRET_SIZE     = 32

      # The size of the seeds d and z and of the message m.
      SEED_SIZE = 32

      # The bits per coefficient of the ciphertext's two parts (d_u and d_v).
      U_BIT_COUNT = {{ u_bit_count }}
      V_BIT_COUNT = {{ v_bit_count }}

      private alias Ring = ::Crystal::Beryl::Crypto::V1::ModuleLatticeKeyEncapsulation::PolynomialRing
      private alias HashFunctions = ::Crystal::Beryl::Crypto::V1::ModuleLatticeKeyEncapsulation::HashFunctions

      private POLYNOMIAL_BYTESIZE      = Ring::ENCODED_12_BYTESIZE
      private VECTOR_COEFFICIENT_COUNT = VECTOR_LENGTH * Ring::COEFFICIENT_COUNT
      private MATRIX_COEFFICIENT_COUNT = VECTOR_LENGTH * VECTOR_COEFFICIENT_COUNT
      private ENCODED_VECTOR_BYTESIZE  = VECTOR_LENGTH * POLYNOMIAL_BYTESIZE
      private U_POLYNOMIAL_BYTESIZE    = 32 * U_BIT_COUNT
      private U_BYTESIZE               = VECTOR_LENGTH * U_POLYNOMIAL_BYTESIZE

      # The result of encapsulation: the ciphertext to send and the shared
      # secret to keep. The caller owns the secret; `wipe` overwrites it once
      # it has been used (copied into a key schedule, for example).
      struct Encapsulation
        getter ciphertext : Bytes
        getter shared_secret : Bytes

        def initialize(@ciphertext : Bytes, @shared_secret : Bytes)
        end

        # Overwrites the shared secret with zeros, in place: every slice that
        # shares its memory reads zeros afterward.
        def wipe : Nil
          SecretWiping.wipe(@shared_secret)
        end
      end

      # An encapsulation key: `ENCAPSULATION_KEY_SIZE` bytes, ByteEncode₁₂(t̂) ‖ ρ. Reading one
      # runs the modulus check of FIPS 203 §7.2 and expands the matrix Â from
      # ρ, so each encapsulation to the same key skips that work.
      class EncapsulationKey
        @encoded : Bytes
        # t̂, k polynomials in the NTT domain.
        @public_vector = StaticArray(UInt16, {{ 256 * vector_length }}).new(0_u16)
        # Â, row by row: entry (i, j) starts at 256 · (k · i + j).
        @matrix = StaticArray(UInt16, {{ 256 * vector_length * vector_length }}).new(0_u16)
        # H(ek), which `encapsulate` and decapsulation hash with the message.
        @key_hash = StaticArray(UInt8, 32).new(0_u8)

        # Reads *bytes* (`ENCAPSULATION_KEY_SIZE` bytes). Raises `InvalidEncapsulationKey` when
        # the size is wrong or a coefficient of t̂ is not below q.
        def initialize(bytes : Bytes)
          unless bytes.size == ENCAPSULATION_KEY_SIZE
            raise InvalidEncapsulationKey.new("an #{PARAMETER_SET_NAME} encapsulation key is #{ENCAPSULATION_KEY_SIZE} bytes, not #{bytes.size}")
          end
          is_below_modulus = true
          VECTOR_LENGTH.times do |index|
            is_below_modulus &= Ring.decode_12_below_modulus?(
              @public_vector.to_unsafe + index * Ring::COEFFICIENT_COUNT,
              bytes[index * POLYNOMIAL_BYTESIZE, POLYNOMIAL_BYTESIZE])
          end
          unless is_below_modulus
            raise InvalidEncapsulationKey.new("an #{PARAMETER_SET_NAME} encapsulation key holds a coefficient not below q (FIPS 203 §7.2)")
          end
          @encoded = bytes.dup
          expand_matrix
          HashFunctions.hash_h(@key_hash.to_slice, @encoded)
        end

        # :nodoc:
        #
        # Takes the key that key generation computed, with its t̂ and Â.
        def initialize(*, encoded : Bytes, public_vector : Pointer(UInt16), matrix : Pointer(UInt16))
          @encoded = encoded.dup
          public_vector.copy_to(@public_vector.to_unsafe, VECTOR_COEFFICIENT_COUNT)
          matrix.copy_to(@matrix.to_unsafe, MATRIX_COEFFICIENT_COUNT)
          HashFunctions.hash_h(@key_hash.to_slice, @encoded)
        end

        # Returns a copy of the key's encoded bytes.
        def to_slice : Bytes
          @encoded.dup
        end

        # Returns whether *other* encodes the same key.
        def ==(other : EncapsulationKey) : Bool
          @encoded == other.@encoded
        end

        # Hashes the encoded key, so equal keys hash alike.
        def hash(hasher : Crystal::Hasher) : Crystal::Hasher
          @encoded.hash(hasher)
        end

        # Returns a ciphertext and a 32-byte shared secret, from a message
        # drawn from `Random::Secure` (ML-KEM.Encaps, FIPS 203 Algorithm 20).
        def encapsulate : Encapsulation
          message = StaticArray(UInt8, 32).new(0_u8)
          Random::Secure.random_bytes(message.to_slice)
          encapsulation = encapsulate(message.to_slice)
          SecretWiping.wipe(message.to_slice)
          encapsulation
        end

        # Returns the ciphertext and shared secret for the 32-byte *message*
        # (ML-KEM.Encaps_internal, FIPS 203 Algorithm 17). For test vectors:
        # a message that is not random gives away the shared secret.
        def encapsulate(message : Bytes) : Encapsulation
          unless message.size == SEED_SIZE
            raise KeySizeMismatch.new("an ML-KEM message is #{SEED_SIZE} bytes, not #{message.size}")
          end
          DataIndependentTiming.run do
            derived = StaticArray(UInt8, 64).new(0_u8)
            HashFunctions.hash_g(derived.to_slice, message, @key_hash.to_slice)
            ciphertext = Bytes.new(CIPHERTEXT_SIZE)
            encrypt(ciphertext, message, derived.to_slice[32, 32])
            shared_secret = derived.to_slice[0, SHARED_SECRET_SIZE].dup
            SecretWiping.wipe(derived.to_slice)
            Encapsulation.new(ciphertext, shared_secret)
          end
        end

        # :nodoc:
        #
        # H(ek).
        def key_hash : Bytes
          @key_hash.to_slice
        end

        # :nodoc:
        #
        # K-PKE.Encrypt (FIPS 203 Algorithm 14): writes the encryption of the
        # 32-byte *message* under the 32 bytes of *randomness* into
        # *ciphertext* (`CIPHERTEXT_SIZE` bytes).
        def encrypt(ciphertext : Bytes, message : Bytes, randomness : Bytes) : Nil
          unless ciphertext.size == CIPHERTEXT_SIZE && message.size == SEED_SIZE && randomness.size == SEED_SIZE
            raise KeySizeMismatch.new("K-PKE.Encrypt takes a #{CIPHERTEXT_SIZE}-byte ciphertext buffer and a #{SEED_SIZE}-byte message and randomness, " \
                                      "not #{ciphertext.size}, #{message.size} and #{randomness.size}")
          end
          coefficient_count = Ring::COEFFICIENT_COUNT
          secret_vector = StaticArray(UInt16, {{ 256 * vector_length }}).new(0_u16)
          first_error = StaticArray(UInt16, {{ 256 * vector_length }}).new(0_u16)
          second_error = StaticArray(UInt16, 256).new(0_u16)
          VECTOR_LENGTH.times do |index|
            Ring.sample_centered_binomial(secret_vector.to_unsafe + index * coefficient_count, randomness, index.to_u8)
          end
          VECTOR_LENGTH.times do |index|
            Ring.sample_centered_binomial(first_error.to_unsafe + index * coefficient_count, randomness, (VECTOR_LENGTH + index).to_u8)
          end
          Ring.sample_centered_binomial(second_error.to_unsafe, randomness, (2 * VECTOR_LENGTH).to_u8)
          VECTOR_LENGTH.times { |index| Ring.ntt(secret_vector.to_unsafe + index * coefficient_count) }

          # u = NTT⁻¹(Âᵀ ∘ ŷ) + e₁
          vector_u = StaticArray(UInt16, {{ 256 * vector_length }}).new(0_u16)
          VECTOR_LENGTH.times do |row|
            row_of_u = vector_u.to_unsafe + row * coefficient_count
            VECTOR_LENGTH.times do |column|
              entry = @matrix.to_unsafe + (column * VECTOR_LENGTH + row) * coefficient_count
              Ring.add_ntt_product(row_of_u, entry, secret_vector.to_unsafe + column * coefficient_count)
            end
            Ring.inverse_ntt(row_of_u)
            Ring.add_into(row_of_u, first_error.to_unsafe + row * coefficient_count)
            Ring.compress_and_encode(ciphertext[row * U_POLYNOMIAL_BYTESIZE, U_POLYNOMIAL_BYTESIZE], row_of_u, U_BIT_COUNT)
          end

          # v = NTT⁻¹(t̂ᵀ ∘ ŷ) + e₂ + Decompress₁(ByteDecode₁(m))
          polynomial_v = StaticArray(UInt16, 256).new(0_u16)
          VECTOR_LENGTH.times do |index|
            Ring.add_ntt_product(polynomial_v.to_unsafe, @public_vector.to_unsafe + index * coefficient_count,
              secret_vector.to_unsafe + index * coefficient_count)
          end
          Ring.inverse_ntt(polynomial_v.to_unsafe)
          Ring.add_into(polynomial_v.to_unsafe, second_error.to_unsafe)
          message_polynomial = StaticArray(UInt16, 256).new(0_u16)
          Ring.decode_and_decompress(message_polynomial.to_unsafe, message, 1)
          Ring.add_into(polynomial_v.to_unsafe, message_polynomial.to_unsafe)
          Ring.compress_and_encode(ciphertext[U_BYTESIZE, CIPHERTEXT_SIZE - U_BYTESIZE], polynomial_v.to_unsafe, V_BIT_COUNT)

          ::Crystal::Beryl::Crypto::V1::ModuleLatticeKeyEncapsulation.wipe_coefficients(secret_vector.to_unsafe, VECTOR_COEFFICIENT_COUNT)
          ::Crystal::Beryl::Crypto::V1::ModuleLatticeKeyEncapsulation.wipe_coefficients(first_error.to_unsafe, VECTOR_COEFFICIENT_COUNT)
          ::Crystal::Beryl::Crypto::V1::ModuleLatticeKeyEncapsulation.wipe_coefficients(second_error.to_unsafe, coefficient_count)
          ::Crystal::Beryl::Crypto::V1::ModuleLatticeKeyEncapsulation.wipe_coefficients(vector_u.to_unsafe, VECTOR_COEFFICIENT_COUNT)
          ::Crystal::Beryl::Crypto::V1::ModuleLatticeKeyEncapsulation.wipe_coefficients(polynomial_v.to_unsafe, coefficient_count)
          ::Crystal::Beryl::Crypto::V1::ModuleLatticeKeyEncapsulation.wipe_coefficients(message_polynomial.to_unsafe, coefficient_count)
        end

        # Â[i][j] = SampleNTT(ρ ‖ j ‖ i) (FIPS 203 Algorithm 13, steps 3 to 7).
        private def expand_matrix : Nil
          rho = @encoded[ENCODED_VECTOR_BYTESIZE, SEED_SIZE]
          VECTOR_LENGTH.times do |row|
            VECTOR_LENGTH.times do |column|
              entry = @matrix.to_unsafe + (row * VECTOR_LENGTH + column) * Ring::COEFFICIENT_COUNT
              Ring.sample_ntt(entry, rho, column.to_u8, row.to_u8)
            end
          end
        end
      end

      # A decapsulation key: ŝ, the implicit-rejection seed z and the
      # encapsulation key. Its expanded form (`DECAPSULATION_KEY_SIZE` bytes,
      # FIPS 203 §7.1) is
      # ByteEncode₁₂(ŝ) ‖ ek ‖ H(ek) ‖ z.
      class DecapsulationKey
        # ŝ, k polynomials in the NTT domain.
        @secret_vector = StaticArray(UInt16, {{ 256 * vector_length }}).new(0_u16)
        # z, the seed of the implicit-rejection secret J(z ‖ c).
        @implicit_rejection_seed = StaticArray(UInt8, 32).new(0_u8)
        # d ‖ z, kept when the key came from its seeds.
        @seed = StaticArray(UInt8, 64).new(0_u8)
        @has_seed = false
        @is_wiped = false

        getter encapsulation_key : EncapsulationKey

        # True once this decapsulation key has been wiped with `wipe`.
        def wiped? : Bool
          @is_wiped
        end

        # Returns a new key from 32-byte seeds d and z drawn from
        # `Random::Secure` (ML-KEM.KeyGen, FIPS 203 Algorithm 19).
        def self.generate : self
          seeds = StaticArray(UInt8, 64).new(0_u8)
          Random::Secure.random_bytes(seeds.to_slice)
          key = from_seed(seeds.to_slice[0, SEED_SIZE], seeds.to_slice[SEED_SIZE, SEED_SIZE])
          SecretWiping.wipe(seeds.to_slice)
          key
        end

        # Returns the key that the 32-byte seeds *d* and *z* determine
        # (ML-KEM.KeyGen_internal, FIPS 203 Algorithm 16).
        def self.from_seed(d : Bytes, z : Bytes) : self
          unless d.size == SEED_SIZE && z.size == SEED_SIZE
            raise KeySizeMismatch.new("ML-KEM seeds d and z are #{SEED_SIZE} bytes each, not #{d.size} and #{z.size}")
          end
          DataIndependentTiming.run { generate_from_seed(d, z) }
        end

        private def self.generate_from_seed(d : Bytes, z : Bytes) : self
          # (ρ, σ) = G(d ‖ k)
          derived = StaticArray(UInt8, 64).new(0_u8)
          parameter = StaticArray[VECTOR_LENGTH.to_u8]
          HashFunctions.hash_g(derived.to_slice, d, parameter.to_slice)
          # ρ is published in the encapsulation key, and the matrix sampler
          # branches on it, as FIPS 203 allows for public data.
          rho = Declassification.reveal(derived.to_slice[0, SEED_SIZE])
          key = generate_from_expanded_seeds(rho, derived.to_slice[SEED_SIZE, SEED_SIZE], z)
          key.remember_seed(d, z)
          SecretWiping.wipe(derived.to_slice)
          key
        end

        # :nodoc:
        #
        # K-PKE.KeyGen from ρ and σ (FIPS 203 Algorithm 13, steps 3 to 21),
        # with z: the part of key generation that runs on secrets. The timing
        # check calls it directly, holding the public ρ fixed, since the
        # matrix sampler may take a time that depends on ρ.
        def self.generate_from_expanded_seeds(rho : Bytes, sigma : Bytes, z : Bytes) : self
          unless rho.size == SEED_SIZE && sigma.size == SEED_SIZE && z.size == SEED_SIZE
            raise KeySizeMismatch.new("ρ, σ and z are #{SEED_SIZE} bytes each, not #{rho.size}, #{sigma.size} and #{z.size}")
          end
          coefficient_count = Ring::COEFFICIENT_COUNT

          matrix = StaticArray(UInt16, {{ 256 * vector_length * vector_length }}).new(0_u16)
          VECTOR_LENGTH.times do |row|
            VECTOR_LENGTH.times do |column|
              Ring.sample_ntt(matrix.to_unsafe + (row * VECTOR_LENGTH + column) * coefficient_count, rho, column.to_u8, row.to_u8)
            end
          end

          secret_vector = StaticArray(UInt16, {{ 256 * vector_length }}).new(0_u16)
          error_vector = StaticArray(UInt16, {{ 256 * vector_length }}).new(0_u16)
          VECTOR_LENGTH.times do |index|
            Ring.sample_centered_binomial(secret_vector.to_unsafe + index * coefficient_count, sigma, index.to_u8)
          end
          VECTOR_LENGTH.times do |index|
            Ring.sample_centered_binomial(error_vector.to_unsafe + index * coefficient_count, sigma, (VECTOR_LENGTH + index).to_u8)
          end
          VECTOR_LENGTH.times do |index|
            Ring.ntt(secret_vector.to_unsafe + index * coefficient_count)
            Ring.ntt(error_vector.to_unsafe + index * coefficient_count)
          end

          # t̂ = Â ∘ ŝ + ê
          public_vector = StaticArray(UInt16, {{ 256 * vector_length }}).new(0_u16)
          encoded = Bytes.new(ENCAPSULATION_KEY_SIZE)
          VECTOR_LENGTH.times do |row|
            row_of_t = public_vector.to_unsafe + row * coefficient_count
            VECTOR_LENGTH.times do |column|
              Ring.add_ntt_product(row_of_t, matrix.to_unsafe + (row * VECTOR_LENGTH + column) * coefficient_count,
                secret_vector.to_unsafe + column * coefficient_count)
            end
            Ring.add_into(row_of_t, error_vector.to_unsafe + row * coefficient_count)
            Ring.encode_12(encoded[row * POLYNOMIAL_BYTESIZE, POLYNOMIAL_BYTESIZE], row_of_t)
          end
          rho.copy_to(encoded[ENCODED_VECTOR_BYTESIZE, SEED_SIZE])

          # t̂ ‖ ρ is the public key, handed out from here on.
          Declassification.reveal(encoded)
          encapsulation_key = EncapsulationKey.new(encoded: encoded, public_vector: public_vector.to_unsafe, matrix: matrix.to_unsafe)
          key = new(secret_vector: secret_vector.to_unsafe, implicit_rejection_seed: z, encapsulation_key: encapsulation_key)

          ::Crystal::Beryl::Crypto::V1::ModuleLatticeKeyEncapsulation.wipe_coefficients(secret_vector.to_unsafe, VECTOR_COEFFICIENT_COUNT)
          ::Crystal::Beryl::Crypto::V1::ModuleLatticeKeyEncapsulation.wipe_coefficients(error_vector.to_unsafe, VECTOR_COEFFICIENT_COUNT)
          key
        end

        # Reads the expanded form of FIPS 203 §7.1. Raises
        # `InvalidDecapsulationKey` when the size is wrong, when H of the
        # embedded encapsulation key differs from the hash stored after it
        # (the check of FIPS 203 §7.3), or when the embedded encapsulation key
        # fails its own modulus check.
        def initialize(expanded : Bytes)
          unless expanded.size == DECAPSULATION_KEY_SIZE
            raise InvalidDecapsulationKey.new("an #{PARAMETER_SET_NAME} decapsulation key is #{DECAPSULATION_KEY_SIZE} bytes, not #{expanded.size}")
          end
          encoded_key = expanded[ENCODED_VECTOR_BYTESIZE, ENCAPSULATION_KEY_SIZE]
          stored_hash = expanded[ENCODED_VECTOR_BYTESIZE + ENCAPSULATION_KEY_SIZE, 32]
          @encapsulation_key = self.class.read_embedded_encapsulation_key(encoded_key)
          # The key and the stored hash are public, so they compare plainly.
          unless @encapsulation_key.key_hash == stored_hash
            raise InvalidDecapsulationKey.new("the hash inside this #{PARAMETER_SET_NAME} decapsulation key does not match its encapsulation key (FIPS 203 §7.3)")
          end
          VECTOR_LENGTH.times do |index|
            Ring.decode_12(@secret_vector.to_unsafe + index * Ring::COEFFICIENT_COUNT,
              expanded[index * POLYNOMIAL_BYTESIZE, POLYNOMIAL_BYTESIZE])
          end
          expanded[DECAPSULATION_KEY_SIZE - SEED_SIZE, SEED_SIZE].copy_to(@implicit_rejection_seed.to_slice)
        end

        protected def self.read_embedded_encapsulation_key(encoded_key : Bytes) : EncapsulationKey
          EncapsulationKey.new(encoded_key)
        rescue error : InvalidEncapsulationKey
          raise InvalidDecapsulationKey.new("the encapsulation key inside this decapsulation key is invalid: #{error.message}")
        end

        # :nodoc:
        #
        # Takes the key that key generation computed.
        def initialize(*, secret_vector : Pointer(UInt16), implicit_rejection_seed : Bytes, @encapsulation_key : EncapsulationKey)
          secret_vector.copy_to(@secret_vector.to_unsafe, VECTOR_COEFFICIENT_COUNT)
          implicit_rejection_seed.copy_to(@implicit_rejection_seed.to_slice)
        end

        # Returns the expanded form: ByteEncode₁₂(ŝ) ‖ ek ‖ H(ek) ‖ z.
        def to_slice : Bytes
          expanded = Bytes.new(DECAPSULATION_KEY_SIZE)
          VECTOR_LENGTH.times do |index|
            Ring.encode_12(expanded[index * POLYNOMIAL_BYTESIZE, POLYNOMIAL_BYTESIZE],
              @secret_vector.to_unsafe + index * Ring::COEFFICIENT_COUNT)
          end
          @encapsulation_key.to_slice.copy_to(expanded[ENCODED_VECTOR_BYTESIZE, ENCAPSULATION_KEY_SIZE])
          @encapsulation_key.key_hash.copy_to(expanded[ENCODED_VECTOR_BYTESIZE + ENCAPSULATION_KEY_SIZE, 32])
          @implicit_rejection_seed.to_slice.copy_to(expanded[DECAPSULATION_KEY_SIZE - SEED_SIZE, SEED_SIZE])
          expanded
        end

        # Returns a copy of the 64-byte seed d ‖ z, the form FIPS 203 §7.1
        # recommends storing (`from_seed` reads it back), or `nil` for a key read
        # from its expanded form (which does not hold d) or after `wipe`.
        # Callers owning the returned buffer should wipe it with
        # `Crystal::Beryl::Crypto::SecretWiping.wipe`, or use the block form `#seed(&)`
        # which wipes the copy automatically in `ensure`.
        def seed : Bytes?
          return nil unless @has_seed

          @seed.to_slice.dup
        end

        # Yields a copy of the 64-byte seed d ‖ z and wipes that copy in
        # `ensure` before returning. Returns `nil` without yielding when the
        # key has no seed (read from its expanded form or wiped).
        def seed(& : Bytes -> T) : T? forall T
          copy = seed
          return nil unless copy

          begin
            yield copy
          ensure
            SecretWiping.wipe(copy)
          end
        end

        protected def remember_seed(d : Bytes, z : Bytes) : Nil
          d.copy_to(@seed.to_slice[0, SEED_SIZE])
          z.copy_to(@seed.to_slice[SEED_SIZE, SEED_SIZE])
          @has_seed = true
        end

        # Returns the 32-byte shared secret for *ciphertext* (ML-KEM.Decaps,
        # FIPS 203 Algorithms 18 and 21). A ciphertext that does not
        # re-encrypt to itself gets J(z ‖ c), a secret unrelated to the key,
        # chosen in constant time. Raises `CiphertextSizeMismatch` only when
        # *ciphertext* is not `CIPHERTEXT_SIZE` bytes.
        def decapsulate(ciphertext : Bytes) : Bytes
          refuse_if_wiped
          unless ciphertext.size == CIPHERTEXT_SIZE
            raise CiphertextSizeMismatch.new("an #{PARAMETER_SET_NAME} ciphertext is #{CIPHERTEXT_SIZE} bytes, not #{ciphertext.size}")
          end
          DataIndependentTiming.run do
            message = StaticArray(UInt8, 32).new(0_u8)
            decrypt(message.to_slice, ciphertext)

            # (K′, r′) = G(m′ ‖ h)
            derived = StaticArray(UInt8, 64).new(0_u8)
            HashFunctions.hash_g(derived.to_slice, message.to_slice, @encapsulation_key.key_hash)
            shared_secret = derived.to_slice[0, SHARED_SECRET_SIZE].dup

            # K̄ = J(z ‖ c)
            rejection_secret = StaticArray(UInt8, 32).new(0_u8)
            HashFunctions.hash_j(rejection_secret.to_slice, @implicit_rejection_seed.to_slice, ciphertext)

            reencrypted = StaticArray(UInt8, {{ 32 * (u_bit_count * vector_length + v_bit_count) }}).new(0_u8)
            @encapsulation_key.encrypt(reencrypted.to_slice, message.to_slice, derived.to_slice[SHARED_SECRET_SIZE, 32])

            difference = 0_u64
            CIPHERTEXT_SIZE.times do |index|
              difference |= ciphertext.unsafe_fetch(index) ^ reencrypted.unsafe_fetch(index)
            end
            is_reencrypted = ConstantTimeSelection.equal_bit(difference, 0_u64)
            ConstantTimeSelection.copy_if(is_reencrypted ^ 1_u64, shared_secret, rejection_secret.to_slice)

            SecretWiping.wipe(message.to_slice)
            SecretWiping.wipe(derived.to_slice)
            SecretWiping.wipe(rejection_secret.to_slice)
            SecretWiping.wipe(reencrypted.to_slice)
            shared_secret
          end
        end

        # K-PKE.Decrypt (FIPS 203 Algorithm 15): writes the 32-byte message
        # that *ciphertext* decrypts to into *message*.
        private def decrypt(message : Bytes, ciphertext : Bytes) : Nil
          coefficient_count = Ring::COEFFICIENT_COUNT
          vector_u = StaticArray(UInt16, {{ 256 * vector_length }}).new(0_u16)
          product = StaticArray(UInt16, 256).new(0_u16)
          VECTOR_LENGTH.times do |index|
            row_of_u = vector_u.to_unsafe + index * coefficient_count
            Ring.decode_and_decompress(row_of_u, ciphertext[index * U_POLYNOMIAL_BYTESIZE, U_POLYNOMIAL_BYTESIZE], U_BIT_COUNT)
            Ring.ntt(row_of_u)
            Ring.add_ntt_product(product.to_unsafe, @secret_vector.to_unsafe + index * coefficient_count, row_of_u)
          end
          Ring.inverse_ntt(product.to_unsafe)

          # w = v′ − NTT⁻¹(ŝᵀ ∘ NTT(u′)); m = ByteEncode₁(Compress₁(w))
          polynomial_w = StaticArray(UInt16, 256).new(0_u16)
          Ring.decode_and_decompress(polynomial_w.to_unsafe, ciphertext[U_BYTESIZE, CIPHERTEXT_SIZE - U_BYTESIZE], V_BIT_COUNT)
          Ring.subtract_from(polynomial_w.to_unsafe, product.to_unsafe)
          Ring.compress_and_encode(message, polynomial_w.to_unsafe, 1)

          ::Crystal::Beryl::Crypto::V1::ModuleLatticeKeyEncapsulation.wipe_coefficients(product.to_unsafe, coefficient_count)
          ::Crystal::Beryl::Crypto::V1::ModuleLatticeKeyEncapsulation.wipe_coefficients(polynomial_w.to_unsafe, coefficient_count)
        end

        # Overwrites ŝ, z and the seed with zeros, through calls the optimizer
        # keeps, so the key holds no secret afterward and `#seed` returns nil.
        # A wiped key cannot decapsulate (`decapsulate` raises `KeyWiped`), and
        # `to_slice` returns zeros for the secret parts. The encapsulation key,
        # which is public, is kept.
        def wipe : Nil
          @is_wiped = true
          ::Crystal::Beryl::Crypto::V1::ModuleLatticeKeyEncapsulation.wipe_coefficients(@secret_vector.to_unsafe, VECTOR_COEFFICIENT_COUNT)
          SecretWiping.wipe(@implicit_rejection_seed.to_slice)
          SecretWiping.wipe(@seed.to_slice)
          @has_seed = false
        end

        private def refuse_if_wiped : Nil
          raise KeyWiped.new("this #{PARAMETER_SET_NAME} decapsulation key was wiped") if @is_wiped
        end

        def finalize
          wipe
        end
      end
    end
  end
end
