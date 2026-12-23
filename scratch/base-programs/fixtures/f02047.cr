f = ->(x : Int32) { x.to_f }
f.as(Int32, Int32 -> Float64)
