def foo(x : Proc(T, U)) forall T, U
  T
end

foo ->(x : Int32) { x + 1 }
