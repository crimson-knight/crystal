def capture(&block)
  block
end
def foo(x)
  capture do
    x &+ 1
  end
  x = 1 == 2 ? 1 : nil
end
foo(1)
