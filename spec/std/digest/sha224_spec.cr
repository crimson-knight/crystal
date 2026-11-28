require "../spec_helper"
require "./spec_helper"
require "digest/sha224"

describe Digest::SHA224 do
  it_acts_as_digest_algorithm Digest::SHA224
  it_acts_as_block_hash_function Digest::SHA224, "SHA224", 64

  [
    {"", "d14a028c2a3a2bc9476102bb288234c415a2b01f828ea62ac5b3e42f", "0UoCjCo6K8lHYQK7KII0xBWisB+CjqYqxbPkLw=="},
    {"The quick brown fox jumps over the lazy dog", "730e109bd7a8a32b1cb9d9a09aa2325d2430587ddbc0c38bad911525", "cw4Qm9eooyscudmgmqIyXSQwWH3bwMOLrZEVJQ=="},
    {"abc", "23097d223405d8228642a477bda255b32aadbce4bda0b3f7e36c9da7", "Iwl9IjQF2CKGQqR3vaJVsyqtvOS9oLP342ydpw=="},
    {"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq", "75388b16512776cc5dba5da1fd890150b0c6455cb4f58b1952522525", "dTiLFlEndsxdul2h/YkBULDGRVy09YsZUlIlJQ=="},
    {"a", "abd37534c7d9a2efb9465de931cd7055ffdb8879563ae98078d6d6d5", "q9N1NMfZou+5Rl3pMc1wVf/biHlWOumAeNbW1Q=="},
    {"0123456701234567012345670123456701234567012345670123456701234567", "1152a558c1dbcd023222e3472f2b9a2bdf8984e5d82153e6b126a201", "EVKlWMHbzQIyIuNHLyuaK9+JhOXYIVPmsSaiAQ=="},
    {"fooø", "75e7a24dfb44556f6922c20a0c7d59aed115b16b13a87663e384f85f", "deeiTftEVW9pIsIKDH1ZrtEVsWsTqHZj44T4Xw=="},
  ].each do |(string, hexstring, base64digest)|
    it "does digest for #{string.inspect}" do
      bytes = Digest::SHA224.digest(string)
      bytes.hexstring.should eq(hexstring)
    end

    it "resets" do
      digest = Digest::SHA224.new
      digest.update string
      digest.final.hexstring.should eq(hexstring)

      digest.reset
      digest.update string
      digest.final.hexstring.should eq(hexstring)
    end

    it "can't call #final more than once" do
      digest = Digest::SHA224.new
      digest.final
      expect_raises(Digest::FinalizedError) do
        digest.final
      end
    end

    it "does digest for #{string.inspect} in a block" do
      bytes = Digest::SHA224.digest do |ctx|
        string.each_char do |chr|
          ctx.update chr.to_s
        end
      end

      bytes.hexstring.should eq(hexstring)
    end

    it "does .hexdigest for #{string.inspect}" do
      Digest::SHA224.hexdigest(string).should eq(hexstring)
    end

    it "does #hexdigest for #{string.inspect}" do
      digest = Digest::SHA224.new
      hdst = Bytes.new digest.digest_size * 2
      digest.update string

      digest.dup.hexfinal.should eq(hexstring)

      digest.hexfinal(hdst)
      String.new(hdst).should eq(hexstring)

      expect_raises(Digest::FinalizedError) do
        digest.final
      end
    end

    it "does base64digest for #{string.inspect}" do
      Digest::SHA224.base64digest(string).should eq(base64digest)
    end
  end

  it "returns the digest_size" do
    Digest::SHA224.new.digest_size.should eq(28)
  end
end
