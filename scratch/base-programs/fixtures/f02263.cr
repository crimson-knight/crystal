def foo(x : NamedTuple())
  x
end

def bar(**opts : **T) forall T
  opts
end

foo(bar)
