require "../../spec_helper"
require "../../../../src/crystal/vendor/beryl/crypto"

private alias P384 = Crystal::Beryl::Crypto::V1::P384
private alias ProcessorFeatures = Crystal::Beryl::Crypto::ProcessorFeatures

describe P384::PrivateKey do
  # RFC 6979 Appendix A.2.6, SHA-384 and the message "sample".
  scalar = "6B9D3DAD2E1B8C1C05B19875B6659F4DE23C3B667BF297BA9AA47740787137D896D5724E4C70A825F872C9EA60D2EDF5".hexbytes
  public_x = "EC3A4E415B4E19A4568618029F427FA5DA9A8BC4AE92E02E06AAE5286B300C64DEF8F0EA9055866064A254515480BC13"
  public_y = "8015D9B72D7D57244EA8EF9AC0C621896708A59367F9DFB9F54CA84B3F1C9DB1288B231C3AE0D4FE7344FD2533264720"
  point = "04#{public_x}#{public_y}".hexbytes

  first_scalar = Bytes.new(48_u8)
  first_scalar[47_u8] = 1_u8
  last_scalar = "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFC7634D81F4372DDF581A0DB248B0A77AECEC196ACCC52972".hexbytes
  order = "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFC7634D81F4372DDF581A0DB248B0A77AECEC196ACCC52973".hexbytes

  describe ".new" do
    it "derives the RFC 6979 public point from a 48-byte scalar" do
      P384::PrivateKey.new(scalar).public_key.to_uncompressed.should eq point
    end

    context "at the boundary of the scalar range" do
      it "round-trips one and the group order minus one" do
        [first_scalar, last_scalar].each do |endpoint|
          P384::PrivateKey.new(endpoint).to_slice.should eq endpoint
        end
      end
    end

    context "just past the boundary of the scalar range" do
      it "refuses zero and the group order" do
        [Bytes.new(48_u8), order].each do |invalid|
          error = expect_raises(Crystal::Beryl::Crypto::InvalidPrivateKey) { P384::PrivateKey.new(invalid) }
          error.message.should eq "a P-384 private key must be between 1 and the group order minus 1"
        end
      end
    end

    context "just past the boundary of the 48-byte encoding" do
      it "refuses missing, short and long scalars" do
        [0_u8, 47_u8, 49_u8].each do |length|
          error = expect_raises(Crystal::Beryl::Crypto::KeySizeMismatch) { P384::PrivateKey.new(Bytes.new(length, 1_u8)) }
          error.message.should eq "a P-384 private key is 48 bytes, not #{length}"
        end
      end
    end
  end

  describe ".generate" do
    it "generates distinct keys with usable 48-byte scalars" do
      first = P384::PrivateKey.generate
      second = P384::PrivateKey.generate
      first.to_slice.should_not eq second.to_slice
      [first, second].each do |key|
        key.to_slice.size.should eq 48_u8
        restored = P384::PrivateKey.new(key.to_slice)
        restored.public_key.verify("sample", key.sign("sample")).should be_true
      end
    end

    context "at the boundary of the generator's rejection sampling range" do
      it "accepts both endpoint candidates" do
        P384::PrivateKey.in_range_bit(first_scalar).should eq 1_u64
        P384::PrivateKey.in_range_bit(last_scalar).should eq 1_u64
      end
    end

    context "just past the boundary of the generator's rejection sampling range" do
      it "rejects zero and the group order as candidates" do
        [Bytes.new(48_u8), order].each do |candidate|
          P384::PrivateKey.in_range_bit(candidate).should eq 0_u64
          error = expect_raises(Crystal::Beryl::Crypto::InvalidPrivateKey) { P384::PrivateKey.new(candidate) }
          error.message.should eq "a P-384 private key must be between 1 and the group order minus 1"
        end
      end
    end
  end

  describe "#sign" do
    it "derives the published public key and deterministic SHA-384 signature" do
      key = P384::PrivateKey.new(scalar)
      key.public_key.to_uncompressed.should eq point
      signature_r = "94EDBB92A5ECB8AAD4736E56C691916B3F88140666CE9FA73D64C4EA95AD133C81A648152E44ACF96E36DD1E80FABE46"
      signature_s = "99EF4AEB15F178CEA1FE40DB2603138F130E740A19624526203B6351D0A3A94FA329C145786E679E7B82C71A38628AC8"
      signature = key.sign("sample", format: :fixed_width)
      signature.should eq "#{signature_r}#{signature_s}".hexbytes
      # Both integers need a leading zero to keep the DER sign bit clear.
      der = "3066023100#{signature_r}023100#{signature_s}".hexbytes
      key.sign("sample").should eq der
      digest = Crystal::Beryl::Crypto::V1::SHA384.digest("sample")
      key.sign_digest(digest, Crystal::Beryl::Crypto::V1::SHA384).should eq der
      peer = P384::PublicKey.new(point)
      peer.verify("sample", signature, format: :fixed_width).should be_true
      peer.verify("sample!", signature, format: :fixed_width).should be_false
    end

    context "at the boundary of an empty message" do
      it "signs zero bytes" do
        key = P384::PrivateKey.new(scalar)
        key.public_key.verify("", key.sign("")).should be_true
      end
    end

    context "just past the boundary of an empty message" do
      it "distinguishes one zero byte from zero bytes" do
        key = P384::PrivateKey.new(scalar)
        key.public_key.verify("\0", key.sign("")).should be_false
      end
    end
  end

  describe "#sign_digest" do
    it "signs a precomputed SHA-256 digest and binds the signature to that digest" do
      key = P384::PrivateKey.new(scalar)
      digest = Crystal::Beryl::Crypto::V1::SHA256.digest("sample")
      signature = key.sign_digest(digest, Crystal::Beryl::Crypto::V1::SHA256)
      key.public_key.verify_digest(digest, signature).should be_true
      digest[0_u8] ^= 1_u8
      key.public_key.verify_digest(digest, signature).should be_false
    end

    context "at the boundary of the 384-bit digest prefix" do
      it "includes the last bit of byte 48" do
        key = P384::PrivateKey.new(scalar)
        digest = Crystal::Beryl::Crypto::V1::SHA384.digest("sample")
        signature = key.sign_digest(digest, Crystal::Beryl::Crypto::V1::SHA384)
        key.public_key.verify_digest(digest, signature).should be_true
        digest[47_u8] ^= 1_u8
        key.public_key.verify_digest(digest, signature).should be_false
      end
    end

    context "just past the boundary of the 384-bit digest prefix" do
      it "discards byte 49 when signing" do
        key = P384::PrivateKey.new(scalar)
        digest = Bytes.new(49_u8, 1_u8)
        signature = key.sign_digest(digest, Crystal::Beryl::Crypto::V1::SHA384)
        signature.should eq key.sign_digest(digest[0_u8, 48_u8], Crystal::Beryl::Crypto::V1::SHA384)
        digest[47_u8] ^= 1_u8
        key.public_key.verify_digest(digest, signature).should be_false
      end
    end
  end

  describe "#wipe" do
    it "copies the scalar on import and export and wipes only the held copy" do
      input = scalar.dup
      key = P384::PrivateKey.new(input)
      input[0_u8] = 0_u8
      key.to_slice.should eq scalar
      exported = key.to_slice
      key.wipe
      key.to_slice.should eq Bytes.new(48_u8)
      exported.should eq scalar
    end

    context "at the boundary of the held scalar" do
      it "clears the last nonzero byte of the minimum scalar" do
        key = P384::PrivateKey.new(first_scalar)
        held = key.@scalar
        held.should eq first_scalar
        key.wipe
        held.should eq Bytes.new(48_u8)
      end
    end

    context "just past the boundary of the key lifetime" do
      it "leaves the original storage zeroed on a second wipe" do
        key = P384::PrivateKey.new(scalar)
        held = key.@scalar
        held.should eq scalar
        key.wipe
        held.should eq Bytes.new(48_u8)
        key.wipe
        held.should eq Bytes.new(48_u8)
        error = expect_raises(Crystal::Beryl::Crypto::InvalidPrivateKey) { P384::PrivateKey.new(held) }
        error.message.should eq "a P-384 private key must be between 1 and the group order minus 1"
      end
    end
  end

  describe "#shared_secret" do
    it "recovers the published x coordinate with the curve generator as peer" do
      generator = P384::PrivateKey.new(first_scalar).public_key
      P384::PrivateKey.new(scalar).shared_secret(generator).should eq public_x.hexbytes
    end

    context "at the boundary of the scalar range" do
      it "accepts both scalar endpoints and agrees on the published x coordinate" do
        minimum = P384::PrivateKey.new(first_scalar)
        maximum = P384::PrivateKey.new(last_scalar)
        # Multiplication by n - 1 negates the point, preserving its x coordinate.
        peer = P384::PublicKey.new(point)
        minimum.shared_secret(peer).should eq public_x.hexbytes
        maximum.shared_secret(peer).should eq public_x.hexbytes
        P384::PrivateKey.new(scalar).shared_secret(maximum.public_key).should eq public_x.hexbytes
      end
    end

    context "just past the boundary of the peer point encoding" do
      it "refuses a missing or truncated peer before agreement" do
        [0_u8, 96_u8].each do |length|
          error = expect_raises(Crystal::Beryl::Crypto::InvalidPublicKey) { P384::PublicKey.new(point[0_u8, length]) }
          error.message.should eq "the bytes do not encode a P-384 public key"
        end
      end
    end
  end
