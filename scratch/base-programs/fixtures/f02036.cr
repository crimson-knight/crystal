lib LibC
  type Callback = Int32 -> Int32
  fun foo : Callback
  fun bar(x : Callback) : Float64
end

LibC.bar LibC.foo
