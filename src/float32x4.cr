# Four `Float32` lanes held as one value, the shape of a 128-bit SIMD register.
#
# The compiler lowers `Float32x4` to the LLVM vector `<4 x float>`, so each
# operation below is one vector instruction: `f32x4` operations on wasm32 built
# with `--mattr=+simd128`, NEON on aarch64 and SSE on x86_64. On a target without
# vector registers LLVM splits the instruction into four scalar ones, which give
# the same results, apart from the sign and payload of a NaN, which IEEE 754
# leaves open (`#fma` is where they differ in practice).
#
# Every operation works lane by lane unless its documentation says otherwise,
# and follows IEEE 754 binary32 arithmetic in each lane, as `Float32` does, with
# one exception: `#min` and `#max` are IEEE 754-2019 `minimum` and `maximum`,
# which return NaN when either lane is NaN, while `Math.min` and `Math.max` on
# two `Float32` values return the other value.
#
# ```
# a = Float32x4.new(1.0_f32, 2.0_f32, 3.0_f32, 4.0_f32)
# b = Float32x4.splat(10.0_f32)
# (a * b + a)[3] # => 44.0_f32
# ```
#
# Comparisons return an `Int32x4` mask (every bit set where the comparison
# holds, none where it does not), which `Int32x4#select_lanes` and
# `Int32x4#bit_select` turn back into values.
#
# Data-oriented code keeps its fields as arrays of `Float32` and moves four
# elements at a time with `.load` and `#store`. Records stored as rows of four
# floats become columns with `.load_transposed` and go back with
# `.store_transposed`.
struct Float32x4
  # The number of lanes.
  LANE_COUNT = 4

  # Returns a vector whose lanes are *lane0* to *lane3*, in that order.
  @[Primitive(:simd)]
  def self.new(lane0 : Float32, lane1 : Float32, lane2 : Float32, lane3 : Float32) : Float32x4
  end

  # Returns a vector with *value* in every lane.
  @[Primitive(:simd)]
  def self.splat(value : Float32) : Float32x4
  end

  # Returns a vector with `0.0` in every lane.
  @[AlwaysInline]
  def self.zero : Float32x4
    splat(0.0_f32)
  end

  # Loads four consecutive floats from *pointer*, which only needs the alignment
  # of a `Float32`.
  @[Primitive(:simd)]
  def self.load(pointer : Pointer(Float32)) : Float32x4
  end

  # Loads four consecutive floats from *pointer*, which must be aligned to 16
  # bytes. Some targets fault on an unaligned address; use `.load` when the
  # alignment is not known.
  @[Primitive(:simd)]
  def self.load_aligned(pointer : Pointer(Float32)) : Float32x4
  end

  # Loads `slice[offset]` to `slice[offset + 3]`.
  #
  # Raises `IndexError` unless all four elements are inside *slice*.
  @[AlwaysInline]
  def self.load(slice : Slice(Float32), offset : Int32 = 0) : Float32x4
    load(Float32x4.checked_lanes(slice, offset))
  end

  # Loads `slice[offset]` to `slice[offset + 3]`, which must start on a 16-byte
  # boundary.
  #
  # Raises `IndexError` unless all four elements are inside *slice*, and
  # `ArgumentError` unless `slice.to_unsafe + offset` is aligned to 16 bytes.
  @[AlwaysInline]
  def self.load_aligned(slice : Slice(Float32), offset : Int32 = 0) : Float32x4
    load_aligned(Float32x4.checked_aligned_lanes(slice, offset))
  end

  # Returns the vector whose lane bits are those of *bits*.
  @[Primitive(:simd)]
  def self.from_bits(bits : Int32x4) : Float32x4
  end

  # Returns the four columns of the 4 x 4 matrix whose rows are *row0* to
  # *row3*: lane `j` of column `i` is lane `i` of row `j`.
  #
  # ```
  # columns = Float32x4.transpose(
  #   Float32x4.new(1, 2, 3, 4), Float32x4.new(5, 6, 7, 8),
  #   Float32x4.new(9, 10, 11, 12), Float32x4.new(13, 14, 15, 16))
  # columns[0] # => Float32x4(1.0, 5.0, 9.0, 13.0)
  # ```
  @[AlwaysInline]
  def self.transpose(row0 : Float32x4, row1 : Float32x4, row2 : Float32x4, row3 : Float32x4) : {Float32x4, Float32x4, Float32x4, Float32x4}
    low01 = row0.interleave_low(row1)   # r0[0] r1[0] r0[1] r1[1]
    low23 = row2.interleave_low(row3)   # r2[0] r3[0] r2[1] r3[1]
    high01 = row0.interleave_high(row1) # r0[2] r1[2] r0[3] r1[3]
    high23 = row2.interleave_high(row3) # r2[2] r3[2] r2[3] r3[3]
    {
      low01.shuffle_lanes(low23, 0, 1, 4, 5),
      low01.shuffle_lanes(low23, 2, 3, 6, 7),
      high01.shuffle_lanes(high23, 0, 1, 4, 5),
      high01.shuffle_lanes(high23, 2, 3, 6, 7),
    }
  end

  # Gathers four rows of four floats, one from each pointer, and returns them as
  # columns (see `.transpose`). This is the gather of a structure-of-arrays
  # kernel that reads four records stored as rows: lane `j` of column `i` is
  # `row_pointer_j[i]`. The pointers only need the alignment of a `Float32`.
  @[AlwaysInline]
  def self.load_transposed(row_pointer0 : Pointer(Float32), row_pointer1 : Pointer(Float32),
                           row_pointer2 : Pointer(Float32), row_pointer3 : Pointer(Float32)) : {Float32x4, Float32x4, Float32x4, Float32x4}
    transpose(load(row_pointer0), load(row_pointer1), load(row_pointer2), load(row_pointer3))
  end

  # Scatters *columns* back into four rows of four floats, the inverse of
  # `.load_transposed`: `row_pointers[j][i]` becomes lane `j` of `columns[i]`.
  # The pointers only need the alignment of a `Float32`.
  @[AlwaysInline]
  def self.store_transposed(columns : {Float32x4, Float32x4, Float32x4, Float32x4},
                            row_pointers : {Pointer(Float32), Pointer(Float32), Pointer(Float32), Pointer(Float32)}) : Nil
    row0, row1, row2, row3 = transpose(columns[0], columns[1], columns[2], columns[3])
    row0.store(row_pointers[0])
    row1.store(row_pointers[1])
    row2.store(row_pointers[2])
    row3.store(row_pointers[3])
  end

  # Stores the four lanes to *pointer*, which only needs the alignment of a
  # `Float32`.
  @[Primitive(:simd)]
  def store(pointer : Pointer(Float32)) : Nil
  end

  # Stores the four lanes to *pointer*, which must be aligned to 16 bytes.
  @[Primitive(:simd)]
  def store_aligned(pointer : Pointer(Float32)) : Nil
  end

  # Stores the four lanes to `slice[offset]` to `slice[offset + 3]`.
  #
  # Raises `IndexError` unless all four elements are inside *slice*.
  @[AlwaysInline]
  def store(slice : Slice(Float32), offset : Int32 = 0) : Nil
    store(Float32x4.checked_lanes(slice, offset))
  end

  # Stores the four lanes to `slice[offset]` to `slice[offset + 3]`, which must
  # start on a 16-byte boundary.
  #
  # Raises `IndexError` unless all four elements are inside *slice*, and
  # `ArgumentError` unless `slice.to_unsafe + offset` is aligned to 16 bytes.
  @[AlwaysInline]
  def store_aligned(slice : Slice(Float32), offset : Int32 = 0) : Nil
    store_aligned(Float32x4.checked_aligned_lanes(slice, offset))
  end

  # Returns lane *index* without checking that it is in `0...4`.
  @[Primitive(:simd)]
  def unsafe_fetch(index : Int32) : Float32
  end

  # Returns lane *index*.
  #
  # Raises `IndexError` unless *index* is in `0...4`.
  def [](index : Int) : Float32
    raise IndexError.new unless 0 <= index < LANE_COUNT
    unsafe_fetch(index.to_i32!)
  end

  # Returns the lane-wise sum.
  @[Primitive(:simd)]
  def +(other : Float32x4) : Float32x4
  end

  # Returns the lane-wise difference.
  @[Primitive(:simd)]
  def -(other : Float32x4) : Float32x4
  end

  # Returns the lane-wise product.
  @[Primitive(:simd)]
  def *(other : Float32x4) : Float32x4
  end

  # Returns the lane-wise quotient.
  @[Primitive(:simd)]
  def /(other : Float32x4) : Float32x4
  end

  # Returns each lane with its sign flipped, including zeros and NaNs.
  @[Primitive(:simd)]
  def - : Float32x4
  end

  # Returns each lane with its sign bit cleared.
  @[Primitive(:simd)]
  def abs : Float32x4
  end

  # Returns the square root of each lane, correctly rounded.
  @[Primitive(:simd)]
  def sqrt : Float32x4
  end

  # Returns the smaller of each pair of lanes, as IEEE 754-2019 `minimum`
  # defines it: `-0.0` is smaller than `0.0`, and a NaN in either lane gives a
  # NaN (unlike `Math.min`, which ignores a NaN). This is `f32x4.min` on wasm32
  # and `fmin` on aarch64; it gives the same results with every LLVM version
  # the compiler builds with.
  @[Primitive(:simd)]
  def min(other : Float32x4) : Float32x4
  end

  # Returns the larger of each pair of lanes, as IEEE 754-2019 `maximum`
  # defines it: `0.0` is larger than `-0.0`, and a NaN in either lane gives a
  # NaN (unlike `Math.max`, which ignores a NaN). This is `f32x4.max` on wasm32
  # and `fmax` on aarch64; it gives the same results with every LLVM version
  # the compiler builds with.
  @[Primitive(:simd)]
  def max(other : Float32x4) : Float32x4
  end

  # Returns `self * multiplier + addend` in each lane, rounded once, as
  # `Math.fma` does for one value.
  #
  # Targets with a fused multiply-add instruction (aarch64, x86_64 with FMA)
  # use it; other targets (wasm32 among them) compute the same single-rounding
  # result through the C library's `fmaf`, which is much slower. Write
  # `self * multiplier + addend` when two roundings are acceptable.
  #
  # A NaN result may carry a different sign bit on different targets (aarch64's
  # `fmla` and wasm32's `fmaf` disagree), as IEEE 754 allows; every other result
  # is the same everywhere.
  @[Primitive(:simd)]
  def fma(multiplier : Float32x4, addend : Float32x4) : Float32x4
  end

  # Returns the mask of the lanes where `self == other` (false for a NaN).
  @[Primitive(:simd)]
  def lanes_equal(other : Float32x4) : Int32x4
  end

  # Returns the mask of the lanes where `self != other` (true for a NaN).
  @[Primitive(:simd)]
  def lanes_not_equal(other : Float32x4) : Int32x4
  end

  # Returns the mask of the lanes where `self < other` (false for a NaN).
  @[Primitive(:simd)]
  def lanes_less_than(other : Float32x4) : Int32x4
  end

  # Returns the mask of the lanes where `self <= other` (false for a NaN).
  @[Primitive(:simd)]
  def lanes_less_or_equal(other : Float32x4) : Int32x4
  end

  # Returns the mask of the lanes where `self > other` (false for a NaN).
  @[Primitive(:simd)]
  def lanes_greater_than(other : Float32x4) : Int32x4
  end

  # Returns the mask of the lanes where `self >= other` (false for a NaN).
  @[Primitive(:simd)]
  def lanes_greater_or_equal(other : Float32x4) : Int32x4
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
  #
  # ```
  # a = Float32x4.new(0, 1, 2, 3)
  # b = Float32x4.new(4, 5, 6, 7)
  # a.shuffle_lanes(b, 0, 4, 1, 5) # => Float32x4(0.0, 4.0, 1.0, 5.0)
  # ```
  @[Primitive(:simd)]
  def shuffle_lanes(other : Float32x4, index0 : Int32, index1 : Int32, index2 : Int32, index3 : Int32) : Float32x4
  end

  # Returns four lanes of `self` picked by the indices, each an integer literal
  # from 0 to 3. A variable, a constant or an expression is a compile error, as
  # for `#shuffle_lanes`.
  #
  # ```
  # Float32x4.new(0, 1, 2, 3).swizzle(3, 3, 0, 1) # => Float32x4(3.0, 3.0, 0.0, 1.0)
  # ```
  @[Primitive(:simd)]
  def swizzle(index0 : Int32, index1 : Int32, index2 : Int32, index3 : Int32) : Float32x4
  end

  # Returns lanes 0 and 1 of `self` and *other*, interleaved:
  # `self[0], other[0], self[1], other[1]`.
  @[AlwaysInline]
  def interleave_low(other : Float32x4) : Float32x4
    shuffle_lanes(other, 0, 4, 1, 5)
  end

  # Returns lanes 2 and 3 of `self` and *other*, interleaved:
  # `self[2], other[2], self[3], other[3]`.
  @[AlwaysInline]
  def interleave_high(other : Float32x4) : Float32x4
    shuffle_lanes(other, 2, 6, 3, 7)
  end

  # Returns the bits of each lane as an `Int32x4`, unchanged.
  @[Primitive(:simd)]
  def to_bits : Int32x4
  end

  # Returns `true` if every lane equals the matching lane of *other*, as
  # `Float32#==` compares them: a NaN equals nothing, and `-0.0` equals `0.0`.
  def ==(other : Float32x4) : Bool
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

  # Writes `Float32x4(lane0, lane1, lane2, lane3)` to *io*.
  def to_s(io : IO) : Nil
    io << "Float32x4("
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
  protected def self.checked_lanes(slice : Slice(Float32), offset : Int32) : Pointer(Float32)
    unless 0 <= offset && offset <= slice.size - LANE_COUNT
      raise IndexError.new("Float32x4 lanes #{offset}..#{offset.to_i64 + LANE_COUNT - 1} out of bounds for a slice of size #{slice.size}")
    end
    slice.to_unsafe + offset
  end

  # The address of `slice[offset]`, once all four lanes from it are checked to
  # be inside *slice* and the address to be aligned to 16 bytes.
  protected def self.checked_aligned_lanes(slice : Slice(Float32), offset : Int32) : Pointer(Float32)
    pointer = checked_lanes(slice, offset)
    unless pointer.address % sizeof(Float32x4) == 0
      raise ArgumentError.new("Float32x4 aligned access at address 0x#{pointer.address.to_s(16)}, which is not a multiple of #{sizeof(Float32x4)}")
    end
    pointer
  end
end
