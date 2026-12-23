def foo(*, x a)
  a
end

def foo(*, x b)
  previous_def
end

foo(x: 1)
