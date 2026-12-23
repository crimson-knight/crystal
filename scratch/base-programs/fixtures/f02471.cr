def foo(*a)
  foo(a)
end

def foo(a : Tuple(String))
end

foo("a", "b")
