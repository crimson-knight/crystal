class Bar(T)
end

def foo(x : T) forall T
  Bar(T).new
end

foo(1 || 'a')
