require "spec"
require "../support/number"

describe Array do
  describe "#[]?" do
    it "copies only the requested elements for mixed integer widths" do
      [10, 20, 30][1_u8, 1_i64]?.should eq([20])
      [10, 20, 30][-2_i64, 2_u128]?.should eq([20, 30])
    end

    context "at the boundary of the array" do
      it "accepts an empty suffix and clips the count before converting it" do
        [10, 20, 30][3_i64, UInt128::MAX]?.should eq([] of Int32)
        [10, 20, 30][-3_i128, 2_147_483_648_i64]?.should eq([10, 20, 30])
        [10, 20, 30][0, 0_i64]?.should eq([] of Int32)
      end

      {% for type in BUILTIN_INTEGER_TYPES %}
        it "clips the maximum {{type}} count to the available suffix" do
          [10, 20, 30][1, {{type}}::MAX]?.should eq([20, 30])
        end
      {% end %}
    end

    context "just past the boundary of the array" do
      it "returns nil for an absent suffix and rejects negative counts" do
        [10, 20, 30][4_u64, 0]?.should be_nil
        [10, 20, 30][-4_i64, 1]?.should be_nil
        expect_raises(ArgumentError, "Negative count: -1") { [10, 20, 30][0, -1_i64]? }
        expect_raises(IndexError) { [10, 20, 30][UInt128::MAX, 1] }
      end

      {% for type in BUILTIN_INTEGER_TYPES %}
        it "checks the {{type}} limits before narrowing" do
          [10, 20, 30][{{type}}::MAX, 1]?.should be_nil
          {% if type.resolve < Int::Signed %}
            [10, 20, 30][{{type}}::MIN, 1]?.should be_nil
            expect_raises(ArgumentError) { [10, 20, 30][0, {{type}}::MIN]? }
          {% else %}
            [10, 20, 30][{{type}}::MIN, 1]?.should eq([10])
            [10, 20, 30][0, {{type}}::MIN]?.should eq([] of Int32)
          {% end %}
        end
      {% end %}
    end
  end
end
