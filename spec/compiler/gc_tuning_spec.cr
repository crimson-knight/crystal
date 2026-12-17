require "./spec_helper"
require "../support/env"
require "../support/gc_tuning_state"

private DEFAULT_FLOOR = Crystal::GCTuning::FRONT_END_MIN_BYTES_ALLOCATED

# The message `front_end_min_bytes_allocated` refuses *value* with.
private def refusal_of(value : String) : String
  "Invalid CRYSTAL_GC_FRONT_END_MIN_BYTES_ALLOCATED: #{value.inspect} (a whole number of bytes from 0 to #{LibC::SizeT::MAX})"
end

describe Crystal::GCTuning do
  describe ".process_memory_bytes" do
    it "reports an unsigned memory charge" do
      Crystal::GCTuning.process_memory_bytes.should be_a(UInt64)
    end

    context "at the boundary" do
      it "reads a live process on supported hosts" do
        supported = {{ flag?(:darwin) || flag?(:linux) }}
        (Crystal::GCTuning.process_memory_bytes > 0_u64).should eq(supported)
      end
    end

    context "just past the boundary" do
      it "reports zero when the RSS line is missing" do
        Crystal::GCTuning.linux_memory_bytes("VmHWM: 1 kB")[0].should_not be > 0_u64
      end
    end
  end

  describe ".linux_memory_bytes" do
    it "reads VmRSS and VmHWM between unrelated status lines" do
      status = "Name:\tcrystal\nVmHWM:\t  12346 kB\nVmRSS:\t  12345 kB\nThreads:\t3\n"
      Crystal::GCTuning.linux_memory_bytes(status).should eq({12_641_280_i64, 12_642_304_i64})
    end

    context "at the boundary" do
      it "accepts one KiB and the largest count convertible to resident bytes" do
        largest = UInt64::MAX // 1024
        Crystal::GCTuning.linux_memory_bytes("VmRSS: 1 kB\nVmHWM: #{largest} kB").should eq({1024_i64, largest * 1024})
      end
    end

    context "just past the boundary" do
      it "discards overflow, missing and malformed fields independently" do
        too_large = UInt64::MAX // 1024 + 1
        ["", "VmRSS: 1 MB", "VmRSS: -1 kB", "VmRSS: #{too_large} kB", "VmRSS: 99999999999999999999 kB"].each do |line|
          usage = Crystal::GCTuning.linux_memory_bytes("#{line}\nVmHWM: 1 kB\n")
          usage[0].should_not be > 0
          usage.should eq({0_i64, 1024_i64})
        end
        Crystal::GCTuning.linux_memory_bytes("VmRSS: 2 kB").should eq({2048_i64, 0_i64})
      end
    end
  end

  describe ".front_end_min_bytes_allocated" do
    it "uses the default floor when the variable is unset or empty" do
      Crystal::GCTuning.front_end_min_bytes_allocated(nil, false).should eq(DEFAULT_FLOOR)
      Crystal::GCTuning.front_end_min_bytes_allocated("", false).should eq(DEFAULT_FLOOR)
    end

    it "takes 0 as no floor and 1 as the smallest floor" do
      Crystal::GCTuning.front_end_min_bytes_allocated("0", false).should eq(0_u64)
      Crystal::GCTuning.front_end_min_bytes_allocated("1", false).should eq(1_u64)
    end

    it "takes the largest size the collector holds and refuses one more" do
      largest = LibC::SizeT::MAX.to_s
      one_more = (LibC::SizeT::MAX.to_u128 + 1).to_s
      Crystal::GCTuning.front_end_min_bytes_allocated(largest, false).should eq(LibC::SizeT::MAX)
      expect_raises(Crystal::Error, refusal_of(one_more)) do
        Crystal::GCTuning.front_end_min_bytes_allocated(one_more, false)
      end
    end

    it "refuses -1, naming the variable and the value" do
      expect_raises(Crystal::Error, refusal_of("-1")) do
        Crystal::GCTuning.front_end_min_bytes_allocated("-1", false)
      end
    end

    it "refuses a size with a unit (512M)" do
      expect_raises(Crystal::Error, refusal_of("512M")) do
        Crystal::GCTuning.front_end_min_bytes_allocated("512M", false)
      end
    end

    it "refuses a fraction (1.5)" do
      expect_raises(Crystal::Error, refusal_of("1.5")) do
        Crystal::GCTuning.front_end_min_bytes_allocated("1.5", false)
      end
    end

    it "applies no floor under a memory budget, whatever valid value the variable holds" do
      Crystal::GCTuning.front_end_min_bytes_allocated(nil, true).should eq(0_u64)
      Crystal::GCTuning.front_end_min_bytes_allocated("1", true).should eq(0_u64)
      Crystal::GCTuning.front_end_min_bytes_allocated(LibC::SizeT::MAX.to_s, true).should eq(0_u64)
    end

    it "refuses a bad value under a memory budget too" do
      expect_raises(Crystal::Error, refusal_of("512M")) do
        Crystal::GCTuning.front_end_min_bytes_allocated("512M", true)
      end
    end
  end

  {% unless flag?(:gc_none) || flag?(:wasm32) %}
    describe ".tighten_above" do
      around_each do |example|
        with_gc_tuning_state_restored { example.run }
      end

      it "sets the collector threshold and preserves the requested floor policy" do
        Crystal::GCTuning.tighten_above(Int64::MAX, 40_u64, keeps_front_end_floor: true)
        Crystal::GCTuning.tight_heap_bytes.should eq(Int64::MAX)
        Crystal::GCTuning.keeps_front_end_floor_below_tight_heap?.should be_true
      end
    end

    describe ".with_front_end_floor" do
      around_each do |example|
        with_gc_tuning_state_restored { example.run }
      end

      it "keeps the floor until the exact heap threshold and restores it on block exit" do
        previous = LibGC.get_min_bytes_allocd
        threshold = Int64::MAX
        divisor = Crystal::MemoryBudget::TIGHT_FREE_SPACE_DIVISOR
        Crystal::GCTuning.tighten_above(threshold, divisor, keeps_front_end_floor: true)
        with_env("CRYSTAL_GC_FRONT_END_MIN_BYTES_ALLOCATED": "123456789") do
          Crystal::GCTuning.with_front_end_floor do
            Crystal::GCTuning.heap_resized(threshold.to_u64 - 1)
            LibGC.get_min_bytes_allocd.should eq(123_456_789)
            Crystal::GCTuning.ir_generation_divisor.should be_nil
            Crystal::GCTuning.heap_resized(threshold.to_u64)
            LibGC.get_min_bytes_allocd.should eq(0)
            Crystal::GCTuning.ir_generation_divisor.should eq(divisor)
            LibGC.get_free_space_divisor.should be >= divisor
          end
        end
        LibGC.get_min_bytes_allocd.should eq(previous)
      end

      it "suppresses the floor when the heap already exceeds the threshold" do
        Crystal::GCTuning.tighten_above(1_i64, 40_u64, keeps_front_end_floor: true)
        with_env("CRYSTAL_GC_FRONT_END_MIN_BYTES_ALLOCATED": "123456789") do
          Crystal::GCTuning.with_front_end_floor { LibGC.get_min_bytes_allocd }.should eq(0)
        end
        Crystal::GCTuning.ir_generation_divisor.should eq(40_u64)
      end

      it "sets the floor inside the block and gives the previous one back" do
        previous_floor = LibGC.get_min_bytes_allocd
        with_env("CRYSTAL_GC_FRONT_END_MIN_BYTES_ALLOCATED": "123456789") do
          floor_inside = Crystal::GCTuning.with_front_end_floor { LibGC.get_min_bytes_allocd }
          floor_inside.should eq(123_456_789)
        end
        LibGC.get_min_bytes_allocd.should eq(previous_floor)
      end

      it "sets the floor, then gives the previous one back when the block raises" do
        previous_floor = LibGC.get_min_bytes_allocd
        floor_inside = 0_u64
        with_env("CRYSTAL_GC_FRONT_END_MIN_BYTES_ALLOCATED": "123456789") do
          expect_raises(Exception, "inference failed") do
            Crystal::GCTuning.with_front_end_floor do
              floor_inside = LibGC.get_min_bytes_allocd.to_u64
              raise "inference failed"
            end
          end
        end
        floor_inside.should eq(123_456_789)
        LibGC.get_min_bytes_allocd.should eq(previous_floor)
      end

      it "leaves the floor alone when the variable is 0" do
        previous_floor = LibGC.get_min_bytes_allocd
        with_env("CRYSTAL_GC_FRONT_END_MIN_BYTES_ALLOCATED": "0") do
          floor_inside = Crystal::GCTuning.with_front_end_floor { LibGC.get_min_bytes_allocd }
          floor_inside.should eq(previous_floor)
        end
      end

      it "leaves the floor alone while a memory budget is applied" do
        previous_floor = LibGC.get_min_bytes_allocd
        previous_tight_heap_bytes = Crystal::GCTuning.tight_heap_bytes
        Crystal::GCTuning.tight_heap_bytes = 1_000_000_000_u64
        begin
          with_env("CRYSTAL_GC_FRONT_END_MIN_BYTES_ALLOCATED": "123456789") do
            floor_inside = Crystal::GCTuning.with_front_end_floor { LibGC.get_min_bytes_allocd }
            floor_inside.should eq(previous_floor)
          end
        ensure
          Crystal::GCTuning.tight_heap_bytes = previous_tight_heap_bytes
        end
      end

      it "returns the block's value" do
        Crystal::GCTuning.with_front_end_floor { 42 }.should eq(42)
      end
    end
  {% end %}
end
