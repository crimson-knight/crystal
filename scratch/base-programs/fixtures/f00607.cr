def foo(&block : Int32 -> U)
  block
end

f = ->(x : Int64) { x + 1 }
foo &f
