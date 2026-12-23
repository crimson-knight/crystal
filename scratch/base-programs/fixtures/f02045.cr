def foo(x : Int32 -> Float64)
  x.call(1)
end

foo ->(x : Int32, y : Int32) { x.to_f }
