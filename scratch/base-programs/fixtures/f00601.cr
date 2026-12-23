def foo(&block : Int32 -> Int32)
  block.call(1)
end

foo do |x|
  x.to_f
end
