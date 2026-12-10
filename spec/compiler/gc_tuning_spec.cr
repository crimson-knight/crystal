require "./spec_helper"
require "../support/env"

private DEFAULT_FLOOR = Crystal::GCTuning::FRONT_END_MIN_BYTES_ALLOCATED

describe Crystal::GCTuning do
  describe ".front_end_min_bytes_allocated" do
    it "uses the default floor when the variable is unset or empty" do
      Crystal::GCTuning.front_end_min_bytes_allocated(nil, false).should eq(DEFAULT_FLOOR)
      Crystal::GCTuning.front_end_min_bytes_allocated("", false).should eq(DEFAULT_FLOOR)
    end

    it "takes 0 as no floor and 1 as the smallest floor" do
      Crystal::GCTuning.front_end_min_bytes_allocated("0", false).should eq(0_u64)
      Crystal::GCTuning.front_end_min_bytes_allocated("1", false).should eq(1_u64)
    end

    it "takes the largest UInt64 and refuses one more" do
      Crystal::GCTuning.front_end_min_bytes_allocated(UInt64::MAX.to_s, false).should eq(UInt64::MAX)
      Crystal::GCTuning.front_end_min_bytes_allocated("18446744073709551616", false).should eq(DEFAULT_FLOOR)
    end

    it "uses the default floor for values that are not whole numbers" do
      Crystal::GCTuning.front_end_min_bytes_allocated("-1", false).should eq(DEFAULT_FLOOR)
      Crystal::GCTuning.front_end_min_bytes_allocated("512M", false).should eq(DEFAULT_FLOOR)
      Crystal::GCTuning.front_end_min_bytes_allocated("1.5", false).should eq(DEFAULT_FLOOR)
    end

    it "applies no floor under a memory budget, whatever the variable says" do
      Crystal::GCTuning.front_end_min_bytes_allocated(nil, true).should eq(0_u64)
      Crystal::GCTuning.front_end_min_bytes_allocated("1", true).should eq(0_u64)
      Crystal::GCTuning.front_end_min_bytes_allocated(UInt64::MAX.to_s, true).should eq(0_u64)
    end
  end

  {% unless flag?(:gc_none) || flag?(:wasm32) %}
    describe ".with_front_end_floor" do
      it "sets the floor inside the block and gives the previous one back" do
        previous_floor = LibGC.get_min_bytes_allocd
        with_env("CRYSTAL_GC_FRONT_END_MIN_BYTES_ALLOCATED": "123456789") do
          floor_inside = Crystal::GCTuning.with_front_end_floor { LibGC.get_min_bytes_allocd }
          floor_inside.should eq(123_456_789)
        end
        LibGC.get_min_bytes_allocd.should eq(previous_floor)
      end

      it "gives the previous floor back when the block raises" do
        previous_floor = LibGC.get_min_bytes_allocd
        with_env("CRYSTAL_GC_FRONT_END_MIN_BYTES_ALLOCATED": "123456789") do
          expect_raises(Exception, "inference failed") do
            Crystal::GCTuning.with_front_end_floor { raise "inference failed" }
          end
        end
        LibGC.get_min_bytes_allocd.should eq(previous_floor)
      end

      it "leaves the floor alone when the variable is 0" do
        previous_floor = LibGC.get_min_bytes_allocd
        with_env("CRYSTAL_GC_FRONT_END_MIN_BYTES_ALLOCATED": "0") do
          floor_inside = Crystal::GCTuning.with_front_end_floor { LibGC.get_min_bytes_allocd }
          floor_inside.should eq(previous_floor)
        end
      end

      it "returns the block's value" do
        Crystal::GCTuning.with_front_end_floor { 42 }.should eq(42)
      end
    end
  {% end %}
end
