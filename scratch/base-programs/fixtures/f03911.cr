f = -> : Int32 | Float64 { 1 }
x = f.call
x.is_a?(Int32) && x == 1
