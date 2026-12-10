require "spec"

private def lanes_of(vector : Int32x4) : Array(Int32)
  Array.new(4) { |lane| vector[lane] }
end

# *count* integers starting on a 16-byte boundary. The heap only promises 8-byte
# alignment on 32-bit targets such as wasm32, so this rounds the address up.
private def aligned_integers(count : Int32) : Slice(Int32)
  pointer = Pointer(Int32).malloc(count + 4)
  Slice.new(Pointer(Int32).new((pointer.address + 15) & ~15_u64), count)
end

private def float_bits_of(vector : Float32x4) : Array(UInt32)
  Array.new(4) { |lane| vector[lane].unsafe_as(UInt32) }
end

private def runtime_value(value : Int32) : Int32
  # Keeps LLVM from folding the operation under test into a constant.
  Box(Int32).new(value).object
end

describe Int32x4 do
  describe ".new and #[]" do
    it "keep the lane order" do
      lanes_of(Int32x4.new(1, 2, 3, 4)).should eq([1, 2, 3, 4])
    end

    it "keep the extreme values" do
      lanes_of(Int32x4.new(Int32::MIN, Int32::MAX, -1, 0)).should eq([Int32::MIN, Int32::MAX, -1, 0])
    end

    it "accept index 3 and refuse 4 and -1" do
      vector = Int32x4.splat(7)
      vector[3].should eq(7)
      expect_raises(IndexError) { vector[4] }
      expect_raises(IndexError) { vector[-1] }
    end
  end

  it ".splat and .zero fill every lane" do
    lanes_of(Int32x4.splat(runtime_value(Int32::MIN))).should eq([Int32::MIN] * 4)
    lanes_of(Int32x4.zero).should eq([0] * 4)
  end

  describe "wrapping arithmetic" do
    it "adds, wrapping at the extremes" do
      lanes_of(Int32x4.new(Int32::MAX, -1, 5, Int32::MIN) &+ Int32x4.new(1, 1, -7, -1)).should eq([Int32::MIN, 0, -2, Int32::MAX])
    end

    it "subtracts, wrapping at the extremes" do
      lanes_of(Int32x4.new(Int32::MIN, 0, 5, Int32::MAX) &- Int32x4.new(1, 1, 7, -1)).should eq([Int32::MAX, -1, -2, Int32::MIN])
    end

    it "multiplies, keeping the low 32 bits" do
      lanes_of(Int32x4.new(65536, -3, Int32::MIN, 12) &* Int32x4.new(65536, 7, -1, -12)).should eq([0, -21, Int32::MIN, -144])
    end
  end

  describe "bitwise operations" do
    a = Int32x4.new(0b1100, -1, Int32::MIN, 0)
    b = Int32x4.new(0b1010, 0x0f0f0f0f, -1, 0)

    it "&" do
      lanes_of(a & b).should eq([0b1000, 0x0f0f0f0f, Int32::MIN, 0])
    end

    it "|" do
      lanes_of(a | b).should eq([0b1110, -1, -1, 0])
    end

    it "^" do
      lanes_of(a ^ b).should eq([0b0110, ~0x0f0f0f0f, Int32::MAX, 0])
    end

    it "~" do
      lanes_of(~a).should eq([~0b1100, 0, Int32::MAX, -1])
    end
  end

  describe "#min and #max" do
    it "compare as signed integers" do
      a = Int32x4.new(Int32::MIN, -1, 0, Int32::MAX)
      b = Int32x4.new(0, 1, -1, Int32::MIN)
      lanes_of(a.min(b)).should eq([Int32::MIN, -1, -1, Int32::MIN])
      lanes_of(a.max(b)).should eq([0, 1, 0, Int32::MAX])
    end
  end

  describe "comparisons" do
    a = Int32x4.new(Int32::MIN, -1, 0, Int32::MAX)
    b = Int32x4.new(Int32::MAX, -1, -1, Int32::MAX)

    it "lanes_equal" do
      lanes_of(a.lanes_equal(b)).should eq([0, -1, 0, -1])
    end

    it "lanes_not_equal" do
      lanes_of(a.lanes_not_equal(b)).should eq([-1, 0, -1, 0])
    end

    it "lanes_less_than (signed)" do
      lanes_of(a.lanes_less_than(b)).should eq([-1, 0, 0, 0])
    end

    it "lanes_less_or_equal (signed)" do
      lanes_of(a.lanes_less_or_equal(b)).should eq([-1, -1, 0, -1])
    end

    it "lanes_greater_than (signed)" do
      lanes_of(a.lanes_greater_than(b)).should eq([0, 0, -1, 0])
    end

    it "lanes_greater_or_equal (signed)" do
      lanes_of(a.lanes_greater_or_equal(b)).should eq([0, -1, -1, -1])
    end
  end

  describe "#select_lanes" do
    it "takes if_true where the lane is nonzero, any bits set" do
      mask = Int32x4.new(-1, 0, 1, Int32::MIN)
      lanes_of(mask.select_lanes(Int32x4.splat(10), Int32x4.splat(20))).should eq([10, 20, 10, 10])
      selected = mask.select_lanes(Float32x4.splat(Float32::NAN), Float32x4.splat(-0.0_f32))
      selected[0].nan?.should be_true
      selected[1].unsafe_as(UInt32).should eq(0x80000000_u32)
    end
  end

  describe "#bit_select" do
    it "takes each bit from if_true where the mask bit is set" do
      mask = Int32x4.new(-1, 0, 0x0000ffff, Int32::MIN)
      lanes_of(mask.bit_select(Int32x4.splat(0x12345678), Int32x4.splat(-0x12345679)))
        .should eq([0x12345678, -0x12345679, (0x12345678 & 0xffff) | (-0x12345679 & ~0xffff), (0x12345678 & Int32::MIN) | (-0x12345679 & Int32::MAX)])
    end

    it "matches #select_lanes for comparison masks and keeps float bits" do
      values = Float32x4.new(Float32::NAN, -0.0_f32, Float32::INFINITY, Float32::MIN_SUBNORMAL)
      others = Float32x4.splat(1.0_f32)
      mask = Int32x4.new(-1, -1, 0, -1)
      float_bits_of(mask.bit_select(values, others)).should eq(float_bits_of(mask.select_lanes(values, others)))
    end
  end

  describe "mask reductions" do
    it "any_true? is false only when every lane is zero" do
      Int32x4.zero.any_true?.should be_false
      Int32x4.new(0, 0, 0, 1).any_true?.should be_true
      Int32x4.new(Int32::MIN, 0, 0, 0).any_true?.should be_true
    end

    it "all_true? is true only when every lane is nonzero" do
      Int32x4.splat(-1).all_true?.should be_true
      Int32x4.new(1, 2, Int32::MIN, -1).all_true?.should be_true
      Int32x4.new(-1, -1, -1, 0).all_true?.should be_false
    end

    it "move_mask packs the sign bits, lane 0 lowest" do
      Int32x4.new(-1, 0, 0, 0).move_mask.should eq(0b0001)
      Int32x4.new(0, 0, 0, Int32::MIN).move_mask.should eq(0b1000)
      Int32x4.new(-1, Int32::MAX, Int32::MIN, -5).move_mask.should eq(0b1101)
      Int32x4.zero.move_mask.should eq(0)
    end
  end

  describe "#shuffle_lanes and #swizzle" do
    a = Int32x4.new(0, 1, 2, 3)
    b = Int32x4.new(4, 5, 6, 7)

    it "pick lanes in the order given" do
      lanes_of(a.shuffle_lanes(b, 4, 0, 7, 3)).should eq([4, 0, 7, 3])
      lanes_of(a.swizzle(0, 0, 3, 2)).should eq([0, 0, 3, 2])
    end

    it "interleave the halves" do
      lanes_of(a.interleave_low(b)).should eq([0, 4, 1, 5])
      lanes_of(a.interleave_high(b)).should eq([2, 6, 3, 7])
    end
  end

  describe "conversions" do
    it "to_f32 rounds to the nearest float" do
      converted = Int32x4.new(16777217, -1, Int32::MIN, Int32::MAX).to_f32
      Array.new(4) { |lane| converted[lane] }.should eq([16777216.0_f32, -1.0_f32, -2147483648.0_f32, 2147483648.0_f32])
    end

    it "to_f32_bits keeps the bits" do
      float_bits_of(Int32x4.new(0x7fc00000, Int32::MIN, 1, 0).to_f32_bits).should eq([0x7fc00000_u32, 0x80000000_u32, 1_u32, 0_u32])
    end
  end

  describe "loads and stores" do
    it "load and store a slice exactly at its end and refuse one past it" do
      data = Slice(Int32).new(6) { |index| index }
      lanes_of(Int32x4.load(data, 2)).should eq([2, 3, 4, 5])
      expect_raises(IndexError) { Int32x4.load(data, 3) }
      Int32x4.splat(9).store(data, 2)
      data.to_a.should eq([0, 1, 9, 9, 9, 9])
      expect_raises(IndexError) { Int32x4.zero.store(data, 3) }
      expect_raises(IndexError) { Int32x4.zero.store(data, -1) }
    end

    it "load and store through unaligned and aligned pointers" do
      data = Slice(Int32).new(5) { |index| index * 10 }
      lanes_of(Int32x4.load(data.to_unsafe + 1)).should eq([10, 20, 30, 40])

      pointer = aligned_integers(4).to_unsafe
      Int32x4.new(Int32::MIN, -1, 0, Int32::MAX).store_aligned(pointer)
      lanes_of(Int32x4.load_aligned(pointer)).should eq([Int32::MIN, -1, 0, Int32::MAX])
    end

    it "check aligned slice lanes for bounds and alignment" do
      data = aligned_integers(8)
      Int32x4.splat(3).store_aligned(data, 4)
      lanes_of(Int32x4.load_aligned(data, 4)).should eq([3, 3, 3, 3])
      expect_raises(IndexError) { Int32x4.load_aligned(data, 8) }
      expect_raises(ArgumentError) { Int32x4.load_aligned(data, 3) }
    end
  end

  it "#== compares every lane, and equal vectors hash alike" do
    (Int32x4.new(1, 2, 3, 4) == Int32x4.new(1, 2, 3, 4)).should be_true
    (Int32x4.new(1, 2, 3, 4) == Int32x4.new(1, 2, 3, 5)).should be_false
    Int32x4.new(1, 2, 3, 4).hash.should eq(Int32x4.new(1, 2, 3, 4).hash)
  end

  it "#to_s lists the lanes in order" do
    Int32x4.new(Int32::MIN, -1, 0, Int32::MAX).to_s.should eq("Int32x4(-2147483648, -1, 0, 2147483647)")
  end

  it "is 16 bytes, aligned to 16" do
    sizeof(Int32x4).should eq(16)
    alignof(Int32x4).should eq(16)
  end
end
