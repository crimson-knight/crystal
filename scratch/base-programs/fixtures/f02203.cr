def foo(a : Array(T)) forall T
  true
end

def foo(a : T) forall T
  1
end

foo(Array(Int32).new)
