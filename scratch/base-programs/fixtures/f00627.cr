def capture(&block)
  block.call
end
def foo
  yield nil
end
z = nil
foo do |x|
  capture do
    x = 1
  end
  z = x
end
z