end

describe ProcessorFeatures do
  {% if flag?(:x86_64) && !flag?(:beryl_portable_ciphers) %}
    it "sets the runtime vector flag from SSSE3 and SSE4.1 on this CPU" do
      eax = ebx = ecx = edx = 0_u32
      asm("cpuid" : "={eax}"(eax), "={ebx}"(ebx), "={ecx}"(ecx), "={edx}"(edx) : "{eax}"(1_u32), "{ecx}"(0_u32))
      ProcessorFeatures::HAS_VECTOR_INSTRUCTIONS.should eq((ecx & 0x0008_0200_u32) == 0x0008_0200_u32)
    end
  {% end %}

  describe ".has_x86_64_vector_instructions?" do
    it "ignores unrelated ECX flags when deciding whether to use vector ChaCha20" do
      ProcessorFeatures.has_x86_64_vector_instructions?(0xfff7_fdff_u32).should be_false
      ProcessorFeatures.has_x86_64_vector_instructions?(0xffff_ffff_u32).should be_true
    end

    context "at the boundary: both required flags" do
      it "accepts SSSE3 (bit 9) and SSE4.1 (bit 19) with all other bits clear" do
        ProcessorFeatures.has_x86_64_vector_instructions?(0x0008_0200_u32).should be_true
      end
    end

    context "just past the boundary: missing flags" do
      it "refuses each flag alone and neither flag" do
        ProcessorFeatures.has_x86_64_vector_instructions?(0x0000_0200_u32).should be_false
        ProcessorFeatures.has_x86_64_vector_instructions?(0x0008_0000_u32).should be_false
        ProcessorFeatures.has_x86_64_vector_instructions?(0_u32).should be_false
      end
    end
  end
end
