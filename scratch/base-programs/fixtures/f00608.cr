def foo(&block : Int32, Int32 -> U)
  block
end

f = ->(x : Int32) { x + 1 }
foo &f
