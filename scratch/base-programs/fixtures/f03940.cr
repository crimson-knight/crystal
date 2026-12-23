a = 1 || 1.5

foo = ->(x : Int32 | Float64) { x }
foo.call(a)
foo.call(a).to_i!
