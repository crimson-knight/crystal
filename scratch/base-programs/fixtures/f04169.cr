require "prelude"

record Wide, first : Int64, second : Int64, third : Int64, fourth : Int32

struct Pair(A, B)
  def initialize(@first : A, @second : B)
  end
end

lib LibOverlay
  union Overlay
    number : Int32
    wide : Int64[3]
    byte : UInt8
  end
end

class Chain
  @following : Chain?
  @payload : Pair(Wide, Int32) | Wide | Int8 | Nil
  @overlay = LibOverlay::Overlay.new

  def initialize(@following = nil, @payload = nil)
  end
end

chain = Chain.new(Chain.new, Pair.new(Wide.new(1_i64, 2_i64, 3_i64, 4), 5))
entry_or_nil = {"key" => Wide.new(1_i64, 2_i64, 3_i64, 4)}.first?
tuple_or_nil = rand < 2 ? {Pair.new("text", Wide.new(1_i64, 2_i64, 3_i64, 4)), 1} : nil
named_tuple_or_number = rand < 2 ? {wide: Wide.new(1_i64, 2_i64, 3_i64, 4), flag: true} : 1_u8
