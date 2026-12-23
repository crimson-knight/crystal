alias Port = UInt16
@[Bounds(a: 1..2, b: 1..2, c: 1..2, d: 0..3, e: [true], f: ["x"], g: :nilable, returns: :nilable)]
def read(a : Int32?, b : Nil | Port, c : Union(Int64, Nil), d : Bytes?, e : Bool?, f : String | Nil, g : Array(Int32)?) : Port?
  b
end
puts read(1, 2_u16, 1_i64, nil, nil, nil, nil)
