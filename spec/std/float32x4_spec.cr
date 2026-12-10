require "spec"

private NAN      = Float32::NAN
private INF      = Float32::INFINITY
private NEG_ZERO = -0.0_f32
private DENORMAL = Float32::MIN_SUBNORMAL

# The lane bits, so `-0.0` and `0.0` and every NaN payload are told apart.
private def bits_of(vector : Float32x4) : Array(UInt32)
  Array.new(4) { |lane| vector[lane].unsafe_as(UInt32) }
end

private def bits_of(values : Array(Float32)) : Array(UInt32)
  values.map(&.unsafe_as(UInt32))
end

# *count* floats starting on a 16-byte boundary. The heap only promises 8-byte
# alignment on 32-bit targets such as wasm32, so this rounds the address up.
private def aligned_floats(count : Int32) : Slice(Float32)
  pointer = Pointer(Float32).malloc(count + 4)
  Slice.new(Pointer(Float32).new((pointer.address + 15) & ~15_u64), count)
end

private def lanes_of(vector : Float32x4) : Array(Float32)
  Array.new(4) { |lane| vector[lane] }
end

private def lanes_of(mask : Int32x4) : Array(Int32)
  Array.new(4) { |lane| mask[lane] }
end

private def runtime_value(value : Float32) : Float32
  # Keeps LLVM from folding the operation under test into a constant.
  Box(Float32).new(value).object
end

