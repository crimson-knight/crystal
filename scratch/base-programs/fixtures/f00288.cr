def foo(&block)
  block.call
end

foo do
  class B
  end
end
