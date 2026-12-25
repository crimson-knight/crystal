require "../spec_helper"
require "../../../src/compiler/crystal/frontend/memory_limit"

# The message `FrontendMemoryLimit.bytes` refuses *value* with.
private def limit_refusal_of(value : String) : String
  "Invalid --memory-limit: #{value.inspect} (a whole number of bytes from 1 to #{LibC::SizeT::MAX})"
end

describe Crystal::FrontendMemoryLimit do
  describe ".bytes" do
    it "takes 1 as the smallest limit and refuses 0" do
      Crystal::FrontendMemoryLimit.bytes("1").should eq(1_u64)
      expect_raises(Crystal::Error, limit_refusal_of("0")) do
        Crystal::FrontendMemoryLimit.bytes("0")
      end
    end

    it "takes the largest size the collector holds (LibC::SizeT::MAX) and refuses one more" do
      largest = LibC::SizeT::MAX.to_s
      one_more = (LibC::SizeT::MAX.to_u128 + 1).to_s
      Crystal::FrontendMemoryLimit.bytes(largest).should eq(LibC::SizeT::MAX)
      expect_raises(Crystal::Error, limit_refusal_of(one_more)) do
        Crystal::FrontendMemoryLimit.bytes(one_more)
      end
    end

    it "refuses -1, a size with a unit (1G) and a fraction (1.5)" do
      %w[-1 1G 1.5].each do |value|
        expect_raises(Crystal::Error, limit_refusal_of(value)) do
          Crystal::FrontendMemoryLimit.bytes(value)
        end
      end
    end
  end
end
