def foo(unused, foo : Int64)
  unused
end

def foo(foo : Int64)
  foo
end

foo(foo: 1)
