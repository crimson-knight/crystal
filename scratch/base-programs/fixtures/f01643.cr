module T
end

def foo(x : T) forall T
  {{ ::T.module? ? 1 : 'a' }}
end

foo("")
