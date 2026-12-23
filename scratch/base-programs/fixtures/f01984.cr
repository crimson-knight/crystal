def foo(*, x)
  x
end

def foo(*, x)
  previous_def
end

foo(x: 1)
