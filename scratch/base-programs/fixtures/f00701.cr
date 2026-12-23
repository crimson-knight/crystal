def foo(x : Nil | U) forall U
  U
end

foo(1 || nil)
