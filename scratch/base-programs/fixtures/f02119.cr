def foo(x : Proc(String, Nil))
  x
end

foo(->(x : String) { 1 })
