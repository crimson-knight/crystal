def foo(x, *y : *T) forall T
  T
end

foo 1, 'a', ""
