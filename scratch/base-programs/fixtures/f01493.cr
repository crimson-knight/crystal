lib LibC
  fun foo(x : Int32, y : Float64) : Float64
end

t = {y: 2.5, x: 3}
LibC.foo **t
