def foo(&block : Int32 -> U) forall U
  block.call(1)
end

foo do
  1.5
end
