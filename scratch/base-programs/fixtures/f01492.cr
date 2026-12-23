lib LibC
  fun foo(x : Int32, y : Float64, ...) : Float64
end

t = {1, 2.5, 3, 4}
LibC.foo *t
