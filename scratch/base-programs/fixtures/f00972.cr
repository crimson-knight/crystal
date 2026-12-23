def foo(*, bar foo)
  1
end

def foo(*, baz foo)
  2
end

foo(bar: 1) + foo(baz: 1)
