def foo(x : Nil | U) forall U
  U
end

foo(nil || 1)
