def block(&block)
  block.call
end
def times
  yield
  yield
end
x = 1
times do
  if x.is_a?(Int32)
    x &+ 2
  end
  block do
    x = "hello"
  end
end
