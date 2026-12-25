require "../declassification"
require "../data_independent_timing"
require "../error"
require "../secret_wiping"
require "../processor_features"
require "../v1/bitsliced_advanced_encryption_standard"
require "./cipher_block_chaining_with_processor_instructions"

module Crystal::Beryl::Crypto::Compatibility
  # AES in cipher block chaining mode with PKCS#7 padding (FIPS 197,
  # NIST SP 800-38A §6.2, RFC 5652 §6.3), under a 16, 24 or 32-byte key.
  # `padding: :none` leaves the padding out, for formats that pad on their
  # own: the message must then be a whole number of blocks.
  #
  # CBC keeps a message private and does nothing to prove it is whole:
  # anyone can alter the ciphertext, and a receiver that reports bad padding
  # helps an attacker read it. It is here to read and write formats that
  # already use it (Amber's version 1 cookies, Grant's version 1 encrypted
  # attributes), which authenticate the ciphertext with HMAC *before* they
  # decrypt. New designs use `Crystal::Beryl::Crypto.encrypt`.
  #
  # ```
  # cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
  # ciphertext = cipher.encrypt("a private note", initialization_vector: initialization_vector)
  # cipher.decrypt(ciphertext, initialization_vector: initialization_vector) # => the note's bytes, or nil
  #
  # encryption = cipher.start_encryption(initialization_vector: initialization_vector)
  # encryption.update("a private ") + encryption.update("note") + encryption.final # => the same ciphertext
  # ```
  class AdvancedEncryptionStandardInCipherBlockChainingMode
    BLOCK_BYTESIZE = 16

    # How the end of a message fills its last block.
    enum Padding
      # PKCS#7 (RFC 5652 §6.3): 1 to 16 bytes, each holding the padding's
      # length, so a message that is whole blocks already gains a block.
      PKCS7

      # No padding: the message must be a whole number of blocks, and the
      # ciphertext is as long as the message.
      None
    end

    # The bitsliced round keys, or the encryption and decryption round keys
    # as bytes for the processor's AES instructions; the set not in use is
    # empty.
    @round_keys : Slice(UInt64)
    @round_key_bytes : Bytes
    @decryption_round_key_bytes : Bytes
    @round_count : Int32

    # Creates the cipher under *key* (16, 24 or 32 bytes).
    def initialize(key : Bytes)
      @round_count = V1::BitslicedAdvancedEncryptionStandard.round_count_for(key.size)
      if ProcessorFeatures::HAS_AES_INSTRUCTIONS
        @round_keys = Slice(UInt64).empty
        @round_key_bytes = Bytes.new(CipherBlockChainingWithProcessorInstructions::ROUND_KEY_BYTESIZE)
        @decryption_round_key_bytes = Bytes.new(CipherBlockChainingWithProcessorInstructions::ROUND_KEY_BYTESIZE)
        Crystal::Beryl::Crypto::DataIndependentTiming.run do
          CipherBlockChainingWithProcessorInstructions.prepare(key, @round_key_bytes, @decryption_round_key_bytes)
        end
      else
        @round_keys = Slice(UInt64).new(V1::BitslicedAdvancedEncryptionStandard::ROUND_KEY_WORD_COUNT, 0_u64)
        @round_key_bytes = Bytes.empty
        @decryption_round_key_bytes = Bytes.empty
        Crystal::Beryl::Crypto::DataIndependentTiming.run { V1::BitslicedAdvancedEncryptionStandard.expand_key(key, @round_keys) }
      end
    end

    # Returns *plaintext*, padded to a whole number of blocks, encrypted
    # under *initialization_vector* (16 bytes, fresh and unpredictable for
    # every message). With `padding: :none` the plaintext must be whole
    # blocks already, or `Crystal::Beryl::Crypto::MessageNotWholeBlocks` is raised.
    def encrypt(plaintext : Bytes | String, *, initialization_vector : Bytes, padding : Padding = Padding::PKCS7) : Bytes
      plaintext_bytes = plaintext.to_slice
      ensure_whole_blocks(plaintext_bytes.size) if padding.none?
      ciphertext = Bytes.new(padding.none? ? plaintext_bytes.size : padded_bytesize(plaintext_bytes.size))
      encrypt(plaintext_bytes, into: ciphertext, initialization_vector: initialization_vector, padding: padding)
      ciphertext
    end

    # Encrypts *plaintext* into *ciphertext*, which must hold the padded
    # length: `padded_bytesize(plaintext.size)` bytes, or `plaintext.size`
    # with `padding: :none`.
    def encrypt(plaintext : Bytes | String, *, into ciphertext : Bytes, initialization_vector : Bytes,
                padding : Padding = Padding::PKCS7) : Nil
      ensure_initialization_vector_fits(initialization_vector)
      plaintext_bytes = plaintext.to_slice
      ensure_whole_blocks(plaintext_bytes.size) if padding.none?
      ciphertext_bytesize = padding.none? ? plaintext_bytes.size : padded_bytesize(plaintext_bytes.size)
      unless ciphertext.size == ciphertext_bytesize
        raise Crystal::Beryl::Crypto::OutputSizeMismatch.new("the ciphertext is #{ciphertext_bytesize} bytes, the buffer holds #{ciphertext.size}")
      end

      if padding.none?
        Crystal::Beryl::Crypto::DataIndependentTiming.run { encrypt_whole_blocks(initialization_vector, plaintext_bytes, ciphertext) }
      else
        Crystal::Beryl::Crypto::DataIndependentTiming.run { encrypt_with_padding(plaintext_bytes, ciphertext, initialization_vector) }
      end
    end

    private def encrypt_with_padding(plaintext_bytes : Bytes, ciphertext : Bytes, initialization_vector : Bytes) : Nil
      padding_bytesize = ciphertext.size - plaintext_bytes.size
      if ProcessorFeatures::HAS_AES_INSTRUCTIONS
        # The whole blocks go straight from the plaintext; the last block,
        # with its padding, is built in place and chained from the block
        # before it.
        whole_bytesize = ciphertext.size - BLOCK_BYTESIZE
        CipherBlockChainingWithProcessorInstructions.encrypt(@round_key_bytes, @round_count, initialization_vector,
          plaintext_bytes[0, whole_bytesize], ciphertext[0, whole_bytesize])
        last_block = ciphertext[whole_bytesize, BLOCK_BYTESIZE]
        plaintext_bytes[whole_bytesize..].copy_to(last_block)
        last_block[BLOCK_BYTESIZE - padding_bytesize, padding_bytesize].fill(padding_bytesize.to_u8)
        chaining_block = whole_bytesize == 0 ? initialization_vector : ciphertext[whole_bytesize - BLOCK_BYTESIZE, BLOCK_BYTESIZE]
        CipherBlockChainingWithProcessorInstructions.encrypt(@round_key_bytes, @round_count, chaining_block, last_block, last_block)
      else
        plaintext_bytes.copy_to(ciphertext)
        ciphertext[plaintext_bytes.size, padding_bytesize].fill(padding_bytesize.to_u8)
        CipherBlockChaining.encrypt_in_place(@round_keys, @round_count, initialization_vector, ciphertext)
      end
    end

    # The length of the ciphertext of a *plaintext_bytesize*-byte message:
    # padding takes it to the next whole block, adding a block when it is
    # whole already. Raises `ArgumentError` when *plaintext_bytesize* is
    # negative and `Crystal::Beryl::Crypto::MessageTooLong` when the padded length
    # exceeds `Int32::MAX` (2,147,483,647 bytes).
    def padded_bytesize(plaintext_bytesize : Int32) : Int32
      if plaintext_bytesize < 0
        raise ArgumentError.new("plaintext byte count cannot be negative: #{plaintext_bytesize}")
      end
      block_bytesize = BLOCK_BYTESIZE.to_i64
      padded = plaintext_bytesize.to_i64 + (block_bytesize - plaintext_bytesize.to_i64 % block_bytesize)
      if padded > Int32::MAX.to_i64
        raise Crystal::Beryl::Crypto::MessageTooLong.new("padded ciphertext length #{padded} exceeds maximum slice size #{Int32::MAX}")
      end
      padded.to_i32
    end

    # Returns the plaintext of *ciphertext*, or `nil` when the ciphertext is
    # empty, is not a whole number of blocks, or decrypts to malformed
    # padding. The padding is checked in constant time; whether it was well
    # formed, and how long it was, is what this method returns.
    #
    # With `padding: :none` nothing is removed, an empty ciphertext gives an
    # empty plaintext, and only a ciphertext that is not whole blocks gives
    # `nil`.
    def decrypt(ciphertext : Bytes, *, initialization_vector : Bytes, padding : Padding = Padding::PKCS7) : Bytes?
      ensure_initialization_vector_fits(initialization_vector)
      return nil if ciphertext.size % BLOCK_BYTESIZE != 0
      return nil if ciphertext.empty? && !padding.none?

      padded_plaintext = Bytes.new(ciphertext.size)
      plaintext_bytesize = decrypt(ciphertext, into: padded_plaintext, initialization_vector: initialization_vector, padding: padding)
      return nil unless plaintext_bytesize

      padded_plaintext[0, plaintext_bytesize]
    end

    # Decrypts *ciphertext* into *padded_plaintext*, which must be as long,
    # and returns how many of its first bytes are the plaintext; or returns
    # `nil`, with *padded_plaintext* wiped, when the ciphertext is empty, is
    # not a whole number of blocks, or decrypts to malformed padding. With
    # `padding: :none` every byte is the plaintext, an empty ciphertext
    # returns `0`, and only a ciphertext that is not whole blocks returns
    # `nil` (with *padded_plaintext* wiped).
    #
    # Raises `ArgumentError` without writing when *padded_plaintext* is a
    # non-empty read-only slice (such as `String#to_slice`). An empty
    # read-only slice such as `"".to_slice` is accepted because no bytes are
    # written to it.
    def decrypt(ciphertext : Bytes, *, into padded_plaintext : Bytes, initialization_vector : Bytes,
                padding : Padding = Padding::PKCS7) : Int32?
      ensure_initialization_vector_fits(initialization_vector)
      ensure_destination_writable(padded_plaintext)
      if ciphertext.size % BLOCK_BYTESIZE != 0 || (ciphertext.empty? && !padding.none?)
        Crystal::Beryl::Crypto::SecretWiping.wipe(padded_plaintext)
        return nil
      end
      unless padded_plaintext.size == ciphertext.size
        raise Crystal::Beryl::Crypto::OutputSizeMismatch.new("the buffer holds #{padded_plaintext.size} bytes, the ciphertext #{ciphertext.size}")
      end

      if padding.none?
        Crystal::Beryl::Crypto::DataIndependentTiming.run { decrypt_whole_blocks(initialization_vector, ciphertext, padded_plaintext) }
        return ciphertext.size
      end

      padding_bytesize = Crystal::Beryl::Crypto::Declassification.reveal(Crystal::Beryl::Crypto::DataIndependentTiming.run do
        if ProcessorFeatures::HAS_AES_INSTRUCTIONS
          CipherBlockChainingWithProcessorInstructions.decrypt(@decryption_round_key_bytes, @round_count, initialization_vector,
            ciphertext, padded_plaintext)
        else
          CipherBlockChaining.decrypt(@round_keys, @round_count, initialization_vector, ciphertext, padded_plaintext)
        end
        CipherBlockChaining.padding_bytesize(padded_plaintext[padded_plaintext.size - BLOCK_BYTESIZE, BLOCK_BYTESIZE])
      end)
      if padding_bytesize == 0
        Crystal::Beryl::Crypto::SecretWiping.wipe(padded_plaintext)
        return nil
      end

      padded_plaintext.size - padding_bytesize.to_i32
    end

    # Starts encrypting a message that arrives in parts: see `Encryption`.
    def start_encryption(*, initialization_vector : Bytes, padding : Padding = Padding::PKCS7) : Encryption
      ensure_initialization_vector_fits(initialization_vector)
      Encryption.new(self, initialization_vector, padding)
    end

    # Starts decrypting a message that arrives in parts: see `Decryption`.
    def start_decryption(*, initialization_vector : Bytes, padding : Padding = Padding::PKCS7) : Decryption
      ensure_initialization_vector_fits(initialization_vector)
      Decryption.new(self, initialization_vector, padding)
    end

    # Encrypts *plaintext*, a whole number of blocks, into *ciphertext*
    # (which may be the same buffer), chaining from *chaining_block*.
    protected def encrypt_whole_blocks(chaining_block : Bytes, plaintext : Bytes, ciphertext : Bytes) : Nil
      return if plaintext.empty?

      if ProcessorFeatures::HAS_AES_INSTRUCTIONS
        CipherBlockChainingWithProcessorInstructions.encrypt(@round_key_bytes, @round_count, chaining_block, plaintext, ciphertext)
      else
        plaintext.copy_to(ciphertext)
        CipherBlockChaining.encrypt_in_place(@round_keys, @round_count, chaining_block, ciphertext)
      end
    end

    # Decrypts *ciphertext*, a whole number of blocks, into *plaintext*,
    # chaining from *chaining_block*.
    protected def decrypt_whole_blocks(chaining_block : Bytes, ciphertext : Bytes, plaintext : Bytes) : Nil
      return if ciphertext.empty?

      if ProcessorFeatures::HAS_AES_INSTRUCTIONS
        CipherBlockChainingWithProcessorInstructions.decrypt(@decryption_round_key_bytes, @round_count, chaining_block, ciphertext, plaintext)
      else
        CipherBlockChaining.decrypt(@round_keys, @round_count, chaining_block, ciphertext, plaintext)
      end
    end

    # Returns the plaintext length that *padded_block*, the decrypted last
    # block, leaves after its PKCS#7 padding, or `nil` (with the block
    # wiped) when the padding is malformed. The check runs in constant time.
    protected def unpadded_bytesize(padded_block : Bytes) : Int32?
      padding_bytesize = Crystal::Beryl::Crypto::Declassification.reveal(CipherBlockChaining.padding_bytesize(padded_block))
      if padding_bytesize == 0
        Crystal::Beryl::Crypto::SecretWiping.wipe(padded_block)
        return nil
      end

      BLOCK_BYTESIZE - padding_bytesize.to_i32
    end

    private def ensure_whole_blocks(message_bytesize : Int32) : Nil
      return if message_bytesize % BLOCK_BYTESIZE == 0

      raise Crystal::Beryl::Crypto::MessageNotWholeBlocks.new(
        "without padding a CBC message is a whole number of #{BLOCK_BYTESIZE}-byte blocks, not #{message_bytesize} bytes"
      )
    end

    private def ensure_initialization_vector_fits(initialization_vector : Bytes) : Nil
      return if initialization_vector.size == BLOCK_BYTESIZE

      raise Crystal::Beryl::Crypto::NonceSizeMismatch.new(
        "a CBC initialization vector is #{BLOCK_BYTESIZE} bytes, not #{initialization_vector.size}"
      )
    end

    private def ensure_destination_writable(destination : Bytes) : Nil
      return if destination.empty? || !destination.read_only?

      raise ArgumentError.new("cannot write to a read-only output buffer")
    end

    # A message encrypted in parts. Each `update` returns the ciphertext of
    # every block it completes and keeps the bytes of a block not yet full;
    # `final` pads and encrypts that last block (or, with `padding: :none`,
    # checks that nothing is left). The parts put together equal what
    # `encrypt` returns for the whole message, however it was split.
    #
    # After `final`, `update` and `final` raise `Crystal::Beryl::Crypto::StreamEnded`.
    class Encryption
      @cipher : AdvancedEncryptionStandardInCipherBlockChainingMode
      @padding : Padding

      # The last ciphertext block, or the initialization vector before the
      # first.
      @chaining_block : Bytes

      # The bytes of a block not yet full (0 to 15 of them).
      @pending_block : Bytes
      @pending_bytesize : Int32
      @is_finished : Bool

      # :nodoc:
      def initialize(@cipher : AdvancedEncryptionStandardInCipherBlockChainingMode, initialization_vector : Bytes, @padding : Padding)
        @chaining_block = initialization_vector.dup
        @pending_block = Bytes.new(BLOCK_BYTESIZE)
        @pending_bytesize = 0
        @is_finished = false
      end

      # Returns how many complete ciphertext bytes `update` emits for
      # *input_bytesize* new bytes following *pending_bytesize* held bytes
      # (`0..15`). Widens before adding so intermediate sums past `Int32::MAX`
      # do not raise `OverflowError`. Raises `ArgumentError` when
      # *pending_bytesize* is outside `0..15` or *input_bytesize* is negative,
      # and `Crystal::Beryl::Crypto::MessageTooLong` when the emitted slice would exceed
      # `Int32::MAX`.
      #
      # ```
      # Crystal::Beryl::Crypto::Compatibility::AESCBC::Encryption.output_bytesize_for(15, 17) # => 32_u32
      # ```
      def self.output_bytesize_for(pending_bytesize : Int32, input_bytesize : Int32) : UInt32
        unless 0 <= pending_bytesize < BLOCK_BYTESIZE
          raise ArgumentError.new("pending byte count must be 0..#{BLOCK_BYTESIZE - 1}, not #{pending_bytesize}")
        end
        if input_bytesize < 0
          raise ArgumentError.new("input byte count cannot be negative: #{input_bytesize}")
        end
        block_bytesize = BLOCK_BYTESIZE.to_i64
        total_bytesize = pending_bytesize.to_i64 + input_bytesize.to_i64
        whole_bytesize = total_bytesize - total_bytesize % block_bytesize
        if whole_bytesize > Int32::MAX.to_i64
          raise Crystal::Beryl::Crypto::MessageTooLong.new("CBC encryption chunk output of #{whole_bytesize} bytes exceeds maximum slice size #{Int32::MAX}")
        end
        whole_bytesize.to_u32
      end

      # Takes the next part of the message and returns the ciphertext of
      # the blocks it completes: a multiple of 16 bytes, possibly none.
      def update(plaintext : Bytes | String) : Bytes
        raise Crystal::Beryl::Crypto::StreamEnded.new("this CBC encryption has ended; start another") if @is_finished
        plaintext_bytes = plaintext.to_slice
        # At most `Int32::MAX`, which `output_bytesize_for` checks: the
        # conversion for slicing cannot fail.
        whole_bytesize = Encryption.output_bytesize_for(@pending_bytesize, plaintext_bytes.size).to_i32
        ciphertext = Bytes.new(whole_bytesize)
        if whole_bytesize == 0
          plaintext_bytes.copy_to(@pending_block[@pending_bytesize, plaintext_bytes.size])
          @pending_bytesize += plaintext_bytes.size
          return ciphertext
        end

        # The held bytes and the start of this part are laid out in the
        # output and encrypted where they lie.
        taken_bytesize = whole_bytesize - @pending_bytesize
        @pending_block[0, @pending_bytesize].copy_to(ciphertext)
        plaintext_bytes[0, taken_bytesize].copy_to(ciphertext[@pending_bytesize, taken_bytesize])
        Crystal::Beryl::Crypto::DataIndependentTiming.run { @cipher.encrypt_whole_blocks(@chaining_block, ciphertext, ciphertext) }
        ciphertext[whole_bytesize - BLOCK_BYTESIZE, BLOCK_BYTESIZE].copy_to(@chaining_block)

        @pending_bytesize = plaintext_bytes.size - taken_bytesize
        plaintext_bytes[taken_bytesize, @pending_bytesize].copy_to(@pending_block)
        ciphertext
      end

      # Ends the message: returns the padded last block (16 bytes), or no
      # bytes with `padding: :none`. Without padding, bytes left over from a
      # block not yet full raise `Crystal::Beryl::Crypto::MessageNotWholeBlocks`.
      def final : Bytes
        raise Crystal::Beryl::Crypto::StreamEnded.new("this CBC encryption has ended; start another") if @is_finished
        @is_finished = true
        if @padding.none?
          left_over_bytesize = @pending_bytesize
          wipe
          return Bytes.empty if left_over_bytesize == 0

          raise Crystal::Beryl::Crypto::MessageNotWholeBlocks.new(
            "without padding a CBC message is a whole number of #{BLOCK_BYTESIZE}-byte blocks; the last block holds #{left_over_bytesize} of #{BLOCK_BYTESIZE} bytes"
          )
        end

        padding_bytesize = BLOCK_BYTESIZE - @pending_bytesize
        last_block = Bytes.new(BLOCK_BYTESIZE)
        @pending_block[0, @pending_bytesize].copy_to(last_block)
        last_block[@pending_bytesize, padding_bytesize].fill(padding_bytesize.to_u8)
        Crystal::Beryl::Crypto::DataIndependentTiming.run { @cipher.encrypt_whole_blocks(@chaining_block, last_block, last_block) }
        wipe
        last_block
      end

      private def wipe : Nil
        Crystal::Beryl::Crypto::SecretWiping.wipe(@pending_block)
        @pending_bytesize = 0
      end
    end

    # A message decrypted in parts. Each `update` returns the plaintext of
    # the blocks it completes; with PKCS#7 padding the last whole block is
    # held back, since only `final` knows it is the last and can remove its
    # padding. The parts put together equal what `decrypt` returns for the
    # whole ciphertext, however it was split.
    #
    # `final` returns `nil` where `decrypt` would: ciphertext that is not
    # whole blocks, and with PKCS#7 padding also no ciphertext at all or
    # malformed padding. With `padding: :none`, no ciphertext at all ends
    # with `Bytes.empty`, matching `decrypt`. The parts `update` already
    # returned were not checked; as with `decrypt`, authenticate the
    # ciphertext before decrypting it.
    #
    # After `final`, `update` and `final` raise `Crystal::Beryl::Crypto::StreamEnded`.
    class Decryption
      @cipher : AdvancedEncryptionStandardInCipherBlockChainingMode
      @padding : Padding

      # The last ciphertext block decrypted, or the initialization vector
      # before the first.
      @chaining_block : Bytes

      # Ciphertext bytes not yet decrypted (0 to 16 of them).
      @pending_block : Bytes
      @pending_bytesize : Int32
      @is_finished : Bool

      # :nodoc:
      def initialize(@cipher : AdvancedEncryptionStandardInCipherBlockChainingMode, initialization_vector : Bytes, @padding : Padding)
        @chaining_block = initialization_vector.dup
        @pending_block = Bytes.new(BLOCK_BYTESIZE)
        @pending_bytesize = 0
        @is_finished = false
      end

      # Returns how many complete plaintext bytes `update` emits for
      # *input_bytesize* new bytes following *pending_bytesize* held bytes
      # (`0..16` with PKCS#7 padding, `0..15` with `padding: :none`). Widens
      # before adding so a retained block does not overflow `Int32` when the
      # emitted output still fits. Raises `ArgumentError` when
      # *pending_bytesize* is outside the permitted range (`0..16` for PKCS#7,
      # `0..15` for `padding: :none`) or *input_bytesize* is negative, and
      # `Crystal::Beryl::Crypto::MessageTooLong` when the emitted slice would exceed
      # `Int32::MAX`.
      #
      # ```
      # Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(16, 16) # => 16_u32
      # ```
      def self.output_bytesize_for(pending_bytesize : Int32, input_bytesize : Int32, padding : Padding = Padding::PKCS7) : UInt32
        max_pending = padding.none? ? BLOCK_BYTESIZE - 1 : BLOCK_BYTESIZE
        unless 0 <= pending_bytesize <= max_pending
          raise ArgumentError.new("pending byte count must be 0..#{max_pending}, not #{pending_bytesize}")
        end
        if input_bytesize < 0
          raise ArgumentError.new("input byte count cannot be negative: #{input_bytesize}")
        end
        block_bytesize = BLOCK_BYTESIZE.to_i64
        total_bytesize = pending_bytesize.to_i64 + input_bytesize.to_i64
        whole_bytesize = if padding.none?
                           total_bytesize - total_bytesize % block_bytesize
                         else
                           # Keep 1 to 16 bytes back for `final`.
                           total_bytesize == 0_i64 ? 0_i64 : (total_bytesize - 1_i64) // block_bytesize * block_bytesize
                         end
        if whole_bytesize > Int32::MAX.to_i64
          raise Crystal::Beryl::Crypto::MessageTooLong.new("CBC decryption chunk output of #{whole_bytesize} bytes exceeds maximum slice size #{Int32::MAX}")
        end
        whole_bytesize.to_u32
      end

      # Takes the next part of the ciphertext and returns the plaintext of
      # the blocks it completes: a multiple of 16 bytes, possibly none.
      def update(ciphertext : Bytes) : Bytes
        raise Crystal::Beryl::Crypto::StreamEnded.new("this CBC decryption has ended; start another") if @is_finished
        # At most `Int32::MAX`, which `output_bytesize_for` checks: the
        # conversion for slicing cannot fail.
        whole_bytesize = Decryption.output_bytesize_for(@pending_bytesize, ciphertext.size, @padding).to_i32
        plaintext = Bytes.new(whole_bytesize)
        if whole_bytesize == 0
          ciphertext.copy_to(@pending_block[@pending_bytesize, ciphertext.size])
          @pending_bytesize += ciphertext.size
          return plaintext
        end

        taken_bytesize = whole_bytesize - @pending_bytesize
        whole_ciphertext = Bytes.new(whole_bytesize)
        @pending_block[0, @pending_bytesize].copy_to(whole_ciphertext)
        ciphertext[0, taken_bytesize].copy_to(whole_ciphertext[@pending_bytesize, taken_bytesize])
        Crystal::Beryl::Crypto::DataIndependentTiming.run { @cipher.decrypt_whole_blocks(@chaining_block, whole_ciphertext, plaintext) }
        whole_ciphertext[whole_bytesize - BLOCK_BYTESIZE, BLOCK_BYTESIZE].copy_to(@chaining_block)

        @pending_bytesize = ciphertext.size - taken_bytesize
        ciphertext[taken_bytesize, @pending_bytesize].copy_to(@pending_block)
        plaintext
      end

      # Ends the ciphertext: with PKCS#7 padding returns the plaintext of the
      # block held back with its padding removed (0 to 15 bytes), or `nil`
      # when the ciphertext was empty, was not whole blocks, or had malformed
      # padding. With `padding: :none` returns `Bytes.empty` (including when
      # no ciphertext was fed), or `nil` when the ciphertext was not whole
      # blocks.
      def final : Bytes?
        raise Crystal::Beryl::Crypto::StreamEnded.new("this CBC decryption has ended; start another") if @is_finished
        @is_finished = true
        begin
          if @padding.none?
            return @pending_bytesize == 0 ? Bytes.empty : nil
          end
          return nil unless @pending_bytesize == BLOCK_BYTESIZE

          padded_block = Bytes.new(BLOCK_BYTESIZE)
          plaintext_bytesize = Crystal::Beryl::Crypto::DataIndependentTiming.run do
            @cipher.decrypt_whole_blocks(@chaining_block, @pending_block, padded_block)
            @cipher.unpadded_bytesize(padded_block)
          end
          return nil unless plaintext_bytesize

          padded_block[0, plaintext_bytesize]
        ensure
          wipe
        end
      end

      private def wipe : Nil
        Crystal::Beryl::Crypto::SecretWiping.wipe(@pending_block)
        @pending_bytesize = 0
      end
    end
  end

  # The common name of `AdvancedEncryptionStandardInCipherBlockChainingMode`.
  alias AESCBC = AdvancedEncryptionStandardInCipherBlockChainingMode

  # :nodoc:
  #
  # The chaining of SP 800-38A §6.2 and the padding check of RFC 5652 §6.3.
  # Every buffer is treated as secret; sizes are public.
  module CipherBlockChaining
    BLOCK_BYTESIZE = 16

    # Encrypts *buffer*, a whole number of blocks, where it lies: each block
    # is XORed with the ciphertext block before it (the initialization
    # vector for the first) and then encrypted.
    def self.encrypt_in_place(round_keys : Slice(UInt64), round_count : Int32, initialization_vector : Bytes, buffer : Bytes) : Nil
      previous_block = initialization_vector.to_unsafe
      offset = 0
      while offset < buffer.size
        block = buffer[offset, BLOCK_BYTESIZE]
        BLOCK_BYTESIZE.times { |index| block.to_unsafe[index] ^= previous_block[index] }
        V1::BitslicedAdvancedEncryptionStandard.encrypt_blocks(round_keys, round_count, block, block)
        previous_block = block.to_unsafe
        offset += BLOCK_BYTESIZE
      end
    end

    # Decrypts *ciphertext*, a whole number of blocks, into
    # *padded_plaintext*: every block is decrypted, then XORed with the
    # ciphertext block before it.
    def self.decrypt(round_keys : Slice(UInt64), round_count : Int32, initialization_vector : Bytes,
                     ciphertext : Bytes, padded_plaintext : Bytes) : Nil
      V1::BitslicedAdvancedEncryptionStandard.decrypt_blocks(round_keys, round_count, ciphertext, padded_plaintext)
      destination = padded_plaintext.to_unsafe
      BLOCK_BYTESIZE.times { |index| destination[index] ^= initialization_vector.to_unsafe[index] }
      index = BLOCK_BYTESIZE
      while index < ciphertext.size
        destination[index] ^= ciphertext.to_unsafe[index - BLOCK_BYTESIZE]
        index += 1
      end
    end

    # Returns the number of PKCS#7 padding bytes at the end of *last_block*
    # (1 to 16), or 0 when the padding is malformed. Every byte of the block
    # is read and compared whatever the block holds.
    def self.padding_bytesize(last_block : Bytes) : UInt32
      raise Crystal::Beryl::Crypto::OutputSizeMismatch.new("the padding check reads one block of #{BLOCK_BYTESIZE} bytes") unless last_block.size == BLOCK_BYTESIZE

      bytes = last_block.to_unsafe
      padding_bytesize = bytes[BLOCK_BYTESIZE - 1].to_u32!
      difference = 0_u32
      BLOCK_BYTESIZE.times do |distance_from_end|
        # All ones when this byte lies inside the padding.
        is_inside_padding = 0_u32 &- ((distance_from_end.to_u32! &- padding_bytesize) >> 31)
        difference |= is_inside_padding & (bytes[BLOCK_BYTESIZE - 1 - distance_from_end].to_u32! ^ padding_bytesize)
      end
      # A padding size of 0, or over one block, is malformed.
      difference |= (padding_bytesize &- 1_u32) >> 31
      difference |= (BLOCK_BYTESIZE.to_u32! &- padding_bytesize) >> 31

      is_well_formed = ((difference | (0_u32 &- difference)) >> 31) &- 1_u32
      padding_bytesize & is_well_formed
    end
  end
end
