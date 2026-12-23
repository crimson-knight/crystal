def foo(&block : Int32 -> Int32)
  block.call(1)
end

a = 1
foo do |x|
  x &+ a
end
