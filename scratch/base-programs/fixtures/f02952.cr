require "prelude"

a = 1 || 1.5 || 'a'
b = a.as(Int32 | Float64)
b.abs.to_i
