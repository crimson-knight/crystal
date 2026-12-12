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

  it "derives the published public key and deterministic SHA-384 signature" do
    key = P384::PrivateKey.new(scalar)
    key.public_key.to_uncompressed.should eq point
    signature_r = "94EDBB92A5ECB8AAD4736E56C691916B3F88140666CE9FA73D64C4EA95AD133C81A648152E44ACF96E36DD1E80FABE46"
    signature_s = "99EF4AEB15F178CEA1FE40DB2603138F130E740A19624526203B6351D0A3A94FA329C145786E679E7B82C71A38628AC8"
    signature = key.sign("sample", format: :fixed_width)
    signature.should eq "#{signature_r}#{signature_s}".hexbytes
    peer = P384::PublicKey.new(point)
    peer.verify("sample", signature, format: :fixed_width).should be_true
    peer.verify("sample!", signature, format: :fixed_width).should be_false
  end

  it "accepts both scalar endpoints and agrees on the published x coordinate" do
    one = Bytes.new(48)
    one[47] = 1_u8
    minimum = P384::PrivateKey.new(one)
    maximum = P384::PrivateKey.new("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFC7634D81F4372DDF581A0DB248B0A77AECEC196ACCC52972".hexbytes)
    # Multiplication by n - 1 negates the point, preserving its x coordinate.
    peer = P384::PublicKey.new(point)
    minimum.shared_secret(peer).should eq public_x.hexbytes
    maximum.shared_secret(peer).should eq public_x.hexbytes
    P384::PrivateKey.new(scalar).shared_secret(maximum.public_key).should eq public_x.hexbytes
  end

  it "refuses zero and the group order" do
    order = "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFC7634D81F4372DDF581A0DB248B0A77AECEC196ACCC52973".hexbytes
    [Bytes.new(48), order].each do |invalid|
      error = expect_raises(Crystal::Beryl::Crypto::InvalidPrivateKey) { P384::PrivateKey.new(invalid) }
      error.message.should eq "a P-384 private key must be between 1 and the group order minus 1"
    end
  end

  it "refuses missing, short and long scalars" do
    [0, 47, 49].each do |length|
      error = expect_raises(Crystal::Beryl::Crypto::KeySizeMismatch) { P384::PrivateKey.new(Bytes.new(length, 1_u8)) }
      error.message.should eq "a P-384 private key is 48 bytes, not #{length}"
    end
  end
end

describe ProcessorFeatures do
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
