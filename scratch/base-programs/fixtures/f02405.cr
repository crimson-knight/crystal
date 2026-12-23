def foo(&block : Int32[Int32] -> Int32)
  block.call([0])
end

foo { |x| 0 }
