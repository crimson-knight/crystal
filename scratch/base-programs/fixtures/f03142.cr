def foo(&block : Int32 -> Int32)
  block.call(1)
end

a = 1
f = ->(x : Int32) { x &+ a }
foo &f
