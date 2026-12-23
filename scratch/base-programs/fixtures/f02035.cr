lib LibC
  alias Callback = Int32 -> Int32
  fun foo(x : Callback) : Float64
end

f = ->(x : Int32) { x + 1 }
LibC.foo f
