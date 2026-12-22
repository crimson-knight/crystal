require "../declassification"
require "../data_independent_timing"
require "../error"
require "../secret_wiping"
require "../processor_features"
require "../v1/bitsliced_advanced_encryption_standard"
require "../v1/galois_counter_mode_with_processor_instructions"

module Crystal::Beryl::Crypto::Compatibility
  # AES in counter mode (FIPS 197, NIST SP 800-38A §6.5), under a 16, 24 or
  # 32-byte key. The 16-byte initial counter block counts up as one 128-bit
  # big-endian number, the standard incrementing function of SP 800-38A
  # Appendix B.1, and wraps from 2^128 − 1 to 0 as OpenSSL's `aes-*-ctr`
  # does.
  #
  # Counter mode keeps a message private and does nothing to prove it is
  # whole: anyone can flip a bit of the ciphertext and flip the same bit of
  # the plaintext. Using one initial counter block twice under one key, or
  # letting two messages' counters overlap, gives away the exclusive or of
  # the plaintexts. Never use one key for both AES-GCM and AES-CTR: GCM
  # runs the same counter-mode keystream, so a GCM nonce and a CTR counter
  # block can land on the same counters and give the keystream away.
  #
  # It is here for formats and programs that already use it (OpenSSL's
  # `aes-128-ctr`, `aes-192-ctr` and `aes-256-ctr`). New designs use
  # `Crystal::Beryl::Crypto.encrypt`.
  #
  # Encryption and decryption are the same operation.
  #
  # ```
  # cipher = Crystal::Beryl::Crypto::Compatibility::AESCTR.new(key)
  # ciphertext = cipher.encrypt("a private note", initial_counter_block: initial_counter_block)
  # cipher.decrypt(ciphertext, initial_counter_block: initial_counter_block) # => the note's bytes
  #
  # stream = cipher.start_encryption(initial_counter_block: initial_counter_block)
  # stream.update("a private ") + stream.update("note") + stream.final # => the same ciphertext
  # ```
  #
  # On a processor with AES instructions (ARMv8 `aese`, x86-64 AES-NI and
  # VAES) the keystream comes from the counter-mode code AES-GCM uses
  # (`V1::GaloisCounterModeWithProcessorInstructions`); elsewhere from the
  # table-free Boolean circuit (`V1::BitslicedAdvancedEncryptionStandard`).
  # Either way the running time is the same for every key and every
  # message.
  class AdvancedEncryptionStandardInCounterMode
    # The AES block size, and the size of the initial counter block, in bytes.
    BLOCK_BYTESIZE = 16

    # The bitsliced round keys, or the round keys as bytes for the
    # processor's AES instructions; the set not in use is empty.
    @round_keys : Slice(UInt64)
    @round_key_bytes : Bytes
    @round_count : Int32

    # Creates the cipher under *key* (16, 24 or 32 bytes).
    def initialize(key : Bytes)
      @round_count = V1::BitslicedAdvancedEncryptionStandard.round_count_for(key.size)
      if ProcessorFeatures::HAS_AES_INSTRUCTIONS
        @round_keys = Slice(UInt64).empty
        @round_key_bytes = Bytes.new(V1::BitslicedAdvancedEncryptionStandard::ROUND_KEY_BYTESIZE)
        Crystal::Beryl::Crypto::DataIndependentTiming.run { V1::BitslicedAdvancedEncryptionStandard.write_round_key_bytes(key, @round_key_bytes) }
      else
        @round_keys = Slice(UInt64).new(V1::BitslicedAdvancedEncryptionStandard::ROUND_KEY_WORD_COUNT, 0_u64)
        @round_key_bytes = Bytes.empty
        Crystal::Beryl::Crypto::DataIndependentTiming.run { V1::BitslicedAdvancedEncryptionStandard.expand_key(key, @round_keys) }
      end
    end

    # Returns *plaintext* encrypted with the keystream that starts at
    # *initial_counter_block* (16 bytes). The ciphertext is as long as the
    # plaintext.
    def encrypt(plaintext : Bytes | String, *, initial_counter_block : Bytes) : Bytes
      plaintext_bytes = plaintext.to_slice
      ciphertext = Bytes.new(plaintext_bytes.size)
      encrypt(plaintext_bytes, into: ciphertext, initial_counter_block: initial_counter_block)
      ciphertext
    end

    # Encrypts *plaintext* into *ciphertext*, which must be as long.
    def encrypt(plaintext : Bytes | String, *, into ciphertext : Bytes, initial_counter_block : Bytes) : Nil
      ensure_initial_counter_block_fits(initial_counter_block)
      plaintext_bytes = plaintext.to_slice
      unless ciphertext.size == plaintext_bytes.size
        raise Crystal::Beryl::Crypto::OutputSizeMismatch.new("the ciphertext is #{plaintext_bytes.size} bytes, the buffer holds #{ciphertext.size}")
      end

      counter_block_storage = uninitialized UInt8[16]
      counter_block = counter_block_storage.to_slice
      initial_counter_block.copy_to(counter_block)
      xor_keystream(counter_block, plaintext_bytes, ciphertext)
    end

    # Returns the plaintext of *ciphertext* under *initial_counter_block*:
    # the same operation as `encrypt`.
    def decrypt(ciphertext : Bytes, *, initial_counter_block : Bytes) : Bytes
      encrypt(ciphertext, initial_counter_block: initial_counter_block)
    end

    # Decrypts *ciphertext* into *plaintext*, which must be as long.
    def decrypt(ciphertext : Bytes, *, into plaintext : Bytes, initial_counter_block : Bytes) : Nil
      encrypt(ciphertext, into: plaintext, initial_counter_block: initial_counter_block)
    end

    # Starts encrypting a message that arrives in parts: see `Stream`.
    def start_encryption(*, initial_counter_block : Bytes) : Stream
      ensure_initial_counter_block_fits(initial_counter_block)
      Stream.new(self, initial_counter_block)
    end

    # Starts decrypting a message that arrives in parts: the same as
    # `start_encryption`.
    def start_decryption(*, initial_counter_block : Bytes) : Stream
      start_encryption(initial_counter_block: initial_counter_block)
    end

    # Returns how many 16-byte AES blocks cover *remaining_bytesize* bytes:
    # at most 134,217,728, for `Int32::MAX` (2,147,483,647) bytes. Widens to
    # `UInt64` before adding `BLOCK_BYTESIZE - 1`, so no input overflows.
    # Raises `ArgumentError` when *remaining_bytesize* is negative.
    #
    # ```
    # Crystal::Beryl::Crypto::Compatibility::AESCTR.block_count_for(37) # => 3_u32
    # ```
    def self.block_count_for(remaining_bytesize : Int32) : UInt32
      if remaining_bytesize < 0
        raise ArgumentError.new("remaining byte count cannot be negative: #{remaining_bytesize}")
      end
      return 0_u32 if remaining_bytesize == 0

      ((remaining_bytesize.to_u64 + (BLOCK_BYTESIZE - 1).to_u64) // BLOCK_BYTESIZE.to_u64).to_u32
    end

    # Returns `{block_count, bytesize}` for the next non-wrapping 32-bit
    # counter-mode step over *remaining_bytesize* bytes, starting from the low
    # 64 bits *counter_low* of the 128-bit counter block. The step is at
    # most `block_count_for(remaining_bytesize)` blocks and
    # *remaining_bytesize* bytes, so both fit `UInt32`. Raises
    # `ArgumentError` when *remaining_bytesize* is negative.
    #
    # ```
    # Crystal::Beryl::Crypto::Compatibility::AESCTR.step_for(48, 0xffff_fffe_u64) # => {2_u32, 32_u32}
    # ```
    def self.step_for(remaining_bytesize : Int32, counter_low : UInt64) : {UInt32, UInt32}
      blocks_before_wrap = (1_u64 << 32) - (counter_low & 0xffff_ffff_u64)
      blocks_left = block_count_for(remaining_bytesize)
      block_count = Math.min(blocks_left.to_u64, blocks_before_wrap).to_u32
      bytesize = Math.min(block_count.to_u64 * BLOCK_BYTESIZE.to_u64, remaining_bytesize.to_u64).to_u32
      {block_count, bytesize}
    end

    # XORs *input* into *output* with the keystream that starts at
    # *counter_block*, and leaves *counter_block* holding the counter after
    # the last block used (a last block that is not full counts as used).
    #
    # The processor code and the Boolean circuit both step only the last
    # four bytes of a counter block, as GCM does, so the message is cut
    # where those four bytes wrap and the carry is added to the twelve bytes
    # above them here. The counter block is public: it travels beside the
    # ciphertext.
    protected def xor_keystream(counter_block : Bytes, input : Bytes, output : Bytes) : Nil
      scratch_block_storage = uninitialized UInt8[16]
      scratch_block = scratch_block_storage.to_slice
      offset = 0
      Crystal::Beryl::Crypto::DataIndependentTiming.run do
        while offset < input.size
          counter_high = Crystal::Beryl::Crypto::Declassification.reveal(IO::ByteFormat::BigEndian.decode(UInt64, counter_block[0, 8]))
          counter_low = Crystal::Beryl::Crypto::Declassification.reveal(IO::ByteFormat::BigEndian.decode(UInt64, counter_block[8, 8]))
          block_count, step_bytesize = AdvancedEncryptionStandardInCounterMode.step_for(input.size - offset, counter_low)
          # At most the bytes left in *input*, so it fits the slice's Int32.
          bytesize = step_bytesize.to_i32

          counter_block.copy_to(scratch_block)
          xor_keystream_without_carry(scratch_block, input[offset, bytesize], output[offset, bytesize])

          next_counter_low = counter_low &+ block_count.to_u64
          next_counter_high = next_counter_low < counter_low ? counter_high &+ 1 : counter_high
          IO::ByteFormat::BigEndian.encode(next_counter_high, counter_block[0, 8])
          IO::ByteFormat::BigEndian.encode(next_counter_low, counter_block[8, 8])
          offset += bytesize
        end
      end
      SecretWiping.wipe(scratch_block)
    end

    # Counter mode over *input*, whose blocks must not carry out of the last
    # four bytes of *counter_block*. *counter_block* may be changed.
    private def xor_keystream_without_carry(counter_block : Bytes, input : Bytes, output : Bytes) : Nil
      if ProcessorFeatures::HAS_AES_INSTRUCTIONS
        V1::GaloisCounterModeWithProcessorInstructions.xor_counter_keystream(@round_key_bytes, @round_count, counter_block, input, output)
      else
        V1::BitslicedAdvancedEncryptionStandard.xor_counter_keystream(@round_keys, @round_count, counter_block, input, output)
      end
    end

    private def ensure_initial_counter_block_fits(initial_counter_block : Bytes) : Nil
      return if initial_counter_block.size == BLOCK_BYTESIZE

      raise Crystal::Beryl::Crypto::NonceSizeMismatch.new(
        "a CTR initial counter block is #{BLOCK_BYTESIZE} bytes, not #{initial_counter_block.size}"
      )
    end

    # A message encrypted or decrypted in parts. Each `update` returns as
    # many bytes as it is given, and the parts put together equal what
    # `encrypt` returns for the whole message, however it was split. The
    # unused end of a keystream block is kept for the next part.
    #
    # `final` returns no bytes and wipes the stream's keystream; `update`
    # and `final` after it raise `Crystal::Beryl::Crypto::StreamEnded`.
    class Stream
      @cipher : AdvancedEncryptionStandardInCounterMode
      @counter_block : Bytes
      @keystream_block : Bytes

      # How many bytes at the start of `@keystream_block` are used; 16 when
      # none is left.
      @keystream_offset : Int32
      @is_finished : Bool

      # :nodoc:
      def initialize(@cipher : AdvancedEncryptionStandardInCounterMode, initial_counter_block : Bytes)
        @counter_block = initial_counter_block.dup
        @keystream_block = Bytes.new(BLOCK_BYTESIZE)
        @keystream_offset = BLOCK_BYTESIZE
        @is_finished = false
      end

      # Returns the next `input.size` bytes of the output.
      def update(input : Bytes | String) : Bytes
        input_bytes = input.to_slice
        output = Bytes.new(input_bytes.size)
        update(input_bytes, into: output)
        output
      end

      # Writes the next `input.size` bytes of the output into *output*, which
      # must be as long as *input*.
      def update(input : Bytes | String, *, into output : Bytes) : Nil
        raise Crystal::Beryl::Crypto::StreamEnded.new("this CTR stream has ended; start another") if @is_finished
        input_bytes = input.to_slice
        unless output.size == input_bytes.size
          raise Crystal::Beryl::Crypto::OutputSizeMismatch.new("the output is #{input_bytes.size} bytes, the buffer holds #{output.size}")
        end

        # The rest of the keystream block the part before ended in.
        offset = Math.min(BLOCK_BYTESIZE - @keystream_offset, input_bytes.size)
        offset.times do |index|
          output[index] = input_bytes[index] ^ @keystream_block[@keystream_offset + index]
        end
        @keystream_offset += offset

        whole_bytesize = (input_bytes.size - offset) // BLOCK_BYTESIZE * BLOCK_BYTESIZE
        @cipher.xor_keystream(@counter_block, input_bytes[offset, whole_bytesize], output[offset, whole_bytesize])
        offset += whole_bytesize

        tail_bytesize = input_bytes.size - offset
        return if tail_bytesize == 0

        # A part that ends inside a block: the whole keystream block is made
        # now and its unused end kept.
        @keystream_block.fill(0_u8)
        @cipher.xor_keystream(@counter_block, @keystream_block, @keystream_block)
        tail_bytesize.times do |index|
          output[offset + index] = input_bytes[offset + index] ^ @keystream_block[index]
        end
        @keystream_offset = tail_bytesize
      end

      # Ends the message. Counter mode has nothing held back, so this returns
      # no bytes.
      def final : Bytes
        raise Crystal::Beryl::Crypto::StreamEnded.new("this CTR stream has ended; start another") if @is_finished
        @is_finished = true
        SecretWiping.wipe(@keystream_block)
        Bytes.empty
      end
    end
  end

  # The common name of `AdvancedEncryptionStandardInCounterMode`.
  alias AESCTR = AdvancedEncryptionStandardInCounterMode
end
