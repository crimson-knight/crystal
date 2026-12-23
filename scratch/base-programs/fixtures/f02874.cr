def foo
  yield
end

def bar(&block : -> Int32)
  block
end

foo do
  block = bar do
    next 123
  end
  block.call
end
