lib LibC
  fun foo(x : Int32 -> Int32) : Float64
end

def callback(x)
  x + 1
end

LibC.foo ->callback
