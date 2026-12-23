lib LibC
  fun foo(x : Int32 -> Int32) : Float64
end

LibC.foo ->(x) { x + 1 }
