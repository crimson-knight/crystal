def foo(a : T) forall T
  1
end

def foo(a : Array(T)) forall T
  true
end

foo(Array(Int32).new)
