require "prelude"

fun foo(f : Int32 -> Int32) : Int32
  f.call(1)
end

foo(->(x : Int32) { x &+ 1 })
