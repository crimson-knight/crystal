def foo(&block)
  block
end

block = foo do
  {0, 0, 42, 0}
end
block.call
