def foo(x)
  {'a', ""}
end

def raise(msg)
  while true
  end
end

def bar
  x = 1
  return true if x.is_a?(Int32)
  a, b = foo(x)
end

bar
