def foo(proc : Proc(*T, R)) forall T, R
  {T, R}
end

foo(->(x : Int32) { 'a' })
