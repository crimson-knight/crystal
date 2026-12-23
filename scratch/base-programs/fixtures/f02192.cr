def foo(a : Int32.class)
  true
end

def foo(a : T.class) forall T
  1
end

foo(Int32)
