lib LibC
  fun foo(x : Int32) : Float64
end

lib LibC
  fun foo = bar(x : Int32) : Float64
end

LibC.foo(1)
