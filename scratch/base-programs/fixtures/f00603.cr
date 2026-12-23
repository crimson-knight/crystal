def foo(&block : -> U) forall U
  block.call
end

foo do
  1.5
end
