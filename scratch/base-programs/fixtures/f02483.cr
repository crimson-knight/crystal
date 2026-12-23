def foo(x : Tuple(*A, *B)) forall A, B
end

foo({1, 'a'})
