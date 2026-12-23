def foo(x : -> U) forall U
  x.call
end

def foo(x : Nil)
  0
end

a = 1 == 1 ? (->{ 3 }) : nil
foo(a)
