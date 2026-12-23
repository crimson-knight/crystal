def foo(&block : Int32, Int32 -> Int32)
  block.call(1, 2)
end

foo do |_, _|
  3
end
