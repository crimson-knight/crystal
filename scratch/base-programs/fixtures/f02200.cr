def foo(a : Array(Int32))
  true
end

def foo(a : T) forall T
  1
end

foo(Array(Int32).new)
