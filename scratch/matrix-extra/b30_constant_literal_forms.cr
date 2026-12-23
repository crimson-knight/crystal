module Sizes
  HEX = 0xFF_u8
  BIG = 1_000_000_i64
  MASK = ((1 << 12) - 1) | 0b1
  HALF = MASK / 2
  NEG = -BIG
  PART = (BIG // 3).to_i32 % 1000
  WRAP = Int32::MAX &+ 1
end
include Sizes
@[Bounds(a: 0..HEX, b: NEG..BIG, c: [MASK, PART], d: 0.0..HALF, e: WRAP..0)]
def read(a : UInt8, b : Int64, c : Int32, d : Float64, e : Int32)
  a
end
puts read(1_u8, 2_i64, 4095, 1.0, 0)
