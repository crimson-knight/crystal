def foo(x : Tuple(A, *B, C)) forall A, B, C
  {A, B, C}
end

foo({1, 'a', true, 1.5})
