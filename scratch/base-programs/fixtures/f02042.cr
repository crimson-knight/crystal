def foo(x : Int32 -> )
  x.call(1)
end

foo ->(x : Int32) { x.to_f }
