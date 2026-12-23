def foo(x : Int32 -> Float64)
  x.call(1)
end

foo ->(x : Int64) { x.to_f }
