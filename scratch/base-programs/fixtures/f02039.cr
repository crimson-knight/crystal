def foo
  yield 1
end

f = ->(x : Int32) { x.to_f }
foo &f
