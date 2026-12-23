def foo(a : T) forall T
  1
end

def foo(a : Array(Int32))
  true
end

foo(Array(Int32).new)
