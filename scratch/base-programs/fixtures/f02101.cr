def foo(proc : Proc(*T, R)) forall T, R
  {T, R}
end

foo(->(x : Int32, y : Float64) { 'a' })
