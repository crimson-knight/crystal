require "prelude"

def foo(x : T) forall T
  T.to_s
end

a = 1 || 1.5
foo(a)
