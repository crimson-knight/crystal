require "./authenticated_encryption"
require "./bitsliced_advanced_encryption_standard"
require "./galois_hash"
require "./galois_counter_mode_with_processor_instructions"

module Crystal::Beryl::Crypto::V1
  # AES-GCM (FIPS 197 and NIST SP 800-38D): authenticated encryption under a
  # 16, 24 or 32-byte key. It is the cipher of TLS 1.3's
  # `TLS_AES_128_GCM_SHA256` and `TLS_AES_256_GCM_SHA384`.
  #
  # ```
  # cipher = Crystal::Beryl::Crypto::V1::AESGCM.new(key) # AES-256-GCM for a 32-byte key
  # sealed = cipher.encrypt(body, nonce: nonce, associated_data: header)
  # cipher.decrypt(sealed, nonce: nonce, associated_data: header) # => body, or nil
  # ```
  #
  # Use a 12-byte nonce, and count it: one repeated nonce under one key
  # gives away the authentication key. A nonce of another length is
  # accepted, as the standard defines, for formats that already use one.
  #
  # On a processor with AES and carry-less multiply instructions (ARMv8
  # `aese` and `pmull`, x86-64 AES-NI and `pclmulqdq`), both run on those
  # instructions, eight blocks at a time, and on x86-64 with VAES and
  # VPCLMULQDQ four or two blocks to an instruction
  # (`GaloisCounterModeWithProcessorInstructions`). Elsewhere AES runs as a
  # Boolean circuit and GHASH as carry-less multiplies built from integer
  # ones, with no table (`BitslicedAdvancedEncryptionStandard` and
  # `GaloisHash`). Either way the running time is the same for every key and
  # every message.
  class AdvancedEncryptionStandardInGaloisCounterMode < AuthenticatedEncryption
    # The nonce size SP 800-38D recommends, in bytes.
    NONCE_BYTESIZE = 12

    # The tag sizes SP 800-38D §5.2.1.2 defines, in bytes. Sizes under 12
    # exist for formats that already use them; a short tag is easy to forge,
    # and enforces the combined length and decryption count limits of
    # SP 800-38D Appendix C (Table 1 for 4-byte tags, Table 2 for 8-byte tags).
    LIST_OF_TAG_BYTESIZES = [16, 15, 14, 13, 12, 8, 4]

    # SP 800-38D Appendix C Table 1 (32-bit tags, row 6): at most 2^10 bytes
    # of ciphertext and associated data per packet, and at most 2^11
    # authenticated decryptions under one key. Accounting is per cipher
    # instance; callers sharing one key across instances remain responsible
    # for enforcing the aggregate decryption limit across them.
    SHORT_TAG_32_BIT_LARGEST_PACKET_BYTESIZE = 1_024
    SHORT_TAG_32_BIT_MOST_DECRYPTIONS        = 1_u64 << 11

    # SP 800-38D Appendix C Table 2 (64-bit tags, row 1): at most 2^15 bytes
    # of ciphertext and associated data per packet, and at most 2^32
    # authenticated decryptions under one key. Accounting is per cipher
    # instance; callers sharing one key across instances remain responsible
    # for enforcing the aggregate decryption limit across them.
    SHORT_TAG_64_BIT_LARGEST_PACKET_BYTESIZE = 32_768
    SHORT_TAG_64_BIT_MOST_DECRYPTIONS        = 1_u64 << 32

    # SP 800-38D §8.3: at most 2^32 authenticated encryptions across all IV
    # lengths under one key whenever the key is not restricted to
    # deterministically constructed 96-bit (12-byte) nonces. Accounting is
    # per cipher instance; callers sharing one key across instances remain
    # responsible for enforcing the aggregate limit across them.
    LARGEST_NON_STANDARD_NONCE_ENCRYPTION_COUNT = 1_u64 << 32

    # High bit of `@encryption_accounting` marks whether a non-12-byte nonce
    # has been encrypted under this instance; the low 63 bits count every
    # encryption under this instance across all nonce lengths.
    private NON_STANDARD_NONCE_SEEN_BIT = 1_u64 << 63
    private ENCRYPTION_COUNT_MASK       = NON_STANDARD_NONCE_SEEN_BIT - 1_u64

    @round_count : Int32
    @encryption_accounting = Atomic(UInt64).new(0_u64)
    @short_tag_decryption_count = Atomic(UInt64).new(0_u64)

    # The portable code's round keys and hash key; empty when the processor's
    # instructions run.
    @round_keys : Slice(UInt64)
    @hash_key_state : Slice(UInt64)

    # The round keys as bytes and the table of hash key powers, for the
    # processor's instructions; empty when the portable code runs.
    @round_key_bytes : Bytes
    @hash_key_powers : Bytes

    # Creates the cipher under *key* (16, 24 or 32 bytes). *tag_bytesize* is
    # the number of tag bytes kept on each message.
    def initialize(key : Bytes, *, tag_bytesize : Int32 = FULL_TAG_BYTESIZE)
      unless LIST_OF_TAG_BYTESIZES.includes?(tag_bytesize)
        raise TagSizeNotSupported.new("a GCM tag is #{LIST_OF_TAG_BYTESIZES.join(", ")} bytes, not #{tag_bytesize}")
      end
      @tag_bytesize = tag_bytesize
      @round_count = BitslicedAdvancedEncryptionStandard.round_count_for(key.size)
      if ProcessorFeatures::HAS_GALOIS_COUNTER_MODE_INSTRUCTIONS
        @round_keys = Slice(UInt64).empty
        @hash_key_state = Slice(UInt64).empty
        @round_key_bytes = Bytes.new(BitslicedAdvancedEncryptionStandard::ROUND_KEY_BYTESIZE)
        @hash_key_powers = Bytes.new(GaloisCounterModeWithProcessorInstructions::HASH_KEY_POWERS_BYTESIZE)
        DataIndependentTiming.run { GaloisCounterModeWithProcessorInstructions.prepare(key, @round_key_bytes, @hash_key_powers) }
        return
      end

      @round_key_bytes = Bytes.empty
      @hash_key_powers = Bytes.empty
      @round_keys = Slice(UInt64).new(BitslicedAdvancedEncryptionStandard::ROUND_KEY_WORD_COUNT, 0_u64)
      @hash_key_state = Slice(UInt64).new(GaloisHash::STATE_WORD_COUNT, 0_u64)
      DataIndependentTiming.run do
        BitslicedAdvancedEncryptionStandard.expand_key(key, @round_keys)

        # The hash key is the encryption of the all-zero block.
        hash_key_storage = StaticArray(UInt8, 16).new(0_u8)
        hash_key = hash_key_storage.to_slice
        BitslicedAdvancedEncryptionStandard.encrypt_blocks(@round_keys, @round_count, hash_key, hash_key)
        GaloisHash.load_key(@hash_key_state, hash_key)
        SecretWiping.wipe(hash_key)
      end
    end

    def nonce_bytesize : Int32
      NONCE_BYTESIZE
    end

    # Zeroes the expanded round keys and the GHASH key state (the portable
    # code's words, or the processor code's round key bytes and hash key powers).
    protected def wipe_key_material : Nil
      SecretWiping.wipe(@round_keys)
      SecretWiping.wipe(@hash_key_state)
      SecretWiping.wipe(@round_key_bytes)
      SecretWiping.wipe(@hash_key_powers)
    end

    protected def ensure_nonce_is_accepted(nonce : Bytes) : Nil
      raise NonceSizeMismatch.new("a GCM nonce holds at least one byte") if nonce.empty?
    end

    protected def ensure_encryption_packet_size_is_within_limits(plaintext_bytesize : Int32, associated_data_bytesize : Int32) : Nil
      ensure_short_tag_packet_size(plaintext_bytesize, associated_data_bytesize)
    end

    protected def ensure_decryption_packet_size_is_within_limits(ciphertext_bytesize : Int32, associated_data_bytesize : Int32) : Nil
      ensure_short_tag_packet_size(ciphertext_bytesize, associated_data_bytesize)
    end

    protected def ensure_encryption_is_within_limits(nonce : Bytes, plaintext_bytesize : Int32, associated_data_bytesize : Int32) : Nil
      is_non_standard_nonce = nonce.size != NONCE_BYTESIZE
      loop do
        current = @encryption_accounting.get
        count = current & ENCRYPTION_COUNT_MASK
        non_standard_applies = (current & NON_STANDARD_NONCE_SEEN_BIT) != 0_u64 || is_non_standard_nonce
        if non_standard_applies && count >= LARGEST_NON_STANDARD_NONCE_ENCRYPTION_COUNT
          raise InvocationLimitReached.new(
            "AES-GCM allows at most #{LARGEST_NON_STANDARD_NONCE_ENCRYPTION_COUNT} encryptions under one key once a non-12-byte nonce is used (SP 800-38D §8.3)"
          )
        end
        next_count = count < ENCRYPTION_COUNT_MASK ? count + 1_u64 : count
        next_state = (non_standard_applies ? NON_STANDARD_NONCE_SEEN_BIT : 0_u64) | next_count
        _, swapped = @encryption_accounting.compare_and_set(current, next_state)
        return if swapped
      end
    end

    protected def ensure_decryption_is_within_limits(nonce : Bytes, ciphertext_bytesize : Int32, associated_data_bytesize : Int32) : Nil
      limit = short_tag_decryption_limit
      return unless limit

      loop do
        current = @short_tag_decryption_count.get
        if current >= limit
          article = @tag_bytesize == 8 ? "an" : "a"
          raise InvocationLimitReached.new(
            "AES-GCM with #{article} #{@tag_bytesize}-byte tag allows at most #{limit} decryptions under one key (SP 800-38D Appendix C)"
          )
        end
        _, swapped = @short_tag_decryption_count.compare_and_set(current, current + 1_u64)
        return if swapped
      end
    end

    private def ensure_short_tag_packet_size(message_bytesize : Int32, associated_data_bytesize : Int32) : Nil
      limit = case @tag_bytesize
              when 4 then SHORT_TAG_32_BIT_LARGEST_PACKET_BYTESIZE
              when 8 then SHORT_TAG_64_BIT_LARGEST_PACKET_BYTESIZE
              else        return
              end
      combined = message_bytesize.to_i64 + associated_data_bytesize.to_i64
      return if combined <= limit

      article = @tag_bytesize == 8 ? "an" : "a"
      raise MessageTooLong.new(
        "AES-GCM with #{article} #{@tag_bytesize}-byte tag takes at most #{limit} bytes of message and associated data, not #{combined}"
      )
    end

    private def short_tag_decryption_limit : UInt64?
      case @tag_bytesize
      when 4 then SHORT_TAG_32_BIT_MOST_DECRYPTIONS
      when 8 then SHORT_TAG_64_BIT_MOST_DECRYPTIONS
      else        nil
      end
    end

    protected def apply_keystream(nonce : Bytes, input : Bytes, output : Bytes) : Nil
      counter_block_storage = uninitialized UInt8[16]
      counter_block = counter_block_storage.to_slice
      write_first_counter_block(nonce, counter_block)

      # The message starts one block after the block that masks the tag.
      counter = IO::ByteFormat::BigEndian.decode(UInt32, counter_block[12, 4])
      IO::ByteFormat::BigEndian.encode(counter &+ 1_u32, counter_block[12, 4])
      if ProcessorFeatures::HAS_GALOIS_COUNTER_MODE_INSTRUCTIONS
        GaloisCounterModeWithProcessorInstructions.xor_counter_keystream(@round_key_bytes, @round_count, counter_block, input, output)
      else
        BitslicedAdvancedEncryptionStandard.xor_counter_keystream(@round_keys, @round_count, counter_block, input, output)
      end
      SecretWiping.wipe(counter_block)
    end

    # Encrypts and hashes the message in one pass where the processor's
    # instructions run.
    protected def seal(nonce : Bytes, associated_data : Bytes, plaintext : Bytes, ciphertext : Bytes, full_tag : Bytes) : Nil
      return super unless ProcessorFeatures::HAS_GALOIS_COUNTER_MODE_INSTRUCTIONS

      counter_block_storage = uninitialized UInt8[16]
      counter_block = counter_block_storage.to_slice
      write_first_counter_block(nonce, counter_block)
      GaloisCounterModeWithProcessorInstructions.seal(@round_key_bytes, @round_count, @hash_key_powers, counter_block,
        associated_data, plaintext, ciphertext, full_tag, nonce.size == NONCE_BYTESIZE)
      SecretWiping.wipe(counter_block)
    end

    # Checks the tag and decrypts on the processor's instructions, in one
    # pass where they allow it (`GaloisCounterModeWithProcessorInstructions.open`);
    # on a wrong tag *plaintext* is zeros.
    protected def open(nonce : Bytes, associated_data : Bytes, ciphertext : Bytes, tag : Bytes, plaintext : Bytes) : Bool
      return super unless ProcessorFeatures::HAS_GALOIS_COUNTER_MODE_INSTRUCTIONS

      counter_block_storage = uninitialized UInt8[16]
      counter_block = counter_block_storage.to_slice
      write_first_counter_block(nonce, counter_block)
      is_authentic = GaloisCounterModeWithProcessorInstructions.open(@round_key_bytes, @round_count, @hash_key_powers, counter_block,
        associated_data, ciphertext, tag, plaintext, nonce.size == NONCE_BYTESIZE)
      SecretWiping.wipe(counter_block)
      is_authentic
    end

    protected def compute_tag(nonce : Bytes, associated_data : Bytes, ciphertext : Bytes, full_tag : Bytes) : Nil
      counter_block_storage = uninitialized UInt8[16]
      counter_block = counter_block_storage.to_slice
      write_first_counter_block(nonce, counter_block)

      if ProcessorFeatures::HAS_GALOIS_COUNTER_MODE_INSTRUCTIONS
        GaloisCounterModeWithProcessorInstructions.write_tag(@round_key_bytes, @round_count, @hash_key_powers, counter_block,
          associated_data, ciphertext, full_tag)
        SecretWiping.wipe(counter_block)
        return
      end

      hash_state_storage = uninitialized UInt64[8]
      hash_state = Slice.new(hash_state_storage.to_unsafe, GaloisHash::STATE_WORD_COUNT)
      hash_state.copy_from(@hash_key_state)
      GaloisHash.absorb(hash_state, associated_data)
      GaloisHash.absorb(hash_state, ciphertext)

      length_block_storage = uninitialized UInt8[16]
      length_block = length_block_storage.to_slice
      IO::ByteFormat::BigEndian.encode(associated_data.size.to_u64 * 8, length_block[0, 8])
      IO::ByteFormat::BigEndian.encode(ciphertext.size.to_u64 * 8, length_block[8, 8])
      GaloisHash.absorb(hash_state, length_block)

      digest_storage = uninitialized UInt8[16]
      digest = digest_storage.to_slice
      GaloisHash.write_digest(hash_state, digest)

      # The tag is the hash masked with the encryption of the first counter
      # block.
      BitslicedAdvancedEncryptionStandard.encrypt_blocks(@round_keys, @round_count, counter_block, counter_block)
      FULL_TAG_BYTESIZE.times { |index| full_tag.to_unsafe[index] = digest.to_unsafe[index] ^ counter_block.to_unsafe[index] }

      SecretWiping.wipe(digest)
      SecretWiping.wipe(counter_block)
      SecretWiping.wipe(Bytes.new(hash_state_storage.to_unsafe.as(UInt8*), 64))
    end

    # Writes the first counter block of SP 800-38D §7.1 step 2: a 12-byte
    # nonce followed by the number 1, or the hash of a nonce of another
    # length.
    private def write_first_counter_block(nonce : Bytes, counter_block : Bytes) : Nil
      if nonce.size == NONCE_BYTESIZE
        nonce.copy_to(counter_block[0, NONCE_BYTESIZE])
        counter_block[12] = 0_u8
        counter_block[13] = 0_u8
        counter_block[14] = 0_u8
        counter_block[15] = 1_u8
        return
      end

      length_block_storage = StaticArray(UInt8, 16).new(0_u8)
      length_block = length_block_storage.to_slice
      IO::ByteFormat::BigEndian.encode(nonce.size.to_u64 * 8, length_block[8, 8])

      if ProcessorFeatures::HAS_GALOIS_COUNTER_MODE_INSTRUCTIONS
        accumulator_storage = StaticArray(UInt8, 16).new(0_u8)
        accumulator = accumulator_storage.to_slice
        GaloisCounterModeWithProcessorInstructions.absorb(accumulator, @hash_key_powers, nonce)
        GaloisCounterModeWithProcessorInstructions.absorb(accumulator, @hash_key_powers, length_block)
        GaloisCounterModeWithProcessorInstructions.write_digest(accumulator, counter_block)
        SecretWiping.wipe(accumulator)
        return
      end

      hash_state_storage = uninitialized UInt64[8]
      hash_state = Slice.new(hash_state_storage.to_unsafe, GaloisHash::STATE_WORD_COUNT)
      hash_state.copy_from(@hash_key_state)
      GaloisHash.absorb(hash_state, nonce)
      GaloisHash.absorb(hash_state, length_block)
      GaloisHash.write_digest(hash_state, counter_block)
      SecretWiping.wipe(Bytes.new(hash_state_storage.to_unsafe.as(UInt8*), 64))
    end
  end

  # The common name of `AdvancedEncryptionStandardInGaloisCounterMode`.
  alias AESGCM = AdvancedEncryptionStandardInGaloisCounterMode
end
