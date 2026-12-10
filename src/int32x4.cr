# Four `Int32` lanes held as one value, the shape of a 128-bit SIMD register.
#
# The compiler lowers `Int32x4` to the LLVM vector `<4 x i32>`, so each
# operation below is one vector instruction: `i32x4` operations on wasm32 built
# with `--mattr=+simd128`, NEON on aarch64 and SSE on x86_64. On a target without
# vector registers LLVM splits the instruction into four scalar ones, which give
# the same results.
#
# Arithmetic wraps on overflow in every lane, so it is spelled `&+`, `&-` and
# `&*`, as for `Int32`.
#
# An `Int32x4` is also the mask that comparisons return: a lane with every bit
# set (`-1`) where the comparison holds, and `0` where it does not. `#select_lanes`
# and `#bit_select` choose lanes with such a mask.
#
# ```
# a = Float32x4.new(1, 5, 3, 7)
# b = Float32x4.splat(4)
# mask = a.lanes_less_than(b) # => Int32x4(-1, 0, -1, 0)
# mask.select_lanes(a, b)     # => Float32x4(1.0, 4.0, 3.0, 4.0)
# ```
struct Int32x4
  # The number of lanes.
  LANE_COUNT = 4

  # Returns a vector whose lanes are *lane0* to *lane3*, in that order.
  @[Primitive(:simd)]
  def self.new(lane0 : Int32, lane1 : Int32, lane2 : Int32, lane3 : Int32) : Int32x4
  end

  # Returns a vector with *value* in every lane.
  @[Primitive(:simd)]
  def self.splat(value : Int32) : Int32x4
  end

  # Returns a vector with `0` in every lane.
  @[AlwaysInline]
  def self.zero : Int32x4
    splat(0)
  end

  # Loads four consecutive integers from *pointer*, which only needs the
  # alignment of an `Int32`.
  @[Primitive(:simd)]
  def self.load(pointer : Pointer(Int32)) : Int32x4
  end

  # Loads four consecutive integers from *pointer*, which must be aligned to 16
  # bytes. Some targets fault on an unaligned address; use `.load` when the
  # alignment is not known.
  @[Primitive(:simd)]
  def self.load_aligned(pointer : Pointer(Int32)) : Int32x4
  end

  # Loads `slice[offset]` to `slice[offset + 3]`.
  #
  # Raises `IndexError` unless all four elements are inside *slice*.
  @[AlwaysInline]
  def self.load(slice : Slice(Int32), offset : Int32 = 0) : Int32x4
    load(Int32x4.checked_lanes(slice, offset))
  end

  # Loads `slice[offset]` to `slice[offset + 3]`, which must start on a 16-byte
  # boundary.
  #
  # Raises `IndexError` unless all four elements are inside *slice*, and
  # `ArgumentError` unless `slice.to_unsafe + offset` is aligned to 16 bytes.
  @[AlwaysInline]
  def self.load_aligned(slice : Slice(Int32), offset : Int32 = 0) : Int32x4
    load_aligned(Int32x4.checked_aligned_lanes(slice, offset))
  end

  # Stores the four lanes to *pointer*, which only needs the alignment of an
  # `Int32`.
  @[Primitive(:simd)]
  def store(pointer : Pointer(Int32)) : Nil
  end

  # Stores the four lanes to *pointer*, which must be aligned to 16 bytes.
  @[Primitive(:simd)]
  def store_aligned(pointer : Pointer(Int32)) : Nil
  end

  # Stores the four lanes to `slice[offset]` to `slice[offset + 3]`.
  #
  # Raises `IndexError` unless all four elements are inside *slice*.
  @[AlwaysInline]
  def store(slice : Slice(Int32), offset : Int32 = 0) : Nil
    store(Int32x4.checked_lanes(slice, offset))
  end

  # Stores the four lanes to `slice[offset]` to `slice[offset + 3]`, which must
  # start on a 16-byte boundary.
  #
  # Raises `IndexError` unless all four elements are inside *slice*, and
  # `ArgumentError` unless `slice.to_unsafe + offset` is aligned to 16 bytes.
  @[AlwaysInline]
  def store_aligned(slice : Slice(Int32), offset : Int32 = 0) : Nil
    store_aligned(Int32x4.checked_aligned_lanes(slice, offset))
  end

  # Returns lane *index* without checking that it is in `0...4`.
  @[Primitive(:simd)]
  def unsafe_fetch(index : Int32) : Int32
  end

  # Returns lane *index*.
  #
  # Raises `IndexError` unless *index* is in `0...4`.
  def [](index : Int) : Int32
    raise IndexError.new unless 0 <= index < LANE_COUNT
    unsafe_fetch(index.to_i32!)
  end

  # Returns the lane-wise sum, wrapping on overflow.
  @[Primitive(:simd)]
  def &+(other : Int32x4) : Int32x4
  end

  # Returns the lane-wise difference, wrapping on overflow.
  @[Primitive(:simd)]
  def &-(other : Int32x4) : Int32x4
  end

  # Returns the lane-wise product, wrapping on overflow.
  @[Primitive(:simd)]
  def &*(other : Int32x4) : Int32x4
  end

  # Returns the lane-wise bitwise AND.
  @[Primitive(:simd)]
  def &(other : Int32x4) : Int32x4
  end

  # Returns the lane-wise bitwise OR.
  @[Primitive(:simd)]
  def |(other : Int32x4) : Int32x4
  end

  # Returns the lane-wise bitwise exclusive OR.
  @[Primitive(:simd)]
  def ^(other : Int32x4) : Int32x4
  end

  # Returns each lane with every bit flipped.
  @[Primitive(:simd)]
  def ~ : Int32x4
  end

  # Returns the smaller of each pair of lanes, compared as signed integers.
  @[Primitive(:simd)]
  def min(other : Int32x4) : Int32x4
  end

  # Returns the larger of each pair of lanes, compared as signed integers.
  @[Primitive(:simd)]
  def max(other : Int32x4) : Int32x4
  end

  # Returns the mask of the lanes where `self == other`.
  @[Primitive(:simd)]
  def lanes_equal(other : Int32x4) : Int32x4
  end

  # Returns the mask of the lanes where `self != other`.
  @[Primitive(:simd)]
  def lanes_not_equal(other : Int32x4) : Int32x4
  end

  # Returns the mask of the lanes where `self < other`, compared as signed
  # integers.
  @[Primitive(:simd)]
  def lanes_less_than(other : Int32x4) : Int32x4
  end

  # Returns the mask of the lanes where `self <= other`, compared as signed
  # integers.
  @[Primitive(:simd)]
  def lanes_less_or_equal(other : Int32x4) : Int32x4
  end

  # Returns the mask of the lanes where `self > other`, compared as signed
  # integers.
  @[Primitive(:simd)]
  def lanes_greater_than(other : Int32x4) : Int32x4
  end

  # Returns the mask of the lanes where `self >= other`, compared as signed
  # integers.
  @[Primitive(:simd)]
  def lanes_greater_or_equal(other : Int32x4) : Int32x4
  end

  # Returns, in each lane, the lane of *if_true* where `self` is nonzero and the
  # lane of *if_false* where it is zero. It is named `select_lanes`, not
  # `select`, because `Enumerable#select` filters elements and this blends lanes.
  @[Primitive(:simd)]
  def select_lanes(if_true : Float32x4, if_false : Float32x4) : Float32x4
  end

  # :ditto:
  @[Primitive(:simd)]
  def select_lanes(if_true : Int32x4, if_false : Int32x4) : Int32x4
  end

  # Returns, bit by bit, the bits of *if_true* where `self` has a bit set and
  # those of *if_false* where it does not (`v128.bitselect` on wasm32, `bsl` on
  # aarch64). For a comparison mask this is the same as `#select_lanes`.
  @[AlwaysInline]
  def bit_select(if_true : Float32x4, if_false : Float32x4) : Float32x4
    Float32x4.from_bits(bit_select(if_true.to_bits, if_false.to_bits))
  end

  # :ditto:
  @[AlwaysInline]
  def bit_select(if_true : Int32x4, if_false : Int32x4) : Int32x4
    (if_true & self) | (if_false & ~self)
  end

  # Returns `true` if any lane is nonzero.
  @[AlwaysInline]
  def any_true? : Bool
    (unsafe_fetch(0) | unsafe_fetch(1) | unsafe_fetch(2) | unsafe_fetch(3)) != 0
  end

  # Returns `true` if every lane is nonzero.
  @[AlwaysInline]
  def all_true? : Bool
    (unsafe_fetch(0) != 0) & (unsafe_fetch(1) != 0) & (unsafe_fetch(2) != 0) & (unsafe_fetch(3) != 0)
  end

  # Returns the sign bit of each lane packed into the low four bits of an
  # `Int32`, lane 0 in bit 0.
  @[AlwaysInline]
  def move_mask : Int32
    ((unsafe_fetch(0) >> 31) & 1) | ((unsafe_fetch(1) >> 31) & 2) |
      ((unsafe_fetch(2) >> 31) & 4) | ((unsafe_fetch(3) >> 31) & 8)
  end

  # Returns four lanes picked from the lanes of `self` (indices 0 to 3) followed
  # by those of *other* (indices 4 to 7). It is named `shuffle_lanes`, not
  # `shuffle`, because `Array#shuffle` is a random permutation and this one is
  # fixed.
  #
  # Each index must be an integer literal (such as `5`) from 0 to 7: the indices
  # become the instruction's constant mask. A variable, a constant such as
  # `LANE = 2` or an expression such as `1 &+ 1` is a compile error.
  # The indices may be passed by name (`index0:` to `index3:`), in any order,
  # and the same rule holds for each one.
  @[Primitive(:simd)]
  def shuffle_lanes(other : Int32x4, index0 : Int32, index1 : Int32, index2 : Int32, index3 : Int32) : Int32x4
  end

  # Returns four lanes of `self` picked by the indices, each an integer literal
  # from 0 to 3. A variable, a constant or an expression is a compile error, as
  # for `#shuffle_lanes`.
  @[Primitive(:simd)]
  def swizzle(index0 : Int32, index1 : Int32, index2 : Int32, index3 : Int32) : Int32x4
  end

  # Returns lanes 0 and 1 of `self` and *other*, interleaved:
  # `self[0], other[0], self[1], other[1]`.
  @[AlwaysInline]
  def interleave_low(other : Int32x4) : Int32x4
    shuffle_lanes(other, 0, 4, 1, 5)
  end

  # Returns lanes 2 and 3 of `self` and *other*, interleaved:
  # `self[2], other[2], self[3], other[3]`.
  @[AlwaysInline]
  def interleave_high(other : Int32x4) : Int32x4
    shuffle_lanes(other, 2, 6, 3, 7)
  end

  # Returns each lane converted to the nearest `Float32`.
  @[Primitive(:simd)]
  def to_f32 : Float32x4
  end

  # Returns the `Float32x4` whose lane bits are those of `self`.
  @[AlwaysInline]
  def to_f32_bits : Float32x4
    Float32x4.from_bits(self)
  end

  # Returns `true` if every lane equals the matching lane of *other*.
  def ==(other : Int32x4) : Bool
    lanes_equal(other).all_true?
  end

  # Mixes the four lanes, in order, into *hasher*. Lanes that compare equal with
  # `#==` mix in the same way. *hasher* is a `Crystal::Hasher`; the parameter
  # keeps no type restriction because it implements the unrestricted abstract
  # `Object#hash(hasher)`.
  def hash(hasher) : Crystal::Hasher
    LANE_COUNT.times { |lane| hasher = unsafe_fetch(lane).hash(hasher) }
    hasher
  end

  # Writes `Int32x4(lane0, lane1, lane2, lane3)` to *io*.
  def to_s(io : IO) : Nil
    io << "Int32x4("
    LANE_COUNT.times do |lane|
      io << ", " if lane > 0
      unsafe_fetch(lane).to_s(io)
    end
    io << ')'
  end

  # :ditto:
  def inspect(io : IO) : Nil
    to_s(io)
  end

  # The address of `slice[offset]`, once all four lanes from it are checked to
  # be inside *slice*.
  protected def self.checked_lanes(slice : Slice(Int32), offset : Int32) : Pointer(Int32)
    unless 0 <= offset && offset <= slice.size - LANE_COUNT
      raise IndexError.new("Int32x4 lanes #{offset}..#{offset.to_i64 + LANE_COUNT - 1} out of bounds for a slice of size #{slice.size}")
    end
    slice.to_unsafe + offset
  end

  # The address of `slice[offset]`, once all four lanes from it are checked to
  # be inside *slice* and the address to be aligned to 16 bytes.
  protected def self.checked_aligned_lanes(slice : Slice(Int32), offset : Int32) : Pointer(Int32)
    pointer = checked_lanes(slice, offset)
    unless pointer.address % sizeof(Int32x4) == 0
      raise ArgumentError.new("Int32x4 aligned access at address 0x#{pointer.address.to_s(16)}, which is not a multiple of #{sizeof(Int32x4)}")
    end
    pointer
  end
end
