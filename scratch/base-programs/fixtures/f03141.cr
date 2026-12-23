def foo(&block : Int32 -> U) forall U
  block.call(1)
end

a = 1
v = foo do
  1.5 + a
end
v.to_i!
