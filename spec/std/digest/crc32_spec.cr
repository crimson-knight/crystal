require "../spec_helper"
require "./spec_helper"
require "digest/crc32"

describe Digest::CRC32 do
  it_acts_as_digest_algorithm Digest::CRC32

  it "calculates digest from string" do
    Digest::CRC32.digest("foo").to_slice.should eq Bytes[0x8c, 0x73, 0x65, 0x21]
  end

  it "calculates hash from string" do
    Digest::CRC32.hexdigest("foo").should eq("8c736521")
  end

  it "calculates hash from unicode string" do
    Digest::CRC32.hexdigest("fooø").should eq("d5f3a18b")
  end

  it "calculates hash from UInt8 slices" do
    s = Bytes[0x66, 0x6f, 0x6f] # f,o,o
    Digest::CRC32.hexdigest(s).should eq("8c736521")
  end

  it "calculates hash of #to_slice" do
    buffer = StaticArray(UInt8, 1).new(1_u8)
    Digest::CRC32.hexdigest(buffer).should eq("a505df1b")
  end

  it "can take a block" do
    Digest::CRC32.hexdigest do |ctx|
      ctx.update "f"
      ctx.update Bytes[0x6f, 0x6f]
    end.should eq("8c736521")
  end

  it "calculates base64'd hash from string" do
    Digest::CRC32.base64digest("foo").should eq("jHNlIQ==")
  end

  it "resets" do
    digest = Digest::CRC32.new
    digest.update "foo"
    digest.final.hexstring.should eq("8c736521")

    digest.reset
    digest.update "foo"
    digest.final.hexstring.should eq("8c736521")
  end

  it "can't call final twice" do
    digest = Digest::CRC32.new
    digest.final
    expect_raises(Digest::FinalizedError) do
      digest.final
    end
  end

  it "return the digest size" do
    Digest::CRC32.new.digest_size.should eq 4
  end

  it "should be able to calculate crc32" do
    crc = Digest::CRC32.checksum("foo").to_s(16)
    crc.should eq("8c736521")
  end

  it "should be able to calculate crc32 combined" do
    crc1 = Digest::CRC32.checksum("hello")
    crc2 = Digest::CRC32.checksum(" world!")
    combined = Digest::CRC32.combine(crc1, crc2, " world!".size)
    Digest::CRC32.checksum("hello world!").should eq(combined)
  end

  it "combines checksums of pieces of every size" do
    content = Bytes.new(70_000) { |index| (index * 31 + index // 7).to_u8! }
    {0, 1, 2, 3, 100, 4_095, 65_536, 69_999}.each do |split|
      first, second = content[0, split], content[split, content.size - split]
      Digest::CRC32.combine(Digest::CRC32.checksum(first), Digest::CRC32.checksum(second), second.size)
        .should eq(Digest::CRC32.checksum(content))
    end
  end

  # Mica's folding CRC against its own table-driven body; -Duse_libz runs zlib's CRC.
  {% unless flag?(:use_libz) %}
    it "matches the table-driven CRC on inputs long enough to fold several streams" do
      random = Random.new(42)
      data = Bytes.new(3 * 4096 * 3 + 3 * 256 * 2 + 77) { random.rand(256).to_u8 }
      {0, 1, 7, 8, 767, 768, 769, 3 * 4096 - 1, 3 * 4096, 3 * 4096 + 9, 2 * 3 * 4096 + 3 * 256 + 5, data.size}.each do |size|
        Crystal::Mica::Deflate::CRC32.update(0_u32, data.to_unsafe, size).should eq(
          Crystal::Mica::Deflate::CRC32.update_with_tables(0_u32, data.to_unsafe, size))
      end
    end
  {% end %}
end
