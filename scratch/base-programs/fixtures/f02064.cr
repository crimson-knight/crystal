def foo(x : Proc)
  x.call(2)
end

foo ->(x : Int32) { x + 1 }
