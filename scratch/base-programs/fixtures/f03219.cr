def foo(x, y = 1)
  1
end

def foo(x, y : String)
  2
end

foo 1, "hello"
