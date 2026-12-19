require "./spec_helper"
require "../support/env"
require "../support/gc_tuning_state"

private DEFAULT_FLOOR = Crystal::GCTuning::FRONT_END_MIN_BYTES_ALLOCATED

# The message `front_end_min_bytes_allocated` refuses *value* with.
private def refusal_of(value : String) : String
  "Invalid CRYSTAL_GC_FRONT_END_MIN_BYTES_ALLOCATED: #{value.inspect} (a whole number of bytes from 0 to #{LibC::SizeT::MAX})"
end

# The message `collector_off_ceiling_bytes` refuses *value* with.
private def ceiling_refusal_of(value : String) : String
  "Invalid --collector-off-below: #{value.inspect} (a whole number of bytes from 1 to #{LibC::SizeT::MAX})"
end

private ONE_MEBIBYTE = 1_048_576

{% unless flag?(:gc_none) %}
  lib LibGCSpecHeap
    # Grows the collector's heap by *bytes*, as an allocation that needs room does.
    fun expand_hp = GC_expand_hp(bytes : LibC::SizeT) : LibC::Int
  end
{% end %}

# Allocates *bytes* in one-mebibyte blocks that nothing keeps, so only a
# collection can give their memory back.
@[NoInline]
private def allocate_garbage(bytes : UInt64) : Nil
  (bytes // ONE_MEBIBYTE).times { GC.malloc_atomic(ONE_MEBIBYTE) }
end

{% unless flag?(:gc_none) %}
  # Allocates one-mebibyte blocks that nothing keeps, with the collector set
  # to collect as often as it can, until it collects, and says whether it
  # did. The collector fills free and unmapped heap space before it collects,
  # and a long spec process can hold a gigabyte of that, so the garbage is
  # bounded by the whole heap plus 64 MiB rather than by a fixed size.
  @[NoInline]
  private def collects_on_garbage? : Bool
    LibGC.set_free_space_divisor(LibGC::Word.new(1000))
    LibGC.set_min_bytes_allocd(LibC::SizeT.new(1))
    collections_before = Crystal::GCTuning.collection_number
    (Crystal::GCTuning.full_heap_bytes // ONE_MEBIBYTE + 64).times do
      GC.malloc_atomic(ONE_MEBIBYTE)
      return true if Crystal::GCTuning.collection_number > collections_before
    end
    false
  end
{% end %}

describe Crystal::GCTuning do
  describe ".free_space_divisor" do
    it "uses the target's default when the variable is unset, empty or 0" do
      Crystal::GCTuning.free_space_divisor(nil).should eq(Crystal::GCTuning::FREE_SPACE_DIVISOR)
      Crystal::GCTuning.free_space_divisor("").should eq(Crystal::GCTuning::FREE_SPACE_DIVISOR)
      Crystal::GCTuning.free_space_divisor("0").should eq(Crystal::GCTuning::FREE_SPACE_DIVISOR)
    end

    it "takes 1 as the smallest divisor and 3 for the collector's own default" do
      Crystal::GCTuning.free_space_divisor("1").should eq(1_u64)
      Crystal::GCTuning.free_space_divisor("3").should eq(3_u64)
    end

    it "takes the collector's largest word (LibC::SizeT::MAX) and uses the default one past it" do
      largest = LibC::SizeT::MAX.to_s
      one_more = (LibC::SizeT::MAX.to_u128 + 1).to_s
      Crystal::GCTuning.free_space_divisor(largest).should eq(LibC::SizeT::MAX.to_u64)
      Crystal::GCTuning.free_space_divisor(one_more).should eq(Crystal::GCTuning::FREE_SPACE_DIVISOR)
    end

    it "uses the target's default for a value that is not a whole number" do
      Crystal::GCTuning.free_space_divisor("-1").should eq(Crystal::GCTuning::FREE_SPACE_DIVISOR)
      Crystal::GCTuning.free_space_divisor("1.5").should eq(Crystal::GCTuning::FREE_SPACE_DIVISOR)
    end

    it "defaults to 1 on wasm32 and to 10 elsewhere" do
      {% if flag?(:wasm32) %}
        Crystal::GCTuning::FREE_SPACE_DIVISOR.should eq(1_u64)
      {% else %}
        Crystal::GCTuning::FREE_SPACE_DIVISOR.should eq(10_u64)
      {% end %}
    end
  end

  describe ".collector_off_ceiling_bytes" do
    it "takes 1 as the smallest ceiling and refuses 0" do
      Crystal::GCTuning.collector_off_ceiling_bytes("1", nil).should eq(1_u64)
      expect_raises(Crystal::Error, ceiling_refusal_of("0")) do
        Crystal::GCTuning.collector_off_ceiling_bytes("0", nil)
      end
    end

    it "takes the largest size the collector holds (LibC::SizeT::MAX) and refuses one more" do
      largest = LibC::SizeT::MAX.to_s
      one_more = (LibC::SizeT::MAX.to_u128 + 1).to_s
      Crystal::GCTuning.collector_off_ceiling_bytes(largest, nil).should eq(LibC::SizeT::MAX)
      expect_raises(Crystal::Error, ceiling_refusal_of(one_more)) do
        Crystal::GCTuning.collector_off_ceiling_bytes(one_more, nil)
      end
    end

    it "refuses -1, a size with a unit (1G) and a fraction (1.5)" do
      %w[-1 1G 1.5].each do |value|
        expect_raises(Crystal::Error, ceiling_refusal_of(value)) do
          Crystal::GCTuning.collector_off_ceiling_bytes(value, nil)
        end
      end
    end

    it "takes a ceiling one byte below the memory limit and refuses one at the limit" do
      limit = 536_870_912_u64
      Crystal::GCTuning.collector_off_ceiling_bytes((limit - 1).to_s, limit).should eq(limit - 1)
      expect_raises(Crystal::Error, "Invalid --collector-off-below: 536870912 must be below --memory-limit 536870912, or the check runs out of memory before it collects") do
        Crystal::GCTuning.collector_off_ceiling_bytes(limit.to_s, limit)
      end
    end

    it "states a default ceiling of 1 GiB, below the 4 GiB a wasm32 module can address" do
      Crystal::GCTuning::COLLECTOR_OFF_CEILING_BYTES.should eq(1_073_741_824_u64)
      Crystal::GCTuning::COLLECTOR_OFF_CEILING_BYTES.should be < 4_294_967_296_u64
    end
  end

  {% unless flag?(:gc_none) %}
    describe ".turn_off_collector_until" do
      around_each do |example|
        with_gc_tuning_state_restored { example.run }
      end

      it "keeps the collector off one byte below the ceiling and turns it back on at the ceiling" do
        ceiling = Crystal::GCTuning.full_heap_bytes + 64_u64 * ONE_MEBIBYTE
        Crystal::GCTuning.collector_off?.should be_false
        Crystal::GCTuning.turn_off_collector_until(ceiling)
        Crystal::GCTuning.collector_off?.should be_true
        LibGC.is_disabled.should_not eq(0)

        Crystal::GCTuning.heap_resized(ceiling - 1)
        Crystal::GCTuning.collector_off?.should be_true
        LibGC.is_disabled.should_not eq(0)

        Crystal::GCTuning.heap_resized(ceiling)
        Crystal::GCTuning.collector_off?.should be_false
        LibGC.is_disabled.should eq(0)
      end

      it "keeps the first ceiling when asked again while the collector is off" do
        first_ceiling = Crystal::GCTuning.full_heap_bytes + 64_u64 * ONE_MEBIBYTE
        Crystal::GCTuning.turn_off_collector_until(first_ceiling)
        Crystal::GCTuning.turn_off_collector_until(first_ceiling + 64_u64 * ONE_MEBIBYTE)
        Crystal::GCTuning.heap_resized(first_ceiling)
        Crystal::GCTuning.collector_off?.should be_false
        LibGC.is_disabled.should eq(0)
      end

      it "does nothing when asked to turn a collector back on that is already on" do
        Crystal::GCTuning.turn_off_collector_until(Crystal::GCTuning.full_heap_bytes + ONE_MEBIBYTE)
        Crystal::GCTuning.heap_resized(Crystal::GCTuning.full_heap_bytes + ONE_MEBIBYTE)
        Crystal::GCTuning.turn_collector_back_on
        Crystal::GCTuning.collector_off?.should be_false
        LibGC.is_disabled.should eq(0)
      end

      it "leaves the collector on when the heap has already reached the ceiling" do
        Crystal::GCTuning.turn_off_collector_until(Crystal::GCTuning.full_heap_bytes)
        Crystal::GCTuning.collector_off?.should be_false
        LibGC.is_disabled.should eq(0)
      end

      it "measures the heap as the collector's resize callback does, unmapped bytes included" do
        stats = GC.stats
        Crystal::GCTuning.full_heap_bytes.should eq(stats.heap_size + stats.unmapped_bytes)
      end

      it "collects on garbage with the collector on (the control)" do
        collects_on_garbage?.should be_true
      end

      it "makes no collection while the heap stays below the ceiling" do
        LibGC.set_free_space_divisor(LibGC::Word.new(1000))
        LibGC.set_min_bytes_allocd(LibC::SizeT.new(1))
        Crystal::GCTuning.turn_off_collector_until(Crystal::GCTuning.full_heap_bytes + 128_u64 * ONE_MEBIBYTE)
        collections_before = Crystal::GCTuning.collection_number
        allocate_garbage(48_u64 * ONE_MEBIBYTE)
        Crystal::GCTuning.collection_number.should eq(collections_before)
        Crystal::GCTuning.collector_off?.should be_true
      end

      it "turns collecting back on and allocates when an allocation fails while the collector is off" do
        Crystal::GCTuning.turn_off_collector_until(Crystal::GCTuning.full_heap_bytes + 64_u64 * ONE_MEBIBYTE)
        memory = Crystal::GCTuning.out_of_memory(LibC::SizeT.new(1024))
        memory.null?.should be_false
        LibGC.base(memory).should eq(memory)
        Crystal::GCTuning.collector_off?.should be_false
        LibGC.is_disabled.should eq(0)
      end

      it "hands an allocation failure on to the previous handler while the collector is on" do
        Crystal::GCTuning.turn_off_collector_until(Crystal::GCTuning.full_heap_bytes + 64_u64 * ONE_MEBIBYTE)
        Crystal::GCTuning.turn_collector_back_on
        # The collector's own handler, which the spec process keeps, returns null.
        Crystal::GCTuning.out_of_memory(LibC::SizeT.new(1024)).null?.should be_true
        Crystal::GCTuning.collector_off?.should be_false
      end

      it "collects again once the heap grows to the ceiling, whatever free space the heap had" do
        Crystal::GCTuning.turn_off_collector_until(Crystal::GCTuning.full_heap_bytes + ONE_MEBIBYTE)
        Crystal::GCTuning.collector_off?.should be_true

        # The same callback as a growth for an allocation; this growth does not depend on the heap's free space.
        LibGCSpecHeap.expand_hp(LibC::SizeT.new(8 * ONE_MEBIBYTE)).should_not eq(0)
        Crystal::GCTuning.collector_off?.should be_false
        LibGC.is_disabled.should eq(0)
        collects_on_garbage?.should be_true
      end
    end
  {% end %}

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
    describe ".with_front_end_floor" do
      around_each do |example|
        with_gc_tuning_state_restored { example.run }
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
