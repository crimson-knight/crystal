def foo(x : Proc(Int32, Int32))
  x.call(2)
end

foo ->(x : Int32) { x + 1 }
