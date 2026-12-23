def foo(x : Proc(Nil))
  x
end

a = 1
proc = foo(->{ a = 2 })
proc.call
a
