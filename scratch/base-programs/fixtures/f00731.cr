def foo(x : T, y : String) forall T
  1
end

def foo(x : Char, y : T) forall T
  true
end

foo('a', 1)
