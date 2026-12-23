def foo(*, x)
  x
end

def foo(*, x)
  previous_def x: x || 'a'
end

foo(x: 1)
