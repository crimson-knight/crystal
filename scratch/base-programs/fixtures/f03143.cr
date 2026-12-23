def foo(&block : Int32 ->)
  yield 1
  block.call 2
end

a = 0
foo { |x| a &+= x }
a