describe Float32x4 do
  describe ".new" do
    it "keeps the lane order" do
      lanes_of(Float32x4.new(1.0_f32, 2.0_f32, 3.0_f32, 4.0_f32)).should eq([1.0_f32, 2.0_f32, 3.0_f32, 4.0_f32])
    end

    it "keeps NaN, infinities, negative zero and denormals bit for bit" do
      vector = Float32x4.new(NAN, -INF, NEG_ZERO, DENORMAL)
      bits_of(vector).should eq(bits_of([NAN, -INF, NEG_ZERO, DENORMAL]))
    end
  end

  describe ".splat" do
    it "puts the value in every lane" do
      bits_of(Float32x4.splat(runtime_value(NEG_ZERO))).should eq(bits_of([NEG_ZERO, NEG_ZERO, NEG_ZERO, NEG_ZERO]))
      lanes_of(Float32x4.splat(runtime_value(DENORMAL))).should eq([DENORMAL] * 4)
    end
  end

  it ".zero is positive zero in every lane" do
    bits_of(Float32x4.zero).should eq([0_u32] * 4)
  end

  describe "#[]" do
    it "returns each lane" do
      vector = Float32x4.new(10.0_f32, 11.0_f32, 12.0_f32, 13.0_f32)
      vector[0].should eq(10.0_f32)
      vector[3].should eq(13.0_f32)
    end

    it "accepts index 3 and refuses 4 and -1" do
      vector = Float32x4.splat(1.0_f32)
      vector[3].should eq(1.0_f32)
      expect_raises(IndexError) { vector[4] }
      expect_raises(IndexError) { vector[-1] }
    end
  end

  describe "arithmetic" do
    a = Float32x4.new(1.5_f32, -2.0_f32, INF, DENORMAL)
    b = Float32x4.new(0.5_f32, 4.0_f32, 1.0_f32, DENORMAL)

    it "adds lane by lane" do
      lanes_of(a + b).should eq([2.0_f32, 2.0_f32, INF, DENORMAL + DENORMAL])
    end

    it "subtracts lane by lane, giving NaN for infinity minus infinity" do
      result = Float32x4.new(INF, 1.0_f32, 0.0_f32, DENORMAL) - Float32x4.new(INF, 1.0_f32, 0.0_f32, DENORMAL)
      result[0].nan?.should be_true
      bits_of(result)[1..].should eq(bits_of([0.0_f32, 0.0_f32, 0.0_f32]))
    end

    it "multiplies lane by lane" do
      lanes_of(a * b).should eq([0.75_f32, -8.0_f32, INF, 0.0_f32])
    end

    it "divides lane by lane, with signed infinities and NaN for zero divisors" do
      result = Float32x4.new(1.0_f32, -1.0_f32, 0.0_f32, 6.0_f32) / Float32x4.new(0.0_f32, 0.0_f32, 0.0_f32, 3.0_f32)
      result[0].should eq(INF)
      result[1].should eq(-INF)
      result[2].nan?.should be_true
      result[3].should eq(2.0_f32)
    end

    it "negates every lane, zeros and NaN included" do
      result = -Float32x4.new(0.0_f32, NEG_ZERO, INF, NAN)
      bits_of(result)[0..2].should eq(bits_of([NEG_ZERO, 0.0_f32, -INF]))
      result[3].nan?.should be_true
      result[3].sign_bit.should eq(-1)
    end

    it "matches the scalar result in every lane" do
      values = [1.1_f32, -3.7_f32, 1e30_f32, DENORMAL]
      x = Float32x4.new(values[0], values[1], values[2], values[3])
      y = Float32x4.splat(runtime_value(0.3_f32))
      bits_of(x * y + x / y).should eq(bits_of(values.map { |value| value * 0.3_f32 + value / 0.3_f32 }))
    end
  end

  describe "#abs" do
    it "clears the sign bit of every lane" do
      result = Float32x4.new(NEG_ZERO, -INF, -DENORMAL, -NAN).abs
      bits_of(result)[0..2].should eq(bits_of([0.0_f32, INF, DENORMAL]))
      result[3].nan?.should be_true
      result[3].sign_bit.should eq(1)
    end
  end

  describe "#sqrt" do
    it "takes the square root of every lane" do
      result = Float32x4.new(4.0_f32, NEG_ZERO, INF, -1.0_f32).sqrt
      bits_of(result)[0..2].should eq(bits_of([2.0_f32, NEG_ZERO, INF]))
      result[3].nan?.should be_true
    end

    it "keeps a denormal's root correctly rounded" do
      Float32x4.splat(runtime_value(DENORMAL)).sqrt[0].should eq(Math.sqrt(DENORMAL))
    end
  end

  describe "#min and #max" do
    it "order negative zero below positive zero" do
      a = Float32x4.new(0.0_f32, NEG_ZERO, 0.0_f32, NEG_ZERO)
      b = Float32x4.new(NEG_ZERO, 0.0_f32, 0.0_f32, NEG_ZERO)
      bits_of(a.min(b)).should eq(bits_of([NEG_ZERO, NEG_ZERO, 0.0_f32, NEG_ZERO]))
      bits_of(a.max(b)).should eq(bits_of([0.0_f32, 0.0_f32, 0.0_f32, NEG_ZERO]))
    end

    it "give NaN when either lane is NaN" do
      a = Float32x4.new(NAN, 1.0_f32, NAN, 2.0_f32)
      b = Float32x4.new(1.0_f32, NAN, NAN, 3.0_f32)
      minimum = a.min(b)
      maximum = a.max(b)
      [minimum[0], minimum[1], minimum[2], maximum[0], maximum[1], maximum[2]].all?(&.nan?).should be_true
      minimum[3].should eq(2.0_f32)
      maximum[3].should eq(3.0_f32)
    end

    it "handle infinities and denormals" do
      a = Float32x4.new(-INF, INF, DENORMAL, -DENORMAL)
      b = Float32x4.new(0.0_f32, 0.0_f32, 0.0_f32, 0.0_f32)
      lanes_of(a.min(b)).should eq([-INF, 0.0_f32, 0.0_f32, -DENORMAL])
      lanes_of(a.max(b)).should eq([0.0_f32, INF, DENORMAL, 0.0_f32])
    end
  end

  describe "#fused_multiply_add" do
    it "rounds once" do
      # 1 + 2^-23 squared is 1 + 2^-22 + 2^-46; the separate product rounds the
      # last term away, the fused one keeps it in the difference.
      x = 1.0_f32 + Float32::EPSILON
      product = x * x
      a = Float32x4.splat(runtime_value(x))
      c = Float32x4.splat(runtime_value(-product))
      a.fused_multiply_add(a, c)[0].should eq(2.0_f32 ** -46)
      (a * a + c)[0].should eq(0.0_f32)
    end

    it "propagates NaN and infinities" do
      result = Float32x4.new(INF, 0.0_f32, NAN, 2.0_f32).fused_multiply_add(
        Float32x4.new(0.0_f32, INF, 1.0_f32, 3.0_f32), Float32x4.new(1.0_f32, 1.0_f32, 1.0_f32, NEG_ZERO))
      result[0].nan?.should be_true
      result[1].nan?.should be_true
      result[2].nan?.should be_true
      result[3].should eq(6.0_f32)
    end

    it "keeps the sign of an exact zero sum" do
      result = Float32x4.splat(runtime_value(NEG_ZERO)).fused_multiply_add(Float32x4.splat(1.0_f32), Float32x4.splat(NEG_ZERO))
      bits_of(result).should eq(bits_of([NEG_ZERO, NEG_ZERO, NEG_ZERO, NEG_ZERO]))
    end
  end

  describe "comparisons" do
    a = Float32x4.new(1.0_f32, NAN, NEG_ZERO, INF)
    b = Float32x4.new(2.0_f32, NAN, 0.0_f32, INF)

    it "lanes_equal is false for NaN and true for -0.0 against 0.0" do
      lanes_of(a.lanes_equal(b)).should eq([0, 0, -1, -1])
    end

    it "lanes_not_equal is true for NaN" do
      lanes_of(a.lanes_not_equal(b)).should eq([-1, -1, 0, 0])
    end

    it "lanes_less_than" do
      lanes_of(a.lanes_less_than(b)).should eq([-1, 0, 0, 0])
    end

    it "lanes_less_or_equal" do
      lanes_of(a.lanes_less_or_equal(b)).should eq([-1, 0, -1, -1])
    end

    it "lanes_greater_than" do
      lanes_of(b.lanes_greater_than(a)).should eq([-1, 0, 0, 0])
    end

    it "lanes_greater_or_equal" do
      lanes_of(b.lanes_greater_or_equal(a)).should eq([-1, 0, -1, -1])
    end

    it "orders denormals above zero" do
      lanes_of(Float32x4.splat(DENORMAL).lanes_greater_than(Float32x4.zero)).should eq([-1] * 4)
    end
  end

  describe "#==" do
    it "compares as Float32 does" do
      (Float32x4.new(1.0_f32, 2.0_f32, 0.0_f32, INF) == Float32x4.new(1.0_f32, 2.0_f32, NEG_ZERO, INF)).should be_true
      (Float32x4.splat(NAN) == Float32x4.splat(NAN)).should be_false
      (Float32x4.new(1.0_f32, 2.0_f32, 3.0_f32, 4.0_f32) == Float32x4.new(1.0_f32, 2.0_f32, 3.0_f32, 5.0_f32)).should be_false
    end

    it "hashes equal vectors alike" do
      Float32x4.new(1.0_f32, 2.0_f32, 3.0_f32, 4.0_f32).hash.should eq(Float32x4.new(1.0_f32, 2.0_f32, 3.0_f32, 4.0_f32).hash)
    end
  end

  describe "#shuffle and #swizzle" do
    a = Float32x4.new(0.0_f32, 1.0_f32, 2.0_f32, 3.0_f32)
    b = Float32x4.new(4.0_f32, 5.0_f32, 6.0_f32, 7.0_f32)

    it "pick lanes from both vectors in the order given" do
      lanes_of(a.shuffle(b, 0, 4, 1, 5)).should eq([0.0_f32, 4.0_f32, 1.0_f32, 5.0_f32])
      lanes_of(a.shuffle(b, 7, 6, 3, 0)).should eq([7.0_f32, 6.0_f32, 3.0_f32, 0.0_f32])
    end

    it "pick lanes of one vector, repeating them" do
      lanes_of(a.swizzle(3, 3, 0, 1)).should eq([3.0_f32, 3.0_f32, 0.0_f32, 1.0_f32])
    end

    it "move NaN and negative zero bits unchanged" do
      special = Float32x4.new(NAN, NEG_ZERO, -INF, DENORMAL)
      bits_of(special.swizzle(3, 2, 1, 0)).should eq(bits_of([DENORMAL, -INF, NEG_ZERO, NAN]))
    end

    it "interleave the low and high halves" do
      lanes_of(a.interleave_low(b)).should eq([0.0_f32, 4.0_f32, 1.0_f32, 5.0_f32])
      lanes_of(a.interleave_high(b)).should eq([2.0_f32, 6.0_f32, 3.0_f32, 7.0_f32])
    end
  end

  describe ".transpose" do
    it "turns rows into columns" do
      columns = Float32x4.transpose(
        Float32x4.new(1.0_f32, 2.0_f32, 3.0_f32, 4.0_f32),
        Float32x4.new(5.0_f32, 6.0_f32, 7.0_f32, 8.0_f32),
        Float32x4.new(9.0_f32, 10.0_f32, 11.0_f32, 12.0_f32),
        Float32x4.new(13.0_f32, 14.0_f32, 15.0_f32, 16.0_f32))
      columns.map { |column| lanes_of(column) }.should eq({
        [1.0_f32, 5.0_f32, 9.0_f32, 13.0_f32],
        [2.0_f32, 6.0_f32, 10.0_f32, 14.0_f32],
        [3.0_f32, 7.0_f32, 11.0_f32, 15.0_f32],
        [4.0_f32, 8.0_f32, 12.0_f32, 16.0_f32],
      })
    end

    it "is its own inverse, bit for bit" do
      rows = {Float32x4.new(NAN, NEG_ZERO, INF, DENORMAL), Float32x4.splat(1.0_f32),
              Float32x4.new(-INF, -DENORMAL, 0.0_f32, 2.0_f32), Float32x4.splat(NEG_ZERO)}
      columns = Float32x4.transpose(*rows)
      Float32x4.transpose(*columns).map { |row| bits_of(row) }.should eq(rows.map { |row| bits_of(row) })
    end
  end

  describe ".load_transposed and .store_transposed" do
    it "gather four rows into columns and scatter them back" do
      records = Slice(Float32).new(19) { |index| index.to_f32 }
      # Four records of four floats at unaligned offsets 3, 7, 11 and 15.
      pointers = {records.to_unsafe + 3, records.to_unsafe + 7, records.to_unsafe + 11, records.to_unsafe + 15}
      columns = Float32x4.load_transposed(*pointers)
      lanes_of(columns[0]).should eq([3.0_f32, 7.0_f32, 11.0_f32, 15.0_f32])
      lanes_of(columns[3]).should eq([6.0_f32, 10.0_f32, 14.0_f32, 18.0_f32])

      copy = Slice(Float32).new(19, 0.0_f32)
      Float32x4.store_transposed(columns, {copy.to_unsafe + 3, copy.to_unsafe + 7, copy.to_unsafe + 11, copy.to_unsafe + 15})
      copy[3..].should eq(records[3..])
      copy[0..2].should eq(Slice[0.0_f32, 0.0_f32, 0.0_f32])
    end
  end

  describe "loads and stores" do
    it "loads and stores through an unaligned pointer" do
      data = Slice(Float32).new(9) { |index| index.to_f32 }
      vector = Float32x4.load(data.to_unsafe + 1)
      lanes_of(vector).should eq([1.0_f32, 2.0_f32, 3.0_f32, 4.0_f32])
      vector.store(data.to_unsafe + 5)
      data.to_a.should eq([0.0_f32, 1.0_f32, 2.0_f32, 3.0_f32, 4.0_f32, 1.0_f32, 2.0_f32, 3.0_f32, 4.0_f32])
    end

    it "loads and stores through an aligned pointer" do
      pointer = aligned_floats(8).to_unsafe
      (pointer.address % 16).should eq(0)
      Float32x4.new(NAN, NEG_ZERO, INF, DENORMAL).store_aligned(pointer + 4)
      bits_of(Float32x4.load_aligned(pointer + 4)).should eq(bits_of([NAN, NEG_ZERO, INF, DENORMAL]))
    end

    it "loads from a slice exactly at its end and refuses one past it" do
      data = Slice(Float32).new(6) { |index| index.to_f32 }
      lanes_of(Float32x4.load(data, 2)).should eq([2.0_f32, 3.0_f32, 4.0_f32, 5.0_f32])
      expect_raises(IndexError) { Float32x4.load(data, 3) }
      expect_raises(IndexError) { Float32x4.load(data, -1) }
      expect_raises(IndexError) { Float32x4.load(Slice(Float32).new(3, 0.0_f32)) }
    end

    it "stores to a slice exactly at its end and refuses one past it" do
      data = Slice(Float32).new(6, 0.0_f32)
      Float32x4.splat(1.0_f32).store(data, 2)
      data.to_a.should eq([0.0_f32, 0.0_f32, 1.0_f32, 1.0_f32, 1.0_f32, 1.0_f32])
      expect_raises(IndexError) { Float32x4.splat(2.0_f32).store(data, 3) }
      data.to_a.should eq([0.0_f32, 0.0_f32, 1.0_f32, 1.0_f32, 1.0_f32, 1.0_f32])
    end

    it "loads and stores aligned slice lanes exactly at the end and refuses one past it" do
      data = aligned_floats(8)
      Float32x4.new(1.0_f32, 2.0_f32, 3.0_f32, 4.0_f32).store_aligned(data, 4)
      lanes_of(Float32x4.load_aligned(data, 4)).should eq([1.0_f32, 2.0_f32, 3.0_f32, 4.0_f32])
      expect_raises(IndexError) { Float32x4.load_aligned(data, 8) }
      expect_raises(IndexError) { Float32x4.zero.store_aligned(data, 8) }
    end

    it "refuses an aligned slice access that is not on a 16-byte boundary" do
      data = aligned_floats(8)
      expect_raises(ArgumentError) { Float32x4.load_aligned(data, 1) }
      expect_raises(ArgumentError) { Float32x4.zero.store_aligned(data, 2) }
    end
  end

  describe "#to_bits and .from_bits" do
    it "round-trip every bit pattern" do
      vector = Float32x4.new(NAN, NEG_ZERO, -INF, DENORMAL)
      lanes_of(vector.to_bits).should eq([0x7fc00000, Int32::MIN, 0xff800000_u32.to_i32!, 1])
      bits_of(Float32x4.from_bits(vector.to_bits)).should eq(bits_of(vector))
    end
  end

  describe "#to_s" do
    it "lists the lanes in order" do
      Float32x4.new(1.0_f32, NEG_ZERO, INF, NAN).to_s.should eq("Float32x4(1.0, -0.0, Infinity, NaN)")
      Float32x4.zero.inspect.should eq("Float32x4(0.0, 0.0, 0.0, 0.0)")
    end
  end

  it "is 16 bytes, aligned to 16" do
    sizeof(Float32x4).should eq(16)
    alignof(Float32x4).should eq(16)
  end

  it "can be stored in a nilable variable, an array and a struct" do
    vectors = [Float32x4.splat(1.0_f32), Float32x4.splat(2.0_f32)]
    maybe = vectors.first?
    maybe.should eq(Float32x4.splat(1.0_f32))
    {vectors[1], 3}.first.should eq(Float32x4.splat(2.0_f32))
  end
end
