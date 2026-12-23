def foo(a : Int32)
  true
end

def foo(a : T) forall T
  1
end

foo(1)
