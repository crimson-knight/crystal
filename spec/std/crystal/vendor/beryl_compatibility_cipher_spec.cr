require "../../spec_helper"
require "../../../../src/crystal/vendor/beryl/crypto/compatibility/advanced_encryption_standard_in_counter_mode"
require "../../../../src/crystal/vendor/beryl/crypto/compatibility/advanced_encryption_standard_in_cipher_block_chaining_mode"

private def zeroed?(buffer : Bytes) : Bool
  buffer.all?(&.==(0_u8))
end

describe Crystal::Beryl::Crypto::Compatibility do
  key = Bytes[
    0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
    0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f,
  ]
  initialization_vector = Bytes[
    0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17,
    0x18, 0x19, 0x1a, 0x1b, 0x1c, 0x1d, 0x1e, 0x1f,
  ]

  describe Crystal::Beryl::Crypto::Compatibility::AESCTR do
    describe ".block_count_for" do
      it "returns a UInt32 block count" do
        typeof(Crystal::Beryl::Crypto::Compatibility::AESCTR.block_count_for(17)).should eq UInt32
      end

      it "counts a partial last block" do
        Crystal::Beryl::Crypto::Compatibility::AESCTR.block_count_for(17).should eq 2_u32
      end

      context "at the boundary: 0, Int32::MAX - 15, and Int32::MAX" do
        it "returns 0 for an empty input and widens before adding up to Int32::MAX" do
          Crystal::Beryl::Crypto::Compatibility::AESCTR.block_count_for(0).should eq 0_u32
          # Largest input where (remaining + 15) still fits in Int32: 134_217_727 blocks.
          Crystal::Beryl::Crypto::Compatibility::AESCTR.block_count_for(Int32::MAX - 15).should eq 134_217_727_u32
          # One byte past that (and up to Int32::MAX) needs 134_217_728 blocks and must not overflow Int32.
          Crystal::Beryl::Crypto::Compatibility::AESCTR.block_count_for(Int32::MAX - 14).should eq 134_217_728_u32
          Crystal::Beryl::Crypto::Compatibility::AESCTR.block_count_for(Int32::MAX).should eq 134_217_728_u32
        end
      end

      context "just past the boundary: negative remaining byte count" do
        it "raises ArgumentError with the exact message for -1" do
          error = expect_raises(ArgumentError) do
            Crystal::Beryl::Crypto::Compatibility::AESCTR.block_count_for(-1)
          end
          error.message.should eq "remaining byte count cannot be negative: -1"
        end
      end
    end

    describe ".step_for" do
      it "returns a UInt32 block count and a UInt32 byte step" do
        typeof(Crystal::Beryl::Crypto::Compatibility::AESCTR.step_for(17, 0_u64)).should eq Tuple(UInt32, UInt32)
      end

      it "returns the exact byte count of a partial last block" do
        Crystal::Beryl::Crypto::Compatibility::AESCTR.step_for(17, 0_u64).should eq({2_u32, 17_u32})
      end

      context "at the boundary of the low 64-bit word" do
        it "leaves byte 17 for the next counter after UInt64::MAX" do
          Crystal::Beryl::Crypto::Compatibility::AESCTR.step_for(17, UInt64::MAX).should eq({1_u32, 16_u32})
        end
      end

      context "at the boundary: Int32::MAX and 32-bit counter wrap" do
        it "computes non-wrapping block counts and byte steps without Int32 overflow" do
          Crystal::Beryl::Crypto::Compatibility::AESCTR.step_for(0, 0_u64).should eq({0_u32, 0_u32})
          Crystal::Beryl::Crypto::Compatibility::AESCTR.step_for(Int32::MAX, 0_u64).should eq({134_217_728_u32, 2_147_483_647_u32})
          Crystal::Beryl::Crypto::Compatibility::AESCTR.step_for(Int32::MAX, 0xffff_fffe_u64).should eq({2_u32, 32_u32})
          # Largest input whose block count fits before the 32-bit wrap (2 blocks = 32 bytes).
          Crystal::Beryl::Crypto::Compatibility::AESCTR.step_for(32, 0xffff_fffe_u64).should eq({2_u32, 32_u32})
          # One block past the 32-bit wrap boundary (3 blocks = 48 bytes) splits at 2 blocks.
          Crystal::Beryl::Crypto::Compatibility::AESCTR.step_for(48, 0xffff_fffe_u64).should eq({2_u32, 32_u32})
        end
      end

      context "just past the boundary: negative remaining byte count" do
        it "raises ArgumentError with the exact message for -1" do
          error = expect_raises(ArgumentError) do
            Crystal::Beryl::Crypto::Compatibility::AESCTR.step_for(-1, 0_u64)
          end
          error.message.should eq "remaining byte count cannot be negative: -1"
        end
      end
    end

    describe "#encrypt" do
      it "wraps the full 128-bit counter and resumes at byte two of the zero block" do
        cipher = Crystal::Beryl::Crypto::Compatibility::AESCTR.new(key)
        maximum = Bytes.new(16_u8, 0xff_u8)
        zeros = Bytes.new(32_u8)
        # Independent AES-128 encryptions of the all-ones and all-zero counters.
        last_block = "3c441f32ce07822364d7a2990e50bb13".hexbytes
        zero_block = "c6a13b37878f5b826f4f8162a1c8d879".hexbytes
        ciphertext = cipher.encrypt(zeros, initial_counter_block: maximum)
        ciphertext[0_u8, 16_u8].should eq last_block
        ciphertext[16_u8, 16_u8].should eq zero_block

        stream = cipher.start_encryption(initial_counter_block: maximum)
        counter = stream.@counter_block
        keystream = stream.@keystream_block
        counter.should eq maximum
        stream.@keystream_offset.should eq 16_u8

        stream.update(zeros[0_u8, 16_u8]).should eq last_block
        counter.should eq Bytes.new(16_u8)
        stream.@keystream_offset.should eq 16_u8

        stream.update(zeros[16_u8, 1_u8]).should eq zero_block[0_u8, 1_u8]
        one = "00000000000000000000000000000001".hexbytes
        counter.should eq one
        keystream.should eq zero_block
        stream.@keystream_offset.should eq 1_u8

        stream.update(zeros[17_u8, 15_u8]).should eq zero_block[1_u8, 15_u8]
        counter.should eq one
        stream.@keystream_offset.should eq 16_u8
        stream.final.should eq Bytes.empty
        keystream.should eq Bytes.new(16_u8)
      end

      it "carries from the maximum low word into the high word on the next block" do
        cipher = Crystal::Beryl::Crypto::Compatibility::AESCTR.new(key)
        # Independent AES-128 block encryptions of 2^64 - 1 and 2^64, big endian.
        counter = "0000000000000000ffffffffffffffff".hexbytes
        keystream = cipher.encrypt(Bytes.new(32_u8), initial_counter_block: counter)
        keystream[0_u8, 16_u8].should eq "39a7ef0a0a5852a8bfd2032344bf9412".hexbytes
        keystream[16_u8, 16_u8].should eq "13189a6ae4ab07ae70a3aabd30be99de".hexbytes
      end

      it "encrypts a zero block with the AES-128 keystream for counter zero" do
        cipher = Crystal::Beryl::Crypto::Compatibility::AESCTR.new(key)
        cipher.encrypt(Bytes.new(16_u8), initial_counter_block: Bytes.new(16_u8)).should eq "c6a13b37878f5b826f4f8162a1c8d879".hexbytes
      end

      context "just past the boundary: invalid counter length" do
        it "refuses missing, short and long counters" do
          cipher = Crystal::Beryl::Crypto::Compatibility::AESCTR.new(key)
          [0_u8, 15_u8, 17_u8].each do |length|
            error = expect_raises(Crystal::Beryl::Crypto::NonceSizeMismatch) do
              cipher.encrypt(Bytes.new(16_u8), initial_counter_block: Bytes.new(length))
            end
            error.message.should eq "a CTR initial counter block is 16 bytes, not #{length}"
          end
        end
      end

      context "at the boundary: 32-bit counter wrap" do
        counter_near_wrap = "000000000000000000000000fffffffe".hexbytes
        last_counter = "000000000000000000000000ffffffff".hexbytes
        counter_after_carry = "00000000000000000000000100000000".hexbytes
        next_counter = "00000000000000000000000100000001".hexbytes
        # AES-128 encryptions of the first three counters, computed independently.
        first_block = "0b3076752114f7d0ec5b8283036668d1".hexbytes
        last_block = "57941ff3415881a0b2a7917ac5fa33b8".hexbytes
        carried_block = "426c768faa410b72ab103951259ba14a".hexbytes
        zeros = Bytes.new(48_u8)
        expected = first_block + last_block + carried_block

        it "carries across the 32-bit counter-wrap boundary without reusing keystream" do
          cipher = Crystal::Beryl::Crypto::Compatibility::AESCTR.new(key)
          counter_without_carry = Bytes.new(16_u8)

          # Largest input whose block count fits before the 32-bit wrap (2 blocks = 32 bytes).
          fitting_plaintext = "0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20".hexbytes
          fitting_ciphertext = cipher.encrypt(fitting_plaintext, initial_counter_block: counter_near_wrap)
          cipher.decrypt(fitting_ciphertext, initial_counter_block: counter_near_wrap).should eq fitting_plaintext

          # One block past the 32-bit wrap boundary (3 blocks = 48 bytes).
          keystream = cipher.encrypt(zeros, initial_counter_block: counter_near_wrap)
          expected_third_block = cipher.encrypt(Bytes.new(16_u8, 0_u8), initial_counter_block: counter_after_carry)
          wrapped_third_block = cipher.encrypt(Bytes.new(16_u8, 0_u8), initial_counter_block: counter_without_carry)

          keystream.should eq expected
          keystream[32_u8, 16_u8].should eq expected_third_block
          keystream[32_u8, 16_u8].should_not eq wrapped_third_block

          # Keep the mixed whole-block and partial-block updates in both directions.
          encryption = cipher.start_encryption(initial_counter_block: counter_near_wrap)
          encryption.update(zeros[0_u8, 17_u8]).should eq expected[0_u8, 17_u8]
          encryption.@counter_block.should eq counter_after_carry
          encryption.@keystream_block.should eq last_block
          encryption.@keystream_offset.should eq 1_u8
          encryption.update(zeros[17_u8, 31_u8]).should eq expected[17_u8, 31_u8]
          encryption.@counter_block.should eq next_counter
          encryption.@keystream_offset.should eq 16_u8
          encryption.final.should eq Bytes.empty

          decryption = cipher.start_decryption(initial_counter_block: counter_near_wrap)
          decryption.update(keystream[0_u8, 33_u8]).should eq zeros[0_u8, 33_u8]
          decryption.@counter_block.should eq next_counter
          decryption.@keystream_block.should eq carried_block
          decryption.@keystream_offset.should eq 1_u8
          decryption.update(keystream[33_u8, 15_u8]).should eq zeros[33_u8, 15_u8]
          decryption.@counter_block.should eq next_counter
          decryption.@keystream_offset.should eq 16_u8
          decryption.final.should eq Bytes.empty
        end

        it "advances the low 32-bit word on refill and consumes the carried block starting at byte 33" do
          cipher = Crystal::Beryl::Crypto::Compatibility::AESCTR.new(key)
          {
            {cipher.start_encryption(initial_counter_block: counter_near_wrap), zeros, expected},
            {cipher.start_decryption(initial_counter_block: counter_near_wrap), expected, zeros},
          }.each do |stream, input, output|
            counter = stream.@counter_block
            retained = stream.@keystream_block
            counter.should eq counter_near_wrap
            retained.should eq Bytes.new(16_u8)
            stream.@keystream_offset.should eq 16_u8

            stream.update(input[0_u8, 15_u8]).should eq output[0_u8, 15_u8]
            counter.should eq last_counter
            retained.should eq first_block
            stream.@keystream_offset.should eq 15_u8

            stream.update(input[15_u8, 1_u8]).should eq output[15_u8, 1_u8]
            counter.should eq last_counter
            retained.should eq first_block
            stream.@keystream_offset.should eq 16_u8

            # Byte 17 generates the last block before wrap and advances the counter.
            stream.update(input[16_u8, 1_u8]).should eq output[16_u8, 1_u8]
            counter.should eq counter_after_carry
            retained.should eq last_block
            stream.@keystream_offset.should eq 1_u8

            stream.update(input[17_u8, 15_u8]).should eq output[17_u8, 15_u8]
            counter.should eq counter_after_carry
            retained.should eq last_block
            stream.@keystream_offset.should eq 16_u8

            stream.update(input[32_u8, 1_u8]).should eq output[32_u8, 1_u8]
            counter.should eq next_counter
            retained.should eq carried_block
            stream.@keystream_offset.should eq 1_u8

            stream.update(input[33_u8, 15_u8]).should eq output[33_u8, 15_u8]
            counter.should eq next_counter
            retained.should eq carried_block
            stream.@keystream_offset.should eq 16_u8

            stream.final.should eq Bytes.empty
            counter.should eq next_counter
            retained.should eq Bytes.new(16_u8)
            stream.@keystream_offset.should eq 16_u8
          end
        end
      end
    end
  end

  describe Crystal::Beryl::Crypto::Compatibility::AESCBC do
    # AES-128-CBC of 15 ASCII bytes followed by a single 0x01 padding byte.
    block = "495a5fb1db6124a9ca7aa584bf49ae7b".hexbytes

    describe "#decrypt" do
      it "returns the unpadded length and writes the 15 plaintext bytes into the caller's buffer" do
        cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
        destination = Bytes.new(16_u8, 0xa5_u8)
        cipher.decrypt(block, into: destination, initialization_vector: initialization_vector).should eq 15_u8
        destination[0_u8, 15_u8].should eq "0123456789abcde".to_slice
      end

      it "returns all 16 bytes including the final 0x01 with padding disabled" do
        cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
        destination = Bytes.new(16_u8, 0xa5_u8)
        cipher.decrypt(block, into: destination, initialization_vector: initialization_vector, padding: :none).should eq 16_u8
        destination.should eq "0123456789abcde\x01".to_slice
      end

      context "just past the boundary of an exact ciphertext-sized destination" do
        it "refuses missing, short and long output without changing the buffer" do
          cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
          [0_u8, 15_u8, 17_u8].each do |size|
            destination = Bytes.new(size, 0xa5_u8)
            error = expect_raises(Crystal::Beryl::Crypto::OutputSizeMismatch) do
              cipher.decrypt(block, into: destination, initialization_vector: initialization_vector)
            end
            error.message.should eq "the buffer holds #{size} bytes, the ciphertext 16"
            destination.should eq Bytes.new(size, 0xa5_u8)
          end
        end
      end

      it "rejects read-only output before either decrypting or wiping it" do
        cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
        valid = cipher.encrypt("secret", initialization_vector: initialization_vector)
        [valid, valid[0_u8, 15_u8], valid[0_u8, 1_u8]].each do |ciphertext|
          original = Bytes.new(ciphertext.size.to_u8, 0x41_u8)
          backing = String.new(original)
          destination = backing.to_slice
          destination.read_only?.should be_true
          error = expect_raises(ArgumentError) do
            cipher.decrypt(ciphertext, into: destination, initialization_vector: initialization_vector)
          end
          error.message.should eq "cannot write to a read-only output buffer"
          backing.to_slice.should eq original
        end
      end

      context "at the boundary: empty ciphertext" do
        it "accepts empty read-only output and applies the padding rule to empty input" do
          cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
          destination = "".to_slice
          destination.read_only?.should be_true
          cipher.decrypt(Bytes.empty, into: destination, initialization_vector: initialization_vector, padding: :pkcs7).should be_nil
          cipher.decrypt(Bytes.empty, into: destination, initialization_vector: initialization_vector, padding: :none).should eq 0_u8
        end
      end

      it "wipes the entire writable destination even when malformed input is shorter" do
        cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
        destination = Bytes.new(32_u8, 0xa5_u8)
        cipher.decrypt(Bytes.new(17_u8), into: destination, initialization_vector: initialization_vector).should be_nil
        destination.should eq Bytes.new(32_u8)
      end

      context "just past the boundary: malformed ciphertext lengths and empty PKCS#7 input" do
        it "refuses malformed ciphertext lengths (1, 15, 17) and zeroes the output buffer" do
          cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)

          [1_u8, 15_u8, 17_u8].each do |malformed_length|
            malformed_ciphertext = Bytes.new(malformed_length, 0x42_u8)
            [
              Crystal::Beryl::Crypto::Compatibility::AESCBC::Padding::PKCS7,
              Crystal::Beryl::Crypto::Compatibility::AESCBC::Padding::None,
            ].each do |padding|
              output_buffer = Bytes.new(malformed_length, 0xa5_u8)
              result = cipher.decrypt(
                malformed_ciphertext,
                into: output_buffer,
                initialization_vector: initialization_vector,
                padding: padding,
              )
              result.should be_nil
              zeroed?(output_buffer).should be_true
            end
          end

          # Empty ciphertext with PKCS#7 padding must also be refused and wipe a non-empty buffer.
          reused_buffer = Bytes.new(16_u8, 0xa5_u8)
          cipher.decrypt(
            Bytes.empty,
            into: reused_buffer,
            initialization_vector: initialization_vector,
            padding: Crystal::Beryl::Crypto::Compatibility::AESCBC::Padding::PKCS7,
          ).should be_nil
          zeroed?(reused_buffer).should be_true
        end
      end

      context "when PKCS#7 padding is malformed" do
        it "returns nil and zeroes the output buffer" do
          cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
          plaintext = "sensitive payload across two blocks!"
          ciphertext = cipher.encrypt(plaintext, initialization_vector: initialization_vector)
          tampered = ciphertext.dup
          tampered[tampered.size.to_u8 - 1_u8] ^= 0xff_u8

          output_buffer = Bytes.new(tampered.size.to_u8, 0xa5_u8)
          result = cipher.decrypt(tampered, into: output_buffer, initialization_vector: initialization_vector)
          result.should be_nil
          zeroed?(output_buffer).should be_true
        end
      end
    end

    describe "#start_decryption" do
      it "wipes the retained block after successfully returning its plaintext" do
        cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
        stream = cipher.start_decryption(initialization_vector: initialization_vector)
        stream.update(block).should eq Bytes.empty
        pending = stream.@pending_block
        pending.should eq block
        stream.final.should eq "0123456789abcde".to_slice
        pending.should eq Bytes.new(16_u8)
        stream.@pending_bytesize.should eq 0_u8
      end

      it "releases the retained PKCS#7 block on byte 17 and wipes the second block at final" do
        cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
        # Independent AES-128-CBC ciphertext for the two plaintext slices below.
        first_block = "eb9e5ba41b902db8252982aa1a23f4be".hexbytes
        second_block = "9b7712da5238f96fcae65814b96a4bb3".hexbytes
        stream = cipher.start_decryption(initialization_vector: initialization_vector, padding: :pkcs7)
        pending = stream.@pending_block
        chain = stream.@chaining_block
        stream.@pending_bytesize.should eq 0_u8
        pending.should eq Bytes.new(16_u8)
        chain.should eq initialization_vector

        stream.update(first_block[0_u8, 15_u8]).should eq Bytes.empty
        stream.@pending_bytesize.should eq 15_u8
        pending[0_u8, 15_u8].should eq first_block[0_u8, 15_u8]
        chain.should eq initialization_vector

        stream.update(first_block[15_u8, 1_u8]).should eq Bytes.empty
        stream.@pending_bytesize.should eq 16_u8
        pending.should eq first_block
        chain.should eq initialization_vector

        stream.update(second_block[0_u8, 1_u8]).should eq "0123456789abcdef".to_slice
        stream.@pending_bytesize.should eq 1_u8
        pending[0_u8].should eq 0x9b_u8
        chain.should eq first_block

        stream.update(second_block[1_u8, 15_u8]).should eq Bytes.empty
        stream.@pending_bytesize.should eq 16_u8
        pending.should eq second_block
        chain.should eq first_block

        stream.final.should eq "retained bytes!".to_slice
        stream.@pending_bytesize.should eq 0_u8
        pending.should eq Bytes.new(16_u8)
        chain.should eq first_block
      end

      it "emits the completed unpadded block immediately and ends with no trailing bytes" do
        cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
        stream = cipher.start_decryption(initialization_vector: initialization_vector, padding: :none)
        pending = stream.@pending_block
        chain = stream.@chaining_block
        stream.@pending_bytesize.should eq 0_u8
        chain.should eq initialization_vector
        stream.update(block[0_u8, 15_u8]).should eq Bytes.empty
        stream.@pending_bytesize.should eq 15_u8
        chain.should eq initialization_vector
        pending[0_u8, 15_u8].should eq block[0_u8, 15_u8]
        stream.update(block[15_u8, 1_u8]).should eq "0123456789abcde\x01".to_slice
        stream.@pending_bytesize.should eq 0_u8
        chain.should eq block
        stream.final.should eq Bytes.empty
        pending.should eq Bytes.new(16_u8)
        stream.@pending_bytesize.should eq 0_u8
      end

      context "at the boundary: empty ciphertext" do
        it "refuses an empty PKCS#7 stream finalized before the first update" do
          cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
          stream = cipher.start_decryption(initialization_vector: initialization_vector, padding: :pkcs7)
          stream.final.should be_nil
        end

        it "returns empty plaintext for an unpadded stream finalized before the first update" do
          cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
          stream = cipher.start_decryption(initialization_vector: initialization_vector, padding: :none)
          stream.final.should eq Bytes.empty
        end
      end

      context "just past the boundary: malformed ciphertext lengths" do
        it "wipes the retained full block when its PKCS#7 padding is invalid" do
          cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
          # A final plaintext byte of zero cannot be a PKCS#7 padding length.
          ciphertext = cipher.encrypt(Bytes.new(16_u8), initialization_vector: initialization_vector, padding: :none)
          stream = cipher.start_decryption(initialization_vector: initialization_vector)
          stream.update(ciphertext).should eq Bytes.empty
          pending = stream.@pending_block
          pending.should eq ciphertext
          stream.final.should be_nil
          pending.should eq Bytes.new(16_u8)
          stream.@pending_bytesize.should eq 0_u8
        end

        it "refuses malformed ciphertext lengths (1, 15, 17) in CBC-in-parts decryption" do
          cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)

          [1_u8, 15_u8, 17_u8].each do |malformed_length|
            malformed_ciphertext = Bytes.new(malformed_length, 0x42_u8)
            [
              Crystal::Beryl::Crypto::Compatibility::AESCBC::Padding::PKCS7,
              Crystal::Beryl::Crypto::Compatibility::AESCBC::Padding::None,
            ].each do |padding|
              decryption = cipher.start_decryption(
                initialization_vector: initialization_vector,
                padding: padding,
              )
              # Keep the original storage so replacing it cannot masquerade as wiping it.
              pending = decryption.@pending_block
              output = decryption.update(malformed_ciphertext)
              if malformed_length == 17_u8
                output.should eq "b57383707f11d0261812353be1546736".hexbytes
                decryption.@pending_bytesize.should eq 1_u8
                pending[0_u8].should eq 0x42_u8
              else
                output.should eq Bytes.empty
                decryption.@pending_bytesize.should eq malformed_length
                pending[0_u8, malformed_length].should eq malformed_ciphertext
              end
              decryption.final.should be_nil
              zeroed?(pending).should be_true
              decryption.@pending_bytesize.should eq 0_u8
            end
          end
        end
      end

      context "when streaming across block boundaries" do
        it "round-trips CBC-in-parts encryption and decryption" do
          cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
          plaintext = "CBC streaming roundtrip across block boundaries!".to_slice

          encryption = cipher.start_encryption(initialization_vector: initialization_vector)
          ciphertext_io = IO::Memory.new
          ciphertext_io.write(encryption.update(plaintext[0_u8, 11_u8]))
          ciphertext_io.write(encryption.update(plaintext[11_u8, 20_u8]))
          ciphertext_io.write(encryption.update(plaintext[31_u8..]))
          ciphertext_io.write(encryption.final)
          ciphertext = ciphertext_io.to_slice

          decryption = cipher.start_decryption(initialization_vector: initialization_vector)
          recovered_io = IO::Memory.new
          recovered_io.write(decryption.update(ciphertext[0_u8, 17_u8]))
          recovered_io.write(decryption.update(ciphertext[17_u8..]))
          if final_part = decryption.final
            recovered_io.write(final_part)
          else
            fail("expected CBC-in-parts decryption final to return bytes")
          end
          recovered_io.to_slice.should eq plaintext
        end
      end
    end

    describe "Encryption#update" do
      it "emits the block on byte 16 and retains byte 17 under both padding modes" do
        cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
        plaintext = "000102030405060708090a0b0c0d0e0f1112131415161718191a1b1c1d1e1f20".hexbytes
        # Independent AES-128-CBC blocks for the key and IV above.
        first_block = "954f64f2e4e86e9eee82d20216684899".hexbytes
        second_block = "0c1993631a17cbc657e05f3729f0ae2c".hexbytes
        {
          Crystal::Beryl::Crypto::Compatibility::AESCBC::Padding::PKCS7,
          Crystal::Beryl::Crypto::Compatibility::AESCBC::Padding::None,
        }.each do |padding|
          stream = cipher.start_encryption(initialization_vector: initialization_vector, padding: padding)
          pending = stream.@pending_block
          chain = stream.@chaining_block
          stream.@pending_bytesize.should eq 0_u8
          chain.should eq initialization_vector

          stream.update(plaintext[0_u8, 15_u8]).should eq Bytes.empty
          stream.@pending_bytesize.should eq 15_u8
          pending[0_u8, 15_u8].should eq plaintext[0_u8, 15_u8]
          chain.should eq initialization_vector

          stream.update(plaintext[15_u8, 1_u8]).should eq first_block
          stream.@pending_bytesize.should eq 0_u8
          chain.should eq first_block

          stream.update(plaintext[16_u8, 1_u8]).should eq Bytes.empty
          stream.@pending_bytesize.should eq 1_u8
          pending[0_u8].should eq 0x11_u8
          chain.should eq first_block

          stream.update(plaintext[17_u8, 15_u8]).should eq second_block
          stream.@pending_bytesize.should eq 0_u8
          chain.should eq second_block
        end
      end
    end

    describe "#padded_bytesize" do
      it "adds a complete padding block to aligned plaintext" do
        cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
        cipher.padded_bytesize(16).should eq 32_u8
      end

      context "at the boundary: 0 and Int32::MAX - 16" do
        it "returns the padded block size at both ends of the valid range" do
          cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
          cipher.padded_bytesize(0).should eq 16_u8
          cipher.padded_bytesize(Int32::MAX - 16).should eq 2_147_483_632_u32
        end
      end

      context "just past the boundary: -1 and Int32::MAX - 15" do
        it "raises ArgumentError for -1 and MessageTooLong one step above the largest valid input" do
          cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
          error = expect_raises(ArgumentError) do
            cipher.padded_bytesize(-1)
          end
          error.message.should eq "plaintext byte count cannot be negative: -1"

          error = expect_raises(Crystal::Beryl::Crypto::MessageTooLong) do
            cipher.padded_bytesize(Int32::MAX - 15)
          end
          error.message.should eq "padded ciphertext length 2147483648 exceeds maximum slice size 2147483647"
        end
      end
    end

    describe "Encryption.output_bytesize_for" do
      it "returns a UInt32" do
        typeof(Crystal::Beryl::Crypto::Compatibility::AESCBC::Encryption.output_bytesize_for(0, 16)).should eq UInt32
      end

      context "at the boundary of the input size" do
        it "accepts Int32::MAX input bytes with an empty pending buffer" do
          Crystal::Beryl::Crypto::Compatibility::AESCBC::Encryption.output_bytesize_for(0, Int32::MAX).should eq 2_147_483_632_u32
        end
      end

      context "at the boundary: 0 and Int32::MAX - 15" do
        it "accepts 0 and the largest valid pending and input byte counts" do
          Crystal::Beryl::Crypto::Compatibility::AESCBC::Encryption.output_bytesize_for(0, 0).should eq 0_u8
          Crystal::Beryl::Crypto::Compatibility::AESCBC::Encryption.output_bytesize_for(15, 0).should eq 0_u8
          Crystal::Beryl::Crypto::Compatibility::AESCBC::Encryption.output_bytesize_for(15, Int32::MAX - 15).should eq 2_147_483_632_u32
        end
      end

      context "just past the boundary: -1, pending 16, and Int32::MAX - 14" do
        it "raises ArgumentError or MessageTooLong with exact messages" do
          error = expect_raises(ArgumentError) do
            Crystal::Beryl::Crypto::Compatibility::AESCBC::Encryption.output_bytesize_for(-1, 0)
          end
          error.message.should eq "pending byte count must be 0..15, not -1"

          error = expect_raises(ArgumentError) do
            Crystal::Beryl::Crypto::Compatibility::AESCBC::Encryption.output_bytesize_for(16, 0)
          end
          error.message.should eq "pending byte count must be 0..15, not 16"

          error = expect_raises(ArgumentError) do
            Crystal::Beryl::Crypto::Compatibility::AESCBC::Encryption.output_bytesize_for(0, -1)
          end
          error.message.should eq "input byte count cannot be negative: -1"

          error = expect_raises(Crystal::Beryl::Crypto::MessageTooLong) do
            Crystal::Beryl::Crypto::Compatibility::AESCBC::Encryption.output_bytesize_for(15, Int32::MAX - 14)
          end
          error.message.should eq "CBC encryption chunk output of 2147483648 bytes exceeds maximum slice size 2147483647"
        end
      end
    end

    describe "Decryption.output_bytesize_for" do
      it "returns a UInt32" do
        typeof(Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(0, 16, :pkcs7)).should eq UInt32
      end

      context "at the boundary of the input size" do
        it "accepts Int32::MAX input bytes with an empty pending buffer" do
          Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(0, Int32::MAX, :pkcs7).should eq 2_147_483_632_u32
          Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(0, Int32::MAX, :none).should eq 2_147_483_632_u32
        end
      end

      context "at the boundary: 0 and Int32::MAX - 15" do
        it "accepts 0 and widens across Int32::MAX + 1 for the largest valid input" do
          Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(0, 0).should eq 0_u8
          Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(16, 0).should eq 0_u8
          Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(
            0,
            0,
            Crystal::Beryl::Crypto::Compatibility::AESCBC::Padding::None,
          ).should eq 0_u8
          # 16 + (Int32::MAX - 15) = Int32::MAX + 1 = 2_147_483_648; holding back 16 bytes emits 2_147_483_632.
          Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(16, Int32::MAX - 15).should eq 2_147_483_632_u32
          Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(
            15,
            Int32::MAX - 15,
            Crystal::Beryl::Crypto::Compatibility::AESCBC::Padding::None,
          ).should eq 2_147_483_632_u32
        end
      end

      context "just past the boundary: -1, pending overflow, and Int32::MAX - 14" do
        it "raises ArgumentError or MessageTooLong with exact messages" do
          error = expect_raises(ArgumentError) do
            Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(-1, 0)
          end
          error.message.should eq "pending byte count must be 0..16, not -1"

          error = expect_raises(ArgumentError) do
            Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(17, 0)
          end
          error.message.should eq "pending byte count must be 0..16, not 17"

          error = expect_raises(ArgumentError) do
            Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(
              -1,
              0,
              Crystal::Beryl::Crypto::Compatibility::AESCBC::Padding::None,
            )
          end
          error.message.should eq "pending byte count must be 0..15, not -1"

          error = expect_raises(ArgumentError) do
            Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(
              16,
              0,
              Crystal::Beryl::Crypto::Compatibility::AESCBC::Padding::None,
            )
          end
          error.message.should eq "pending byte count must be 0..15, not 16"

          error = expect_raises(ArgumentError) do
            Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(0, -1)
          end
          error.message.should eq "input byte count cannot be negative: -1"

          error = expect_raises(ArgumentError) do
            Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(
              0,
              -1,
              Crystal::Beryl::Crypto::Compatibility::AESCBC::Padding::None,
            )
          end
          error.message.should eq "input byte count cannot be negative: -1"

          error = expect_raises(Crystal::Beryl::Crypto::MessageTooLong) do
            Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(16, Int32::MAX - 14)
          end
          error.message.should eq "CBC decryption chunk output of 2147483648 bytes exceeds maximum slice size 2147483647"

          error = expect_raises(Crystal::Beryl::Crypto::MessageTooLong) do
            Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(
              15,
              Int32::MAX - 14,
              Crystal::Beryl::Crypto::Compatibility::AESCBC::Padding::None,
            )
          end
          error.message.should eq "CBC decryption chunk output of 2147483648 bytes exceeds maximum slice size 2147483647"
        end
      end
    end
  end
end
