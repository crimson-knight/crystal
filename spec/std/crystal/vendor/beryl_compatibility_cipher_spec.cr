require "../../spec_helper"
require "crystal/vendor/beryl/crypto/compatibility/advanced_encryption_standard_in_counter_mode"
require "crystal/vendor/beryl/crypto/compatibility/advanced_encryption_standard_in_cipher_block_chaining_mode"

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
    it "widens block counts before adding at the Int32::MAX boundary" do
      # Largest input where (remaining + 15) still fits in Int32: 134_217_727 blocks.
      largest_int32_unwidened = Int32::MAX - 15
      Crystal::Beryl::Crypto::Compatibility::AESCTR.block_count_for(largest_int32_unwidened).should eq 134_217_727_u64
      # One byte past that (and up to Int32::MAX) needs 134_217_728 blocks and must not overflow Int32.
      Crystal::Beryl::Crypto::Compatibility::AESCTR.block_count_for(largest_int32_unwidened + 1).should eq 134_217_728_u64
      Crystal::Beryl::Crypto::Compatibility::AESCTR.block_count_for(Int32::MAX).should eq 134_217_728_u64
      Crystal::Beryl::Crypto::Compatibility::AESCTR.step_for(Int32::MAX, 0_u64).should eq({134_217_728_u64, Int32::MAX})
      Crystal::Beryl::Crypto::Compatibility::AESCTR.step_for(Int32::MAX, 0xffff_fffe_u64).should eq({2_u64, 32})
      Crystal::Beryl::Crypto::Compatibility::AESCTR.block_count_for(0).should eq 0_u64
      expect_raises(ArgumentError) do
        Crystal::Beryl::Crypto::Compatibility::AESCTR.block_count_for(-1)
      end
    end

    it "carries across the 32-bit counter-wrap boundary without reusing keystream" do
      cipher = Crystal::Beryl::Crypto::Compatibility::AESCTR.new(key)
      # Two blocks before the low 32-bit counter word wraps.
      counter_near_wrap = Bytes[
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0xfe,
      ]
      counter_after_carry = Bytes[
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
      ]
      counter_without_carry = Bytes.new(16, 0_u8)

      # Largest input whose block count fits before the 32-bit wrap (2 blocks = 32 bytes).
      Crystal::Beryl::Crypto::Compatibility::AESCTR.step_for(32, 0xffff_fffe_u64).should eq({2_u64, 32})
      fitting_plaintext = Bytes.new(32) { |i| (i + 1).to_u8 }
      fitting_ciphertext = cipher.encrypt(fitting_plaintext, initial_counter_block: counter_near_wrap)
      cipher.decrypt(fitting_ciphertext, initial_counter_block: counter_near_wrap).should eq fitting_plaintext

      # One block past the 32-bit wrap boundary (3 blocks = 48 bytes).
      Crystal::Beryl::Crypto::Compatibility::AESCTR.step_for(48, 0xffff_fffe_u64).should eq({2_u64, 32})
      zeros = Bytes.new(48, 0_u8)
      keystream = cipher.encrypt(zeros, initial_counter_block: counter_near_wrap)
      expected_third_block = cipher.encrypt(Bytes.new(16, 0_u8), initial_counter_block: counter_after_carry)
      wrapped_third_block = cipher.encrypt(Bytes.new(16, 0_u8), initial_counter_block: counter_without_carry)

      keystream[32, 16].should eq expected_third_block
      keystream[32, 16].should_not eq wrapped_third_block

      # Streaming across the same boundary must match one-shot encryption and decrypt back cleanly.
      encryption = cipher.start_encryption(initial_counter_block: counter_near_wrap)
      streamed = IO::Memory.new
      streamed.write(encryption.update(zeros[0, 17]))
      streamed.write(encryption.update(zeros[17, 31]))
      streamed.write(encryption.final)
      streamed.to_slice.should eq keystream

      decryption = cipher.start_decryption(initial_counter_block: counter_near_wrap)
      recovered = IO::Memory.new
      recovered.write(decryption.update(keystream[0, 33]))
      recovered.write(decryption.update(keystream[33, 15]))
      recovered.write(decryption.final)
      recovered.to_slice.should eq zeros
    end
  end

  describe Crystal::Beryl::Crypto::Compatibility::AESCBC do
    it "refuses malformed ciphertext lengths (1, 15, 17) and zeroes the output buffer" do
      cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)

      [1, 15, 17].each do |malformed_length|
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
      reused_buffer = Bytes.new(16, 0xa5_u8)
      cipher.decrypt(
        Bytes.empty,
        into: reused_buffer,
        initialization_vector: initialization_vector,
        padding: Crystal::Beryl::Crypto::Compatibility::AESCBC::Padding::PKCS7,
      ).should be_nil
      zeroed?(reused_buffer).should be_true
    end

    it "zeroes the output buffer when PKCS#7 padding is malformed" do
      cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
      plaintext = "sensitive payload across two blocks!"
      ciphertext = cipher.encrypt(plaintext, initialization_vector: initialization_vector)
      tampered = ciphertext.dup
      tampered[tampered.size - 1] ^= 0xff_u8

      output_buffer = Bytes.new(tampered.size, 0xa5_u8)
      result = cipher.decrypt(tampered, into: output_buffer, initialization_vector: initialization_vector)
      result.should be_nil
      zeroed?(output_buffer).should be_true
    end

    it "refuses malformed ciphertext lengths (1, 15, 17) in CBC-in-parts decryption" do
      cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)

      [1, 15, 17].each do |malformed_length|
        malformed_ciphertext = Bytes.new(malformed_length, 0x42_u8)
        [
          Crystal::Beryl::Crypto::Compatibility::AESCBC::Padding::PKCS7,
          Crystal::Beryl::Crypto::Compatibility::AESCBC::Padding::None,
        ].each do |padding|
          decryption = cipher.start_decryption(
            initialization_vector: initialization_vector,
            padding: padding,
          )
          decryption.update(malformed_ciphertext)
          decryption.final.should be_nil
        end
      end
    end

    it "round-trips CBC-in-parts encryption and decryption" do
      cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
      plaintext = "CBC streaming roundtrip across block boundaries!".to_slice

      encryption = cipher.start_encryption(initialization_vector: initialization_vector)
      ciphertext_io = IO::Memory.new
      ciphertext_io.write(encryption.update(plaintext[0, 11]))
      ciphertext_io.write(encryption.update(plaintext[11, 20]))
      ciphertext_io.write(encryption.update(plaintext[31..]))
      ciphertext_io.write(encryption.final)
      ciphertext = ciphertext_io.to_slice

      decryption = cipher.start_decryption(initialization_vector: initialization_vector)
      recovered_io = IO::Memory.new
      recovered_io.write(decryption.update(ciphertext[0, 17]))
      recovered_io.write(decryption.update(ciphertext[17..]))
      if final_part = decryption.final
        recovered_io.write(final_part)
      else
        fail("expected CBC-in-parts decryption final to return bytes")
      end
      recovered_io.to_slice.should eq plaintext
    end

    it "enforces Int32::MAX boundaries on CBC padded and streaming chunk sizes" do
      cipher = Crystal::Beryl::Crypto::Compatibility::AESCBC.new(key)
      largest_fitting_padded = Int32::MAX - 16 # 2_147_483_631 -> pads to 2_147_483_632 (<= Int32::MAX)
      cipher.padded_bytesize(largest_fitting_padded).should eq 2_147_483_632
      expect_raises(Crystal::Beryl::Crypto::MessageTooLong) do
        cipher.padded_bytesize(largest_fitting_padded + 1)
      end

      Crystal::Beryl::Crypto::Compatibility::AESCBC::Encryption.output_bytesize_for(15, Int32::MAX - 16).should eq 2_147_483_632
      expect_raises(Crystal::Beryl::Crypto::MessageTooLong) do
        Crystal::Beryl::Crypto::Compatibility::AESCBC::Encryption.output_bytesize_for(15, Int32::MAX)
      end

      Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(16, Int32::MAX - 16).should eq 2_147_483_632
      expect_raises(Crystal::Beryl::Crypto::MessageTooLong) do
        Crystal::Beryl::Crypto::Compatibility::AESCBC::Decryption.output_bytesize_for(16, Int32::MAX)
      end
    end
  end
end
