require "../spec_helper"
require "./spec_helper"
require "digest/sha384"

describe Digest::SHA384 do
  it_acts_as_digest_algorithm Digest::SHA384
  it_acts_as_block_hash_function Digest::SHA384, "SHA384", 128

  [
    {"", "38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b", "OLBgp1GsljhM2TJ+sbHjaiH9txEUvgdDTAzHv2P24donTt6/529l+9Ua0vFImLlb"},
    {"The quick brown fox jumps over the lazy dog", "ca737f1014a48f4c0b6dd43cb177b0afd9e5169367544c494011e3317dbf9a509cb1e5dc1e85a941bbee3d7f2afbc9b1", "ynN/EBSkj0wLbdQ8sXewr9nlFpNnVExJQBHjMX2/mlCcseXcHoWpQbvuPX8q+8mx"},
    {"abc", "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7", "ywB1P0WjXou1oD1pmsZQBycsMqsO3tFjGotgWkP/W+2AhgcroefMI1i67KE0yCWn"},
    {"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq", "3391fdddfc8dc7393707a65b1b4709397cf8b1d162af05abfe8f450de5f36bc6b0455a8520bc4e6f5fe95b1fe3c8452b", "M5H93fyNxzk3B6ZbG0cJOXz4sdFirwWr/o9FDeXza8awRVqFILxOb1/pWx/jyEUr"},
    {"a", "54a59b9f22b0b80880d8427e548b7c23abd873486e1f035dce9cd697e85175033caa88e6d57bc35efae0b5afd3145f31", "VKWbnyKwuAiA2EJ+VIt8I6vYc0huHwNdzpzWl+hRdQM8qojm1XvDXvrgta/TFF8x"},
    {"0123456701234567012345670123456701234567012345670123456701234567", "72f5893331c249312d3c2b7a9709a7b96908b7769179dd9824ed578669fcc1f1c2de02c03b3d35a467aa0b472c1bb3d1", "cvWJMzHCSTEtPCt6lwmnuWkIt3aRed2YJO1Xhmn8wfHC3gLAOz01pGeqC0csG7PR"},
    {"fooø", "cc2fcc777f55be7bb862a3ac9b29505b54bb36dc2b3c05eb75edf43e8eefea41d3e3fc278c15b1ca3d1ec9ab8189f4c4", "zC/Md39Vvnu4YqOsmylQW1S7NtwrPAXrde30Po7v6kHT4/wnjBWxyj0eyauBifTE"},
  ].each do |(string, hexstring, base64digest)|
    it "does digest for #{string.inspect}" do
      bytes = Digest::SHA384.digest(string)
      bytes.hexstring.should eq(hexstring)
    end

    it "resets" do
      digest = Digest::SHA384.new
      digest.update string
      digest.final.hexstring.should eq(hexstring)

      digest.reset
      digest.update string
      digest.final.hexstring.should eq(hexstring)
    end

    it "can't call #final more than once" do
      digest = Digest::SHA384.new
      digest.final
      expect_raises(Digest::FinalizedError) do
        digest.final
      end
    end

    it "does digest for #{string.inspect} in a block" do
      bytes = Digest::SHA384.digest do |ctx|
        string.each_char do |chr|
          ctx.update chr.to_s
        end
      end

      bytes.hexstring.should eq(hexstring)
    end

    it "does .hexdigest for #{string.inspect}" do
      Digest::SHA384.hexdigest(string).should eq(hexstring)
    end

    it "does #hexdigest for #{string.inspect}" do
      digest = Digest::SHA384.new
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
      Digest::SHA384.base64digest(string).should eq(base64digest)
    end
  end

  it "returns the digest_size" do
    Digest::SHA384.new.digest_size.should eq(48)
  end
end
