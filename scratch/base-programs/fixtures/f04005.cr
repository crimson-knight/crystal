struct Float32x4
  @[Primitive(:simd)]
  def self.new(lane0 : Float32, lane1 : Float32, lane2 : Float32, lane3 : Float32) : Float32x4
  end

  @[Primitive(:simd)]
  def self.splat(value : Float32) : Float32x4
  end

  @[Primitive(:simd)]
  def self.load(pointer : Pointer(Float32)) : Float32x4
  end

  @[Primitive(:simd)]
  def self.load_aligned(pointer : Pointer(Float32)) : Float32x4
  end

  @[Primitive(:simd)]
  def self.from_bits(bits : Int32x4) : Float32x4
  end

  @[Primitive(:simd)]
  def store(pointer : Pointer(Float32)) : Nil
  end

  @[Primitive(:simd)]
  def store_aligned(pointer : Pointer(Float32)) : Nil
  end

  @[Primitive(:simd)]
  def unsafe_fetch(index : Int32) : Float32
  end

  @[Primitive(:simd)]
  def +(other : Float32x4) : Float32x4
  end

  @[Primitive(:simd)]
  def -(other : Float32x4) : Float32x4
  end

  @[Primitive(:simd)]
  def *(other : Float32x4) : Float32x4
  end

  @[Primitive(:simd)]
  def /(other : Float32x4) : Float32x4
  end

  @[Primitive(:simd)]
  def - : Float32x4
  end

  @[Primitive(:simd)]
  def abs : Float32x4
  end

  @[Primitive(:simd)]
  def sqrt : Float32x4
  end

  @[Primitive(:simd)]
  def min(other : Float32x4) : Float32x4
  end

  @[Primitive(:simd)]
  def max(other : Float32x4) : Float32x4
  end

  @[Primitive(:simd)]
  def fma(multiplier : Float32x4, addend : Float32x4) : Float32x4
  end

  @[Primitive(:simd)]
  def lanes_less_than(other : Float32x4) : Int32x4
  end

  @[Primitive(:simd)]
  def lanes_not_equal(other : Float32x4) : Int32x4
  end

  @[Primitive(:simd)]
  def shuffle_lanes(other : Float32x4, index0 : Int32, index1 : Int32, index2 : Int32, index3 : Int32) : Float32x4
  end

  @[Primitive(:simd)]
  def swizzle(index0 : Int32, index1 : Int32, index2 : Int32, index3 : Int32) : Float32x4
  end

  @[Primitive(:simd)]
  def to_bits : Int32x4
  end
end

struct Int32x4
  @[Primitive(:simd)]
  def self.new(lane0 : Int32, lane1 : Int32, lane2 : Int32, lane3 : Int32) : Int32x4
  end

  @[Primitive(:simd)]
  def unsafe_fetch(index : Int32) : Int32
  end

  @[Primitive(:simd)]
  def &+(other : Int32x4) : Int32x4
  end

  @[Primitive(:simd)]
  def &(other : Int32x4) : Int32x4
  end

  @[Primitive(:simd)]
  def ~ : Int32x4
  end

  @[Primitive(:simd)]
  def min(other : Int32x4) : Int32x4
  end

  @[Primitive(:simd)]
  def lanes_greater_than(other : Int32x4) : Int32x4
  end

  @[Primitive(:simd)]
  def select_lanes(if_true : Float32x4, if_false : Float32x4) : Float32x4
  end

  @[Primitive(:simd)]
  def to_f32 : Float32x4
  end

  @[Primitive(:simd)]
  def shuffle_lanes(other : Int32x4, index0 : Int32, index1 : Int32, index2 : Int32, index3 : Int32) : Int32x4
  end

  @[Primitive(:simd)]
  def swizzle(index0 : Int32, index1 : Int32, index2 : Int32, index3 : Int32) : Int32x4
  end
end
