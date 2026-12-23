lib LibProbe
  fun probe(values : StaticArray(Float32x4, 4)*, pair : {Float32x4, Int32}*, named : Pointer({vector: Float32x4})) : Int32
  fun probe_tuple(values : {Float32x4*, Int32}) : Int32
end

@[Extern]
struct Holder
  def initialize(@values : StaticArray(Float32x4, 4)*)
  end
end
